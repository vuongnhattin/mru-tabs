#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FROM_VERSION="0.1.0"
TO_VERSION="9.9.9"
PORT="18765"
BAD_CHECKSUM=0
WRONG_BUNDLE=0

usage() {
  cat <<EOF
Usage: ./scripts/test-update.sh [options]

Spins up a local mock GitHub Releases server and launches MRUTabs (Developer).app
pointing at it via MRUTABS_UPDATE_API_URL so you can test the full in-app update
flow (download -> SHA256 verify -> extract -> swap -> relaunch) locally.

Options:
  --from <version>   Installed starting version (default: 0.1.0)
  --to <version>     Mock release target version (default: 9.9.9)
  --port <port>      Local HTTP server port (default: 18765)
  --bad-checksum     Write an invalid SHA256 to test checksum rejection
  --wrong-bundle     Package a production bundle to test bundle ID mismatch rejection
  -h, --help         Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --from)
      FROM_VERSION="$2"
      shift 2
      ;;
    --to)
      TO_VERSION="$2"
      shift 2
      ;;
    --port)
      PORT="$2"
      shift 2
      ;;
    --bad-checksum)
      BAD_CHECKSUM=1
      shift
      ;;
    --wrong-bundle)
      WRONG_BUNDLE=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

STAGING_DIR="$(mktemp -d /tmp/mru-tabs-update-test.XXXXXX)"
cleanup() {
  if [[ -n "${SERVER_PID:-}" ]]; then
    kill "$SERVER_PID" 2>/dev/null || true
  fi
  rm -rf "$STAGING_DIR"
}
trap cleanup EXIT INT TERM

echo "==> Building mock target release v$TO_VERSION..."
if [[ "$WRONG_BUNDLE" -eq 1 ]]; then
  APP_VERSION="$TO_VERSION" "$ROOT_DIR/build.sh"
  TARGET_BUNDLE="$ROOT_DIR/build/MRUTabs.app"
else
  APP_VERSION="$TO_VERSION" "$ROOT_DIR/build.sh" --dev
  TARGET_BUNDLE="$ROOT_DIR/build/MRUTabs (Developer).app"
fi

ZIP_NAME="MRUTabs-${TO_VERSION}.zip"
ZIP_PATH="$STAGING_DIR/$ZIP_NAME"
ditto -c -k --sequesterRsrc --keepParent "$TARGET_BUNDLE" "$ZIP_PATH"
rm -rf "$TARGET_BUNDLE"

ZIP_SIZE="$(stat -f%z "$ZIP_PATH")"
if [[ "$BAD_CHECKSUM" -eq 1 ]]; then
  SHA256="0000000000000000000000000000000000000000000000000000000000000000"
else
  SHA256="$(shasum -a 256 "$ZIP_PATH" | awk '{print $1}')"
fi

printf '%s  %s\n' "$SHA256" "$ZIP_NAME" > "$STAGING_DIR/SHA256SUMS.txt"
SUMS_SIZE="$(stat -f%z "$STAGING_DIR/SHA256SUMS.txt")"

cat > "$STAGING_DIR/latest.json" <<EOF
{
  "tag_name": "v${TO_VERSION}",
  "name": "v${TO_VERSION} (Local Test)",
  "html_url": "http://127.0.0.1:${PORT}/",
  "body": "Local mock update from v${FROM_VERSION} to v${TO_VERSION}.",
  "draft": false,
  "prerelease": false,
  "published_at": "2026-12-23T00:00:00Z",
  "assets": [
    {
      "name": "${ZIP_NAME}",
      "browser_download_url": "http://127.0.0.1:${PORT}/${ZIP_NAME}",
      "size": ${ZIP_SIZE}
    },
    {
      "name": "SHA256SUMS.txt",
      "browser_download_url": "http://127.0.0.1:${PORT}/SHA256SUMS.txt",
      "size": ${SUMS_SIZE}
    }
  ]
}
EOF

echo "==> Installing starting Developer build v$FROM_VERSION..."
APP_VERSION="$FROM_VERSION" "$ROOT_DIR/scripts/install.sh" --dev

echo "==> Starting local mock release server on http://127.0.0.1:${PORT}..."
python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$STAGING_DIR" &
SERVER_PID=$!
sleep 0.5

echo "==> Restarting MRUTabs (Developer).app pointed at local mock feed..."
osascript -e 'tell application id "com.mrutabs.app.dev" to quit' 2>/dev/null || true
pkill -x "MRUTabsDeveloper" 2>/dev/null || true
sleep 0.5

# Reset skipped/notified state so automatic notification can also be tested cleanly
defaults delete com.mrutabs.app.dev skippedUpdateVersion 2>/dev/null || true
defaults delete com.mrutabs.app.dev lastNotifiedUpdateVersion 2>/dev/null || true
defaults delete com.mrutabs.app.dev lastUpdateCheckDate 2>/dev/null || true

MRUTABS_UPDATE_API_URL="http://127.0.0.1:${PORT}/latest.json" \
  open -n "$HOME/Applications/MRUTabs (Developer).app"

echo ""
echo "Ready! MRUTabs (Developer).app v${FROM_VERSION} is running against:"
echo "  http://127.0.0.1:${PORT}/latest.json"
echo ""
echo "In the app:"
echo "  1. Open Settings -> Updates -> Check Now (or wait ~5s for auto-check)"
echo "  2. Click 'Install & Relaunch'"
echo "  3. Verify Settings shows Version ${TO_VERSION} after relaunch"
echo ""
echo "Press Ctrl+C when finished to stop the mock server."
wait "$SERVER_PID"
