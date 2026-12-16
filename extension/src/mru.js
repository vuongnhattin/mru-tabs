/**
 * Pure MRU tab ordering helpers (no chrome.* dependencies).
 */

/**
 * Move tabId to index 0, removing any existing occurrences.
 * @param {number[]} list
 * @param {number} tabId
 * @returns {number[]}
 */
export function moveToFront(list, tabId) {
  if (typeof tabId !== "number") return [...list];
  const next = [tabId];
  for (const id of list) {
    if (id !== tabId) {
      next.push(id);
    }
  }
  return next;
}

/**
 * Append tabId to the end if not already present (used for tabs.onCreated).
 * @param {number[]} list
 * @param {number} tabId
 * @returns {number[]}
 */
export function appendIfMissing(list, tabId) {
  if (typeof tabId !== "number") return [...list];
  if (list.includes(tabId)) return [...list];
  return [...list, tabId];
}

/**
 * Remove tabId from the MRU list.
 * @param {number[]} list
 * @param {number} tabId
 * @returns {number[]}
 */
export function removeTab(list, tabId) {
  return list.filter((id) => id !== tabId);
}

/**
 * Replace removedTabId with addedTabId in place, deduplicating if addedTabId already exists.
 * If removedTabId is not found, appends addedTabId if missing.
 * @param {number[]} list
 * @param {number} addedTabId
 * @param {number} removedTabId
 * @returns {number[]}
 */
export function replaceTab(list, addedTabId, removedTabId) {
  if (typeof addedTabId !== "number") return removeTab(list, removedTabId);
  const removedIdx = list.indexOf(removedTabId);
  if (removedIdx === -1) {
    return appendIfMissing(list, addedTabId);
  }
  const result = [];
  let inserted = false;
  for (let i = 0; i < list.length; i++) {
    const id = list[i];
    if (id === removedTabId) {
      if (!inserted) {
        result.push(addedTabId);
        inserted = true;
      }
    } else if (id === addedTabId) {
      // Skip duplicate so the replaced slot wins
      continue;
    } else {
      result.push(id);
    }
  }
  return result;
}

/**
 * Sort comparator for tabs missing from the persisted MRU list:
 * prefer higher lastAccessed (Chrome 121+), fallback to lower tab index.
 */
function compareMissingTabs(a, b) {
  const aHas = typeof a.lastAccessed === "number" && Number.isFinite(a.lastAccessed);
  const bHas = typeof b.lastAccessed === "number" && Number.isFinite(b.lastAccessed);
  if (aHas && bHas && a.lastAccessed !== b.lastAccessed) {
    return b.lastAccessed - a.lastAccessed;
  }
  if (aHas && !bHas) return -1;
  if (!aHas && bHas) return 1;
  return (a.index ?? 0) - (b.index ?? 0);
}

/**
 * Reconcile a persisted MRU list with currently open tabs from chrome.tabs.query({}).
 * - Drops IDs that no longer exist
 * - Deduplicates
 * - Appends missing open tabs sorted by lastAccessed desc (fallback: index asc)
 * @param {number[]} persistedList
 * @param {Array<{id?: number, lastAccessed?: number, index?: number}>} currentTabs
 * @returns {number[]}
 */
export function reconcile(persistedList, currentTabs) {
  const openMap = new Map();
  for (const tab of currentTabs) {
    if (typeof tab?.id === "number") {
      openMap.set(tab.id, tab);
    }
  }

  const seen = new Set();
  const result = [];

  if (Array.isArray(persistedList)) {
    for (const id of persistedList) {
      if (openMap.has(id) && !seen.has(id)) {
        seen.add(id);
        result.push(id);
      }
    }
  }

  const missing = [];
  for (const [id, tab] of openMap.entries()) {
    if (!seen.has(id)) {
      missing.push(tab);
    }
  }
  missing.sort(compareMissingTabs);
  for (const tab of missing) {
    result.push(tab.id);
  }

  return result;
}

/**
 * Order a single window's tabs according to the global MRU list.
 * Guarantees the currently active tab is placed at index 0.
 * @param {number[]} mruList
 * @param {Array<{id?: number, active?: boolean, lastAccessed?: number, index?: number}>} windowTabs
 * @returns {Array<{id?: number, active?: boolean, lastAccessed?: number, index?: number}>}
 */
export function orderWindowTabs(mruList, windowTabs) {
  const byId = new Map();
  let activeTab = null;
  for (const tab of windowTabs) {
    if (typeof tab?.id !== "number") continue;
    byId.set(tab.id, tab);
    if (tab.active) {
      activeTab = tab;
    }
  }

  const ordered = [];
  const seen = new Set();

  if (activeTab) {
    ordered.push(activeTab);
    seen.add(activeTab.id);
  }

  for (const id of mruList) {
    if (seen.has(id)) continue;
    const tab = byId.get(id);
    if (tab) {
      ordered.push(tab);
      seen.add(id);
    }
  }

  const missing = [];
  for (const [id, tab] of byId.entries()) {
    if (!seen.has(id)) {
      missing.push(tab);
    }
  }
  missing.sort(compareMissingTabs);
  for (const tab of missing) {
    ordered.push(tab);
  }

  return ordered;
}

/**
 * Positive modulo matching native MRUIndex.resolve(presses:count:).
 * @param {number} presses
 * @param {number} count
 * @returns {number | null}
 */
export function resolveIndex(presses, count) {
  if (typeof count !== "number" || count <= 0) return null;
  return ((presses % count) + count) % count;
}
