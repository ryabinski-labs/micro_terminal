#!/usr/bin/env bash
# Builds the launch screenshot and demo GIF from a real test-mode run:
# one 900x600 window, 10,000 lines of output, 5 s idle, then the measured
# footprint. Requires a logged-in GUI session and Screen Recording permission
# for the invoking terminal.
#
#   ./bench/capture-demo.sh
#
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

APP="${MICROTERM_APP:-$REPO_ROOT/.build/release/MicroTerminal}"
FIXTURE="$REPO_ROOT/Tests/Fixtures/ls-laR-usr-10k.txt"
TMP="$(mktemp -d -t microterm-demo.XXXXXX)"
CFG="$TMP/config"
REPORT="$TMP/report.json"
FRAMES="$TMP/frames"
mkdir -p "$FRAMES"

cleanup() {
  if [ -n "${APP_PID:-}" ]; then
    kill "$APP_PID" >/dev/null 2>&1 || true
    wait "$APP_PID" >/dev/null 2>&1 || true
  fi
  rm -rf "$TMP"
}
trap cleanup EXIT

if [ ! -x "$APP" ]; then
  echo "==> swift build -c release"
  swift build -c release
fi

if ! command -v ffmpeg >/dev/null 2>&1; then
  echo "ffmpeg is required to write docs/demo.gif" >&2
  exit 1
fi

echo "version = 1" > "$CFG"
chmod +x bench/report.sh

SCRIPT=$(python3 - "$FIXTURE" "$REPO_ROOT/bench/report.sh" <<'PY'
import json, shlex, sys
fixture = shlex.quote(sys.argv[1])
report = shlex.quote(sys.argv[2])
print(json.dumps([
    {"op": "open_window", "width": 900, "height": 600},
    {"op": "wait", "seconds": 1},
    {"op": "run", "window": 0, "command": "clear; cat " + fixture},
    {"op": "wait_idle", "window": 0, "seconds": 5},
    {"op": "mark", "name": "idle"},
    {"op": "wait", "seconds": 0.4},
    {"op": "run", "window": 0, "command": "clear; printf '\\033]0;benchmark\\007'; " + report + "; printf '\\033[?25l'; sleep 300"},
    {"op": "wait", "seconds": 2},
    {"op": "hold"},
]))
PY
)

MICROTERM_TEST_REPORT="$REPORT" MICROTERM_CONFIG_PATH="$CFG" MICROTERM_TEST_SCRIPT="$SCRIPT" \
  MICROTERM_DEMO_FOOTPRINT_FILE="$TMP/footprint.txt" "$APP" &
APP_PID=$!

for _ in $(seq 1 300); do
  if grep -q '"idle"' "$REPORT" 2>/dev/null; then break; fi
  sleep 0.2
done

if ! kill -0 "$APP_PID" >/dev/null 2>&1; then
  echo "micro_terminal exited before the report was ready" >&2
  exit 1
fi

# Sample before screencapture makes AppKit allocate the full Retina surface.
# Do this before the window lookup: the report command starts 0.4 s after the
# mark and must find this file instead of measuring the app from inside itself.
/usr/bin/footprint -p "$APP_PID" 2>/dev/null | awk '
  /Footprint:/ { for (i=1;i<=NF;i++) if ($i=="Footprint:") { v=$(i+1); u=$(i+2);
    if (u=="KB") {printf "%.0f\n", v/1024; exit}
    else if (u=="GB") {printf "%.0f\n", v*1024; exit}
    else {printf "%.0f\n", v; exit} } }' > "$TMP/footprint.txt"
echo "footprint sample: $(cat "$TMP/footprint.txt") MB"

WINDOW_ID="$(swift bench/window-id.swift "$APP_PID")"
if [ -z "$WINDOW_ID" ] || [ "$WINDOW_ID" = "0" ]; then
  echo "could not find the micro_terminal window" >&2
  exit 1
fi

# Capture the reveal while bench/report.sh prints the measured result.
for i in $(seq -w 1 24); do
  screencapture -x -o -l "$WINDOW_ID" "$FRAMES/frame$i.png"
  sleep 0.12
done

# The last frame is the steady-state screenshot.
cp "$FRAMES/frame24.png" docs/screenshot.png

ffmpeg -y -loglevel error -framerate 6 -i "$FRAMES/frame%02d.png" \
  -vf "scale=900:-1:flags=lanczos,split[s0][s1];[s0]palettegen=max_colors=128[p];[s1][p]paletteuse=dither=bayer" \
  -loop 0 docs/demo.gif

echo "wrote docs/screenshot.png and docs/demo.gif"
file docs/screenshot.png docs/demo.gif
