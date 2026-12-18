import {
  moveToFront,
  appendIfMissing,
  removeTab,
  replaceTab,
  reconcile,
} from "./mru.js";
import { NativeClient } from "./native.js";
import { SessionManager } from "./session.js";

const MRU_STORAGE_KEY = "mruTabIds";
const FOCUS_STORAGE_KEY = "focusState";
const ENABLED_STORAGE_KEY = "extensionEnabled";
const PERSIST_DEBOUNCE_MS = 200;

let mruList = [];
let enabled = true;
let initialized = false;
let initPromise = null;
let persistTimer = null;

let focusState = {
  focused: false,
  windowId: null,
};

const sessionManager = new SessionManager();

const nativeClient = new NativeClient({
  onMessage: (msg) => {
    void handleNativeMessage(msg);
  },
  getHelloPayload: async () => {
    await ensureInitialized();
    const manifest = chrome.runtime.getManifest();
    let incognitoAllowed = null;
    try {
      if (chrome.extension?.isAllowedIncognitoAccess) {
        incognitoAllowed = await chrome.extension.isAllowedIncognitoAccess();
      }
    } catch {
      incognitoAllowed = null;
    }
    return {
      type: "hello",
      protocol: 1,
      extVersion: manifest.version || "0.1.0",
      focused: focusState.focused,
      windowId: focusState.windowId,
      incognitoAllowed,
    };
  },
});

function schedulePersist() {
  if (persistTimer !== null) {
    clearTimeout(persistTimer);
  }
  persistTimer = setTimeout(() => {
    persistTimer = null;
    void chrome.storage.session.set({ [MRU_STORAGE_KEY]: mruList }).catch(() => {});
  }, PERSIST_DEBOUNCE_MS);
}

async function persistFocusState() {
  try {
    await chrome.storage.session.set({ [FOCUS_STORAGE_KEY]: focusState });
  } catch {
    // Ignore
  }
}

async function ensureInitialized() {
  if (initialized) return;
  if (initPromise) return initPromise;

  initPromise = (async () => {
    try {
      const [stored, localStored] = await Promise.all([
        chrome.storage.session.get([MRU_STORAGE_KEY, FOCUS_STORAGE_KEY]),
        chrome.storage.local.get([ENABLED_STORAGE_KEY]),
      ]);
      enabled = localStored[ENABLED_STORAGE_KEY] !== false;
      const persisted = Array.isArray(stored[MRU_STORAGE_KEY]) ? stored[MRU_STORAGE_KEY] : [];
      const openTabs = await chrome.tabs.query({});
      mruList = reconcile(persisted, openTabs);

      if (stored[FOCUS_STORAGE_KEY]) {
        focusState = stored[FOCUS_STORAGE_KEY];
      }

      // Refresh actual current focus state from browser
      try {
        const lastWin = await chrome.windows.getLastFocused({ windowTypes: ["normal"] });
        if (lastWin && typeof lastWin.id === "number") {
          focusState = {
            focused: Boolean(lastWin.focused),
            windowId: lastWin.focused ? lastWin.id : null,
          };
          const [activeTab] = await chrome.tabs.query({ windowId: lastWin.id, active: true });
          if (activeTab && typeof activeTab.id === "number" && lastWin.focused) {
            mruList = moveToFront(mruList, activeTab.id);
          }
        }
      } catch {
        // No normal windows open yet
      }

      await chrome.storage.session.set({
        [MRU_STORAGE_KEY]: mruList,
        [FOCUS_STORAGE_KEY]: focusState,
      });
    } catch (err) {
      console.error("[MRU Tabs] Initialization failed:", err);
    } finally {
      initialized = true;
    }
  })();

  return initPromise;
}

async function handleNativeMessage(msg) {
  if (!msg || typeof msg.type !== "string") return;
  await ensureInitialized();
  if (!enabled) return;

  switch (msg.type) {
    case "begin": {
      if (typeof msg.sessionId !== "number") return;
      await sessionManager.begin(msg.sessionId, {
        getFocusedWindowId: () => focusState.windowId,
        getMruList: async () => {
          await ensureInitialized();
          return mruList;
        },
        sendMessage: (payload) => {
          nativeClient.send(payload);
        },
      });
      break;
    }
    case "commit": {
      if (typeof msg.sessionId !== "number" || typeof msg.presses !== "number") return;
      await sessionManager.commit(msg.sessionId, msg.presses);
      break;
    }
    case "closeTab": {
      if (typeof msg.sessionId !== "number" || typeof msg.tabId !== "number") return;
      await sessionManager.closeTab(msg.sessionId, msg.tabId);
      break;
    }
    case "cancel": {
      if (typeof msg.sessionId !== "number") return;
      sessionManager.cancel(msg.sessionId);
      break;
    }
    default:
      break;
  }
}

