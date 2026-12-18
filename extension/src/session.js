import { orderWindowTabs, resolveIndex } from "./mru.js";
import { fetchFaviconsForTabs } from "./favicon.js";

const SNAPSHOT_TTL_MS = 30_000;

/**
 * Manages active Ctrl+Tab switcher snapshots keyed by sessionId.
 */
export class SessionManager {
  constructor() {
    /** @type {Map<number, { windowId: number, tabs: Array<{tabId: number, windowId: number, title: string, url: string}>, createdAt: number }>} */
    this.snapshots = new Map();
  }

  pruneExpired(now = Date.now()) {
    for (const [id, snapshot] of this.snapshots.entries()) {
      if (now - snapshot.createdAt > SNAPSHOT_TTL_MS) {
        this.snapshots.delete(id);
      }
    }
  }

  /**
   * Handle `begin { sessionId }` from the native app.
   * @param {number} sessionId
   * @param {{ getFocusedWindowId: () => number | null, getMruList: () => Promise<number[]>, sendMessage: (msg: object) => void }} ctx
   */
  async begin(sessionId, ctx) {
    this.pruneExpired();

    try {
      let windowId = ctx.getFocusedWindowId();
      if (typeof windowId !== "number" || windowId === chrome.windows.WINDOW_ID_NONE) {
        const lastWin = await chrome.windows.getLastFocused({ windowTypes: ["normal"] });
        if (!lastWin || !lastWin.focused) {
          let incognitoAllowed = true;
          try {
            if (chrome.extension?.isAllowedIncognitoAccess) {
              incognitoAllowed = await chrome.extension.isAllowedIncognitoAccess();
            }
          } catch {
            incognitoAllowed = true;
          }
          if (!incognitoAllowed) {
            ctx.sendMessage({
              type: "error",
              sessionId,
              message: "incognito_not_allowed",
            });
            return;
          }
        }
        windowId = lastWin?.id ?? null;
      }

      if (typeof windowId !== "number" || windowId === chrome.windows.WINDOW_ID_NONE) {
        ctx.sendMessage({ type: "tabs", sessionId, tabs: [] });
        return;
      }

      const [mruList, windowTabs] = await Promise.all([
        ctx.getMruList(),
        chrome.tabs.query({ windowId }),
      ]);

      const ordered = orderWindowTabs(mruList, windowTabs);
      const tabs = ordered.map((tab) => ({
        tabId: tab.id,
        windowId: tab.windowId,
        title: tab.title || tab.url || "Untitled",
        url: tab.url || "",
      }));

      this.snapshots.set(sessionId, {
        windowId,
        tabs,
        didCloseTab: false,
        createdAt: Date.now(),
      });

      // Send tabs immediately without waiting for favicons
      ctx.sendMessage({ type: "tabs", sessionId, tabs });

      // Fetch favicons asynchronously and send if session is still active
      if (tabs.length > 0) {
        void this.#sendIconsAsync(sessionId, tabs, ctx.sendMessage);
      }
    } catch (err) {
      ctx.sendMessage({
        type: "error",
        sessionId,
        message: err instanceof Error ? err.message : String(err),
      });
    }
  }

  async #sendIconsAsync(sessionId, tabs, sendMessage) {
    try {
      const icons = await fetchFaviconsForTabs(tabs);
      if (!this.snapshots.has(sessionId)) return;
      if (Object.keys(icons).length > 0) {
        sendMessage({ type: "icons", sessionId, icons });
      }
    } catch {
      // Non-fatal: overlay falls back to default globe icon
    }
  }

  /**
   * Handle `closeTab { sessionId, tabId }` from the native app.
   * @param {number} sessionId
   * @param {number} tabId
   */
  async closeTab(sessionId, tabId) {
    this.pruneExpired();
    const snapshot = this.snapshots.get(sessionId);
    if (snapshot) {
      snapshot.tabs = snapshot.tabs.filter((t) => t.tabId !== tabId);
      snapshot.didCloseTab = true;
    }

    try {
      await chrome.tabs.remove(tabId);
    } catch (err) {
      // Tab may already be closed — fail gracefully
      console.warn("[MRU Tabs] tabs.remove failed:", err);
    }
  }

  /**
   * Handle `commit { sessionId, presses }` from the native app.
   * @param {number} sessionId
   * @param {number} presses
   */
  async commit(sessionId, presses) {
    this.pruneExpired();
    const snapshot = this.snapshots.get(sessionId);
    this.snapshots.delete(sessionId);

    if (!snapshot || snapshot.tabs.length === 0) {
      return;
    }
    if (!snapshot.didCloseTab && snapshot.tabs.length < 2) {
      return;
    }

    const index = resolveIndex(presses, snapshot.tabs.length);
    if (index === null || (!snapshot.didCloseTab && index === 0)) {
      return;
    }

    const target = snapshot.tabs[index];
    if (!target) return;

    try {
      await chrome.tabs.update(target.tabId, { active: true });
    } catch (err) {
      // Tab may have been closed while overlay was open — fail gracefully
      console.warn("[MRU Tabs] tabs.update failed:", err);
      return;
    }

    if (typeof target.windowId === "number") {
      try {
        await chrome.windows.update(target.windowId, { focused: true });
      } catch (err) {
        console.warn("[MRU Tabs] windows.update failed:", err);
      }
    }
  }

  /**
   * Handle `cancel { sessionId }` from the native app.
   * @param {number} sessionId
   */
  cancel(sessionId) {
    this.snapshots.delete(sessionId);
    this.pruneExpired();
  }

  clear() {
    this.snapshots.clear();
  }
}
