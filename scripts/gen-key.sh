#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
EXT_DIR="$ROOT_DIR/extension"
KEY_PEM="$ROOT_DIR/.extension-key.pem"
LEGACY_KEY_PEM="$EXT_DIR/key.pem"
MANIFEST="$EXT_DIR/manifest.json"
EXT_ID_FILE="$EXT_DIR/.extension-id"

FORCE=0
if [[ "${1:-}" == "--force" ]]; then
  FORCE=1
fi

if [[ ! -f "$KEY_PEM" && -f "$LEGACY_KEY_PEM" ]]; then
  mv "$LEGACY_KEY_PEM" "$KEY_PEM"
  chmod 600 "$KEY_PEM"
fi

if [[ ! -f "$KEY_PEM" || "$FORCE" -eq 1 ]]; then
  openssl genrsa 2048 > "$KEY_PEM" 2>/dev/null
  chmod 600 "$KEY_PEM"
fi

DER_TMP="$(mktemp)"
trap 'rm -f "$DER_TMP"' EXIT

openssl rsa -in "$KEY_PEM" -pubout -outform DER -out "$DER_TMP" 2>/dev/null

PUB_B64="$(base64 < "$DER_TMP" | tr -d '\n')"
HEX32="$(shasum -a 256 "$DER_TMP" | awk '{print substr($1, 1, 32)}')"
EXT_ID="$(printf '%s' "$HEX32" | tr '0123456789abcdef' 'abcdefghijklmnop')"

python3 - "$MANIFEST" "$PUB_B64" <<'PY'
import json, sys

manifest_path, pub_b64 = sys.argv[1], sys.argv[2]
with open(manifest_path, "r", encoding="utf-8") as f:
    data = json.load(f)

ordered = {}
inserted = False
for k, v in data.items():
    ordered[k] = v
    if k == "version" and not inserted:
        ordered["key"] = pub_b64
        inserted = True
if not inserted:
    ordered["key"] = pub_b64
else:
    ordered["key"] = pub_b64

with open(manifest_path, "w", encoding="utf-8") as f:
    json.dump(ordered, f, indent=2)
    f.write("\n")
PY

printf '%s\n' "$EXT_ID" > "$EXT_ID_FILE"
printf '%s\n' "$EXT_ID"
