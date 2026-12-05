# Contributing

Thanks for helping improve micro_terminal. This is a small macOS terminal; the feature
set is intentionally narrow.

## Before you start

- Read `README.md` and `docs/prd/micro-terminal.md`.
- For anything larger than a bug fix, open an issue first so the scope and design can be
  agreed before code is written.
- The non-goals are real: no tabs, split panes, inline images (sixel/kitty/iTerm2),
  font ligatures, plugins, scripting API, or an in-app auto-updater.

## Setup

Requirements: macOS 14+, Xcode 16+ (Swift 6), Xcode command-line tools.

```sh
git clone https://github.com/ryabinski-labs/micro_terminal.git
cd micro_terminal
swift build
swift test
```

Run the app:

```sh
swift build -c release
./scripts/build-app.sh
open build/micro_terminal.app
```

The acceptance suite drives the real app and needs a logged-in GUI session:

```sh
MICROTERM_ACCEPTANCE=1 swift test --filter AcceptanceTests
```

## Pull requests

1. Create a branch from `main` and keep the change focused.
2. Add or update tests. A behavior change without a test is not ready.
3. Run `swift test` and, for window/PTY changes, the relevant acceptance tests.
4. Update the TDD artifact (`tdd/micro-terminal.tdd.yaml`) when behavior or budgets
   change, then regenerate the Markdown companion.
5. Open a pull request against `main`. CI must be green and a maintainer must approve the
   merge. Do not push to `main` directly.

Commit messages should explain *why*, not just *what*. Sign off commits with the
Developer Certificate of Origin:

```sh
git commit -s
```

By contributing, you certify that you wrote the change or have the right to submit it
under the project's MIT license.

## Style

- Follow the existing Swift style and file layout.
- Keep `TermCore` free of AppKit.
- Prefer clear names and small functions over comments that restate the code.
- Do not add third-party runtime dependencies without prior agreement.
- Preserve the public API and the non-goals unless the change is explicitly approved.

## Reporting bugs

Use the issue template and include the macOS version, app version (About), steps to
reproduce, expected vs. actual behavior, and the debug readout from Option-Cmd-M when the
issue is memory- or rendering-related. Report security issues privately per
`SECURITY.md`.
