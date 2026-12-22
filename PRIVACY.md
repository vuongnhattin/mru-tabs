# Privacy Policy for MRU Tabs

Last updated: 2026-12-22

## Overview

MRU Tabs is a local-only browser extension and macOS companion app. It does not collect, sell, or transmit any personal data or browsing history off your device.

## Data Processed Locally

To provide `Ctrl+Tab` Most-Recently-Used (MRU) tab switching, the extension processes the following information strictly locally on your Mac:

- **Tab metadata (tab IDs, window IDs, titles, URLs, and 32px cached favicons):** Used only to maintain per-window MRU order, render the local switcher overlay via the companion `MRUTabs.app`, and activate the tab you select.
- **Session state:** The MRU tab order is stored in `chrome.storage.session` so it survives Manifest V3 service worker restarts during your browsing session.

## No Off-Device Transmission or Third Parties

- **No extension network requests:** The browser extension makes zero external network requests.
- **Optional app update checks:** The macOS companion app (`MRUTabs.app`) periodically fetches the latest release metadata from GitHub Releases (`api.github.com/repos/vuongnhattin/mru-tabs/releases/latest`) to notify you when a newer version is available. This sends no browsing data or personal identifiers and can be disabled in Settings.
- **Local IPC only:** Tab metadata and favicons travel solely between the browser extension and `MRUTabs.app` on your machine via Chrome Native Messaging (`com.mrutabs.relay`) and a local Unix domain socket.
- **No analytics, ads, or third-party services:** MRU Tabs contains no telemetry, tracking, cookies, or third-party SDKs.

## Data Retention and Deletion

`chrome.storage.session` data is ephemeral and is automatically cleared when your browser session closes or when the extension is uninstalled. Uninstalling the extension removes all extension state from the browser.

## Changes to This Policy

If this privacy policy changes in the future, updates will be posted to this file in the repository with an updated "Last updated" date.

## Contact

If you have any questions about this privacy policy, please contact:
- Email: tinvuongnhat@gmail.com
- GitHub Issues: https://github.com/vuongnhattin/mru-tabs/issues
