<p align="center">
  <img src="extension/icons/128.png" width="96" alt="MRU Tabs icon">
</p>

<h1 align="center">MRU Tabs</h1>

<p align="center">
  Native macOS <code>Ctrl+Tab</code> Most-Recently-Used tab switcher for Brave and Chrome.<br>
  Fast tap to jump, hold to browse.
</p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#everything-it-does">Features</a> ·
  <a href="#architecture">Architecture</a> ·
  <a href="#private-by-default">Privacy</a> ·
  <a href="#documentation">Docs</a>
</p>

<p align="center">
  <a href="#build-it-yourself"><img src="https://img.shields.io/badge/macOS-13%2B-black" alt="macOS 13 and newer"></a>
  <a href="#build-it-yourself"><img src="https://img.shields.io/badge/Swift-5.9%2B-orange" alt="Swift 5.9 and newer"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT License"></a>
</p>

A native macOS `Ctrl+Tab` Most-Recently-Used (MRU) tab switcher with a non-activating visual overlay for Brave Browser and Google Chrome. No background cloud services, no telemetry, and fail-open by design.

## Everything it does

### Tab switching

- **True MRU ordering.** Tap `Ctrl+Tab` to jump straight to the previous tab without flashing the overlay.
- **Hold to browse.** Hold `Ctrl` (>150 ms) to open the MRU list with favicons, titles, and domains.
- **Reverse and cancel.** Tap `Shift`, `↑`, or `Ctrl+Shift+Tab` to step backward; press `Esc` or any other key to cancel without changing tabs; click any row to switch immediately.

### Focus and browser integration

- **Zero-focus-stealing overlay.** Uses a non-activating `NSPanel` so the browser keeps keyboard focus and text cursor state intact, including in fullscreen Spaces and `brave://` / `chrome://` pages.
- **Multi-window, multi-profile, and multi-browser.** Each browser profile connects via its own `mrutabs-relay` instance; `MRUTabs.app` routes to whichever browser and profile currently has focus.
- **Fail-open design.** If Brave or Chrome is not frontmost, the extension is disconnected, or Accessibility permission is not granted, `Ctrl+Tab` passes through untouched.

## Architecture

1. **`MRUTabs.app`** (`native/Sources/MRUTabsApp`) — Menu bar (`LSUIElement`) app owning Accessibility permission, `CGEventTap` on a dedicated `CFRunLoop` thread, pure `SwitcherSession` state machine, SwiftUI overlay, and Unix domain socket IPC server (`~/Library/Application Support/MRUTabs/ipc.sock`).
2. **`mrutabs-relay`** (`native/Sources/MRUTabsRelay`) — Lightweight native messaging host bundled inside `MRUTabs.app/Contents/MacOS/mrutabs-relay`. Bridges Chrome Native Messaging framing (stdin/stdout) ↔ NDJSON (Unix socket) and auto-launches `MRUTabs.app` if needed.
3. **Extension (MV3)** (`extension/`) — Tracks tab MRU order (persisted to `chrome.storage.session`), takes per-window snapshots on `begin`, activates tabs on `commit`, and streams 32px favicons via `/_favicon/`.

## Install

```sh
brew install --cask vuongnhattin/tap/mru-tabs
xattr -cr /Applications/MRUTabs.app
open /Applications/MRUTabs.app
```

> **Note:** `xattr -cr` clears the macOS Gatekeeper quarantine attribute so macOS won't block the app on first launch (the release binary is not notarized with an Apple Developer ID).

Then finish setup in your Mac and browser:

