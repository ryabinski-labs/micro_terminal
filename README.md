# micro_terminal

[![PR Validation](https://github.com/ryabinski-labs/micro_terminal/actions/workflows/pr-validation.yml/badge.svg)](https://github.com/ryabinski-labs/micro_terminal/actions/workflows/pr-validation.yml)
[![OpenSSF Scorecard](https://api.scorecard.dev/projects/github.com/ryabinski-labs/micro_terminal/badge)](https://scorecard.dev/viewer/?uri=github.com/ryabinski-labs/micro_terminal)

A memory-lean macOS terminal built with Swift and AppKit. It behaves like a small
Terminal.app: login shell, 256-color and 24-bit color, alternate screen, bracketed paste,
multiple windows, find, settings, and copy/paste. It treats memory as its primary design
constraint.

The problem is a terminal that is always open holding hundreds of megabytes of inactive
scrollback and graphics. The outcome is a small native terminal that behaves like
Terminal.app for everyday work while compressing history and releasing memory when windows
are idle or hidden.

![micro_terminal benchmark: 41 MB with 10,000 lines of scrollback](docs/screenshot.png)

## Who it's for

micro_terminal is for macOS developers and power users on 8–24 GB Macs who keep a
terminal open all day next to memory-heavy apps.

The goal is a small, native terminal that is comfortable for everyday shell work without
becoming one of the largest apps on the machine. It should look and behave like
Terminal.app for prompts, colors, vim/htop/less/tmux, copy/paste, and multiple windows,
while compressing history and giving memory back when windows are idle or hidden.

## When to use it

- You want a native macOS terminal with a deliberately small feature set.
- You care about physical memory, scrollback cost, and idle CPU.
- You want multiple windows, find-in-scrollback, settings, and copy/paste without tabs or
  inline images.

## When not to use it

- You need tabs, split panes, inline images, font ligatures, plugins, a scripting API, or
  an in-app auto-updater. These are explicit non-goals.
- You need Linux or Windows support, or a disk-backed unlimited scrollback.

## Quick start

```sh
brew tap ryabinski-labs/tap
brew trust --cask ryabinski-labs/tap/micro-terminal
brew install --cask micro-terminal
```

That installs the signed 1.0.8 release. The [install guide](docs/installation.md) covers
the DMG, updates, uninstalls, and troubleshooting.

## Install

The signed, notarized release is [v1.0.8](https://github.com/ryabinski-labs/micro_terminal/releases/tag/v1.0.8).
Detailed steps for Homebrew, the DMG, updates, uninstalls, and troubleshooting are in
[docs/installation.md](docs/installation.md).

### Homebrew

```sh
brew tap ryabinski-labs/tap
brew trust --cask ryabinski-labs/tap/micro-terminal
brew install --cask micro-terminal
```

Homebrew requires trusting a third-party tap before it loads the cask. If a manually
installed copy is already in `/Applications`, quit the app and use
`brew install --cask --force micro-terminal`, or remove the old copy first. The official
`homebrew/cask` submission is pending; the tap is the current brew path.

The cask installs the app, not a command in your `PATH`. Open it from Applications or with
`open -a micro_terminal`.

### DMG

Download [micro_terminal.dmg](https://github.com/ryabinski-labs/micro_terminal/releases/download/v1.0.8/micro_terminal.dmg),
open it, and drag `micro_terminal.app` to Applications. The release page also publishes the
SHA-256 checksum.

## At a glance

| | |
| --- | --- |
| Platform | macOS 14 Sonoma or newer |
| Built with | Swift 6, AppKit, CoreText, Dispatch, Apple Compression |
| Runtime dependencies | none |
| Memory | 39–40 MB measured for one active 900×600 window with 10,000 lines (44 MB budget) |
| Throughput | 100 MB `cat` in ~2 s measured (5 s guardrail) |
| License | MIT |

## Why

A terminal is open all day, and macOS terminals are often among the largest apps on the
machine. `micro_terminal` keeps the feature set small and manages memory explicitly:
10,000 lines of compressed scrollback, hot rows compressed as output settles, hidden
windows trimmed, and glyph/color caches dropped when they are not needed.

## Benchmarks

One 900×600 window, 10,000 lines from the `ls -laR /usr` fixture, sampled 5 seconds after
output stops with `/usr/bin/footprint` on a Mac17,9 (macOS 27.2.1, arm64):

| Run | Footprint | Lines retained | Compressed scrollback |
| --- | ---: | ---: | ---: |
| 1 | 39 MB | 10,026 | 86,803 bytes |
| 2 | 40 MB | 10,026 | 86,803 bytes |
| 3 | 39 MB | 10,026 | 86,803 bytes |
| Median | 39 MB | 10,026 | 86,803 bytes |

![benchmark demo](docs/demo.gif)

Reproduce it with `./bench/terminal-footprint.sh`. The method, the raw output, the
Terminal.app shared-process caveat, and the measurement notes are in
[docs/benchmarks.md](docs/benchmarks.md). The 44 MB budget is the release gate; the
measured figure is for the reference workload, not a promise for every macOS version or
font.

`./bench/terminal-throughput.sh` runs the same warm-cache 100 MB `cat` in an 80×24 window
for both terminals. On 2026-12-05, micro_terminal took 1.9–2.6 s (median 1.9 s) and
Terminal.app took 4.3–6.3 s (median 4.8 s). Terminal.app varies with its own session state;
the script opens a new window for each run and closes only that window.

## Status

v1.0.8 is released as source and as a signed, notarized, stapled universal DMG.

Known limitations are tracked in the PRD and TDD artifact:

- `SC-006-e`: macOS keeps about 16 MB of a minimized window's backing surface; the
  hidden-window budget is 30 MB (DL-014).
- The Homebrew tap is live; the official `homebrew/cask` submission is pending. The cask
  template with the v1.0.8 checksum is in `packaging/homebrew/`.
- The benchmark uses plain-text scrollback; color-heavy screens can transiently add
  window-server surface memory. See [docs/benchmarks.md](docs/benchmarks.md).

## Build and run

Use this path if you want to build the app or work on the code. The release install is
covered in [Install](#install).

Requirements: macOS 14+, Xcode 16+ (Swift 6), and the Xcode command-line tools.

```sh
git clone https://github.com/ryabinski-labs/micro_terminal.git
cd micro_terminal
swift build -c release
./scripts/build-app.sh
open build/micro_terminal.app
```

`build/micro_terminal.app` is the runnable bundle. `scripts/build-app.sh` builds the
release binary, writes the app bundle and icon, and ad-hoc signs it for local use.

## Tests

```sh
swift test --no-parallel                               # unit + integration
MICROTERM_ACCEPTANCE=1 swift test --filter AcceptanceTests --skip PerformanceTests
MICROTERM_ACCEPTANCE=1 swift test --filter PerformanceTests   # idle machine
MICROTERM_ACCEPTANCE=1 MICROTERM_PERF_REPORT_ONLY=1 swift test --filter PerformanceTests   # report, never fail (CI)
./scripts/memtest.sh                                          # CI memory gate
```

The acceptance suite launches the real app and opens windows; it needs a logged-in macOS
GUI session. The memory gate measures the process footprint with `/usr/bin/footprint`.

## Usage

- Cmd-N opens a window in the working directory reported by OSC 7, else home.
- Cmd-F searches all scrollback; Return jumps to the next match.
- Cmd-C and Cmd-V copy and paste; paste is bracketed when the program enables it.
- Drag a file or image onto the window to insert its shell-escaped path. Files from
  Finder keep their path; image data dragged from a browser is saved to a temporary PNG
  first.
- Drag selects text; double-click selects the word; triple-click selects the line. With a
  program that enables xterm mouse reporting, hold Option while dragging to select text,
  and Cmd-A selects the whole buffer.
- Option-Cmd-M shows the debug readout: footprint, scrollback bytes, glyph cache, and
  last trim reason.
- Cmd-comma opens Settings. When `focus_follows_mouse = on` (or **Focus follows mouse** is checked in Settings), hovering a terminal window focuses it so you can type immediately.
- Scrolling back into history then starting or resuming a full-screen or mouse-reporting program returns the view to the live screen; wheel scrolling always works back down to the bottom.

## Memory

The reference window is 900×600 points with 10,000 lines of scrollback. The budgets are
44 MB for the first window, 20 MB for each extra window, and 30 MB incremental for a
hidden window. The 2026-12-05 runs measured 39–40 MB (median 39 MB) with 10,026 retained
lines and 86,803 bytes of compressed scrollback; `./bench/terminal-footprint.sh`
reproduces the sample and [docs/benchmarks.md](docs/benchmarks.md) documents the method.
Trimming runs when a window is hidden for 10 s, when the app is inactive for 60 s, when a
visible window has been idle for 120 s, and on memory-pressure events. Scrollback stays in
RAM in 64 KB blocks allocated with `mmap` and released with `madvise`; it is never written
to disk.

## Architecture

| Target | Role |
| --- | --- |
| `TermCore` | PTY session, xterm parser/grid, compressed scrollback, trim policy, config |
| `TermUI` | CoreText renderer, settings window |
| `MicroTerminal` | AppKit app, windows, menus, clipboard, find, trimming wiring |
| `TermCoreTests` / `AcceptanceTests` | Unit/integration and real-app acceptance tests |

No third-party runtime dependencies. The TDD artifact in `tdd/` maps every requirement
to a falsifiable scenario and its test.

## Contributing

Read [CONTRIBUTING.md](CONTRIBUTING.md). Small, focused pull requests are welcome. Use
`git commit -s` to certify the Developer Certificate of Origin. The project is a macOS
desktop app; keep changes within the existing feature set (no tabs, split panes, inline
images, plugins, or scripting API).

## Security and support

Report vulnerabilities privately as described in [SECURITY.md](SECURITY.md). Support
boundaries are in [SUPPORT.md](SUPPORT.md).

## License

MIT. See [LICENSE](LICENSE).
