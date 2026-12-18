import test from "node:test";
import assert from "node:assert/strict";
import { SessionManager } from "../src/session.js";

function installChromeMock({ lastWin, windowTabs = [], incognitoAllowed = false }) {
  globalThis.chrome = {
    windows: {
      WINDOW_ID_NONE: -1,
      getLastFocused: async () => lastWin,
    },
    tabs: {
      query: async () => windowTabs,
    },
    extension: {
      isAllowedIncognitoAccess: async () => incognitoAllowed,
    },
  };
}

test("SessionManager sends incognito_not_allowed when unfocused normal window and incognito disabled", async () => {
  installChromeMock({
    lastWin: { id: 10, focused: false },
    windowTabs: [{ id: 1, windowId: 10, title: "Normal Tab", url: "https://example.com", active: true }],
    incognitoAllowed: false,
  });

  const manager = new SessionManager();
  const sent = [];
  await manager.begin(42, {
    getFocusedWindowId: () => null,
    getMruList: async () => [1],
    sendMessage: (msg) => sent.push(msg),
  });

  assert.deepEqual(sent, [{ type: "error", sessionId: 42, message: "incognito_not_allowed" }]);
});

test("SessionManager sends incognito_not_allowed when no normal window exists and incognito disabled", async () => {
  installChromeMock({
    lastWin: undefined,
    windowTabs: [],
    incognitoAllowed: false,
  });

  const manager = new SessionManager();
  const sent = [];
  await manager.begin(43, {
    getFocusedWindowId: () => null,
    getMruList: async () => [],
    sendMessage: (msg) => sent.push(msg),
  });

  assert.deepEqual(sent, [{ type: "error", sessionId: 43, message: "incognito_not_allowed" }]);
});

test("SessionManager returns tabs when incognito is allowed or normal window is focused", async () => {
  installChromeMock({
    lastWin: { id: 10, focused: true },
    windowTabs: [{ id: 1, windowId: 10, title: "Normal Tab", url: "https://example.com", active: true }],
    incognitoAllowed: false,
  });

  const manager = new SessionManager();
  const sent = [];
  await manager.begin(44, {
    getFocusedWindowId: () => null,
    getMruList: async () => [1],
    sendMessage: (msg) => sent.push(msg),
  });

  assert.equal(sent.length, 1);
  assert.equal(sent[0].type, "tabs");
  assert.equal(sent[0].sessionId, 44);
  assert.equal(sent[0].tabs.length, 1);
});
