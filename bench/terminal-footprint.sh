#!/usr/bin/env bash
# Measures micro_terminal's steady-state footprint with a fixed workload:
# one 900x600-point window, 10,000 lines of output, 5 seconds idle.
#
# Output is a Markdown table plus the app's own report (scrollback count and
# MemoryProbe footprint). Run from the repo root:
#   ./bench/terminal-footprint.sh
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

APP="$REPO_ROOT/.build/release/MicroTerminal"
FIXTURE="$REPO_ROOT/Tests/Fixtures/ls-laR-usr-10k.txt"
TMP="$(mktemp -d -t microterm-bench.XXXXXX)"
CFG="$TMP/config"
REPORT="$TMP/report.json"

cleanup() {
  if [ -n "${APP_PID:-}" ]; then kill "$APP_PID" >/dev/null 2>&1 || true; wait "$APP_PID" >/dev/null 2>&1 || true; fi
  rm -rf "$TMP"
}
trap cleanup EXIT

if [ ! -x "$APP" ]; then
  echo "==> swift build -c release"
  swift build -c release
fi

echo "version = 1" > "$CFG"
SCRIPT=$(python3 - "$FIXTURE" <<'PY'
import json, sys
fixture = sys.argv[1]
print(json.dumps([
    {"op": "open_window", "width": 900, "height": 600},
    {"op": "wait", "seconds": 1},
    {"op": "run", "window": 0, "command": "cat " + fixture},
    {"op": "wait_idle", "window": 0, "seconds": 5},
    {"op": "mark", "name": "idle"},
    {"op": "hold"},
]))
PY
)

MICROTERM_TEST_REPORT="$REPORT" MICROTERM_CONFIG_PATH="$CFG" MICROTERM_TEST_SCRIPT="$SCRIPT" "$APP" &
APP_PID=$!

for _ in $(seq 1 150); do
  if grep -q '"idle"' "$REPORT" 2>/dev/null; then break; fi
  sleep 0.2
done
sleep 1

if ! kill -0 "$APP_PID" >/dev/null 2>&1; then
  echo "micro_terminal exited before it could be measured" >&2
  exit 1
fi

FOOTPRINT_MB="$(/usr/bin/footprint -p "$APP_PID" 2>/dev/null | awk '
  /Footprint:/ { for (i=1;i<=NF;i++) if ($i=="Footprint:") { v=$(i+1); u=$(i+2);
    if (u=="KB") {printf "%.2f", v/1024; exit}
    else if (u=="GB") {printf "%.2f", v*1024; exit}
    else {printf "%.2f", v; exit} } }')"
MODEL="$(sysctl -n hw.model)"
OS="$(sw_vers -productVersion) ($(sw_vers -buildVersion))"
DATE="$(date +%Y-%m-%d)"

python3 - "$REPORT" "$FOOTPRINT_MB" "$MODEL" "$OS" "$DATE" <<'PY'
import json, sys
report_path, footprint, model, os_version, date = sys.argv[1:6]
data = json.load(open(report_path))
mark = data.get("marks", {}).get("idle", {})
lines = (mark.get("scrollback_lines") or [0])[0]
window = mark.get("window_frame", "?")
print()
print("| Date | Mac | macOS | Window | Lines | Footprint |")
print("| --- | --- | --- | --- | ---: | ---: |")
print(f"| {date} | {model} | {os_version} | {window} | {lines} | {footprint} MB |")
print()
print(f"App report footprint_bytes: {mark.get('footprint_bytes', 0)}")
print(f"Scrollback storage: {mark.get('scrollback_storage_bytes', 0)} bytes")
print(f"Scrollback hot: {mark.get('scrollback_hot_bytes', 0)} bytes")
PY

echo
echo "Reference only: the PRD's Terminal.app baseline was 257 MB footprint / 306 MB peak"
echo "in the maintainer's real session (macOS 27.2, arm64, 24 GB, 2026-12-05)."
echo "Terminal.app shares one process across windows; do not compare it to a single-window"
echo "figure unless both are measured with the same window and scrollback workload."
