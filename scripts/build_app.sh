#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MODE="release"
SIGN=1

for arg in "$@"; do
  case "$arg" in
    --dev) MODE="dev" ;;
    --release) MODE="release" ;;
    --no-sign) SIGN=0 ;;
    *) echo "Unknown flag: $arg" >&2; exit 2 ;;
  esac
done

if [[ "$MODE" == "release" ]]; then
  "$ROOT/scripts/build_core.sh" --release
  SWIFT_FLAGS=(-O -whole-module-optimization)
else
  "$ROOT/scripts/build_core.sh" --dev
  SWIFT_FLAGS=(-Onone -g)
fi

APP_DIR="$ROOT/dist/BleedBar.app"
MACOS_DIR="$APP_DIR/Contents/MacOS"
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR"

SDK_PATH="$(xcrun --show-sdk-path)"
SOURCES=("$ROOT"/macos/Sources/BleedBar/*.swift)

swiftc \
  -target arm64-apple-macosx15.0 \
  -sdk "$SDK_PATH" \
  -file-prefix-map "$ROOT=." \
  "${SWIFT_FLAGS[@]}" \
  -import-objc-header "$ROOT/build/include/bleedbar_core.h" \
  "${SOURCES[@]}" \
  "$ROOT/build/lib/libbleedbar_core.a" \
  -framework AppKit \
  -framework Foundation \
  -framework CoreGraphics \
  -framework UniformTypeIdentifiers \
  -o "$MACOS_DIR/BleedBar"

if [[ "$MODE" == "release" ]]; then
  strip -x "$MACOS_DIR/BleedBar"
fi

cp "$ROOT/macos/Info.plist" "$APP_DIR/Contents/Info.plist"
printf 'APPL????' > "$APP_DIR/Contents/PkgInfo"

if [[ "$SIGN" -eq 1 ]]; then
  codesign --force --deep --sign - "$APP_DIR" >/dev/null
fi

echo "Built $APP_DIR ($MODE)"
du -sh "$APP_DIR"
