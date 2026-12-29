#!/usr/bin/env bash
set -euo pipefail

VERSION="${1:-0.1.0}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/dist/BleedBar.app"
ZIP="$ROOT/dist/BleedBar-v${VERSION}-macos-arm64.zip"

"$ROOT/scripts/build_app.sh" --release

echo "=== VERIFY CODESIGN ==="
codesign --verify --deep --strict "$APP"

echo "=== VERIFY LINKED LIBS ==="
otool -L "$APP/Contents/MacOS/BleedBar"

echo "=== VERIFY NO PRIVATE PATHS IN BINARY STRINGS ==="
if strings "$APP/Contents/MacOS/BleedBar" | grep -qE "/Users/"; then
  echo "ERROR: found /Users/ path in binary strings!" >&2
  strings "$APP/Contents/MacOS/BleedBar" | grep -E "/Users/" | head -n 20 >&2
  exit 1
fi
echo "binary_strings_ok=true"

rm -f "$ZIP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
echo "ZIP=$ZIP"
ls -lh "$ZIP"
shasum -a 256 "$ZIP"
