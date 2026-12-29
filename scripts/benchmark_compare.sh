#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/dist/BleedBar.app"
BIN="$APP/Contents/MacOS/BleedBar"
CODEXBAR="/Applications/CodexBar.app"

if [[ ! -x "$BIN" ]]; then
  echo "Missing $BIN; run ./scripts/build_app.sh --release first." >&2
  exit 1
fi

echo "=== DISK SIZE ==="
du -sk "$APP" "$CODEXBAR" 2>/dev/null || true
du -sh "$APP" "$CODEXBAR" 2>/dev/null || true

echo "=== COLD LAUNCH (3 runs to first live render) ==="
pkill -x BleedBar 2>/dev/null || true
sleep 1
for i in 1 2 3; do
  LOG="/tmp/bleedbar-bench-${i}.txt"
  rm -f "$LOG"
  "$BIN" --benchmark-log "$LOG" --benchmark-exit
  echo "run_${i}: $(cat "$LOG" 2>/dev/null || echo missing)"
  rm -f "$LOG"
done

echo "=== START BLEEDBAR ALONGSIDE CODEXBAR ==="
open "$APP"
sleep 12

BB_PID="$(pgrep -x BleedBar | head -n 1 || true)"
CB_PID="$(pgrep -x CodexBar | head -n 1 || true)"

tree_pids() {
  local root_pid="$1"
  echo "$root_pid"
  local kids
  kids="$(pgrep -P "$root_pid" 2>/dev/null || true)"
  for k in $kids; do
    tree_pids "$k"
  done
}

sum_rss_kb() {
  local root_pid="$1"
  local total=0
  for p in $(tree_pids "$root_pid"); do
    local rss
    rss="$(ps -o rss= -p "$p" 2>/dev/null | tr -d ' ' || echo 0)"
    total=$((total + ${rss:-0}))
  done
  echo "$total"
}

child_count() {
  local root_pid="$1"
  local count
  count="$(pgrep -P "$root_pid" 2>/dev/null | wc -l | tr -d ' ')"
  echo "${count:-0}"
}

cpu_seconds() {
  local root_pid="$1"
  local pids
  pids="$(tree_pids "$root_pid" | tr '\n' ',')"
  pids="${pids%,}"
  python3 - "$pids" <<'PY'
import subprocess, sys
pids = sys.argv[1]
out = subprocess.check_output(["ps", "-o", "cputime=", "-p", pids], text=True).strip()
total = 0.0
for line in out.splitlines():
    s = line.strip()
    if not s:
        continue
    # format: [[DD-]HH:]MM:SS.cc
    days = 0
    if "-" in s:
        d, s = s.split("-", 1)
        days = int(d)
    parts = [float(p) for p in s.split(":")]
    if len(parts) == 3:
        sec = parts[0] * 3600 + parts[1] * 60 + parts[2]
    elif len(parts) == 2:
        sec = parts[0] * 60 + parts[1]
    else:
        sec = parts[0]
    total += days * 86400 + sec
print(f"{total:.3f}")
PY
}

echo "=== PROCESS SNAPSHOT (t=0) ==="
if [[ -n "$BB_PID" ]]; then
  echo "BleedBar pid=$BB_PID children=$(child_count "$BB_PID") rss_kb=$(sum_rss_kb "$BB_PID")"
  BB_CPU_0="$(cpu_seconds "$BB_PID")"
  if command -v footprint >/dev/null 2>&1; then
    footprint -p "$BB_PID" 2>/dev/null | grep -E "phys_footprint:" | head -n 1 || true
  fi
fi
if [[ -n "$CB_PID" ]]; then
  echo "CodexBar pid=$CB_PID children=$(child_count "$CB_PID") rss_kb=$(sum_rss_kb "$CB_PID")"
  CB_CPU_0="$(cpu_seconds "$CB_PID")"
  if command -v footprint >/dev/null 2>&1; then
    footprint -p "$CB_PID" 2>/dev/null | grep -E "phys_footprint:" | head -n 1 || true
  fi
fi

echo "=== IDLE CPU WINDOW (60s) ==="
sleep 60

if [[ -n "$BB_PID" ]]; then
  BB_CPU_1="$(cpu_seconds "$BB_PID")"
  BB_PCT="$(python3 -c "print(f'{(($BB_CPU_1 - $BB_CPU_0)/60.0)*100.0:.3f}')")"
  echo "BleedBar cpu_delta_s=$(python3 -c "print(f'{$BB_CPU_1-$BB_CPU_0:.3f}')") avg_cpu_pct=${BB_PCT}% children_end=$(child_count "$BB_PID") rss_kb_end=$(sum_rss_kb "$BB_PID")"
fi
if [[ -n "$CB_PID" ]]; then
  CB_CPU_1="$(cpu_seconds "$CB_PID")"
  CB_PCT="$(python3 -c "print(f'{(($CB_CPU_1 - $CB_CPU_0)/60.0)*100.0:.3f}')")"
  echo "CodexBar cpu_delta_s=$(python3 -c "print(f'{$CB_CPU_1-$CB_CPU_0:.3f}')") avg_cpu_pct=${CB_PCT}% children_end=$(child_count "$CB_PID") rss_kb_end=$(sum_rss_kb "$CB_PID")"
fi
