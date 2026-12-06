# vttest goldens

SC-004-i replays recorded vttest byte streams into an 80x24 `Terminal` and compares the
screen text with dumps captured from xterm. The committed files are:

- `menu1.in` and `menu1.golden` — cursor movements, including the DECALN E frame.
- `menu2.in` and `menu2.golden` — wrap-around mode, including DECAWM (`?7l`).

The test in `Tests/AcceptanceTests/AcceptanceTests.swift` reads every `*.golden`, replays
the matching `*.in`, and compares `Terminal.visibleText`.

## Capture

The capture uses xterm under Xvfb in a Debian container. Podman or Docker works.

```sh
podman run --name microterm-vttest -d \
  -v "$PWD/tests/vttest:/work" -w /work \
  debian:bookworm-slim sleep infinity

podman exec microterm-vttest bash -lc '
  apt-get update &&
  DEBIAN_FRONTEND=noninteractive apt-get install -y \
    xvfb xterm vttest xdotool x11-utils fonts-dejavu-core'
```

Start Xvfb and xterm with `print-immediate` bound to `Ctrl+F12`. The command runs vttest
under `script`, which records the byte stream in `menu1.in`.

```sh
podman exec microterm-vttest bash -lc '
  export DISPLAY=:99
  Xvfb :99 -screen 0 1024x768x24 >/tmp/xvfb.log 2>&1 &
  sleep 1
  xterm -geometry 80x24 -tn xterm-256color -hold \
    -xrm "XTerm*printFileImmediate: /work/menu1-screen" \
    -xrm "XTerm*printModeImmediate: 0" \
    -xrm "XTerm*printOptsImmediate: 0" \
    -xrm "XTerm*VT100.translations: #override Ctrl <KeyPress> F12: print-immediate()" \
    -e script -q -f -O /work/menu1.in -c vttest >/tmp/xterm.log 2>&1 &
  sleep 2
  wid=$(xdotool search --class xterm | head -1)
  xdotool windowfocus --sync "$wid"
  xdotool key --window "$wid" 1
  xdotool key --window "$wid" Return
  sleep 3
  xdotool key --window "$wid" ctrl+F12
  sleep 1
  pkill xterm
  pkill Xvfb'
```

Copy the screen dump back and strip trailing blanks. The golden is the 24 rows joined by
newlines, with no extra newline at the end:

```sh
podman cp "microterm-vttest:$(podman exec microterm-vttest bash -lc 'ls /work/menu1-screen* | head -1')" tests/vttest/menu1.screen
python3 - <<'PY'
from pathlib import Path
base = Path("tests/vttest")
lines = (base / "menu1.screen").read_text().splitlines()
(base / "menu1.golden").write_text("\n".join(line.rstrip() for line in lines))
PY
```

Repeat with menu `2` and the `menu2` prefix for the wrap-around screen.

The `script` header line is removed from `menu1.in` and `menu2.in`; the committed streams
start with the vttest escape sequence:

```sh
python3 - <<'PY'
from pathlib import Path
for name in ("menu1", "menu2"):
    path = Path("tests/vttest") / f"{name}.in"
    raw = path.read_bytes()
    if raw.startswith(b"Script started"):
        raw = raw.split(b"\n", 1)[1]
    path.write_bytes(raw)
PY
```

The goldens are text only. Attribute dumps are not captured yet.

Clean up the container:

```sh
podman rm -f microterm-vttest
```
