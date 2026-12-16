const badgeEl = document.getElementById("status-badge");
const errorMsgEl = document.getElementById("error-msg");

function render(status) {
  if (!status) return;

  const state = status.state || "disconnected";
  badgeEl.textContent = state === "disabled" ? "off" : state;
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

void refresh();
