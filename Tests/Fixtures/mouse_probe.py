import os
import sys
import termios
import tty

# Enables xterm mouse reporting (?1000 + SGR ?1006), waits for one click, and writes
# the raw event to MOUSE_PROBE_OUT. Used by SC-024-g: the click must arrive at the
# cell under the pointer (the view's content inset must not shift the row).
fd = sys.stdin.fileno()
old = termios.tcgetattr(fd)
tty.setraw(fd)
out = sys.stdout.buffer
out.write(b"\x1b[?1000h\x1b[?1006h")
out.write(b"mouse probe ready\r\n")
out.flush()

data = b""
while len(data) < 128:
    chunk = os.read(fd, 1)
    if not chunk:
        break
    data += chunk
    if chunk in (b"M", b"m"):
        break

out.write(b"\x1b[?1000l\x1b[?1006l")
out.flush()
termios.tcsetattr(fd, termios.TCSADRAIN, old)
with open(os.environ["MOUSE_PROBE_OUT"], "wb") as handle:
    handle.write(data)
