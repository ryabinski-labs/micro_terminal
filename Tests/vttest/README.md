# vttest goldens

SC-004-i replays recorded vttest byte streams into an 80x24 `Terminal` and compares the
screen text and attributes with golden dumps captured from xterm.

This directory is intentionally empty of goldens in the source release because capturing
them needs an X11 xterm:

1. Install XQuartz, `xterm`, and `vttest` (`brew install --cask xquartz`, then
   `brew install xterm vttest`; log out and back in after installing XQuartz).
2. Run `xterm -e vttest` at 80x24 with `TERM=xterm-256color`.
3. Record the byte stream for menu 1 (cursor movements) and menu 2 (screen features) by
   running the session under `script -q /dev/null` or an xterm logging wrapper.
4. Capture the resulting screen text and attributes from the same xterm and save them as
   `menu1.golden` / `menu2.golden`; save the stream as `menu1.in` / `menu2.in`.
5. Re-run `MICROTERM_ACCEPTANCE=1 swift test --filter TestSC_004_i`.

Until the goldens are committed, SC-004-i remains a known red release blocker.
