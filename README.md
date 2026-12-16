# MRU Tabs for Brave & Chrome (macOS)

A native macOS `Ctrl+Tab` Most-Recently-Used (MRU) tab switcher with a non-activating visual overlay for Brave Browser and Google Chrome.

## Features

- **True MRU ordering**: tap `Ctrl+Tab` to jump to the previous tab without flashing the overlay; hold `Ctrl` (>150 ms) to browse the MRU list with favicons, titles, and domains.
- **Reverse & cancel**: tap `Shift`, `↑`, or `Ctrl+Shift+Tab` to step backward; `Esc` or any other key cancels without changing tabs; clicking any row switches immediately.
- **Fail-open design**: if Brave/Chrome is not frontmost, the extension is disconnected, or Accessibility permission is not granted, `Ctrl+Tab` passes through untouched.
- **Multi-window, multi-profile & multi-browser**: each browser profile connects via its own `mrutabs-relay` instance; `MRUTabs.app` routes to whichever browser and profile currently has focus.
- **Zero-focus-stealing overlay**: uses a non-activating `NSPanel` so the browser keeps keyboard focus and text cursor state intact (including in fullscreen Spaces and `brave://` / `chrome://` pages).

## Architecture

1. **`MRUTabs.app`** (`native/Sources/MRUTabsApp`): Menu bar (`LSUIElement`) app owning Accessibility permission, `CGEventTap` on a dedicated `CFRunLoop` thread, pure `SwitcherSession` state machine, SwiftUI overlay, and Unix domain socket IPC server (`~/Library/Application Support/MRUTabs/ipc.sock`).
2. **`mrutabs-relay`** (`native/Sources/MRUTabsRelay`): Lightweight native messaging host bundled inside `MRUTabs.app/Contents/MacOS/mrutabs-relay`. Bridges Chrome Native Messaging framing (stdin/stdout) ↔ NDJSON (Unix socket) and auto-launches `MRUTabs.app` if needed.
3. **Extension (MV3)** (`extension/`): Tracks tab MRU order (persisted to `chrome.storage.session`), takes per-window snapshots on `begin`, activates tabs on `commit`, and streams 32px favicons via `/_favicon/`.

See [docs/PROTOCOL.md](docs/PROTOCOL.md) for the full IPC wire protocol, and [docs/LESSONS_LEARNED.md](docs/LESSONS_LEARNED.md) for macOS 27 permission details, troubleshooting, and known pitfalls.

## Requirements

- macOS 13+
- Swift 5.9+ (Xcode / Command Line Tools)
- Node.js 18+ (for extension unit tests)
- Brave Browser (Release, Beta, or Nightly) or Google Chrome (Release, Beta, Dev, or Canary)

## Install

```bash
./scripts/gen-key.sh
./scripts/install.sh
```

Then:
1. Grant **Accessibility** permission to **MRU Tabs** in *System Settings → Privacy & Security → Accessibility*.
2. Open `brave://extensions` (or `chrome://extensions`), enable **Developer mode**, and **Load unpacked** the `extension/` folder.
3. *(Recommended for Brave)* In `brave://settings`, search *"recently used"* and enable **"Cycle through the most recently used tabs with Ctrl-Tab"** so fail-open fallback also uses MRU order.

### Code signing note

macOS TCC binds Accessibility permission to the app's code signature. Ad-hoc builds (`SIGN_IDENTITY="-"`, the default) lose Accessibility permission after a rebuild. To keep permission across rebuilds, sign with a local development certificate:

```bash
SIGN_IDENTITY="Apple Development: Your Name (TEAMID)" ./scripts/install.sh
```

If rebuilding with ad-hoc signing, reset TCC and re-enable:

```bash
tccutil reset Accessibility com.mrutabs.app
```

## Uninstall

```bash
./scripts/uninstall.sh
```

## Development & Tests

Run extension unit tests:

```bash
node --test extension/test/mru.test.js
```

Run Swift unit tests (`MRUTabsSharedTests` & `MRUTabsCoreTests`):

```bash
swift test --package-path native
```

Build the signed `.app` bundle only:

```bash
./scripts/build-app.sh
```
