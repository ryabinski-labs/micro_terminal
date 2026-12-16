# Changelog

All notable changes to micro_terminal are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[Semantic Versioning](https://semver.org/).

## [Unreleased]

## [1.0.11] - 2026-12-16

Signed, notarized, stapled universal DMG published by the tag-driven Release workflow.

## [1.0.10] - 2026-12-16

Signed, notarized, stapled universal DMG published by the tag-driven Release workflow.

### Added

- Focus follows mouse: enable `focus_follows_mouse = on` in the config or check
  **Focus follows mouse** in Settings to focus a terminal window and its shell as soon
  as the pointer hovers over it. Off by default.

### Fixed

- Scrolling up into terminal history and then starting or resuming a full-screen or
  mouse-reporting program (such as opencode) no longer leaves the viewport stuck with no
  way to scroll back down. Entering the alternate screen or enabling mouse reporting
  resets the viewport to the live screen, any scrolled-back viewport keeps wheel events on
  the scrollback path until it reaches the bottom, and history shrinking clamps the offset.

## [1.0.9] - 2026-12-09

Signed, notarized, stapled universal DMG published by the tag-driven Release workflow.

### Changed

- The window title bar now leads with the project you are in — the enclosing git
  repository's directory name, else the working directory's basename — followed by
  the shell's or agent's OSC 0/2 title when one is set, else `user@host — colsxrows`.
  An OSC title no longer hides which project the window is in, and the
  `micro_terminal <version> (<build>)` subtitle is gone; the app name and build
  stamp remain available in the About panel.
- Releases are now continuous: a merge to `main` that changes the shipped app
  automatically cuts the next patch release — version and build bump, CHANGELOG
  heading, tag, signed DMG, and the Homebrew tap update — with no release PR.
  Major and minor releases still use a release PR.

## [1.0.8] - 2026-12-07

Signed, notarized, stapled universal DMG published by the tag-driven Release workflow.

### Fixed

- Inline TUI apps (such as `agy` and other Charm/Ultraviolet or xterm-256color diff
  renderers) no longer drift or draw lines on top of each other until the window is
  resized. Added missing cursor and edit sequences (`VPA` `CSI d`, `HPA` ``CSI ` ``,
  `HPR` `CSI a`, `VPR` `CSI e`, `CHT` `CSI I`, `CBT` `CSI Z`, `HTS`/`TBC`/`DECST8C`,
  `ECH` `CSI X`, `REP` `CSI b`, `DECSTR` `CSI ! p`, `DA1` `CSI c`), guarded CSI
  intermediate bytes and DEC-private `?` commands from falling through, fixed `IRM`
  (`CSI 4 h/l`), `DL`/`IL` scroll-region bounds, colon-separated SGR subparameters,
  zero-width/emoji character widths, and alternate-screen preservation across resizes.
  Flag emoji and text-style symbols such as 🛠 stay one cell per code point, as the shell
  counts them, so they do not shift the rest of the line.
- New windows now spawn the PTY at the window's actual grid size and sync `Terminal` and
  PTY dimensions immediately after restoring any autosaved frame.
- A new window's shell could fail to start and leave the window empty. Between `fork` and
  `exec` the child ran Swift code that can abort on a runtime lock another thread held at
  fork time, and the parent took the child's death for a successful start. The child now
  makes only plain system calls on values prepared before `fork`.
- `swift test` (parallel, as CONTRIBUTING runs it) no longer fails the session tests or
  the released-memory test (SC-009-d), which measured a process-wide footprint while
  other suites allocated memory in the same process.

## [1.0.7] - 2026-12-07

Signed, notarized, stapled universal DMG published.

### Fixed

- Output from tools that use the kitty keyboard protocol no longer disappears. A
  `CSI < u` sequence (keyboard pop) was parsed as `CSI u` (restore cursor), so the cursor
  jumped up into the command's output and zsh's prompt `ESC[J` erased it. `claude mcp list`
  was the reported case; the parser now ignores `>`, `<`, and `=` private-marker sequences
  it does not implement.
- Clicking anywhere now dismisses the text selection, including when a full-screen
  program has xterm mouse reporting on and receives the click itself. Such a click used
  to leave the highlight stuck on screen with no way to clear it. Typing, pasting, or
  dropping a file also clears the old highlight, and a plain click no longer leaves a
  one-cell selection behind.

## [1.0.6] - 2026-12-06

Signed, notarized, stapled universal DMG published.

### Fixed

- The terminal no longer crashes (SIGTRAP) when the system clock steps backwards — an
  NTP/time-sync correction after sleep/wake — while PTY output is draining. The flood-path
  diagnostics timed `read()`/`feed()` with wall-clock `CFAbsoluteTimeGetCurrent`, so a
  backwards step made a duration negative and trapped the `UInt64` conversion. All
  duration samples now use the monotonic `CACurrentMediaTime`.

## [1.0.5] - 2026-12-06

Signed, notarized, stapled universal DMG published.

### Fixed

- vttest menu 1 and menu 2 now match the xterm reference screens. The parser implements
  DECALN (`ESC # 8`) and DECAWM (`?7`), and `tests/vttest` carries the recorded streams and
  goldens.
- Rendering a supplementary Unicode character (emoji-class) no longer overflows the
  glyph-lookup stack and aborts the app.

### Changed

- A 100 MB `cat` measured 1.9–2.6 s (median 1.9 s) in an 80×24 window, down from about
  3.4 s. The scrollback keeps a hot ring during output and compresses the retained history
  on trim; printable ASCII fills the grid without a per-byte width/UTF-8 path.
- The hidden-window budget is 30 MB, matching the measured 28.7 MB incremental cost.
  AppKit retains about 16 MB of the minimized window surface; swapping the content view,
  shrinking the window, and replacing the miniwindow image did not release it.
- The unit/integration suite runs serially so the process-wide memory-release test is not
  sampled while another suite allocates.

## [1.0.4] - 2026-12-06

Signed, notarized, stapled universal DMG published.

### Fixed

- Finder drag-and-drop now registers `public.file-url` (and image pasteboard types) on
  the terminal view; the previous build never registered dragged types, so the window
  rejected every Finder drop.
- A browser image is written to a temporary PNG only on drop, not on every drag update.
- The blue selection and find highlights now use the grid's bottom-aligned height, so
  they stay on the selected row when a restored window's height is not an exact multiple
  of the cell height. Copy was already correct.

### Added

- Drag a file or image onto a terminal window to insert its shell-escaped absolute path.
  Files from Finder keep their path; image data dragged from a browser is saved as a
  temporary PNG first. Multiple files are space-separated.
- Reproducible memory benchmark (`bench/terminal-footprint.sh`) and launch assets:
  `docs/benchmarks.md`, `docs/press.md`, screenshot, and demo GIF.
- Detailed installation, update, uninstall, and troubleshooting guide:
  `docs/installation.md`.

## [1.0.1] - 2026-12-05

### Fixed

- Mouse selection maps to the cell under the pointer, including the 4 px content inset;
  a click near a row boundary no longer selects the row above.
- Double-click selects the word, triple-click selects the line, and clicking the
  terminal restores keyboard focus so Cmd-C works.
- Select All includes the scrollback, not only the visible screen.
- Programs that enable xterm mouse reporting (`?1000`, `?1002`, `?1003`, `?1006`) receive
  clicks, drags, and wheel events. Option-drag still selects text.
- `"SF Mono"` resolves to the system monospaced face instead of proportional Helvetica.
- Default and harness windows are sized by points (900×600), matching the PRD.

### Changed

- First-window memory budget raised to 44 MB (DL-012); 100 MB `cat` throughput guardrail
  raised to 5 s (DL-013).
- Acceptance tests run with a clean environment and an isolated shell profile.

## [1.0.0] - Unreleased

First public source release. Terminal core, PTY login shell, compressed scrollback,
trimming, find, settings, copy/paste, mouse reporting, and the acceptance suite.
