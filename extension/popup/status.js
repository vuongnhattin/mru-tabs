const badgeEl = document.getElementById("status-badge");
const messageEl = document.getElementById("status-message");
const actionsEl = document.getElementById("actions");
const githubLinkEl = document.getElementById("github-link");
const reconnectBtnEl = document.getElementById("reconnect-btn");
const toggleEl = document.getElementById("toggle-enabled");
const devTagEl = document.getElementById("dev-tag");

const STATE_LABELS = {
  connected: "Connected",
  connecting: "Connecting…",
  permission_required: "Permission",
  app_not_running: "App Closed",
  host_not_found: "Not Installed",
  disconnected: "Disconnected",
  disabled: "Off",
};

const DEFAULT_MESSAGES = {
  connected: "Ready — press Ctrl+Tab to switch tabs.",
  connecting: "Connecting to MRU Tabs.app…",
  app_not_running: "Open MRU Tabs.app, or download it from GitHub.",
  host_not_found: "MRU Tabs.app isn't installed yet.",
  permission_required: "Grant browser permission in MRU Tabs.app.",
  disconnected: "Disconnected from MRU Tabs.app.",
  disabled: "Extension is paused.",
};

let currentEnabled = true;

try {
  const manifest = chrome.runtime.getManifest();
  if (manifest?.name?.includes("Developer")) {
    devTagEl.hidden = false;
  }
} catch {
  // Ignore
}

function render(status) {
  if (!status) return;

  if (typeof status.enabled === "boolean") {
    currentEnabled = status.enabled;
  }
  toggleEl.checked = currentEnabled;

  const state = currentEnabled ? status.state || "disconnected" : "disabled";
  badgeEl.textContent = STATE_LABELS[state] || state;
  badgeEl.className = "badge";
  if (state === "disabled" || state === "app_not_running") {
    badgeEl.classList.add("disabled");
  } else if (state === "connected") {
    badgeEl.classList.add("connected");
  } else if (state === "connecting") {
    badgeEl.classList.add("connecting");
  } else {
    badgeEl.classList.add("error");
  }

  const msg = status.lastError || DEFAULT_MESSAGES[state] || "";
  messageEl.textContent = msg;
  messageEl.className =
    state === "permission_required" || state === "host_not_found" || state === "disconnected"
      ? "message is-error"
      : "message";

  const showGithub = state === "app_not_running" || state === "host_not_found";
  const showReconnect =
    currentEnabled &&
    (state === "app_not_running" || state === "host_not_found" || state === "disconnected");

  githubLinkEl.hidden = !showGithub;
  reconnectBtnEl.hidden = !showReconnect;
  actionsEl.hidden = !showGithub && !showReconnect;
}

async function refresh() {
  try {
    const response = await chrome.runtime.sendMessage({ type: "getStatus" });
    render(response);
  } catch (err) {
    render({
      state: "disconnected",
      lastError: err instanceof Error ? err.message : String(err),
    });
  }
}

toggleEl.addEventListener("change", async () => {
  const nextEnabled = toggleEl.checked;
  toggleEl.disabled = true;
  try {
    const response = await chrome.runtime.sendMessage({
      type: "setEnabled",
      enabled: nextEnabled,
    });
    render(response);
  } finally {
    toggleEl.disabled = false;
  }
});

reconnectBtnEl.addEventListener("click", async () => {
  reconnectBtnEl.disabled = true;
  try {
    const response = await chrome.runtime.sendMessage({ type: "reconnect" });
    render(response);
  } finally {
    reconnectBtnEl.disabled = false;
  }
});

if (chrome.storage?.onChanged) {
  chrome.storage.onChanged.addListener((changes, areaName) => {
    if (areaName === "session" && changes.nativeConnectionState?.newValue) {
      render(changes.nativeConnectionState.newValue);
    }
  });
}

void refresh();
