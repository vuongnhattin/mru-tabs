# Lessons Learned & Troubleshooting Guide (For Future Agents)

This document records the real issues encountered while building and running **MRU Tabs** on macOS (including **macOS 27**), along with root causes, diagnostic commands, and permanent fixes. Read this before modifying event tapping, permissions, routing, or build scripts.

---

## 1. macOS 27.3 Per-App Permissions: `kAXTrustedCheckOptionTargetBundleIdentifier` & `CGEvent.tapCreateForPid`

- **Minimum OS:** MRU Tabs targets **macOS 27.3+** exclusively (`Package.swift` `.macOS("27.3")`, `Info.plist` `LSMinimumSystemVersion` `27.3`). All pre-27.3 global Accessibility and `.cgSessionEventTap` fallbacks have been removed.
- **Root Cause & Mechanism on macOS 27.3:**
  - Global **Accessibility** (*Privacy & Security → Accessibility*) is restricted to designated assistive apps (screen readers, dictation tools).
  - Non-assistive apps use per-app control under **Privacy & Security → System & App Protection Override** (*Choose Apps* → **Always** for Brave / Chrome).
  - With per-app browser permission only, WindowServer does **not** deliver browser keyboard events to a global `.cgSessionEventTap` — events only reach a PID-targeted tap via **`CGEvent.tapCreateForPid(pid: browserPid, place: .headInsertEventTap, options: .defaultTap, ...)`**.
  - macOS 27.3 SDK (`AXUIElement.h`) introduces **`kAXTrustedCheckOptionTargetBundleIdentifier`** (and `kAXTrustedCheckTargetAllApplications`):
    - Calling `AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionTargetBundleIdentifier: bundleId, kAXTrustedCheckOptionPrompt: false])` accurately checks per-app access **even when the target browser is not running**.
    - Setting `kAXTrustedCheckOptionPrompt: true` triggers the native macOS 27.3 per-app prompt via `universalAccessAuthWarn` **the first time**, but if the user ever dismissed/denied the prompt earlier, `universalAccessAuthWarn` logs `phase=recentlyDenied via=bundle` and **silently drops all subsequent prompts** with no error return.
    - **Mitigation:** After calling `requestAccess(forBundleId:)`, check `Permissions.isSystemPermissionPromptVisible()` after ~0.45s; if no `universalAccessAuthWarn` dialog appeared and access is still denied, automatically open *System & App Protection Override* (`x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility`) and display inline instructions pointing to *System & App Protection Override → Always*.
- **Rules for future agents:**
  - Do **not** revert `EventTapController` to `.cgSessionEventTap` or `.cghidEventTap` — both global taps return valid ports (`enabled=true`) yet receive 0 browser events under macOS 27.3 per-app control.
  - Always check/request per-browser access with `kAXTrustedCheckOptionTargetBundleIdentifier` instead of bare `AXIsProcessTrusted()`.
  - Keep a fallback button opening `x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility` so users who previously denied the prompt or chose *Ask First* can switch to **Always** under *System & App Protection Override*.

---

## 2. Suppressing Mission Control (`Ctrl+↑` / `Ctrl+↓`) Without a Global HID Tap

- **Symptom:**
  - While holding `Ctrl` after `Ctrl+Tab`, pressing `↑` or `↓` triggers macOS **Mission Control** / **Application Windows** instead of navigating the overlay.
- **Root Cause:**
  - Mission Control (`Ctrl+↑`) and Application Windows (`Ctrl+↓`) are WindowServer **Symbolic Hotkeys** processed *before* events reach Brave's PID tap (`CGEvent.tapCreateForPid`).
- **Fix (in `SymbolicHotKeySuppressor.swift` & `AppDelegate.swift`):**
  - Resolve SkyLight's `CGSGetSymbolicHotKeyValue`, `CGSIsSymbolicHotKeyEnabled`, and `CGSSetSymbolicHotKeyEnabled` via `dlsym`.
  - On session start (`.sendBegin`), temporarily disable only currently-enabled symbolic hotkeys bound to `Ctrl+↑` / `Ctrl+↓` (excluding Cmd/Opt), writing their IDs to `UserDefaults` (`suppressedSymbolicHotKeyIds`) beforehand.
  - Immediately restore them on `.sendCommit`, `.sendCancel`, `.hideOverlay`, `applicationWillTerminate`, and `recoverOnLaunch()` (crash safety).
  - Outside an active switcher session, `Ctrl+↑` / `Ctrl+↓` continue to trigger Mission Control normally.

---

## 3. Borderless `NSPanel` Rounded Corners, Hover & Auto-Scroll Gotchas

- **White/rectangular 4-corner bleed on `NSVisualEffectView`:**
  - Setting `effect.layer?.cornerRadius` alone does not clip `NSVisualEffectView`'s backdrop or window shadow cleanly.
  - **Fix:** Set `effect.maskImage` to a stretchable rounded-rect `NSImage` (with `capInsets`), set `hostingView.layer?.backgroundColor = NSColor.clear.cgColor`, clip SwiftUI content to the same `cornerRadius`, and call `panel.invalidateShadow()` after `panel.setFrame(...)`.
- **Hover in a non-activating `NSPanel`:**
  - Set `panel.acceptsMouseMovedEvents = true` so SwiftUI `.onHover` receives hover updates without stealing focus from Brave.
