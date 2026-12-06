# Changelog

All notable changes to micro_terminal are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[Semantic Versioning](https://semver.org/).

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
