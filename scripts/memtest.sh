#!/usr/bin/env bash
# CI memory gate (REQ-016, SC-016-a).
#
# Launches micro_terminal in test mode — one held process, no visible window — measures its
# memory footprint with /usr/bin/footprint, and fails when the footprint exceeds the budget.
#
# MEMTEST_BUDGET_SCALE scales the base budget (default 1.0). The acceptance test runs with
# 0.01, shrinking the budget to 1% so any real footprint exceeds it and the gate fails —
# proving the gate actually rejects an over-budget build.
#
# Output contract asserted by SC-016-a:
#   footprint_mb=<measured megabytes>
#   budget_mb=<scaled budget megabytes>
# Exit status: 0 when footprint <= budget; non-zero otherwise, and non-zero when the
# footprint cannot be measured (a gate that cannot verify the budget must not pass).
set -u

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCALE="${MEMTEST_BUDGET_SCALE:-1.0}"
BASE_BUDGET_MB="${MEMTEST_BASE_BUDGET_MB:-44}"   # PRD budgets: 44 MB for the first window (DL-012)

# Scaled budget in MB (awk keeps it exact for fractional scales such as 0.01).
BUDGET_MB="$(awk -v b="$BASE_BUDGET_MB" -v s="$SCALE" 'BEGIN { printf "%.2f", b * s }')"

# Locate the app binary: prefer the release bundle, fall back to the debug build.
APP_BIN="$REPO_ROOT/build/micro_terminal.app/Contents/MacOS/micro_terminal"
[ -x "$APP_BIN" ] || APP_BIN="$REPO_ROOT/.build/debug/MicroTerminal"

report() {
  echo "footprint_mb=$1"
  echo "budget_mb=$BUDGET_MB"
}

if [ ! -x "$APP_BIN" ]; then
  report "nan"
  echo "memtest: no micro_terminal binary found; run 'swift build' first" >&2
  exit 2
fi

# Test mode holds the process open without opening a window (AppDelegate skips the default
# window when MICROTERM_TEST_SCRIPT is set; the "hold" step keeps the run loop alive).
REPORT="$(mktemp -t microterm-memtest.XXXXXX)"
MICROTERM_TEST_REPORT="$REPORT" \
MICROTERM_TEST_SCRIPT='[{"op":"hold"}]' \
  "$APP_BIN" >/dev/null 2>&1 &
APP_PID=$!

cleanup() {
  kill "$APP_PID" >/dev/null 2>&1
  wait "$APP_PID" >/dev/null 2>&1
  rm -f "$REPORT"
}
trap cleanup EXIT

# Wait for the process to come up, then let AppKit settle before sampling.
up=0
for _ in 1 2 3 4 5 6 7 8 9 10; do
  if kill -0 "$APP_PID" >/dev/null 2>&1; then up=1; break; fi
  sleep 0.3
done
if [ "$up" -eq 0 ]; then
  report "nan"
  echo "memtest: app exited before it could be measured" >&2
  exit 2
fi
sleep 1

# /usr/bin/footprint prints a summary line like:  MicroTerminal [pid]: 64-bit  Footprint: 9505 KB (...)
FOOTPRINT_MB="$(/usr/bin/footprint -p "$APP_PID" 2>/dev/null | awk '
  /Footprint:/ {
    for (i = 1; i <= NF; i++) {
      if ($i == "Footprint:") {
        v = $(i + 1); u = $(i + 2)
        if (u == "KB")      { printf "%.2f", v / 1024; exit }
        else if (u == "GB") { printf "%.2f", v * 1024; exit }
        else                { printf "%.2f", v;       exit }
      }
    }
  }')"

if [ -z "$FOOTPRINT_MB" ]; then
  report "nan"
  echo "memtest: could not measure the app footprint" >&2
  exit 2
fi

report "$FOOTPRINT_MB"

# Fail when the footprint exceeds the (scaled) budget.
awk -v f="$FOOTPRINT_MB" -v b="$BUDGET_MB" 'BEGIN { exit (f > b) ? 1 : 0 }'
