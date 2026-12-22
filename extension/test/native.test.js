import test from "node:test";
import assert from "node:assert/strict";
import { NativeClient, getNativeHostName } from "../src/native.js";

function createChromeMock() {
  const storageSession = new Map();
  const badge = { text: "", color: "", title: "" };
  const ports = [];

  globalThis.chrome = {
    storage: {
      session: {
        async set(obj) {
          for (const [k, v] of Object.entries(obj)) {
            storageSession.set(k, v);
          }
        },
      },
    },
    action: {
      async setBadgeText({ text }) {
        badge.text = text;
      },
      async setBadgeBackgroundColor({ color }) {
        badge.color = color;
      },
      async setTitle({ title }) {
        badge.title = title;
      },
    },
    runtime: {
      lastError: null,
      connectNative() {
        const messageListeners = [];
        const disconnectListeners = [];
        const posted = [];
        let disconnected = false;
        const port = {
          posted,
          get disconnected() {
            return disconnected;
          },
          postMessage(msg) {
            posted.push(msg);
          },
          disconnect() {
            disconnected = true;
          },
          onMessage: {
            addListener(fn) {
              messageListeners.push(fn);
            },
          },
          onDisconnect: {
            addListener(fn) {
              disconnectListeners.push(fn);
            },
          },
          triggerDisconnect(errMsg = "") {
            globalThis.chrome.runtime.lastError = errMsg ? { message: errMsg } : null;
            for (const fn of disconnectListeners) fn();
            globalThis.chrome.runtime.lastError = null;
          },
          triggerMessage(msg) {
            for (const fn of messageListeners) fn(msg);
          },
        };
        ports.push(port);
        return port;
      },
    },
  };

  return { badge, ports };
}

test("NativeClient connects, sends hello, clears badge, and forwards messages", async () => {
  const { badge, ports } = createChromeMock();
  const client = new NativeClient({
    onMessage: () => {},
    getHelloPayload: async () => ({ type: "hello", protocol: 1 }),
  });

  await client.connect();
  assert.equal(ports.length, 1);
  assert.equal(client.getStatus().state, "connected");
  assert.equal(badge.text, "");
  assert.equal(badge.title, "MRU Tabs");
  assert.deepEqual(ports[0].posted[0], { type: "hello", protocol: 1 });

  assert.equal(client.send({ type: "focus", focused: true }), true);
  assert.equal(ports[0].posted.length, 2);
});

test("NativeClient transitions to app_not_running and reconnects immediately on host_ready", async () => {
  const { badge, ports } = createChromeMock();
  let helloCount = 0;
  const client = new NativeClient({
    onMessage: () => {},
    getHelloPayload: async () => {
      helloCount += 1;
      return { type: "hello", protocol: 1, seq: helloCount };
    },
  });

  await client.connect();
  assert.equal(ports.length, 1);
  const port = ports[0];
  assert.equal(port.posted.length, 1);

  port.triggerMessage({ type: "error", message: "app_not_running" });
  await new Promise((resolve) => setTimeout(resolve, 0));
  assert.equal(port.disconnected, false);
  assert.equal(client.getStatus().state, "app_not_running");
  assert.equal(client.getStatus().lastError, "Open MRU Tabs.app to start switching.");
  assert.equal(badge.text, "!");
  assert.equal(badge.color, "#D93025");
  assert.equal(badge.title, "MRU Tabs (App Not Running)");

  port.triggerMessage({ type: "host_ready" });
  await new Promise((resolve) => setTimeout(resolve, 0));
  assert.equal(ports.length, 1);
  assert.equal(port.posted.length, 2);
  assert.deepEqual(port.posted[1], { type: "hello", protocol: 1, seq: 2 });
  assert.equal(client.getStatus().state, "connected");
  assert.equal(client.getStatus().lastError, "");
  assert.equal(badge.text, "");
});

test("NativeClient transitions between permission_required and connected on permission_status", async () => {
  const { badge, ports } = createChromeMock();
  const client = new NativeClient({
    onMessage: () => {},
    getHelloPayload: async () => ({ type: "hello", protocol: 1 }),
  });

  await client.connect();
  const port = ports[0];
  assert.equal(client.getStatus().state, "connected");

  port.triggerMessage({
    type: "permission_status",
    granted: false,
    message: "Permission required for Brave Browser",
  });
  await new Promise((resolve) => setTimeout(resolve, 0));
  assert.equal(client.getStatus().state, "permission_required");
  assert.equal(client.getStatus().lastError, "Permission required for Brave Browser");
  assert.equal(badge.text, "!");
  assert.equal(badge.title, "MRU Tabs (Permission Required)");

  port.triggerMessage({ type: "permission_status", granted: true });
  await new Promise((resolve) => setTimeout(resolve, 0));
  assert.equal(client.getStatus().state, "connected");
  assert.equal(client.getStatus().lastError, "");
  assert.equal(badge.text, "");
  assert.equal(badge.title, "MRU Tabs");
});

test("getNativeHostName selects production host for CWS ID and dev host otherwise", () => {
  createChromeMock();
  globalThis.chrome.runtime.id = "kbphindbgliclgmhkiebmdlfnofhkjdj";
  assert.equal(getNativeHostName(), "com.mrutabs.relay");

  globalThis.chrome.runtime.id = "abcdefghijklmnopqrstuvwxyzabcdef";
  assert.equal(getNativeHostName(), "com.mrutabs.relay.dev");
});
