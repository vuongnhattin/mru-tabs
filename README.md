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
  <a href="#features">Features</a> ·
  <a href="#privacy">Privacy</a> ·
  <a href="#build-it-yourself">Build it yourself</a>
</p>

<p align="center">
  <a href="#build-it-yourself"><img src="https://img.shields.io/badge/macOS-27.3%2B-black" alt="macOS 27.3 and newer"></a>
  <a href="#build-it-yourself"><img src="https://img.shields.io/badge/Swift-5.9%2B-orange" alt="Swift 5.9 and newer"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT License"></a>
</p>

## Features

- **Fast tap & hold to browse:** Tap `Ctrl+Tab` to jump to the previous tab without flashing the overlay; hold `Ctrl` (>100 ms) to browse the MRU list with favicons, titles, and domains.
- **Full navigation:** `Shift`, `↑`, or `Ctrl+Shift+Tab` to step backward; `Esc` (or any other key) to cancel; click any row to switch.
- **Zero-focus-stealing overlay:** Keeps browser focus and cursor state intact, including in fullscreen Spaces and internal browser pages.
- **Multi-window, multi-profile, multi-browser:** Routes automatically to whichever supported browser and profile is currently focused.
- **Fail-open:** Passes `Ctrl+Tab` through untouched when the browser isn't frontmost, disconnected, or missing permission.

## Install

```sh
brew install --cask vuongnhattin/tap/mru-tabs
xattr -cr /Applications/MRUTabs.app
open /Applications/MRUTabs.app
```

Then open **Settings → Browsers & Permissions** from the menu bar icon (it opens automatically on first launch) to enable your browsers, grant permission, and install the browser extension. (`xattr -cr` clears the Gatekeeper quarantine flag since the release binary is not notarized.)

To uninstall:

```sh
brew uninstall --cask mru-tabs
```

## Privacy

Tab metadata and favicons stay strictly local on your Mac between the browser extension and `MRUTabs.app` over a local Unix socket—no accounts, tracking, or telemetry. `MRUTabs.app` periodically queries GitHub Releases to notify you when a new app version is available (can be turned off in Settings).

## Build it yourself

Requires **macOS 27.3+**, **Xcode** (Swift 5.9+; if `xcode-select -p` points to Command Line Tools, run `sudo xcode-select -s /Applications/Xcode.app/Contents/Developer`), **Node.js 18+** (for extension tests), and **Brave** or **Chrome**.

Build, install `~/Applications/MRUTabs (Developer).app`, register its native messaging host, and launch:

```sh
./build.sh --dev --install
```

Then open **Settings → Browsers & Permissions** from the menu bar icon to enable your browsers, grant permission, and load the unpacked `extension/` directory in your browser.

Run all unit tests (Swift & extension):

```sh
./build.sh --test
```

## License

[MIT](LICENSE), copyright 2026 Vương Nhật Tín.