// --- Tab & Window Listeners (registered synchronously at top level) ---

chrome.tabs.onActivated.addListener((activeInfo) => {
  if (typeof activeInfo.windowId === "number" && activeInfo.windowId !== chrome.windows.WINDOW_ID_NONE) {
    if (!focusState.focused || focusState.windowId !== activeInfo.windowId) {
      focusState = { focused: true, windowId: activeInfo.windowId };
      nativeClient.send({
        type: "focus",
        focused: true,
        windowId: activeInfo.windowId,
      });
      void persistFocusState();
    }
  }
  void (async () => {
    await ensureInitialized();
    mruList = moveToFront(mruList, activeInfo.tabId);
    schedulePersist();
  })();
});

chrome.tabs.onCreated.addListener((tab) => {
  void (async () => {
    await ensureInitialized();
    if (typeof tab.id === "number") {
      // Do not bring to front until activated
      mruList = appendIfMissing(mruList, tab.id);
      schedulePersist();
    }
  })();
});

chrome.tabs.onRemoved.addListener((tabId) => {
  void (async () => {
    await ensureInitialized();
    mruList = removeTab(mruList, tabId);
    schedulePersist();
  })();
});

chrome.tabs.onReplaced.addListener((addedTabId, removedTabId) => {
  void (async () => {
    await ensureInitialized();
    mruList = replaceTab(mruList, addedTabId, removedTabId);
    schedulePersist();
  })();
});

chrome.windows.onFocusChanged.addListener((windowId) => {
  const focused = windowId !== chrome.windows.WINDOW_ID_NONE;
  focusState = {
    focused,
    windowId: focused ? windowId : null,
  };

  // Send focus immediately to avoid async reordering between rapid macOS focus events
  nativeClient.send({
    type: "focus",
    focused: focusState.focused,
    windowId: focusState.windowId,
  });

  void (async () => {
    await ensureInitialized();
    await persistFocusState();

    if (focused) {
      try {
        const [activeTab] = await chrome.tabs.query({ windowId, active: true });
        if (activeTab && typeof activeTab.id === "number") {
          mruList = moveToFront(mruList, activeTab.id);
          schedulePersist();
        }
      } catch {
        // Window may have closed immediately
      }
    }
  })();
});

// --- Lifecycle & Popup Messaging ---

function buildStatusResponse() {
  return {
    ...nativeClient.getStatus(),
    enabled,
    mruCount: mruList.length,
    focused: focusState.focused,
    windowId: focusState.windowId,
  };
}

async function syncNativeConnection() {
  await ensureInitialized();
  await nativeClient.setEnabled(enabled);
}

chrome.runtime.onStartup.addListener(() => {
  void syncNativeConnection();
});

chrome.runtime.onInstalled.addListener(() => {
  void syncNativeConnection();
});

chrome.runtime.onMessage.addListener((message, _sender, sendResponse) => {
  if (!message || typeof message.type !== "string") return false;

  if (message.type === "getStatus") {
    void (async () => {
      await ensureInitialized();
      const current = nativeClient.getStatus();
      if (
        enabled &&
        (current.state === "connected" || current.state === "permission_required")
      ) {
        nativeClient.send({ type: "check_permission" });
      }
      sendResponse(buildStatusResponse());
    })();
    return true;
  }

  if (message.type === "setEnabled") {
    void (async () => {
      await ensureInitialized();
      enabled = Boolean(message.enabled);
      try {
        await chrome.storage.local.set({ [ENABLED_STORAGE_KEY]: enabled });
      } catch (err) {
        console.warn("[MRU Tabs] Failed to persist enabled state:", err);
      }
      if (!enabled) {
        sessionManager.clear();
      }
      await nativeClient.setEnabled(enabled);
      sendResponse(buildStatusResponse());
    })();
    return true;
  }

  if (message.type === "reconnect") {
    void (async () => {
      await ensureInitialized();
      if (enabled) {
        await nativeClient.reconnectNow();
      }
      sendResponse(buildStatusResponse());
    })();
    return true;
  }

  return false;
});

// Top-level startup
void syncNativeConnection();
