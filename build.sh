#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NATIVE_DIR="$ROOT_DIR/native"
BUILD_DIR="$ROOT_DIR/build"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"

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

if [[ "$TEST" -eq 1 ]]; then
  echo "==> Running Swift unit tests..."
  swift test --package-path "$NATIVE_DIR"
  echo "==> Running extension unit tests..."
  node --test "$ROOT_DIR"/extension/test/*.test.js
  if [[ "$INSTALL" -eq 0 && "$DEV" -eq 0 ]]; then
    exit 0
  fi
fi

if [[ "$INSTALL" -eq 1 ]]; then
  INSTALL_ARGS=()
  if [[ "$DEV" -eq 1 ]]; then
    INSTALL_ARGS+=(--dev)
  fi
  exec "$ROOT_DIR/scripts/install.sh" ${INSTALL_ARGS[@]+"${INSTALL_ARGS[@]}"}
fi

if [[ "$DEV" -eq 1 ]]; then
  APP_NAME="MRUTabs (Developer)"
  DISPLAY_NAME="MRU Tabs (Developer)"
  EXECUTABLE="MRUTabsDeveloper"
  BUNDLE_ID="com.mrutabs.app.dev"
else
  APP_NAME="MRUTabs"
  DISPLAY_NAME="MRU Tabs"
  EXECUTABLE="MRUTabs"
  BUNDLE_ID="com.mrutabs.app"
fi

APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"

EXTRA_FLAGS=()
if [[ -n "${SWIFT_BUILD_FLAGS:-}" ]]; then
  # shellcheck disable=SC2206
  EXTRA_FLAGS=(${SWIFT_BUILD_FLAGS})
fi
if [[ "$DEV" -eq 1 ]]; then
  EXTRA_FLAGS+=(-Xswiftc -DMRUTABS_DEV)
fi

echo "==> Building $APP_NAME and mrutabs-relay (release)..."
swift build -c release --package-path "$NATIVE_DIR" --product MRUTabs ${EXTRA_FLAGS[@]+"${EXTRA_FLAGS[@]}"}
swift build -c release --package-path "$NATIVE_DIR" --product mrutabs-relay ${EXTRA_FLAGS[@]+"${EXTRA_FLAGS[@]}"}

BIN_DIR="$(swift build -c release --package-path "$NATIVE_DIR" ${EXTRA_FLAGS[@]+"${EXTRA_FLAGS[@]}"} --show-bin-path)"

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$BIN_DIR/MRUTabs" "$APP_BUNDLE/Contents/MacOS/$EXECUTABLE"
cp "$BIN_DIR/mrutabs-relay" "$APP_BUNDLE/Contents/MacOS/mrutabs-relay"
cp "$NATIVE_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
cp "$NATIVE_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
if [[ -d "$NATIVE_DIR/Resources/BrowserIcons" ]]; then
  cp -R "$NATIVE_DIR/Resources/BrowserIcons" "$APP_BUNDLE/Contents/Resources/BrowserIcons"
fi

/usr/libexec/PlistBuddy -c "Set :CFBundleExecutable $EXECUTABLE" "$APP_BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$APP_BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleName $APP_NAME" "$APP_BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName $DISPLAY_NAME" "$APP_BUNDLE/Contents/Info.plist"

RESOLVED_VERSION="${APP_VERSION:-}"
if [[ -z "$RESOLVED_VERSION" ]]; then
  RESOLVED_VERSION="$(git -C "$ROOT_DIR" describe --tags --abbrev=0 2>/dev/null || true)"
fi
RESOLVED_VERSION="${RESOLVED_VERSION#v}"
if [[ -n "$RESOLVED_VERSION" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $RESOLVED_VERSION" "$APP_BUNDLE/Contents/Info.plist"
fi

RESOLVED_BUILD="${APP_BUILD:-}"
if [[ -z "$RESOLVED_BUILD" ]]; then
  RESOLVED_BUILD="$(git -C "$ROOT_DIR" rev-list --count HEAD 2>/dev/null || true)"
fi
if [[ -n "$RESOLVED_BUILD" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $RESOLVED_BUILD" "$APP_BUNDLE/Contents/Info.plist"
fi

EXT_ID=""
if [[ -f "$ROOT_DIR/extension/.extension-id" ]]; then
  EXT_ID="$(tr -d '[:space:]' < "$ROOT_DIR/extension/.extension-id")"
elif [[ -f "$ROOT_DIR/extension/manifest.json" ]]; then
  EXT_ID="$(python3 -c 'import json, base64, hashlib, sys; k=json.load(open(sys.argv[1])).get("key",""); print(hashlib.sha256(base64.b64decode(k)).hexdigest()[:32].translate(str.maketrans("0123456789abcdef","abcdefghijklmnop")) if k else "")' "$ROOT_DIR/extension/manifest.json" 2>/dev/null || true)"
fi
if [[ -n "$EXT_ID" ]]; then
  /usr/libexec/PlistBuddy -c "Add :MRUTabsExtensionId string $EXT_ID" "$APP_BUNDLE/Contents/Info.plist"
fi

chmod 755 "$APP_BUNDLE/Contents/MacOS/$EXECUTABLE" "$APP_BUNDLE/Contents/MacOS/mrutabs-relay"

echo "==> Code signing with identity: $SIGN_IDENTITY"
codesign --force --options runtime --sign "$SIGN_IDENTITY" "$APP_BUNDLE/Contents/MacOS/mrutabs-relay"
codesign --force --options runtime --sign "$SIGN_IDENTITY" "$APP_BUNDLE"

echo "==> Verifying signature..."
codesign --verify --deep --strict "$APP_BUNDLE"

echo "==> Built: $APP_BUNDLE"
