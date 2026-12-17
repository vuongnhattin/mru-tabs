const badgeEl = document.getElementById("status-badge");
const errorMsgEl = document.getElementById("error-msg");

const STATE_LABELS = {
  connected: "Connected",
  connecting: "Connecting...",
  permission_required: "Permission Required",
  app_not_running: "App Not Running",
  host_not_found: "Host Not Found",
  disconnected: "Disconnected",
  disabled: "Off",
};

function render(status) {
  if (!status) return;

  const state = status.state || "disconnected";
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

  if (status.lastError) {
    errorMsgEl.textContent = status.lastError;
    errorMsgEl.className =
      state === "app_not_running" ? "error-msg is-muted" : "error-msg is-error";
    errorMsgEl.hidden = false;
  } else {
    errorMsgEl.textContent = "";
    errorMsgEl.className = "error-msg";
    errorMsgEl.hidden = true;
  }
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
