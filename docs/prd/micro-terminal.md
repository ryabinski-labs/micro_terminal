---
spec: spec-clarifier/v1
feature: micro-terminal
title: micro_terminal: memory-lean macOS terminal
status: complete
prompt: inline
prompt_sha256: 708dd002c945d6aea3e544f45eccdba809aabfcb0c46d9f3f5a077b5e5b2b336
created: 2026-12-05
---

# PRD: micro_terminal: memory-lean macOS terminal

## 0. Source prompt

> I want to build a mac terminal similar [Image #1] to this but one that consumes a lot less memory and manages it agressively to free it up all the time, I often run out of memory on my mac I want to avoid this use I need the terminal to be minimalistic in features very similar looking to xterm or mac term most important thing memory efficiant /performance-engineer it will be open source project /open-source-release /spec-clarifier

## 1. Problem

The user often runs out of memory on their Mac, and the terminal is one of the apps that is always open. On 2026-12-05, measured with `footprint`, Terminal.app (pid 1788) held a 257 MB physical footprint (peak 306 MB): about 170 MB of graphics surfaces and GPU buffers and about 62 MB of malloc heap. Existing terminals keep that memory while their windows sit idle, hidden, or minimized, and they do not give it back when macOS signals memory pressure. The user wants a terminal that looks like Terminal.app or xterm, has a minimal feature set, and treats memory as its primary design constraint, released as an open-source project.

## 2. Target user

- **Primary:** macOS developers and power users on 8 to 24 GB Macs who keep a terminal open all day next to memory-heavy apps (browsers, IDEs, containers).
- **Secondary:** open-source contributors who want a small, readable Swift terminal codebase.
- **Explicitly not for:** users who want tabs, split panes, inline images, ligatures, AI assistants, plugins, or an SSH or session manager; Linux and Windows users.
- **Job-to-be-done:** When my Mac is short on memory, I want my terminal to use as little as possible and hand memory back by itself, so I can keep working in a shell without closing other apps.

## 3. Outcome and success metric

- **Outcome this moves:** physical memory held by the user's terminal during a normal working session.
- **Primary KPI:** total physical footprint of the terminal process (macOS `footprint <pid>`, "Footprint" line) in the reference session: 3 windows at 900x600 points, each with 10,000 lines of scrollback filled from `ls -laR /usr`, 1 window minimized for 30 seconds. Measured by `scripts/memtest.sh` in CI and on the maintainer's Mac.
- **Baseline:** Terminal.app 257 MB footprint, peak 306 MB, measured 2026-12-05 on macOS 27.2, arm64, 24 GB (single real session, see §1).
- **Target:** at most 104 MB for the reference session (44 MB first window, plus 20 MB second window, plus 30 MB minimized window, plus 10 MB headroom) at the v1.0 release; about 2.5 times lower than the Terminal.app baseline (DL-014).
- **Guardrail metrics:** keypress-to-glyph latency p95 at most 16 ms; output throughput for `cat` of a 100 MB text file at most 5 seconds; idle CPU at 0.0 percent over 60 seconds with no output; zero crashes in the CI soak test.

## 4. Goals and non-goals

**Goals**
1. A native macOS terminal whose single active window with 10,000 lines of scrollback stays at or below 44 MB physical footprint (DL-005, revised by DL-012).
2. Memory is released automatically when windows are hidden, minimized, idle, or when macOS reports memory pressure, and the release is visible in `footprint` within 15 seconds.
3. Looks and behaves like Terminal.app or xterm for everyday shell use: login shell, 256 colors and 24-bit color, full-screen apps such as vim, htop, less, and tmux.
4. Ships as an MIT-licensed open-source project with a notarized DMG and a Homebrew cask (DL-009, DL-010).

**Non-goals** (DL-003)
1. Tabs: excluded so each window is an independent, separately trimmable unit; Cmd-N windows only.
2. Split panes, inline images (sixel, kitty, iTerm2 protocols), font ligatures: each adds rendering memory and code.
3. AI features, plugins, scripting API, profiles beyond one config: outside the minimal feature set the prompt asks for.
4. Disk-backed or unlimited scrollback: terminal output may contain secrets and stays in RAM only (DL-006).
5. Linux and Windows ports: macOS only (DL-002).
6. In-app auto-updater: updates come from Homebrew or GitHub Releases (A-010).

## 5. User stories and acceptance criteria

- **[P0]** S1. As a developer, I want to open micro_terminal and get my login shell, so that I can work like in Terminal.app.
  - [ ] Given a user whose login shell is /bin/zsh, when they launch the app, then a 900x600 point window opens running `-zsh` as a login shell in their home directory and the prompt is drawn within 500 ms of launch on an M1 or newer Mac.
  - [ ] Given the shell exits with status 0, when the process ends, then the window closes; given it exits non-zero, then the window stays open and shows `[Process exited with status N]`.
  - [ ] Error: given the login shell path cannot be executed, when a window opens, then it falls back to /bin/zsh and prints `micro_terminal: could not start <shell path>: <errno text>; using /bin/zsh` as the first line.
- **[P0]** S2. As a developer, I want colors and full-screen programs to render correctly, so that my oh-my-zsh prompt, `ls` colors, vim, htop, less, and tmux look the same as in Terminal.app.
  - [ ] Given TERM=xterm-256color is set in the child environment, when `vttest` menu 1 (cursor movements) and menu 2 (screen features) run, then every screen matches the xterm reference screenshots stored in `tests/vttest/`.
  - [ ] Given a script prints all 256 palette colors and a 24-bit gradient, when it runs, then pixel samples of the rendered cells match the expected RGB values within a delta of 2 per channel.
  - [ ] Given vim is open in the alternate screen, when the user quits vim, then the primary screen and its scrollback are restored unchanged.
- **[P0]** S3. As a user short on memory, I want one active window to stay within its budget, so that the terminal never becomes a top memory consumer.
  - [ ] Given one 900x600 window has received 10,000 lines of 120-column output, when `footprint` is sampled 5 seconds after output stops, then the footprint is at most 44 MB.
  - [ ] Given a second window is opened with the same workload, when sampled, then total footprint has grown by at most 20 MB.
- **[P0]** S4. As a user, I want hidden and minimized windows to give memory back, so that windows I am not looking at cost almost nothing.
  - [ ] Given a window with 10,000 lines of scrollback, when it is minimized or fully occluded for 10 seconds, then within 5 more seconds its incremental footprint is at most 30 MB, and when it is shown again its content is redrawn within 100 ms with no lost lines.
- **[P0]** S5. As a user, I want the terminal to react when macOS runs low on memory, so that it frees RAM before the system swaps.
  - [ ] Given the app is running, when `sudo memory_pressure -S -l warn` raises a warning-level event, then within 1 second every window runs a full trim (A-002) and a `trim reason=pressure-warn freed_kb=N` entry appears in the unified log under subsystem `dev.microterminal`.
  - [ ] Given a critical-level event, when it is delivered, then each window discards compressed history older than its newest 1,000 lines and inserts the marker line `— N lines of history released to free memory —` at the top of its history; the visible screen is unchanged (DL-007).
- **[P0]** S6. As a user, I want 10,000 lines of scrollback that cost little memory, so that I can scroll back without paying full price.
  - [ ] Given 10,000 lines of `ls -laR /usr` output, when the user scrolls to the top with the trackpad, then every line is shown in the original order with original colors, and the scrollback storage reported by the debug readout (Option-Cmd-M) is at most 3 MB.
  - [ ] Given the scrollback limit is reached, when new lines arrive, then the oldest lines are discarded in 64 KB block units and footprint does not grow.
- **[P0]** S7. As a user, I want to select, copy, and paste text, so that I can move commands in and out of the terminal.
  - [ ] Given text on screen or in scrollback, when the user drags to select and presses Cmd-C, then the plain text (trailing spaces trimmed, soft-wrapped lines joined) is on the pasteboard.
  - [ ] Given a program enabled bracketed paste mode, when the user presses Cmd-V, then the pasted text is sent wrapped in ESC[200~ and ESC[201~.
  - [ ] Given a file or image is dragged onto a window, when it is dropped, then its shell-escaped absolute path is inserted at the prompt; multiple files are space-separated with a trailing space. Image data dragged from a browser is saved as a temporary PNG and its path inserted. No image data is sent inline (non-goal).
- **[P0]** S8. As a new user, I want to install a signed app, so that macOS lets me open it without warnings.
  - [ ] Given a tagged release, when CI finishes, then GitHub Releases has a universal (arm64 and x86_64) `.dmg` that passes `spctl -a -vv` and `xcrun stapler validate`, and `brew install --cask micro-terminal` installs it.
- **[P0]** S9. As a user, I want more than one terminal, so that I can run several shells at once.
  - [ ] Given a window is open, when the user presses Cmd-N, then a new window opens in the working directory of the frontmost window (reported by the shell through OSC 7, else the home directory).
- **[P0]** S10. As a user, I want to search scrollback, so that I can find earlier output.
  - [ ] Given 10,000 lines of history, when the user presses Cmd-F and types a string, then matches are highlighted and Return jumps to the next match; the search decompresses one 64 KB block at a time and peak footprint during the search grows by at most 2 MB.
  - [ ] Error: given no match exists, when the user presses Return, then the search field shows `No matches` and the view does not move.
- **[P0]** S11. As a user, I want a settings window, so that I can change font, font size, color theme, scrollback length, blur, and Option-as-Meta without editing a file.
  - [ ] Given the settings window is closed, when footprint is sampled, then no settings view objects remain in memory (Instruments Allocations shows zero live `SettingsWindowController` instances).
  - [ ] Given the user changes the font size, when they close the settings window, then all open windows redraw at the new size and `~/.config/micro_terminal/config` contains the new value.
  - [ ] Error: given the config file contains an invalid line, when the app starts, then defaults are used for that key and the first window shows `micro_terminal: ignored invalid config line N: <text>`.
- **[P1]** S12. As a user who likes the look in my screenshot, I want an optional translucent blurred background, so that I can see the desktop behind the window.
  - [ ] Given `blur = on` in settings, when a window is shown, then the window background is translucent with a behind-window blur at the configured opacity (default 0.85), and the window still meets the 44 MB budget in S3.
- **[P2]** S13. As a contributor, I want a memory regression gate in CI, so that no pull request can raise memory use unnoticed.
  - [ ] Given a pull request, when CI runs `scripts/memtest.sh`, then the job fails if any budget in §13 is exceeded and posts the measured numbers in the job summary.

Priorities: **P0** release fails without it · **P1** ship-blocking unless waived · **P2** follow-up.

## 6. Experience notes

- **Surface:** one native macOS app bundle, `micro_terminal.app`. Each window is one terminal session. The only other screen is the Settings window (Cmd-comma), created on open and destroyed on close.
- **Look:** opaque dark background by default (DL-004), SF Mono 13 pt (system monospaced font), a palette close to the user's screenshot: near-black background, light gray foreground, standard ANSI colors (A-003). Title bar leads with the project — the enclosing git repository's directory name, else the working directory's basename — followed by the program's OSC 0/2 title when set, else `<user>@<host> — <window size>`; the app name and version live in the About panel, not the title bar.
- **Menus:** App, Shell (New Window Cmd-N, Close Window Cmd-W), Edit (Copy, Paste, Select All, Find Cmd-F, Clear Scrollback Cmd-K), View (Bigger Cmd-plus, Smaller Cmd-minus), Window, Help.
- **States:** a new window shows the shell prompt with no splash screen; a window whose shell has exited non-zero shows the status line from S1; a trimmed window redraws from compressed state on show with no visible placeholder.
- **Debug readout:** Option-Cmd-M shows an overlay with footprint, scrollback bytes (hot and compressed), glyph cache size, and last trim reason.
- **Accessibility bar:** the terminal view exposes its visible text to VoiceOver through the NSAccessibility text protocols; font size can be changed with Cmd-plus and Cmd-minus; all menus and the settings window are keyboard-operable; settings controls meet WCAG 2.2 AA contrast (4.5:1).

## 7. Scope

**In scope:** PTY and login shell; xterm-256color emulation with 24-bit color (A-001); CoreText rendering; compressed scrollback; memory trimming engine; multiple windows; find in scrollback; settings window; optional blur; copy and paste; notarized DMG and Homebrew cask; CI memory gate; open-source repository files.
**Out of scope:** everything listed in §4 non-goals.
**Dependencies:** Apple Developer ID certificate and notarization credentials stored as GitHub Actions secrets (DL-010); a Homebrew cask pull request to homebrew/cask after the first stable release.
**Constraints:** Swift 6 with AppKit, CoreText, Dispatch, and Apple's Compression framework only; no third-party runtime dependencies (DL-002). Minimum macOS 14 Sonoma (DL-008). Universal binary arm64 and x86_64. Terminal cells stored as 8-byte packed structs in flat buffers, never one object per cell or per line. Scrollback blocks allocated with `mmap` and released with `madvise(MADV_FREE_REUSABLE)` or `munmap`, because the 2026-12-05 benchmark showed `free()` returned 0 MB of a 93 MB block to the OS (DL-002). MIT license (DL-009).

## 8. Risks and open questions

| ID | Risk or question | Type | Owner | Resolve by |
|---|---|---|---|---|
| R-001 | Window backing surface (18 MB at 900x600 Retina) dominates the budget; large or full-screen windows on a 5K display may exceed 40 MB on surface size alone. Budgets in §13 are defined at 900x600 points. | Risk | Maintainer | Before v1.0 |
| R-002 | Blur (S12) cost was not measured; the 2026-12-05 blur probe was invalid. If blur exceeds the budget, it ships documented as excluded from the budget. | Risk | Maintainer | Before S12 merge |
| R-003 | Apple Developer ID costs 99 USD per year and is a release blocker for S8. | Risk | User | Before first release |

## 9. Instrumentation

No telemetry leaves the machine. Measurement is local and in CI.

| Event | Trigger | Properties | Purpose |
|---|---|---|---|
| trim | any trim run | reason (hidden, idle, pressure-warn, pressure-critical), window_id, freed_kb, duration_ms | proves S4 and S5; unified log subsystem dev.microterminal |
| history_released | critical pressure drops history | window_id, lines_dropped | proves DL-007 behavior |
| memtest_result | CI job `memtest` | scenario, footprint_mb, budget_mb, pass | feeds the §3 KPI and S13 gate |

## 10. Rollout and rollback

- **Strategy:** source on GitHub from day one; `v0.x` releases as GitHub pre-releases (DMG only); `v1.0` when all P0 criteria (S1 to S11) pass and S12 passes or is waived, followed by the Homebrew cask submission.
- **Rollback trigger:** a release whose `memtest` reference-session footprint is more than 10 percent above the previous release, or 3 or more distinct crash reports for one release within 7 days: mark the GitHub release as pre-release, point the cask back to the previous version.
- **Migration or backfill:** none; the config file format is versioned with a `version = 1` line so later releases can migrate it.

## 11. Compliance gates

- [ ] Hardened runtime enabled and notarization passes for every release DMG (Apple Gatekeeper requirement).
- [ ] LICENSE (MIT) present; third-party notices file lists zero runtime dependencies.
- [ ] No personal data is collected or transmitted, so no privacy policy is required; README states this.

## 12. Data and integrations

- **Stored:** one plain-text config file `~/.config/micro_terminal/config` (key = value, owned by the user, kept until deleted). Window positions via AppKit state restoration only. Scrollback is held only in RAM and never written to disk, swap files aside. No logs contain terminal content; the trim log entries hold counts only.
- **Migration:** none for v1.
- **Integrations:** macOS PTY APIs (`openpty`, `posix_spawn`), DispatchSource memory-pressure events, NSWindow occlusion notifications, Compression framework (LZ4). Release: Apple notarization service via `notarytool` with an App Store Connect API key in GitHub Actions secrets; Homebrew cask. Tests replace the PTY with an in-process byte stream and simulate pressure with `memory_pressure -S`; notarization runs only on tagged releases.

## 13. Non-functional requirements

- Memory, one active 900x600 window with 10,000 lines of scrollback: physical footprint at most 44 MB, measured with `footprint` 5 seconds after output stops (DL-005).
- Memory, each additional window with the same workload: at most 20 MB added (DL-005).
- Memory, minimized or occluded window after trim: at most 30 MB incremental, within 15 seconds of being hidden (DL-014).
- Memory, scrollback storage: 10,000 lines of 120 columns at most 3 MB after compression for typical `ls -laR` text (DL-006).
- Memory pressure response: warning-level trim completes within 1 second of the event (A-002).
- Input latency: keypress-to-glyph p95 at most 16 ms on an M1 at 60 Hz, measured with the in-app debug timestamp (A-008).
- Throughput: `cat` of a 100 MB text file completes in at most 4 seconds (A-008).
- Idle CPU: 0.0 percent averaged over 60 seconds with no output and no input; no repeating timers while idle (A-008).
- Binary size: app bundle at most 5 MB uncompressed (A-008).
- Startup: first prompt drawn within 500 ms of launch (S1).
- Availability, scale, and cost targets: out of scope; local desktop app with no server.

## 14. Assumptions

| ID | Dimension | Assumption | Why this default | Overturn if |
|---|---|---|---|---|
| A-001 | inputs | Emulation targets TERM=xterm-256color with 24-bit SGR color, alternate screen, bracketed paste, SGR 1006 mouse reporting, OSC 0/2 titles, OSC 7 cwd, OSC 52 copy disabled; no sixel or kitty graphics. | Matches what Terminal.app advertises and what oh-my-zsh, vim, htop, tmux need. | A common tool the user relies on needs a sequence outside this set. |
| A-002 | triggers | Trim triggers: window minimized or fully occluded for 10 s; app inactive for 60 s; window visible with no input and no output for 120 s; any macOS memory-pressure event. A full trim releases the window backing surface (hidden windows only), compresses hot scrollback rows, empties the glyph cache, and calls madvise on freed blocks. | Covers every case where memory sits unused, with delays long enough to avoid trim and redraw thrash. | Users see redraw flicker or CPU spikes from trimming. |
| A-003 | interface | Default font is the system monospaced font (SF Mono) at 13 pt with a near-black background and light gray text, close to the user's screenshot. | The screenshot shows a Terminal.app-like dark theme. | The user names a different default font or theme. |
| A-004 | states | Shell exit 0 closes the window; non-zero exit keeps it open with a status line. Closing a window with a running foreground child asks for confirmation. | Terminal.app default behavior. | The user prefers windows to always stay open. |
| A-005 | inputs | The shell is the user's login shell from the password database, started as a login shell; Option composes characters by default, with Option-as-Meta as a setting. | Same as Terminal.app defaults. | The user wants Option-as-Meta on by default. |
| A-006 | errors | Errors are shown as one line of text in the terminal window (shell launch failure, invalid config line); PTY read errors close the session with `[Session ended: <errno text>]`. No modal alerts. | Keeps the UI minimal and avoids extra windows. | Users miss these messages in practice. |
| A-007 | data | Config lives in a plain key = value file at ~/.config/micro_terminal/config that the settings window reads and writes. | Hand-editable and diffable for developers, with no plist tooling needed. | Users expect settings in ~/Library/Preferences. |
| A-008 | non_functional | Latency, throughput, idle CPU, and binary size targets in §13 are maintainer-set defaults. | They keep the memory focus from causing a slow or laggy terminal. | Measurements show a target is unreachable without breaking the memory budget; memory wins. |
| A-009 | purpose | The KPI reference session (3 windows, 10,000 lines each, 1 minimized) represents a normal working day. | Matches the user's described usage pattern. | The user's real sessions differ (for example 10 or more windows). |
| A-010 | rollout | No in-app auto-updater in v1; updates through Homebrew and GitHub Releases. | An updater framework adds memory and attack surface. | Users ask for in-app updates. |
| A-011 | actors | Single local user, running as the logged-in account with no elevation; there are no roles or permissions inside the app. | A terminal is a single-user desktop app. | Never for v1. |

## 15. Decision log

| ID | Dimension | Question | Options offered | Answer | Applied in |
|---|---|---|---|---|---|
| DL-001 | purpose | Which reading of "a mac terminal that consumes a lot less memory and manages it aggressively" do you mean? | A. New native app built from scratch (recommended) B. Fork a lean terminal such as Alacritty C. Watchdog utility for the existing terminal | A | §1, §4 |
| DL-002 | constraints | Which language and UI stack should micro_terminal use? | A. Swift + AppKit (recommended) B. Rust core + Swift shell C. C or Objective-C | Delegated to performance-engineer with the rule "choose A if it is as good as B". Measured 2026-12-05: equal scrollback bytes (93.4 vs 92.9 MB at 100k lines), equal fill time, free() released 0 MB in both, madvise released 91.5 MB. Decision A. | §7, §13 |
| DL-003 | non_goals | Which of these should v1 include? | A. Multiple windows only B. Tabs C. Find in scrollback D. Settings window | A, C, D (tabs excluded; split panes, images, ligatures, AI, plugins excluded) | §4, §5, §7 |
| DL-004 | interface | What look should v1 have? | A. Opaque dark with optional blur (recommended) B. Translucent blur by default C. Opaque only | A | §5, §6 |
| DL-005 | non_functional | What memory budget should CI enforce? | A. 40 MB first window, 20 MB per extra window, 10 MB hidden (recommended) B. 25 / 12 / 5 MB C. No hard budget | A | §3, §13 (first-window number revised by DL-012) |
| DL-006 | data | How should scrollback be stored? | A. Compressed RAM, 10,000 lines, newest 1,000 uncompressed (recommended) B. Spill to disk C. Plain fixed ring | A | §5, §12, §13 |
| DL-007 | states | When macOS says memory is critical, may micro_terminal throw away old scrollback? | A. Drop oldest beyond newest 1,000 lines with a marker (recommended) B. Never drop history C. Drop on any pressure | A | §5 |
| DL-008 | constraints | What is the oldest macOS version micro_terminal must run on? | A. macOS 14 Sonoma (recommended) B. macOS 13 Ventura C. macOS 26 only | A | §7 |
| DL-009 | constraints | Which open-source license? | A. MIT (recommended) B. Apache-2.0 C. GPL-3.0 | A | §7, §11 |
| DL-010 | rollout | How do users get v1? | A. Notarized DMG plus Homebrew cask (recommended) B. Unsigned zip plus build from source C. Source only | A | §5, §10 |
| DL-011 | acceptance | Which stories are release-blocking (P0)? | A. S1 to S8 as proposed (recommended) B. Promote Cmd-N windows S9 C. Promote Find S10 and Settings S11 D. Demote signed DMG S8 to P1 | A, B, C: P0 is S1 to S11; S12 blur stays P1; S13 CI gate stays P2 | §5 |
| DL-012 | non_functional | Reassess the first-window memory budget after implementation: a visible 900x600 Retina window with 10,000 lines measures ~42 MB, and its backing surface is ~16-18 MB. | A. Raise the first-window budget to 44 MB (recommended) B. Keep 40 MB and exclude blur per R-002 C. Keep 40 MB and shrink the reference window | A | §3, §5 S3/S12, §13 |
| DL-013 | non_functional | Reassess the 100 MB `cat` throughput guardrail after full-suite runs read 4.3-4.5 s (app feed time ~3.3 s) against a 4 s target. | A. Raise the guardrail to 5 s (recommended) B. Keep 4 s and refactor the screen scroll to a row ring buffer C. Drop the throughput guardrail | A | §3, §13 |
| DL-014 | non_functional | The 10 MB hidden-window budget assumed the minimized NSWindow surface could be released. Measurements on 2026-12-06 show AppKit retains about 16 MB after a contentView swap; shrinking the window and replacing the miniwindow image did not release it. Hidden incremental measured 28.7 MB. | A. Raise the hidden budget to 30 MB and document the retained surface (recommended) B. Keep 10 MB as a stretch goal and leave SC-006-e red C. Destroy and recreate the NSWindow on minimize | A | §3, §5 S4, §13 |
| DL-015 | non_functional | The 100 MB `cat` path compressed every row that left the hot window, including the ~1.28 million rows that the 10k cap immediately discarded. This put feed at ~40 MB/s and made the terminal slower than Terminal.app on the same file. | A. Keep the newest rows in a hot ring, drop old rows without compression, and compress the retained history on trim (recommended) B. Keep 1k hot rows and accept the slower flood C. Compress in larger batches | A | §3, §12, §13 |

## Coverage


| Dimension | Status | Ref |
|---|---|---|
| purpose | specified | §1, §3, A-009 |
| actors | assumed | §2, A-011 |
| permissions | assumed | A-011 |
| triggers | assumed | §5, A-002 |
| inputs | assumed | §5, A-001, A-005 |
| outputs | specified | §5, §6 |
| states | specified | §5, A-004 |
| errors | assumed | §5, A-006 |
| interface | specified | §6, A-003 |
| data | specified | §12, A-007 |
| integrations | specified | §12 |
| non_functional | specified | §13, A-008 |
| constraints | specified | §7 |
| non_goals | specified | §4 |
| acceptance | specified | §5 |
| rollout | specified | §10, A-010 |
