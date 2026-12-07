import os
import select
import sys
import termios
import tty

# Enters the alternate screen WITHOUT mouse reporting (like less or man), records every
# byte the terminal sends until 3 s pass with no input, and writes them to
# SCROLL_PROBE_OUT. Used by SC-029-g: scrolling must arrive as Up/Down arrow keys.
fd = sys.stdin.fileno()
old = termios.tcgetattr(fd)
tty.setraw(fd)
out = sys.stdout.buffer
out.write(b"\x1b[?1049h")
out.write(b"scroll probe ready\r\n")
out.flush()

data = b""
while len(data) < 4096:
    ready, _, _ = select.select([fd], [], [], 3.0)
    if not ready:
        break
    data += os.read(fd, 256)

out.write(b"\x1b[?1049l")
out.flush()
termios.tcsetattr(fd, termios.TCSADRAIN, old)
with open(os.environ["SCROLL_PROBE_OUT"], "wb") as handle:
    handle.write(data)
