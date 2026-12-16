/**
 * Favicon fetcher with in-memory LRU cache (MV3 service worker compatible).
 */

const MAX_CACHE_ENTRIES = 200;
const cache = new Map();

/**
 * Convert an ArrayBuffer to a base64 string without FileReader (unavailable in SW).
 * @param {ArrayBuffer} buffer
 * @returns {string}
 */
function arrayBufferToBase64(buffer) {
  const bytes = new Uint8Array(buffer);
  const chunkSize = 0x8000;
  const parts = [];
  for (let i = 0; i < bytes.length; i += chunkSize) {
    const chunk = bytes.subarray(i, i + chunkSize);
    parts.push(String.fromCharCode(...chunk));
  }
  return btoa(parts.join(""));
}

function getCached(key) {
  if (!cache.has(key)) return undefined;
  const value = cache.get(key);
  // Refresh LRU recency
  cache.delete(key);
  cache.set(key, value);
  return value;
}

function setCached(key, value) {
  if (cache.has(key)) {
    cache.delete(key);
  } else if (cache.size >= MAX_CACHE_ENTRIES) {
    const oldestKey = cache.keys().next().value;
    if (oldestKey !== undefined) {
      cache.delete(oldestKey);
    }
  }
  cache.set(key, value);
}

/**
 * Fetch a 64px favicon data URL for a page URL via Chromium's /_favicon/ endpoint.
 * @param {string} pageUrl
 * @returns {Promise<string | null>}
 */
export async function fetchFaviconDataUrl(pageUrl) {
  if (!pageUrl || typeof pageUrl !== "string") return null;

  const cached = getCached(pageUrl);
  if (cached !== undefined) return cached;

  try {
    const endpoint = chrome.runtime.getURL(
      `/_favicon/?pageUrl=${encodeURIComponent(pageUrl)}&size=64`
    );
    const response = await fetch(endpoint);
    if (!response.ok) return null;

    const buffer = await response.arrayBuffer();
    if (!buffer || buffer.byteLength === 0) return null;

    const mime = response.headers.get("content-type") || "image/png";
    const dataUrl = `data:${mime};base64,${arrayBufferToBase64(buffer)}`;
    setCached(pageUrl, dataUrl);
    return dataUrl;
  } catch {
    return null;
  }
}

/**
 * Fetch favicons for a list of tabs concurrently.
 * @param {Array<{tabId: number, url: string}>} tabs
 * @returns {Promise<Record<string, string>>}
 */
export async function fetchFaviconsForTabs(tabs) {
  const results = await Promise.all(
    tabs.map(async (tab) => {
      const dataUrl = await fetchFaviconDataUrl(tab.url);
      return dataUrl ? [String(tab.tabId), dataUrl] : null;
    })
  );

  const icons = {};
  for (const entry of results) {
    if (entry) {
      icons[entry[0]] = entry[1];
    }
  }
  return icons;
}