- **Auto-scroll in `ScrollViewReader`:**
  - `LazyVStack` + conflicting `.id(index)` inside `ForEach(..., id: \.element.tabId)` fails to scroll off-screen rows on macOS.
  - **Fix:** Use `VStack` and call `proxy.scrollTo(tab.tabId, anchor: ...)` matching the `ForEach` identity on `.onAppear`, `.onChange(of: selectedIndex)`, and `.onChange(of: tabs.count)`.

---

## 4. Extension Focus Race & `Clients: 1 (none focused)` Fail-Open

- **Symptom:**
  - Extension popup shows `connected`, menu bar shows `Accessibility: Granted`, `Clients: 1 (none focused)`, and `Ctrl+Tab` falls through to Brave.
- **Root Cause:**
  1. In `extension/src/background.js`, `chrome.windows.onFocusChanged` previously `await`ed `chrome.storage.session` and `chrome.tabs.query` *before* calling `nativeClient.send({ type: "focus", ... })`. Rapid macOS `WINDOW_ID_NONE` ↔ `windowId` transitions could complete out of order and leave `focused: false`.
  2. In `native/Sources/MRUTabsApp/ClientRegistry.swift`, `targetClientId()` previously returned `nil` whenever no client had `focused == true`. Transient `WINDOW_ID_NONE` events on macOS (e.g., clicking menu bar, closing popups, switching Spaces) caused unnecessary fail-open even when Brave was frontmost and only 1 profile was connected.
- **Fix:**
  - Send `{ type: "focus", focused, windowId }` **synchronously** at the start of `chrome.windows.onFocusChanged` (before any `await`).
  - Self-heal focus state inside `chrome.tabs.onActivated` if `!focusState.focused`.
  - In `ClientRegistry.targetClientId()`: prefer `focused == true` (latest `lastFocusChange`), then fall back to the sole connected client (when `clients.count == 1`), or the client with the most recent `lastFocusedAt`.
  - Still **fail open** when `0` clients are connected or Brave is not frontmost.

---

## 5. `host_not_found` (`Specified native messaging host not found.`)

- **Symptom:**
  - Extension popup shows `Native Host: host_not_found` with `Specified native messaging host not found.`
- **Root Cause:**
  - Unpacked extension was loaded in Brave before `./scripts/install.sh` created `~/Applications/MRUTabs.app` and `~/Library/Application Support/BraveSoftware/Brave-Browser/NativeMessagingHosts/com.mrutabs.relay.json` (or `allowed_origins` Extension ID did not match `extension/.extension-id`).
- **Fix:**
  - Always run `./scripts/install.sh` (which generates `.extension-key.pem` & `extension/.extension-id` if missing, installs `~/Applications/MRUTabs.app`, writes the native messaging host manifest with absolute `path` and trailing `/` in `allowed_origins`, and launches the app).
  - Then click **Reconnect** in the extension popup.

---

## 6. macOS `/bin/bash` 3.2 + `set -u` Fails on Empty Array Expansion

- **Symptom:**
  - `./scripts/build-app.sh` fails with `EXTRA_FLAGS[@]: unbound variable` when `SWIFT_BUILD_FLAGS` is unset.
- **Root Cause:**
  - macOS ships `/bin/bash` 3.2, where `"${ARR[@]}"` triggers `unbound variable` under `set -u` when `ARR` is empty.
- **Fix:**
  - Always expand optional arrays as `${EXTRA_FLAGS[@]+"${EXTRA_FLAGS[@]}"}` in scripts under `scripts/`.

---

## 7. SwiftPM Builds Inside Sandboxed Environments

- **Symptom:**
  - `swift build` / `swift test` fails with:
    `error opening '/var/folders/.../C/clang/ModuleCache/...' for output: Operation not permitted`.
- **Root Cause:**
  - `swiftc` writes module caches to Darwin's per-user cache dir (`/var/folders/.../C/...`), which is blocked in sandboxes that only allow workspace + `/tmp`.
- **Fix:**
  - Override cache paths to `/tmp` when running sandboxed:
    ```bash
    CLANG_MODULE_CACHE_PATH=/tmp/mru-tabs-clang-cache \
    SWIFTPM_MODULECACHE_OVERRIDE=/tmp/mru-tabs-swift-cache \
    swift test --package-path native --disable-sandbox \
      --cache-path /tmp/mru-tabs-spm-cache --scratch-path native/.build
    ```

---

## 8. Quick Diagnostic & Hygiene Notes

- **`zsh` `log` builtin:** In `zsh`, `log` is a shell builtin. Always invoke `/usr/bin/log`:
  ```bash
  /usr/bin/log show --predicate 'subsystem == "com.mrutabs"' --last 5m --info
  ```
- **Unified log persistence:** `.info` logs are not reliably persisted by macOS unified logging; use `logger.notice(...)` temporarily when debugging live runs.
- **Secure Event Input check:** If keyboard events stop reaching the tap globally, check whether another app enabled Secure Input:
  ```bash
  ioreg -l -w 0 | grep -i SecureInput
  ```
- **Release-mode `AppDelegate` lifetime:** `NSApplication.shared.delegate` is weak; keep `withExtendedLifetime(delegate) { app.run() }` in `native/Sources/MRUTabsApp/main.swift` so release optimizations never deallocate `AppDelegate` early.
- **Code signing & TCC:** Ad-hoc builds (`SIGN_IDENTITY="-"`) change signature on every rebuild. If you have a local Apple Development certificate, pass `SIGN_IDENTITY="Apple Development: ..."` to `./scripts/install.sh` to avoid re-granting permissions after rebuilds.
