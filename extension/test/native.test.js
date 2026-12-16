import test from "node:test";
import assert from "node:assert/strict";
import { NativeClient } from "../src/native.js";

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

test("NativeClient setEnabled(false) disconnects, sets OFF badge, and blocks connect/send", async () => {
  const { badge, ports } = createChromeMock();
  const client = new NativeClient({
    onMessage: () => {},
    getHelloPayload: async () => ({ type: "hello", protocol: 1 }),
  });

  await client.connect();
  assert.equal(ports.length, 1);
  assert.equal(client.getStatus().state, "connected");
  assert.equal(client.getStatus().enabled, true);
  assert.equal(badge.text, "");

  assert.equal(client.send({ type: "focus", focused: true }), true);
  assert.equal(ports[0].posted.length, 2);

  await client.setEnabled(false);
  assert.equal(ports[0].disconnected, true);
  assert.equal(client.getStatus().enabled, false);
  assert.equal(client.getStatus().state, "disabled");
  assert.equal(badge.text, "OFF");
  assert.equal(badge.title, "MRU Tabs (Off)");
  assert.equal(client.send({ type: "focus", focused: true }), false);

  // connect() and reconnectNow() remain no-ops while disabled
  await client.connect();
  await client.reconnectNow();
  assert.equal(ports.length, 1);
  assert.equal(client.getStatus().state, "disabled");
});

test("NativeClient setEnabled(true) reconnects after being disabled", async () => {
  const { badge, ports } = createChromeMock();
  const client = new NativeClient({
    onMessage: () => {},
    getHelloPayload: async () => ({ type: "hello", protocol: 1 }),
  });

  await client.setEnabled(false);
  assert.equal(ports.length, 0);
  assert.equal(badge.text, "OFF");

  await client.setEnabled(true);
  assert.equal(ports.length, 1);
  assert.equal(client.getStatus().enabled, true);
  assert.equal(client.getStatus().state, "connected");
  assert.equal(badge.text, "");
  assert.equal(badge.title, "MRU Tabs");
  assert.deepEqual(ports[0].posted[0], { type: "hello", protocol: 1 });
});

test("NativeClient ignores disconnect reconnect scheduling when disabled", async () => {
  const { ports } = createChromeMock();
  const client = new NativeClient({
    onMessage: () => {},
    getHelloPayload: async () => ({ type: "hello", protocol: 1 }),
  });

  await client.connect();
  const port = ports[0];
  await client.setEnabled(false);
  port.triggerDisconnect("Native host exited");
  assert.equal(client.reconnectTimer, null);
  assert.equal(client.getStatus().state, "disabled");
});
