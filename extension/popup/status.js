const enabledToggleEl = document.getElementById("enabled-toggle");
const toggleLabelEl = document.getElementById("toggle-label");
const badgeEl = document.getElementById("status-badge");
const mruCountEl = document.getElementById("mru-count");
const disabledMsgEl = document.getElementById("disabled-msg");
const errorMsgEl = document.getElementById("error-msg");
const reconnectBtn = document.getElementById("reconnect-btn");

function render(status) {
  if (!status) return;

  const enabled = status.enabled !== false;
  enabledToggleEl.checked = enabled;
  toggleLabelEl.textContent = enabled ? "ON" : "OFF";

  const state = enabled ? status.state || "disconnected" : "disabled";
  badgeEl.textContent = state === "disabled" ? "off" : state;
  badgeEl.className = "badge";
  if (state === "disabled") {
    badgeEl.classList.add("disabled");
  } else if (state === "connected") {
    badgeEl.classList.add("connected");
  } else if (state === "connecting") {
    badgeEl.classList.add("connecting");
  } else {
    badgeEl.classList.add("error");
  }

  mruCountEl.textContent =
    typeof status.mruCount === "number" ? String(status.mruCount) : "-";

  disabledMsgEl.hidden = enabled;
  reconnectBtn.disabled = !enabled;

  if (enabled && status.lastError) {
    errorMsgEl.textContent = status.lastError;
    errorMsgEl.hidden = false;
  } else {
    errorMsgEl.textContent = "";
    errorMsgEl.hidden = true;
  }
}

async function refresh() {
  try {
    const response = await chrome.runtime.sendMessage({ type: "getStatus" });
    render(response);
  } catch (err) {
    render({
      enabled: true,
      state: "disconnected",
      lastError: err instanceof Error ? err.message : String(err),
    });
  }
}

enabledToggleEl.addEventListener("change", async () => {
  const nextEnabled = enabledToggleEl.checked;
  enabledToggleEl.disabled = true;
  try {
    const response = await chrome.runtime.sendMessage({
      type: "setEnabled",
      enabled: nextEnabled,
    });
    render(response);
  } catch (err) {
    enabledToggleEl.checked = !nextEnabled;
    render({
      enabled: !nextEnabled,
      state: "disconnected",
      lastError: err instanceof Error ? err.message : String(err),
    });
  } finally {
    enabledToggleEl.disabled = false;
  }
});

reconnectBtn.addEventListener("click", async () => {
  if (!enabledToggleEl.checked) return;
  reconnectBtn.disabled = true;
  try {
    const response = await chrome.runtime.sendMessage({ type: "reconnect" });
    render(response);
  } catch (err) {
    render({
      enabled: true,
      state: "disconnected",
      lastError: err instanceof Error ? err.message : String(err),
    });
  } finally {
    reconnectBtn.disabled = !enabledToggleEl.checked;
  }
});

void refresh();
