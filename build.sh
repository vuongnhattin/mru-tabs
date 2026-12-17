#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

DEV=0
INSTALL=0
TEST=0

usage() {
  cat <<EOF
Usage: ./build.sh [options]

Options:
  --dev       Build/install the separate Developer variant (MRUTabs (Developer).app)
  --install   Install to ~/Applications, update NativeMessagingHosts, and launch
  --test      Run Swift and extension unit tests
  -h, --help  Show this help message
EOF
}

for arg in "$@"; do
  case "$arg" in
    --dev) DEV=1 ;;
    --install) INSTALL=1 ;;
    --test) TEST=1 ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      usage >&2
      exit 1
      ;;
  esac
done

ARGS=()
if [[ "$DEV" -eq 1 ]]; then
  ARGS+=(--dev)
fi

if [[ "$TEST" -eq 1 ]]; then
  echo "==> Running Swift unit tests..."
  swift test --package-path "$ROOT_DIR/native"
  echo "==> Running extension unit tests..."
  node --test "$ROOT_DIR"/extension/test/*.test.js
  if [[ "$INSTALL" -eq 0 && "$DEV" -eq 0 ]]; then
    exit 0
  fi
fi

if [[ "$INSTALL" -eq 1 ]]; then
  exec "$ROOT_DIR/scripts/install.sh" ${ARGS[@]+"${ARGS[@]}"}
else
  exec "$ROOT_DIR/scripts/build-app.sh" ${ARGS[@]+"${ARGS[@]}"}
fi