1. Grant **Accessibility** permission to **MRU Tabs** in *System Settings → Privacy & Security → Accessibility*.
2. Install the companion extension from the [Chrome Web Store](https://chromewebstore.google.com/detail/kbphindbgliclgmhkiebmdlfnofhkjdj) (works in both Brave and Google Chrome).
3. *(Recommended for Brave)* In `brave://settings`, search *"recently used"* and enable **"Cycle through the most recently used tabs with Ctrl-Tab"** so fail-open fallback also uses MRU order.

## Uninstall

If installed via Homebrew:

```sh
brew uninstall --cask mru-tabs
```

If built from source:

```sh
./scripts/uninstall.sh        # remove MRUTabs.app
./scripts/uninstall.sh --dev  # remove MRUTabs (Developer).app
```

## Private by default

MRU Tabs runs entirely locally on your Mac. Tab metadata and favicons travel only between the browser extension and `MRUTabs.app` over a local Unix domain socket—there are no network requests, accounts, or analytics.

Accessibility is the only macOS permission requested, used solely to intercept `Ctrl+Tab` when Brave or Chrome is frontmost. If it is not granted, the app fails open and leaves `Ctrl+Tab` untouched.

## Build it yourself

### What you need

- macOS 13+
- Swift 5.9+ via **Xcode** (Command Line Tools alone do not include `SwiftUIMacros`). If `xcode-select -p` points to Command Line Tools, switch it to Xcode:
  ```sh
  sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
  ```
- Node.js 18+ (for extension unit tests)
- Brave Browser (Release, Beta, or Nightly) or Google Chrome (Release, Beta, Dev, or Canary)

### Build and install from source

```sh
./scripts/gen-key.sh
./build.sh --install        # install MRUTabs.app (or ./scripts/install.sh)
```

Or install the separate **Developer** variant (`MRUTabs (Developer).app`, bundle ID `com.mrutabs.app.dev`, separate socket `MRUTabs-Dev`, and native host `com.mrutabs.relay.dev`) so it coexists with the official app without overwriting its settings or permissions:

```sh
./build.sh --dev --install  # install MRUTabs (Developer).app
```

> **Note:** The unpacked extension in `extension/` automatically connects to `com.mrutabs.relay.dev` (while the Chrome Web Store extension connects to `com.mrutabs.relay`). Avoid running both `MRUTabs.app` and `MRUTabs (Developer).app` simultaneously on the same browser, as both will intercept `Ctrl+Tab`.

Then load the unpacked extension in your browser:

1. Grant **Accessibility** (or per-app control on macOS 27+) permission to **MRU Tabs** (or **MRU Tabs (Developer)**) in *System Settings → Privacy & Security*.
2. Open `brave://extensions` (or `chrome://extensions`), enable **Developer mode**, and **Load unpacked** the `extension/` folder.

### Code signing note

macOS TCC binds Accessibility permission to the app's code signature. Ad-hoc builds (`SIGN_IDENTITY="-"`, the default) lose Accessibility permission after a rebuild. To keep permission across rebuilds, sign with a local development certificate:

```sh
SIGN_IDENTITY="Apple Development: Your Name (TEAMID)" ./scripts/install.sh
```

If rebuilding with ad-hoc signing, reset TCC and re-enable:

```sh
tccutil reset Accessibility com.mrutabs.app
```

### Build and test

Build the signed `.app` bundle only:

```sh
./build.sh                  # build MRUTabs.app
./build.sh --dev            # build MRUTabs (Developer).app
```

Run Swift unit tests (`MRUTabsSharedTests` & `MRUTabsCoreTests`):

```sh
swift test --package-path native
```

Run extension unit tests:

```sh
node --test extension/test/*.test.js
```

## When something misbehaves

See [lessons learned & troubleshooting](docs/LESSONS_LEARNED.md) for macOS permission details, common fixes, and known pitfalls.

## Documentation

- [IPC wire protocol](docs/PROTOCOL.md) — message framing and session lifecycle between `MRUTabs.app`, `mrutabs-relay`, and the extension
- [Lessons learned](docs/LESSONS_LEARNED.md) — macOS permission details, troubleshooting, and known pitfalls

## License

[MIT](LICENSE), copyright 2026 Vương Nhật Tín.
