#!/usr/bin/env bash
set -euo pipefail

echo "==> Stopping MRUTabs..."
osascript -e 'tell application id "com.mrutabs.app" to quit' 2>/dev/null || true
pkill -x MRUTabs 2>/dev/null || true
pkill -x mrutabs-relay 2>/dev/null || true
sleep 0.3

echo "==> Removing ~/Applications/MRUTabs.app..."
rm -rf "$HOME/Applications/MRUTabs.app"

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
  manifest="$base_dir/NativeMessagingHosts/com.mrutabs.relay.json"
  if [[ -f "$manifest" ]]; then
    rm -f "$manifest"
    echo "==> Removed $manifest"
  fi
done

echo "==> Removing socket directory..."
rm -rf "$HOME/Library/Application Support/MRUTabs"

echo "==> Resetting Accessibility TCC entry..."
tccutil reset Accessibility com.mrutabs.app 2>/dev/null || true

echo "==> Uninstall complete."
