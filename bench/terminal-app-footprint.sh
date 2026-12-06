#!/usr/bin/env bash
# Measures Apple Terminal.app with the same visible workload as
# bench/terminal-footprint.sh: one 900x600-point window, the 10,000-line
# fixture, then 5 seconds idle.
#
# Terminal.app is a single process shared by all windows, so this reports the
# footprint delta between the existing session and the new window instead of
# the process total. The new window is closed afterwards; existing windows are
# left untouched. macOS may ask for Automation permission to control Terminal.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

FIXTURE="$REPO_ROOT/Tests/Fixtures/ls-laR-usr-10k.txt"
PID="$(pgrep -x Terminal | head -1 || true)"

if [ -z "$PID" ]; then
  echo "Terminal.app is not running; open it once and rerun." >&2
  exit 1
fi

if [ ! -f "$FIXTURE" ]; then
  echo "Missing fixture: $FIXTURE" >&2
  exit 1
fi

footprint_mb() {
  /usr/bin/footprint -p "$1" 2>/dev/null | awk '
    /Footprint:/ { for (i=1;i<=NF;i++) if ($i=="Footprint:") { v=$(i+1); u=$(i+2);
      if (u=="KB") {printf "%.2f", v/1024; exit}
      else if (u=="GB") {printf "%.2f", v*1024; exit}
      else {printf "%.2f", v; exit} } }'
}

BASE_MB="$(footprint_mb "$PID")"
if [ -z "$BASE_MB" ]; then
  echo "Could not read Terminal.app footprint." >&2
  exit 1
fi

# Shell-quote the fixture for the command sent to Terminal.
QUOTED_FIXTURE="$(python3 - "$FIXTURE" <<'PY'
import shlex, sys
print(shlex.quote(sys.argv[1]))
PY
)"

# `do script` without a target opens a new window; front window is then ours.
NEW_ID="$(osascript <<APPLESCRIPT
with timeout of 15 seconds
  tell application "Terminal"
    do script "cat $QUOTED_FIXTURE"
    set bounds of front window to {80, 80, 980, 680}
    return id of front window
  end tell
end timeout
APPLESCRIPT
)"

cleanup() {
  if [ -n "${NEW_ID:-}" ]; then
    osascript <<APPLESCRIPT >/dev/null 2>&1 || true
with timeout of 10 seconds
  tell application "Terminal"
    if exists window id $NEW_ID then
      close window id $NEW_ID
    end if
  end tell
end timeout
APPLESCRIPT
  fi
}
trap cleanup EXIT

# Let cat finish and the renderer go idle, matching the 5 s wait_idle plus 1 s
# settle used for micro_terminal.
sleep 7

AFTER_MB="$(footprint_mb "$PID")"
HISTORY="$(osascript -e "with timeout of 60 seconds" -e "tell application \"Terminal\" to get history of selected tab of window id $NEW_ID" -e "end timeout" 2>/dev/null || true)"
LINES="$(printf '%s' "$HISTORY" | wc -l | tr -d ' ')"
TAB_SIZE="$(osascript -e "with timeout of 10 seconds" -e "tell application \"Terminal\" to get {number of rows, number of columns} of selected tab of window id $NEW_ID" -e "end timeout" 2>/dev/null | tr -d ' ' || echo "?")"
MODEL="$(sysctl -n hw.model)"
OS="$(sw_vers -productVersion) ($(sw_vers -buildVersion))"
DATE="$(date +%Y-%m-%d)"

python3 - "$BASE_MB" "$AFTER_MB" "$LINES" "$TAB_SIZE" "$MODEL" "$OS" "$DATE" <<'PY'
import sys
base, after, lines, tab, model, os_version, date = sys.argv[1:8]
delta = float(after) - float(base)
print()
print("| Date | Mac | macOS | Window | Lines retained | Footprint delta | Process total |")
print("| --- | --- | --- | --- | ---: | ---: | ---: |")
print(f"| {date} | {model} | {os_version} | 900x600 | {lines} | {delta:.2f} MB | {after} MB |")
print()
print(f"Baseline before the new window: {base} MB")
print(f"Terminal tab rows,columns: {tab}")
print("Terminal.app shares one process across windows; the delta is the closest")
print("same-machine estimate for one new 900x600 window.")
PY
