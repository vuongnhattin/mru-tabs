const cardEl = document.getElementById("status-card");
const messageEl = document.getElementById("status-message");
const githubLinkEl = document.getElementById("github-link");
const pillEl = document.getElementById("status-pill");
const devTagEl = document.getElementById("dev-tag");

const DEFAULT_MESSAGES = {
  connecting: "Connecting to MRU Tabs.app…",
  app_not_running: "Open MRU Tabs.app to start switching. Don't have it yet?",
  host_not_found: "MRU Tabs.app isn't installed yet.",
  permission_required: "Grant browser permission in MRU Tabs.app.",
  disconnected: "Disconnected from MRU Tabs.app.",
};

const PILL_LABELS = {
  connected: "Connected",
  connecting: "Connecting…",
  app_not_running: "Not Running",
  host_not_found: "Not Installed",
  permission_required: "Permission",
  disconnected: "Disconnected",
};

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

  const state = status.state || "disconnected";
  const isError =
    state === "permission_required" ||
    state === "host_not_found" ||
    state === "disconnected";

  pillEl.textContent = PILL_LABELS[state] || "Disconnected";
  pillEl.className =
    state === "connected"
      ? "status-pill is-connected"
      : isError
        ? "status-pill is-error"
        : "status-pill";

  if (state === "connected") {
    cardEl.hidden = true;
    githubLinkEl.hidden = true;
    messageEl.textContent = "";
    return;
  }

  const showGithub = state === "app_not_running" || state === "host_not_found";
  const msg =
    state === "app_not_running"
      ? DEFAULT_MESSAGES.app_not_running
      : status.lastError || DEFAULT_MESSAGES[state] || "";

  messageEl.textContent = msg;
  cardEl.className = isError ? "card is-error" : "card";
  githubLinkEl.hidden = !showGithub;
  cardEl.hidden = false;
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

if (chrome.storage?.onChanged) {
  chrome.storage.onChanged.addListener((changes, areaName) => {
    if (areaName === "session" && changes.nativeConnectionState?.newValue) {
      render(changes.nativeConnectionState.newValue);
    }
  });
}

void refresh();
