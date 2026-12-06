# Install micro_terminal

micro_terminal 1.0.4 runs on macOS 14 Sonoma or newer, on Apple silicon and Intel Macs.
The release is signed with a Developer ID, notarized by Apple, and stapled, so Gatekeeper
opens it without a bypass. It has no runtime dependencies.

## Choose an install

- Use Homebrew if you already use it and want updates through `brew upgrade`.
- Use the DMG if you do not use Homebrew, or you want a one-off install.
- Build from source if you want to change the code or run the tests.

The Homebrew cask lives in the `ryabinski-labs/tap` tap. The official `homebrew/cask`
submission is pending. Until it lands, the tap is the brew path.

## Requirements

- macOS 14 Sonoma or newer.
- An Apple silicon or Intel Mac. The release is universal, so no Rosetta install is needed.
- Less than 3 MB of disk space for the app.
- For a source build: Xcode 16 or newer with Swift 6, plus the command-line tools.

## Install with Homebrew

These steps assume Homebrew is installed. If it is not, install it from
https://brew.sh first.

Homebrew requires you to trust a third-party tap before it will load a cask from it. This
is a Homebrew policy, not a macOS Gatekeeper bypass. The app is still checked against its
Developer ID signature and notarization, and Homebrew checks the cask's SHA-256 before it
installs the app.

```sh
brew tap ryabinski-labs/tap
brew trust --cask ryabinski-labs/tap/micro-terminal
brew install --cask micro-terminal
```

The cask token is `micro-terminal`. The app is `micro_terminal.app`.

If Homebrew reports that `/Applications/micro_terminal.app` already exists, quit the app,
then run:

```sh
brew install --cask --force micro-terminal
```

`--force` replaces the copy in Applications. It does not touch your shell files or your
settings.

Confirm the install:

```sh
brew list --cask micro-terminal
/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" /Applications/micro_terminal.app/Contents/Info.plist
/usr/sbin/spctl -a -vv /Applications/micro_terminal.app
```

The version should be 1.0.4. `spctl` should report `accepted` and
`source=Notarized Developer ID`.

The cask installs the app, not a command in your `PATH`. Open it from Applications, or run
`open -a micro_terminal`.

### Update

```sh
brew update
brew upgrade --cask micro-terminal
```

micro_terminal has no auto-updater. Updates are manual, through Homebrew or a new DMG.

### Uninstall

```sh
brew uninstall --cask micro-terminal
```

The app keeps its settings in `~/.config/micro_terminal/config`. Remove that folder if you
want a clean reset. If no other cask uses the tap, remove it with
`brew untap ryabinski-labs/tap`.

## Install from the DMG

