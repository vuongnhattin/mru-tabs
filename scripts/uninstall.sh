#!/usr/bin/env bash
set -euo pipefail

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
  EXECUTABLE="MRUTabsDeveloper"
  BUNDLE_ID="com.mrutabs.app.dev"
  HOST_NAME="com.mrutabs.relay.dev"
  SOCKET_DIR="$HOME/Library/Application Support/MRUTabs-Dev"
else
  APP_NAME="MRUTabs"
  EXECUTABLE="MRUTabs"
  BUNDLE_ID="com.mrutabs.app"
  HOST_NAME="com.mrutabs.relay"
  SOCKET_DIR="$HOME/Library/Application Support/MRUTabs"
fi

DEST_APP="$HOME/Applications/$APP_NAME.app"

echo "==> Stopping $APP_NAME..."
osascript -e "tell application id \"$BUNDLE_ID\" to quit" 2>/dev/null || true
pkill -x "$EXECUTABLE" 2>/dev/null || true
pkill -f "$DEST_APP/Contents/MacOS/mrutabs-relay" 2>/dev/null || true
sleep 0.3

echo "==> Removing $DEST_APP..."
rm -rf "$DEST_APP"

BROWSER_DIRS=(
  "$HOME/Library/Application Support/BraveSoftware/Brave-Browser"
  "$HOME/Library/Application Support/BraveSoftware/Brave-Browser-Beta"
  "$HOME/Library/Application Support/BraveSoftware/Brave-Browser-Nightly"
  "$HOME/Library/Application Support/Google/Chrome"
  "$HOME/Library/Application Support/Google/Chrome Beta"
  "$HOME/Library/Application Support/Google/Chrome Dev"
  "$HOME/Library/Application Support/Google/Chrome Canary"
)

for base_dir in "${BROWSER_DIRS[@]}"; do
  manifest="$base_dir/NativeMessagingHosts/$HOST_NAME.json"
  if [[ -f "$manifest" ]]; then
    rm -f "$manifest"
    echo "==> Removed $manifest"
  fi
done

echo "==> Removing socket directory ($SOCKET_DIR)..."
rm -rf "$SOCKET_DIR"

echo "==> Resetting Accessibility TCC entry ($BUNDLE_ID)..."
tccutil reset Accessibility "$BUNDLE_ID" 2>/dev/null || true

echo "==> Uninstall complete."
