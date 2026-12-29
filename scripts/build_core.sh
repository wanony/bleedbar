#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="$HOME/.blood/bin:$PATH"

OPT_FLAG="--release"
if [[ "${1:-}" == "--dev" ]]; then
  OPT_FLAG="--dev"
fi

mkdir -p "$ROOT/build/lib" "$ROOT/build/include"
cd "$ROOT"

blood build bleedbar.cabi "$OPT_FLAG" --emit staticlib \
  --emit-header "$ROOT/build/include/bleedbar_core.h" \
  --rt-prefix bleedbar_rt \
  -o "$ROOT/build/lib/libbleedbar_core.a"
