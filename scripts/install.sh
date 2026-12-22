#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
EXT_DIR="$ROOT_DIR/extension"
EXT_ID_FILE="$EXT_DIR/.extension-id"
DEST_APPS="$HOME/Applications"

DEV=0
for arg in "$@"; do
  case "$arg" in
    --dev) DEV=1 ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 1
      ;;
  esac
done

if [[ "$DEV" -eq 1 ]]; then
  APP_NAME="MRUTabs (Developer)"
  DISPLAY_NAME="MRU Tabs (Developer)"
  EXECUTABLE="MRUTabsDeveloper"
  BUNDLE_ID="com.mrutabs.app.dev"
  HOST_NAME="com.mrutabs.relay.dev"
  BUILD_ARGS=(--dev)
else
  APP_NAME="MRUTabs"
  DISPLAY_NAME="MRU Tabs"
  EXECUTABLE="MRUTabs"
  BUNDLE_ID="com.mrutabs.app"
  HOST_NAME="com.mrutabs.relay"
  BUILD_ARGS=()
fi

DEST_APP="$DEST_APPS/$APP_NAME.app"
RELAY_PATH="$DEST_APP/Contents/MacOS/mrutabs-relay"

if [[ ! -f "$EXT_ID_FILE" ]]; then
  echo "==> Generating extension key and ID..."
  "$ROOT_DIR/scripts/gen-key.sh" > /dev/null
fi

EXT_ID="$(tr -d '[:space:]' < "$EXT_ID_FILE")"
if [[ -z "$EXT_ID" ]]; then
  echo "Error: extension/.extension-id is empty. Run scripts/gen-key.sh first." >&2
  exit 1
fi

"$ROOT_DIR/build.sh" ${BUILD_ARGS[@]+"${BUILD_ARGS[@]}"}

echo "==> Installing $DEST_APP..."
osascript -e "tell application id \"$BUNDLE_ID\" to quit" 2>/dev/null || true
pkill -x "$EXECUTABLE" 2>/dev/null || true
sleep 0.3

mkdir -p "$DEST_APPS"
rm -rf "$DEST_APP"
cp -R "$ROOT_DIR/build/$APP_NAME.app" "$DEST_APP"
rm -rf "$ROOT_DIR/build/$APP_NAME.app"
rmdir "$ROOT_DIR/build" 2>/dev/null || true

CWS_EXT_ID="kbphindbgliclgmhkiebmdlfnofhkjdj"
if [[ "$EXT_ID" == "$CWS_EXT_ID" ]]; then
  ALLOWED_ORIGINS="\"chrome-extension://$CWS_EXT_ID/\""
else
  ALLOWED_ORIGINS="\"chrome-extension://$CWS_EXT_ID/\",
    \"chrome-extension://$EXT_ID/\""
fi

MANIFEST_JSON=$(cat <<EOF
{
  "name": "$HOST_NAME",
  "description": "$DISPLAY_NAME native messaging relay",
  "path": "$RELAY_PATH",
  "type": "stdio",
  "allowed_origins": [
    $ALLOWED_ORIGINS
  ]
}
EOF
)

BROWSER_DIRS=(
  "$HOME/Library/Application Support/BraveSoftware/Brave-Browser"
  "$HOME/Library/Application Support/BraveSoftware/Brave-Browser-Beta"
  "$HOME/Library/Application Support/BraveSoftware/Brave-Browser-Nightly"
  "$HOME/Library/Application Support/Google/Chrome"
  "$HOME/Library/Application Support/Google/Chrome Beta"
  "$HOME/Library/Application Support/Google/Chrome Dev"
  "$HOME/Library/Application Support/Google/Chrome Canary"
)

INSTALLED_HOSTS=0
for base_dir in "${BROWSER_DIRS[@]}"; do
  if [[ -d "$base_dir" ]]; then
    host_dir="$base_dir/NativeMessagingHosts"
    mkdir -p "$host_dir"
    printf '%s\n' "$MANIFEST_JSON" > "$host_dir/$HOST_NAME.json"
    echo "==> Installed native messaging host manifest: $host_dir/$HOST_NAME.json"
    INSTALLED_HOSTS=$((INSTALLED_HOSTS + 1))
  fi
done

if [[ "$INSTALLED_HOSTS" -eq 0 ]]; then
  # Ensure default Brave directory has the manifest even if Brave hasn't been launched yet
  host_dir="$HOME/Library/Application Support/BraveSoftware/Brave-Browser/NativeMessagingHosts"
  mkdir -p "$host_dir"
  printf '%s\n' "$MANIFEST_JSON" > "$host_dir/$HOST_NAME.json"
  echo "==> Installed native messaging host manifest: $host_dir/$HOST_NAME.json"
fi

echo "==> Launching $DEST_APP..."
open "$DEST_APP"

cat <<EOF

Installation complete!

Next steps (macOS 27.3+):
1. Follow the 2-step Setup window (or menu bar -> Setup Guide...) to allow
   $DISPLAY_NAME ($BUNDLE_ID) to control Brave / Chrome ("At Any Time").
   You can also manage this in System Settings -> Privacy & Security ->
   System & App Protection Override.
2. Load the extension in your browser:
   - Open brave://extensions (or chrome://extensions)
   - Enable "Developer mode"
   - Click "Load unpacked" and select:
     $EXT_DIR
   - Verify Extension ID matches: $EXT_ID
   - (Optional) Click Details -> enable "Allow in Private" / "Allow in Incognito"
3. (Recommended) In Brave (brave://settings), search "recently used" and enable:
   "Cycle through the most recently used tabs with Ctrl-Tab"
   so fail-open fallback also uses MRU order.
EOF
