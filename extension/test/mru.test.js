import test from "node:test";
import assert from "node:assert/strict";
import {
  moveToFront,
  appendIfMissing,
  removeTab,
  replaceTab,
  reconcile,
  orderWindowTabs,
  resolveIndex,
} from "../src/mru.js";

test("moveToFront moves existing tab to front and deduplicates", () => {
  assert.deepEqual(moveToFront([1, 2, 3, 2], 2), [2, 1, 3]);
  assert.deepEqual(moveToFront([1, 2], 5), [5, 1, 2]);
  assert.deepEqual(moveToFront([], 10), [10]);
});

test("appendIfMissing appends new tab at end without reordering existing", () => {
  assert.deepEqual(appendIfMissing([3, 1], 4), [3, 1, 4]);
  assert.deepEqual(appendIfMissing([3, 1], 3), [3, 1]);
});

test("removeTab removes matching tabId", () => {
  assert.deepEqual(removeTab([1, 2, 3], 2), [1, 3]);
  assert.deepEqual(removeTab([1, 2], 99), [1, 2]);
});

test("replaceTab replaces in place and deduplicates", () => {
  assert.deepEqual(replaceTab([10, 20, 30], 25, 20), [10, 25, 30]);
  assert.deepEqual(replaceTab([10, 20, 30], 30, 10), [30, 20]);
  assert.deepEqual(replaceTab([10, 20], 99, 77), [10, 20, 99]);
});

test("reconcile drops closed tabs and appends missing sorted by lastAccessed desc", () => {
  const persisted = [2, 999, 1, 2];
  const open = [
    { id: 1, index: 0, lastAccessed: 100 },
    { id: 2, index: 1, lastAccessed: 200 },
    { id: 3, index: 2, lastAccessed: 150 },
    { id: 4, index: 3, lastAccessed: 300 },
  ];
  assert.deepEqual(reconcile(persisted, open), [2, 1, 4, 3]);
});

test("reconcile falls back to tab index when lastAccessed is absent", () => {
  const open = [
    { id: 10, index: 2 },
    { id: 11, index: 0 },
    { id: 12, index: 1 },
  ];
  assert.deepEqual(reconcile([], open), [11, 12, 10]);
});

test("orderWindowTabs places active tab at index 0 even if MRU drifted", () => {
  const mru = [1, 2, 3];
  const windowTabs = [
    { id: 1, active: false, index: 0 },
    { id: 2, active: false, index: 1 },
    { id: 3, active: true, index: 2 },
    { id: 4, active: false, index: 3, lastAccessed: 500 },
  ];
  const ordered = orderWindowTabs(mru, windowTabs);
  assert.deepEqual(
    ordered.map((t) => t.id),
    [3, 1, 2, 4]
  );
});

test("resolveIndex handles positive, negative, wrap-around, and edge counts", () => {
  assert.equal(resolveIndex(1, 4), 1);
  assert.equal(resolveIndex(4, 4), 0);
  assert.equal(resolveIndex(5, 4), 1);
  assert.equal(resolveIndex(-1, 4), 3);
  assert.equal(resolveIndex(-5, 4), 3);
  assert.equal(resolveIndex(1, 1), 0);
  assert.equal(resolveIndex(1, 0), null);
});