Download `micro_terminal.dmg` from the
[v1.0.4 release](https://github.com/ryabinski-labs/micro_terminal/releases/tag/v1.0.4).
The release also publishes `micro_terminal.dmg.sha256`.

1. Open the DMG.
2. Drag `micro_terminal.app` to Applications.
3. Eject the DMG.
4. Open `micro_terminal.app` from Applications.

If an older copy is in Applications, quit it and choose Replace when Finder asks. The
first launch may show the standard macOS confirmation for an app downloaded from the
internet. Click Open.

If macOS blocks the app, do not disable Gatekeeper. Check the download first:

```sh
shasum -a 256 ~/Downloads/micro_terminal.dmg
/usr/sbin/spctl -a -vv -t open --context context:primary-signature ~/Downloads/micro_terminal.dmg
```

The SHA-256 for 1.0.4 is:

```text
8ce4f3124ec58a03bd57916ccffb33dc8acb2ffa663c29669e72cc298113e2a5
```

`spctl` should report `accepted` and `source=Notarized Developer ID`. If the hash or the
signature check fails, download the DMG again. If it still fails, open an issue with the
command output.

### Update

Download the new DMG, quit the app, replace the copy in Applications, and open it again.
If you installed with Homebrew, use `brew upgrade` instead so Homebrew keeps track of the
app.

### Uninstall

Quit the app and drag `micro_terminal.app` from Applications to the Trash. Remove
`~/.config/micro_terminal/config` if you want to delete the settings.

## Build from source

Use this path if you want to change the code or run the tests. The release DMG is the
supported install for normal use.

```sh
git clone https://github.com/ryabinski-labs/micro_terminal.git
cd micro_terminal
swift build -c release
./scripts/build-app.sh
open build/micro_terminal.app
```

`scripts/build-app.sh` writes the app bundle and ad-hoc signs it for local use. That build
is not notarized. Gatekeeper treats a locally built app differently from the signed
release, which is expected.

Run the tests:

```sh
swift test
MICROTERM_ACCEPTANCE=1 swift test --filter AcceptanceTests --skip PerformanceTests
MICROTERM_ACCEPTANCE=1 swift test --filter PerformanceTests
./scripts/memtest.sh
./bench/terminal-footprint.sh
```

The acceptance tests open real windows, so run them in a logged-in GUI session. The
performance tests need an idle machine. The memory gate and the benchmark both use
`/usr/bin/footprint`.

## First run

Open the app. It starts one window with your login shell. There is no setup wizard.
macOS may ask for access to Desktop, Documents, or Downloads the first time a shell command
reads one of those folders. That prompt comes from macOS, not micro_terminal.

- Cmd-N opens another window.
- Cmd-F searches the scrollback.
- Cmd-comma opens Settings.
- Cmd-C and Cmd-V copy and paste. Paste is bracketed when the program enables it.
- Option-Cmd-M shows the debug panel with the footprint, scrollback size, glyph cache, and
  last trim reason.
- Drag a file or image onto the window to insert its shell-quoted path. A browser image is
  saved as a temporary PNG first.

Settings are written to `~/.config/micro_terminal/config`. The file is plain `key = value`
text. The Settings window is the safer way to change it. Invalid lines are ignored and
reported in the first window.

## Troubleshooting

Start with the error text. These are the install problems reported so far.

### Homebrew refuses to load the cask

The error says the tap is untrusted. Run the trust command from the install section:

```sh
brew trust --cask ryabinski-labs/tap/micro-terminal
```

### Homebrew finds an existing app

Quit micro_terminal, then run `brew install --cask --force micro-terminal`. The force flag
replaces the copy in Applications. If you prefer to keep the old copy, move it out of
Applications first.

### Homebrew cannot find the cask

Tap the repository, then update Homebrew:

```sh
brew tap ryabinski-labs/tap
brew update
```

### `micro_terminal` is not a command

The cask installs an app bundle, not a shell command. Open it from Applications, or run
`open -a micro_terminal`. There is no separate CLI in 1.0.4.

### macOS says the app cannot be verified

Do not disable Gatekeeper. Check the SHA-256 and run the `spctl` command from the DMG
section. If the release DMG fails either check, download it again and open an issue with
the output.

### The app opens with a different shell

micro_terminal uses `$SHELL` when it is set, and falls back to the shell in your user
record. To check the login shell:

```sh
dscl . -read /Users/$USER UserShell
```

Start the app from Finder if you want the login-shell default. A shell started by another
terminal can pass its own `$SHELL` to the app.

### A settings change did not apply

Open `~/.config/micro_terminal/config` and check the line. Invalid lines are ignored and
the app prints a warning in the first window. Quit the app, fix the line, and open it
again. Removing the file restores the defaults.

### macOS 13 or older

micro_terminal 1.0.4 requires macOS 14 or newer. The app will not run on older releases.

## Support

Report bugs and installation problems at
https://github.com/ryabinski-labs/micro_terminal/issues. Report security issues through
the private vulnerability reporting link in
[SECURITY.md](../SECURITY.md).

micro_terminal is released under the MIT license. The source is at
https://github.com/ryabinski-labs/micro_terminal.
