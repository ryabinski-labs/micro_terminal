#!/usr/bin/env bash
# Compares micro_terminal and Terminal.app on the same warm-cache 100 MB cat.
# Both measurements include the shell and terminal backpressure; neither writes
# the file through /dev/null. Terminal.app is opened in a new window per run and
# only that window is closed.
#
#   ./bench/terminal-throughput.sh
#   BENCH_SIZE_MB=100 BENCH_RUNS=3 ./bench/terminal-throughput.sh
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

APP="${MICROTERM_APP:-$REPO_ROOT/.build/release/MicroTerminal}"
SIZE_MB="${BENCH_SIZE_MB:-100}"
RUNS="${BENCH_RUNS:-3}"
TMP="$(mktemp -d -t microterm-throughput.XXXXXX)"
BIG="$TMP/throughput.txt"
CFG="$TMP/config"
REPORT="$TMP/report.json"
echo "version = 1" > "$CFG"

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

python3 - "$BIG" "$SIZE_MB" <<'PY'
import sys
path, mb = sys.argv[1], int(sys.argv[2])
line = "the quick brown fox jumps over the lazy dog 0123456789 abcdefghijklmnopqrstuvwxyz\n"
target = mb * 1024 * 1024
with open(path, "w") as f:
    written = 0
    while written < target:
        f.write(line)
        written += len(line)
PY

# Warm the page cache so both tools measure terminal work, not disk.
cat "$BIG" > /dev/null

echo "Fixture: ${SIZE_MB} MB, warm cache"
echo

micro_times=()
term_times=()

for run in $(seq 1 "$RUNS"); do
  rm -f "$REPORT"
  SCRIPT=$(python3 - "$BIG" <<'PY'
import json, shlex, sys
print(json.dumps([
    {"op": "open_window", "cols": 80, "rows": 24},
    {"op": "wait", "seconds": 1},
    {"op": "run", "window": 0, "command": "cat " + shlex.quote(sys.argv[1])},
    {"op": "wait_idle", "window": 0, "seconds": 1},
    {"op": "mark", "name": "done"},
    {"op": "hold"},
]))
PY
)
  MICROTERM_TEST_REPORT="$REPORT" MICROTERM_CONFIG_PATH="$CFG" MICROTERM_TEST_SCRIPT="$SCRIPT" \
    "$APP" >/dev/null 2>&1 &
  APP_PID=$!
  for _ in $(seq 1 900); do
    grep -q '"done"' "$REPORT" 2>/dev/null && break
    if ! kill -0 "$APP_PID" >/dev/null 2>&1; then break; fi
    sleep 0.2
  done
  MICRO_TIME=$(python3 - "$REPORT" <<'PY'
import json, sys
try:
    d = json.load(open(sys.argv[1]))
    print(f"{d['marks']['done']['elapsed_s']:.3f}")
except Exception:
    print("nan")
PY
)
  kill "$APP_PID" >/dev/null 2>&1 || true
  wait "$APP_PID" >/dev/null 2>&1 || true
  unset APP_PID
  micro_times+=("$MICRO_TIME")

  TERM_FILE="$TMP/terminal-$run.txt"
  rm -f "$TERM_FILE"
  TERM_ID=$(osascript <<APPLESCRIPT
with timeout of 15 seconds
  tell application "Terminal"
    do script "/usr/bin/time -p cat $(python3 -c 'import shlex,sys; print(shlex.quote(sys.argv[1]))' "$BIG") 2> $(python3 -c 'import shlex,sys; print(shlex.quote(sys.argv[1]))' "$TERM_FILE")"
    return id of front window
  end tell
end timeout
APPLESCRIPT
)
  for _ in $(seq 1 900); do
    grep -q '^real' "$TERM_FILE" 2>/dev/null && break
    sleep 0.2
  done
  TERM_TIME=$(awk '/^real/ {print $2; exit}' "$TERM_FILE" 2>/dev/null || echo "nan")
  term_times+=("$TERM_TIME")
  osascript -e "with timeout of 10 seconds" -e "tell application \"Terminal\" to close window id $TERM_ID" -e "end timeout" >/dev/null 2>&1 || true
done

python3 - "${micro_times[@]}" -- "${term_times[@]}" <<'PY'
import statistics
import sys

args = sys.argv[1:]
split = args.index("--")
micro = [float(x) for x in args[:split] if x != "nan"]
term = [float(x) for x in args[split + 1:] if x != "nan"]

def summary(values):
    if not values:
        return "n/a"
    if len(values) == 1:
        return f"{values[0]:.3f} s"
    return f"{min(values):.3f}-{max(values):.3f} s (median {statistics.median(values):.3f})"

print("| Terminal | Runs | Time |")
print("| --- | ---: | ---: |")
print(f"| micro_terminal | {len(micro)} | {summary(micro)} |")
print(f"| Terminal.app | {len(term)} | {summary(term)} |")
print()
print("Both run `cat` on the same warm-cache file in an 80x24 window.")
print("Terminal.app variance reflects its own session and window-server state.")
PY
