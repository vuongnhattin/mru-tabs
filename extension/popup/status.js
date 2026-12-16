const badgeEl = document.getElementById("status-badge");
const mruCountEl = document.getElementById("mru-count");
const errorMsgEl = document.getElementById("error-msg");
const reconnectBtn = document.getElementById("reconnect-btn");

function render(status) {
  if (!status) return;

  const state = status.state || "disconnected";
  badgeEl.textContent = state;
  badgeEl.className = "badge";
  if (state === "connected") {
    badgeEl.classList.add("connected");
  } else if (state === "connecting") {
    badgeEl.classList.add("connecting");
  } else {
    badgeEl.classList.add("error");
  }

  mruCountEl.textContent =
    typeof status.mruCount === "number" ? String(status.mruCount) : "-";

  if (status.lastError) {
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
      state: "disconnected",
      lastError: err instanceof Error ? err.message : String(err),
    });
  }
}

reconnectBtn.addEventListener("click", async () => {
  reconnectBtn.disabled = true;
  try {
    const response = await chrome.runtime.sendMessage({ type: "reconnect" });
    render(response);
  } catch (err) {
    render({
      state: "disconnected",
      lastError: err instanceof Error ? err.message : String(err),
    });
  } finally {
    reconnectBtn.disabled = false;
  }
});

void refresh();
