# Benchmarks

The release gate is the PRD's reference window: one 900×600-point window with 10,000
lines of scrollback, sampled with `/usr/bin/footprint` 5 seconds after output stops. The
budget is 44 MB for the first window (`SC-005-a`).

## Reproduce

```sh
./bench/terminal-footprint.sh
```

The script builds the release binary, opens the reference window in test mode, runs
`cat Tests/Fixtures/ls-laR-usr-10k.txt`, waits for the output to settle, trims the render
caches, and samples the process footprint. It prints a Markdown row and the app's own
scrollback counters.

## Result

Measured 2026-12-05 on:

| | |
| --- | --- |
| Mac | Mac17,9 (Apple silicon, 24 GB) |
| macOS | 27.2.1 (26B131) |
| Build | release, `micro_terminal 1.0.4 (5)` |

| Run | Footprint | Lines retained | Compressed scrollback |
| --- | ---: | ---: | ---: |
| 1 | 39 MB | 10,026 | 86,803 bytes |
| 2 | 40 MB | 10,026 | 86,803 bytes |
| 3 | 39 MB | 10,026 | 86,803 bytes |
| Median | 39 MB | 10,026 | 86,803 bytes |

Raw output from one run:

```text
| Date | Mac | macOS | Window | Lines | Footprint |
| --- | --- | --- | --- | ---: | ---: |
| 2026-12-05 | Mac17,9 | 27.2.1 (26B131) | {{0, 0}, {896, 596}} | 10026 | 39.00 MB |

App report footprint_bytes: 41403448
Scrollback storage: 86803 bytes
Scrollback hot: 0 bytes
```

The app's internal `MemoryProbe` reported 41.4 MB in that run. The PRD gate uses
`/usr/bin/footprint` (39 MB), so that is the number quoted in the README. The difference is
the measurement boundary: `footprint` de-duplicates shared pages and reports the process
footprint, while `MemoryProbe` reads `task_info`'s `phys_footprint`.

The 10,026 retained lines include the visible screen and the prompt; the fixture itself is
10,000 lines. The compressed scrollback is 86,803 bytes because hot rows are compressed
when output settles. The 44 MB budget is a release gate, not a promise for every macOS
version, font, or window server build.

## Throughput

`./bench/terminal-throughput.sh` runs the same warm-cache 100 MB `cat` in an 80×24 window
for micro_terminal and Terminal.app. Both include shell and terminal backpressure; the
file is not redirected to `/dev/null`. Terminal.app gets a new window for each run, and
only that window is closed.

Measured 2026-12-05 on the same Mac17,9:

micro_terminal: 3 runs, 1.9–2.6 s (median 1.9 s).

Terminal.app: 3 runs, 4.3–6.3 s (median 4.8 s).

Terminal.app throughput varies with its own session and window-server state; earlier runs
on the same machine measured 3.1–5.4 s. The slowest micro_terminal run in the scripted
comparison (2.6 s) was faster than every Terminal.app run in that comparison (4.3–6.3 s),
and the medians are about 2.5× apart. This is a same-machine comparison, not a
hardware-independent claim.

The 100 MB path keeps a hot scrollback ring while output is active and drops old rows
without compressing rows the 10k cap would immediately evict. `trim()` compresses the
retained history when output settles, which is why the idle memory result above still
holds.

## Terminal.app comparison

The PRD baseline is **257 MB physical footprint, 306 MB peak**, measured on 2026-12-05
with three windows on the same machine. That is a whole-process, whole-session number.

Terminal.app is a single process shared by all windows. A same-machine spot check on
2026-12-05 started with a 227 MB Terminal.app process that already had two windows. Adding
a 900×600 window that retained 10,005 lines raised the process footprint by about 17 MB
(227 MB → 230 MB); a second run measured a 5 MB delta. The delta is noisy because the
window server and shared caches are already warm.

Do not read the 257 MB baseline as a per-window cost, and do not compare a single
micro_terminal process directly with a long-running Terminal.app session that has other
windows. The honest comparison is:

- micro_terminal: **39–40 MB** for one 900×600 window with 10,000 lines.
- Terminal.app: **257 MB** for the maintainer's three-window session (306 MB peak).

`./bench/terminal-app-footprint.sh` repeats the spot check. It opens one new Terminal.app
window, samples the process delta, and closes only that window; existing windows are left
alone.

## Measurement notes

- Sample from an **external** process. Running `footprint -p <app-pid>` from inside the
  app's own shell perturbs the sample and can make the app look much larger.
- `screencapture` forces AppKit to allocate the full Retina surface. The screenshot
  harness (`./bench/capture-demo.sh`) samples the footprint **before** it starts capturing
  and prints that value.
- Color-heavy full-screen output can temporarily add window-server surfaces. The reference
  workload is the plain-text `ls -laR /usr` fixture; sample again after the screen has been
  idle if you are comparing a color-heavy session.
- Run on an idle machine. Other GPU or window-server activity changes the graphics
  categories that dominate the footprint.
- `MemoryProbe` and `/usr/bin/footprint` use different accounting boundaries; quote only
  one of them in a given comparison.
