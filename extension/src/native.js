/**
 * Native Messaging connection manager with exponential backoff and status tracking.
 */

const NATIVE_HOST_NAME = "com.mrutabs.relay";
const INITIAL_BACKOFF_MS = 1000;
const MAX_BACKOFF_MS = 30_000;
const CONNECTION_STORAGE_KEY = "nativeConnectionState";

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
      } else {
        await chrome.action.setBadgeText({ text: "!" });
        await chrome.action.setBadgeBackgroundColor({ color: "#D93025" });
      }
    } catch {
      // Ignore badge errors
    }
  }

  getStatus() {
    return {
      state: this.state,
      lastError: this.lastError,
    };
  }

  async connect() {
    if (this.port) return;

    if (this.reconnectTimer !== null) {
      clearTimeout(this.reconnectTimer);
      this.reconnectTimer = null;
    }

    await this.#setState("connecting", "");
    this.receivedFirstMessage = false;

    let port;
    try {
      port = chrome.runtime.connectNative(NATIVE_HOST_NAME);
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      console.warn("[MRU Tabs] connectNative threw:", msg);
      await this.#setState("host_not_found", msg);
      this.#scheduleReconnect();
      return;
    }

    this.port = port;

    port.onMessage.addListener((message) => {
      if (!this.receivedFirstMessage) {
        this.receivedFirstMessage = true;
        this.backoffMs = INITIAL_BACKOFF_MS;
      }

      if (message && message.type === "error" && message.message === "app_not_running") {
        void this.#setState("app_not_running", "MRUTabs.app is not running");
        return;
      }

      if (this.state !== "connected") {
        void this.#setState("connected", "");
      }

      this.onMessage(message);
    });

    port.onDisconnect.addListener(() => {
      const errMsg = chrome.runtime.lastError?.message || "";
      console.warn("[MRU Tabs] Native port disconnected:", errMsg || "(no error)");
      this.port = null;

      let nextState = "disconnected";
      if (
        errMsg.includes("not found") ||
        errMsg.includes("Specified native messaging host not found")
      ) {
        nextState = "host_not_found";
      } else if (this.state === "app_not_running") {
        nextState = "app_not_running";
      }

      void this.#setState(nextState, errMsg);
      this.#scheduleReconnect();
    });

    // Send hello immediately on connect
    try {
      const hello = await this.getHelloPayload();
      if (this.port === port) {
        port.postMessage(hello);
        // Optimistically mark connected once hello posts without error;
        // onDisconnect will override if the host fails to start.
        await this.#setState("connected", "");
      }
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      console.warn("[MRU Tabs] Failed to post hello:", msg);
    }
  }

  async reconnectNow() {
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
    if (!this.port) return false;
    try {
      this.port.postMessage(message);
      return true;
    } catch (err) {
      console.warn("[MRU Tabs] postMessage failed:", err);
      return false;
    }
  }

  #scheduleReconnect() {
    if (this.reconnectTimer !== null) return;
    const delay = this.backoffMs;
    this.backoffMs = Math.min(this.backoffMs * 2, MAX_BACKOFF_MS);
    this.reconnectTimer = setTimeout(() => {
      this.reconnectTimer = null;
      void this.connect();
    }, delay);
  }
}
