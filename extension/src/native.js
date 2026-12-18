/**
 * Native Messaging connection manager with exponential backoff and status tracking.
 */

const CWS_EXTENSION_ID = "kbphindbgliclgmhkiebmdlfnofhkjdj";
const PROD_NATIVE_HOST_NAME = "com.mrutabs.relay";
const DEV_NATIVE_HOST_NAME = "com.mrutabs.relay.dev";
const INITIAL_BACKOFF_MS = 1000;
const MAX_BACKOFF_MS = 30_000;
const CONNECTION_STORAGE_KEY = "nativeConnectionState";

export function getNativeHostName() {
  return globalThis.chrome?.runtime?.id === CWS_EXTENSION_ID
    ? PROD_NATIVE_HOST_NAME
    : DEV_NATIVE_HOST_NAME;
}

export class NativeClient {
  /**
   * @param {{ onMessage: (msg: any) => void, getHelloPayload: () => Promise<object> }} callbacks
   */
  constructor(callbacks) {
    this.onMessage = callbacks.onMessage;
    this.getHelloPayload = callbacks.getHelloPayload;

    /** @type {chrome.runtime.Port | null} */
    this.port = null;
    this.backoffMs = INITIAL_BACKOFF_MS;
    this.reconnectTimer = null;
    this.enabled = true;
    this.state = "disconnected";
    this.lastError = "";
    this.receivedFirstMessage = false;
  }

  async #setState(state, lastError = "") {
    this.state = state;
    this.lastError = lastError;

    try {
      await chrome.storage.session.set({
        [CONNECTION_STORAGE_KEY]: {
          state,
          lastError,
          updatedAt: Date.now(),
        },
      });
    } catch {
      // Ignore storage errors during shutdown
    }

    try {
      if (state === "connected") {
        await chrome.action.setBadgeText({ text: "" });
        await chrome.action.setTitle({ title: "MRU Tabs" });
      } else if (state === "disabled") {
        await chrome.action.setBadgeText({ text: "OFF" });
        await chrome.action.setBadgeBackgroundColor({ color: "#6B7280" });
        await chrome.action.setTitle({ title: "MRU Tabs (Off)" });
      } else {
        await chrome.action.setBadgeText({ text: "!" });
        await chrome.action.setBadgeBackgroundColor({ color: "#D93025" });
        const titles = {
          app_not_running: "MRU Tabs (App Not Running)",
          permission_required: "MRU Tabs (Permission Required)",
          host_not_found: "MRU Tabs (App Not Installed)",
        };
        await chrome.action.setTitle({
          title: titles[state] || "MRU Tabs",
        });
      }
    } catch {
      // Ignore badge errors
    }
  }

  getStatus() {
    return {
      enabled: this.enabled,
      state: this.state,
      lastError: this.lastError,
    };
  }

  async setEnabled(enabled) {
    this.enabled = Boolean(enabled);
    if (!this.enabled) {
      await this.disconnect();
      return;
    }

    this.backoffMs = INITIAL_BACKOFF_MS;
    if (!this.port) {
      await this.connect();
    }
  }

  async disconnect() {
    if (this.reconnectTimer !== null) {
      clearTimeout(this.reconnectTimer);
      this.reconnectTimer = null;
    }
    const existingPort = this.port;
    this.port = null;
    this.receivedFirstMessage = false;
    if (existingPort) {
      try {
        existingPort.disconnect();
      } catch {
        // Ignore
      }
    }
    await this.#setState("disabled", "");
  }

  async connect() {
    if (!this.enabled || this.port) return;

    if (this.reconnectTimer !== null) {
      clearTimeout(this.reconnectTimer);
      this.reconnectTimer = null;
    }

    await this.#setState("connecting", "");
    this.receivedFirstMessage = false;

    let port;
    try {
      port = chrome.runtime.connectNative(getNativeHostName());
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      console.warn("[MRU Tabs] connectNative threw:", msg);
      await this.#setState("host_not_found", msg);
      this.#scheduleReconnect();
      return;
    }

    this.port = port;

    port.onMessage.addListener((message) => {
      if (!this.enabled || this.port !== port) return;
      if (!this.receivedFirstMessage) {
        this.receivedFirstMessage = true;
        this.backoffMs = INITIAL_BACKOFF_MS;
      }

      if (message && message.type === "error" && message.message === "app_not_running") {
        void this.#setState("app_not_running", "Open MRU Tabs.app to start switching.");
        return;
      }

      if (message && message.type === "permission_status") {
        if (message.granted) {
          void this.#setState("connected", "");
        } else {
          const errMsg =
            typeof message.message === "string" && message.message
              ? message.message
              : "Grant browser permission in MRU Tabs.app.";
          void this.#setState("permission_required", errMsg);
        }
        return;
      }

      if (message && message.type === "host_ready") {
        this.backoffMs = INITIAL_BACKOFF_MS;
        void this.#sendHello(port);
        return;
      }

      if (this.state !== "connected") {
        void this.#setState("connected", "");
      }

      this.onMessage(message);
    });

    port.onDisconnect.addListener(() => {
      const errMsg = chrome.runtime.lastError?.message || "";
      if (this.port !== port) return;
      console.warn("[MRU Tabs] Native port disconnected:", errMsg || "(no error)");
      this.port = null;

      if (!this.enabled) {
        void this.#setState("disabled", "");
        return;
      }

      let nextState = "disconnected";
      let displayErr = errMsg;
      if (
        errMsg.includes("not found") ||
        errMsg.includes("Specified native messaging host not found")
      ) {
        nextState = "host_not_found";
        displayErr = "MRU Tabs.app is not installed.";
      } else if (this.state === "app_not_running") {
        nextState = "app_not_running";
        displayErr = "Open MRU Tabs.app to start switching.";
      }

      void this.#setState(nextState, displayErr);
      this.#scheduleReconnect();
    });

    // Send hello immediately on connect
    await this.#sendHello(port);
  }

  async #sendHello(port) {
    try {
      const hello = await this.getHelloPayload();
      if (this.enabled && this.port === port) {
        port.postMessage(hello);
        // Optimistically mark connected once hello posts without error;
        // onDisconnect or app_not_running will override if the host is unavailable.
        await this.#setState("connected", "");
      }
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      console.warn("[MRU Tabs] Failed to post hello:", msg);
    }
  }

  async reconnectNow() {
    if (!this.enabled) return;
    if (this.reconnectTimer !== null) {
      clearTimeout(this.reconnectTimer);
      this.reconnectTimer = null;
    }
    this.backoffMs = INITIAL_BACKOFF_MS;
    if (this.port) {
      try {
        this.port.disconnect();
      } catch {
        // Ignore
      }
      this.port = null;
    }
    await this.connect();
  }

  send(message) {
    if (!this.enabled || !this.port) return false;
    try {
      this.port.postMessage(message);
      return true;
    } catch (err) {
      console.warn("[MRU Tabs] postMessage failed:", err);
      return false;
    }
  }

  #scheduleReconnect() {
    if (!this.enabled || this.reconnectTimer !== null) return;
    const delay = this.backoffMs;
    this.backoffMs = Math.min(this.backoffMs * 2, MAX_BACKOFF_MS);
    this.reconnectTimer = setTimeout(() => {
      this.reconnectTimer = null;
      void this.connect();
    }, delay);
  }
}
