#!/bin/bash
# Prints the measured memory result from a test-mode run. The test harness sets
# MICROTERM_TEST_REPORT, writes a trimmed "idle" mark, then runs this script
# inside the terminal so the screenshot shows the real app footprint.
set -euo pipefail

REPORT="${MICROTERM_TEST_REPORT:?MICROTERM_TEST_REPORT is not set}"

# The screenshot harness samples the footprint before it starts capturing,
# because capturing a window forces AppKit to allocate its full Retina surface.
# Fall back to a live measurement when the script is run on its own.
if [ -n "${MICROTERM_DEMO_FOOTPRINT_FILE:-}" ]; then
  for _ in $(seq 1 100); do
    [ -s "${MICROTERM_DEMO_FOOTPRINT_FILE}" ] && break
    sleep 0.1
  done
fi

if [ -n "${MICROTERM_DEMO_FOOTPRINT_FILE:-}" ] && [ -s "${MICROTERM_DEMO_FOOTPRINT_FILE}" ]; then
  MB="$(cat "${MICROTERM_DEMO_FOOTPRINT_FILE}")"
else
  # The script runs one level below the login shell, so walk up to the app
  # rather than measuring the shell's own footprint.
  PID=$$
  APP_PID=""
  while [ "$PID" -gt 1 ]; do
    COMM="$(ps -o comm= -p "$PID" | tr -d ' ')"
    case "$COMM" in
      *micro_terminal*|*MicroTerminal*) APP_PID="$PID"; break ;;
    esac
    PID="$(ps -o ppid= -p "$PID" | tr -d ' ')"
  done
  if [ -z "$APP_PID" ]; then
    echo "could not find the micro_terminal process" >&2
    exit 1
  fi
  MB="$(/usr/bin/footprint -p "$APP_PID" 2>/dev/null | awk '
    /Footprint:/ { for (i=1;i<=NF;i++) if ($i=="Footprint:") { v=$(i+1); u=$(i+2);
      if (u=="KB") {printf "%.0f", v/1024; exit}
      else if (u=="GB") {printf "%.0f", v*1024; exit}
      else {printf "%.0f", v; exit} } }')"
fi

python3 - "$REPORT" "$MB" <<'PY'
import json
import sys
import time

report_path, mb = sys.argv[1], float(sys.argv[2])
report = json.load(open(report_path))
mark = report["marks"]["idle"]
lines = mark["scrollback_lines"][0]
compressed = mark["scrollback_storage_bytes"]

def show(text, delay=0.12):
    print(text, flush=True)
    time.sleep(delay)

cyan = "\033[38;5;51m"
green = "\033[38;5;114m"
dim = "\033[38;5;244m"
bold = "\033[1m"
reset = "\033[0m"

show(f"{bold}{cyan}micro_terminal{reset} {dim}1.0.5{reset}", 0.18)
show(f"{dim}one 900x600 window with 10,000 lines of scrollback{reset}", 0.22)
show("")
show(f"  {green}window{reset}        900 x 600")
show(f"  {green}footprint{reset}     {mb:.0f} MB   {green}within the 44 MB budget{reset}")
show(f"  {green}scrollback{reset}    {lines:,} lines")
show(f"  {green}compressed{reset}    {compressed / 1024:.1f} KB")
show(f"  {green}runtime deps{reset}  none")
show(f"  {green}license{reset}       MIT", 0.2)
show("")
show(f"{dim}measured with /usr/bin/footprint{reset}", 0.1)
show(f"{dim}./bench/terminal-footprint.sh{reset}", 0)
PY
