#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
EXT_DIR="$ROOT_DIR/extension"
MANIFEST="$EXT_DIR/manifest.json"
BUILD_DIR="$ROOT_DIR/build"

if [[ ! -f "$MANIFEST" ]]; then
  echo "Error: $MANIFEST not found." >&2
  exit 1
fi

VERSION="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1], encoding="utf-8"))["version"])' "$MANIFEST")"
OUT_ZIP="${1:-$BUILD_DIR/mru-tabs-extension-$VERSION.zip}"

STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT

cp -R "$EXT_DIR/src" "$EXT_DIR/popup" "$EXT_DIR/icons" "$STAGE_DIR/"
find "$STAGE_DIR" -name ".DS_Store" -delete

python3 - "$MANIFEST" "$STAGE_DIR/manifest.json" <<'PY'
import json, sys

src_path, dst_path = sys.argv[1], sys.argv[2]
with open(src_path, "r", encoding="utf-8") as f:
    data = json.load(f)

data["name"] = "MRU Tabs"
data.pop("key", None)

with open(dst_path, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
    f.write("\n")
PY

mkdir -p "$(dirname "$OUT_ZIP")"
rm -f "$OUT_ZIP"
(cd "$STAGE_DIR" && zip -qr "$OUT_ZIP" .)

echo "==> Packaged Chrome Web Store extension: $OUT_ZIP"
