# MRU Tabs Protocol (v1)

## 1. Transport Layer

- **Extension ↔ `mrutabs-relay`:** Chrome Native Messaging framing.
  Each message is a 4-byte unsigned integer length prefix (`uint32`, native byte order — little-endian on Apple Silicon / Intel macOS) followed by UTF-8 JSON bytes.
  - Host → browser max message size: 1 MiB (`1048576` bytes).
  - Browser → host max message size: 64 MiB.
- **`mrutabs-relay` ↔ `MRUTabs.app`:** Unix domain socket (`~/Library/Application Support/MRUTabs/ipc.sock`, directory mode `0700`, socket mode `0600`), **NDJSON** (one JSON object per line terminated by `\n`).
  The relay forwards JSON objects verbatim without interpreting their semantics.

## 2. Extension → App Messages

| `type` | Fields | When |
|---|---|---|
| `hello` | `protocol: 1`, `extVersion: string`, `focused: bool`, `windowId: number \| null` | Immediately after connecting |
| `focus` | `focused: bool`, `windowId: number \| null` | On every `chrome.windows.onFocusChanged` |
| `tabs` | `sessionId: number`, `tabs: [{tabId, windowId, title, url}]` (index `0` = active tab) | Response to `begin` |
| `icons` | `sessionId: number`, `icons: { "<tabId>": "data:image/...;base64,..." }` | Asynchronously after `tabs` |
| `error` | `sessionId?: number`, `message: string` | On processing error |

## 3. App → Extension Messages

| `type` | Fields | Meaning |
|---|---|---|
| `begin` | `sessionId: number` | Start a switcher session and request a tab snapshot |
| `commit` | `sessionId: number`, `presses: int` (signed) | Activate tab at `((presses % n) + n) % n` |
| `closeTab` | `sessionId: number`, `tabId: number` | Close tab in the browser and remove it from the session snapshot |
| `cancel` | `sessionId: number` | Cancel session and discard snapshot |

`presses` is a raw signed counter: `+1` per `Tab`, `-1` per `Shift+Tab`, starting at `+1` (or `-1` if started with `Ctrl+Shift+Tab`). Clicking row `i` in the overlay sends `commit` with `presses = i`. Both app and extension compute `((presses % n) + n) % n`, ensuring commits resolve accurately even before `tabs` arrives at the app.

## 4. Routing (`ClientRegistry`)

- Each Unix socket connection is a distinct client (`clientId` monotonically increasing), attributed to its parent browser process (`browserPid` and `browserBundleId` via `LOCAL_PEERPID` + process ancestry).
- App tracks `focused`, `lastFocusChange`, and `helloReceived` per client.
- **Target client** = within the clients belonging to the frontmost browser (`browserPid` / `browserBundleId`), the client with `focused == true` and the most recent `lastFocusChange` (falling back to the sole client or most recently focused client of that same browser).
- If no target client exists for the frontmost browser, the app **fails open** and does not swallow `Ctrl+Tab`.
