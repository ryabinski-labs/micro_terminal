# Press kit

Facts, links, and images for writing about micro_terminal 1.0.4.

## What it is

micro_terminal is an MIT-licensed, native macOS terminal written in Swift and AppKit. It
is for people on 8–24 GB Macs who keep a terminal open all day and want Terminal.app
behavior without Terminal.app's footprint.

- Version: 1.0.4, released 2026-12-06
- Platform: macOS 14 Sonoma or newer; universal (Apple silicon and Intel)
- Distribution: signed, notarized, stapled DMG and a Homebrew tap
- License: MIT
- Runtime dependencies: none

## The story

The terminal is one of the apps that is always open. On 2026-12-05, Terminal.app held a
257 MB physical footprint (306 MB peak) in a three-window session on a 24 GB Mac.
micro_terminal was built around a different constraint: keep 10,000 lines of scrollback in
compressed `mmap` blocks, return free pages when output settles, and trim when a window is
idle, hidden, or the app is inactive.

In the reference workload (one 900×600 window, 10,000 lines from `ls -laR /usr`, sampled
five seconds after output stops), micro_terminal measured 39–40 MB (median 39 MB) with
10,026 retained lines and 86,803 bytes of compressed scrollback.

The project is deliberately small: no tabs, split panes, inline images, ligatures, plugins,
scripting API, or auto-updater. It is not a GPU terminal and does not claim to be faster
than Ghostty or Alacritty. It is a native AppKit terminal for people who want Terminal.app
behavior with a much smaller memory profile.

## What is different

- Compressed scrollback stays in RAM. 10,000 lines occupy about 87 KB of compressed
  storage after hot rows are sealed; history is never written to disk.
- Memory trimming runs when a window is idle, hidden, or inactive, and on memory-pressure
  events. It releases caches and free pages.
- The app uses native AppKit and CoreText. There is no Electron, no GPU stack, and no
  runtime dependency.
- A 100 MB `cat` measured 1.9–2.6 s (median 1.9 s) in an 80×24 window, versus 4.3–6.3 s
  for Terminal.app on the same Mac in the scripted comparison.
- The feature set is small: login shell, 256-color and 24-bit color, alternate screen,
  bracketed paste, mouse reporting, multiple windows, find, settings, copy/paste, and
  Finder/file drag-and-drop.

## Links

- Repository: https://github.com/ryabinski-labs/micro_terminal
- Release: https://github.com/ryabinski-labs/micro_terminal/releases/tag/v1.0.4
- Homebrew tap: https://github.com/ryabinski-labs/homebrew-tap
- Benchmark method and raw output: https://github.com/ryabinski-labs/micro_terminal/blob/main/docs/benchmarks.md
- Issues: https://github.com/ryabinski-labs/micro_terminal/issues

## Assets

- [Screenshot](screenshot.png)
- [Demo GIF](demo.gif)
- [Benchmark script](../bench/terminal-footprint.sh)
- [App icon](../Resources/AppIcon.icns)

## Install

```sh
brew tap ryabinski-labs/tap
brew trust --cask ryabinski-labs/tap/micro-terminal
brew install --cask micro-terminal
```

Or download the DMG from the release page and drag `micro_terminal.app` to Applications.

Full instructions for Homebrew trust, DMG verification, updates, uninstalls, and
troubleshooting: [Install micro_terminal](installation.md).

## What it is not

- Not a GPU terminal; Ghostty, Alacritty, and kitty are faster at raw rendering.
- Not a tabbed or split-pane terminal.
- Not a replacement for iTerm2's inline images, ligatures, plugins, or scripting.
- Not a Linux or Windows application.
- Not an auto-updating app.

## Known limitations

- macOS keeps a minimized window's backing surface, so the 10 MB incremental hidden-window
  target is not met yet.
- Recorded vttest golden comparisons from xterm are not captured yet.
- Color-heavy full-screen output can transiently add window-server surface memory; the
  reference benchmark uses plain-text scrollback.
- The official `homebrew/cask` submission is pending. The tap is live now.

## Contact

Yoni Ryabinski, maintainer: cigan1@gmail.com

For bug reports and feature requests, use GitHub Issues. For security reports, use the
private vulnerability reporting link in [`SECURITY.md`](../SECURITY.md).
