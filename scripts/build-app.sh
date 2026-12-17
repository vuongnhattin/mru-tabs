#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NATIVE_DIR="$ROOT_DIR/native"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/MRUTabs.app"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"

EXTRA_FLAGS=()
if [[ -n "${SWIFT_BUILD_FLAGS:-}" ]]; then
  # shellcheck disable=SC2206
  EXTRA_FLAGS=(${SWIFT_BUILD_FLAGS})
fi

echo "==> Building MRUTabs and mrutabs-relay (release)..."
swift build -c release --package-path "$NATIVE_DIR" --product MRUTabs ${EXTRA_FLAGS[@]+"${EXTRA_FLAGS[@]}"}
swift build -c release --package-path "$NATIVE_DIR" --product mrutabs-relay ${EXTRA_FLAGS[@]+"${EXTRA_FLAGS[@]}"}

BIN_DIR="$(swift build -c release --package-path "$NATIVE_DIR" ${EXTRA_FLAGS[@]+"${EXTRA_FLAGS[@]}"} --show-bin-path)"

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$BIN_DIR/MRUTabs" "$APP_BUNDLE/Contents/MacOS/MRUTabs"
cp "$BIN_DIR/mrutabs-relay" "$APP_BUNDLE/Contents/MacOS/mrutabs-relay"
cp "$NATIVE_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
cp "$NATIVE_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

chmod 755 "$APP_BUNDLE/Contents/MacOS/MRUTabs" "$APP_BUNDLE/Contents/MacOS/mrutabs-relay"

echo "==> Code signing with identity: $SIGN_IDENTITY"
codesign --force --options runtime --sign "$SIGN_IDENTITY" "$APP_BUNDLE/Contents/MacOS/mrutabs-relay"
codesign --force --options runtime --sign "$SIGN_IDENTITY" "$APP_BUNDLE"

echo "==> Verifying signature..."
codesign --verify --deep --strict "$APP_BUNDLE"

echo "==> Built: $APP_BUNDLE"
