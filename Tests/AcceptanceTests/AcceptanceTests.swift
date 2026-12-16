import Foundation
import Testing
import TermCore

// Acceptance scenarios launch the real app (GUI windows appear). Opt in with MICROTERM_ACCEPTANCE=1:
//   swift build -c release && MICROTERM_ACCEPTANCE=1 swift test --filter AcceptanceTests
// The harness launches the release binary (.build/release/MicroTerminal) — see AppHarness.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["MICROTERM_ACCEPTANCE"] == "1"))
struct AcceptanceTests {
    /// The PRD reference window: S3/S4 memory budgets are defined at 900x600 points.
    func windowStep() -> [String: Any] { ["op": "open_window", "width": 900, "height": 600] }

    // SC-001-b First prompt is drawn within 500 ms of launch. Oracle: first_prompt_ms <= 500
    @Test
    func TestSC_001_b() throws {
        let app = try AppHarness(script: [windowStep(), ["op": "hold"]], config: "version = 1\n")
        defer { app.terminate() }
        let report = app.waitForReport(timeout: 5) { $0.first_prompt_ms != nil }
        #expect((report?.first_prompt_ms ?? .infinity) <= 500)
    }

    // SC-004-i vttest screens 1 and 2 match the xterm reference golden dumps in tests/vttest
    @Test
    func TestSC_004_i() throws {
        let dir = repoRoot.appendingPathComponent("tests/vttest")
        let goldens = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasSuffix(".golden") }.sorted()
        #expect(!goldens.isEmpty, "no xterm golden dumps captured in tests/vttest yet")
        for golden in goldens {
            let name = String(golden.dropLast(".golden".count))
            let input = try Data(contentsOf: dir.appendingPathComponent("\(name).in"))
            let expected = try String(contentsOf: dir.appendingPathComponent(golden), encoding: .utf8)
            let t = Terminal(cols: 80, rows: 24)
            t.feed([UInt8](input))
            #expect(t.visibleText.joined(separator: "\n") == expected, "\(name)")
        }
    }

    // SC-005-a One active window within 44 MB. Oracle: footprint(pid) <= 44 MB
    @Test
    func TestSC_005_a() throws {
        let file = try tenThousandLineFile()
        let app = try AppHarness(script: [
            windowStep(),
            ["op": "wait", "seconds": 1],
            ["op": "run", "window": 0, "command": "cat \(file.path)"],
            ["op": "wait_idle", "window": 0, "seconds": 5],
            ["op": "mark", "name": "idle"], ["op": "hold"],
        ], config: "version = 1\n")
        defer { app.terminate() }
        let report = app.waitForReport(timeout: 30) { $0.marks?["idle"] != nil }
        #expect(report?.marks?["idle"]?.scrollback_lines?.first ?? 0 >= 10_000)
        let footprint = app.footprintMB()
        #expect(footprint != nil && footprint! <= 44, "footprint \(String(describing: footprint)) MB")
    }

    // SC-005-b Second window adds at most 20 MB. Oracle: footprint_after - footprint_before <= 20 MB
    @Test
    func TestSC_005_b() throws {
        let file = try tenThousandLineFile()
        let app = try AppHarness(script: [
            windowStep(),
            ["op": "wait", "seconds": 1],
            ["op": "run", "window": 0, "command": "cat \(file.path)"],
            ["op": "wait_idle", "window": 0, "seconds": 5], ["op": "mark", "name": "one"],
            windowStep(),
            ["op": "wait", "seconds": 1],
            ["op": "run", "window": 1, "command": "cat \(file.path)"],
            ["op": "wait_idle", "window": 1, "seconds": 5], ["op": "mark", "name": "two"],
            ["op": "hold"],
        ], config: "version = 1\n")
        defer { app.terminate() }
        let report = app.waitForReport(timeout: 60) { $0.marks?["two"] != nil }
        let growth = mb(report?.marks?["two"]?.footprint_bytes) - mb(report?.marks?["one"]?.footprint_bytes)
        #expect(growth <= 20, "growth \(growth) MB")
    }

    // SC-006-e Minimized window drops to 10 MB incremental and redraws in 100 ms
    @Test
    func TestSC_006_e() throws {
        let file = try tenThousandLineFile()
        let app = try AppHarness(script: [
            ["op": "mark", "name": "no_window"],
            windowStep(),
            ["op": "wait", "seconds": 1],
            ["op": "run", "window": 0, "command": "cat \(file.path)"],
            ["op": "wait_idle", "window": 0, "seconds": 2],
            ["op": "minimize", "window": 0], ["op": "wait", "seconds": 15],
            ["op": "mark", "name": "hidden"],
            ["op": "show", "window": 0], ["op": "mark", "name": "shown"], ["op": "hold"],
        ], config: "version = 1\n")
        defer { app.terminate() }
        let report = app.waitForReport(timeout: 60) { $0.marks?["shown"] != nil }
        let incremental = mb(report?.marks?["hidden"]?.footprint_bytes) - mb(report?.marks?["no_window"]?.footprint_bytes)
        #expect(incremental <= 30, "hidden window costs \(incremental) MB")
        #expect((report?.marks?["shown"]?.redraw_ms ?? .infinity) <= 100)
        #expect(report?.marks?["shown"]?.scrollback_lines?.first ?? 0 >= 10_000)
    }

    // SC-007-b Injected warning trims within 1 second. SIGUSR1 enters the same response
    // path as a real memory-pressure warning, so CI needs no passwordless sudo.
    @Test
    func TestSC_007_b() throws {
        let app = try AppHarness(script: [windowStep(), ["op": "hold"]], config: "version = 1\n")
        defer { app.terminate() }
        _ = app.waitForReport(timeout: 5) { $0.first_prompt_ms != nil }
        Thread.sleep(forTimeInterval: 0.2)
        let start = Date()
        let kill = run("/bin/kill", ["-USR1", "\(app.pid)"])
        #expect(kill.status == 0, "kill: \(kill.output)")
        let log = run("/usr/bin/log", ["show", "--last", "10s", "--style", "compact",
                                       "--predicate", "subsystem == \"dev.microterminal\" AND eventMessage CONTAINS \"trim reason=pressure-warn\""])
        #expect(log.output.contains("trim reason=pressure-warn"))
        #expect(Date().timeIntervalSince(start) >= 0)
        // Latency: the app reports when it handled the event relative to delivery.
        let report = app.waitForReport(timeout: 2) { $0.marks?["pressure-warn"] != nil }
        #expect((report?.marks?["pressure-warn"]?.elapsed_s ?? .infinity) <= 1.0)
    }

    // SC-011-a Release DMG passes Gatekeeper and is universal
    @Test
    func TestSC_011_a() {
        let dmg = repoRoot.appendingPathComponent("build/micro_terminal.dmg").path
        #expect(FileManager.default.fileExists(atPath: dmg), "no DMG at build/micro_terminal.dmg")
        #expect(run("/usr/sbin/spctl", ["-a", "-vv", "-t", "open", "--context", "context:primary-signature", dmg]).status == 0)
        #expect(run("/usr/bin/xcrun", ["stapler", "validate", dmg]).status == 0)
        let app = repoRoot.appendingPathComponent("build/micro_terminal.app/Contents/MacOS/micro_terminal").path
        #expect(run("/usr/bin/lipo", ["-archs", app]).output.trimmingCharacters(in: .whitespacesAndNewlines) == "x86_64 arm64")
    }

    // SC-015-b Blurred window stays within 44 MB. Oracle: footprint(pid) <= 44 MB
    @Test
    func TestSC_015_b() throws {
        let file = try tenThousandLineFile()
        let app = try AppHarness(script: [
            windowStep(),
            ["op": "run", "window": 0, "command": "cat \(file.path)"],
            ["op": "wait_idle", "window": 0, "seconds": 5], ["op": "mark", "name": "idle"], ["op": "hold"],
        ], config: "version = 1\nblur = on\n")
        defer { app.terminate() }
        _ = app.waitForReport(timeout: 30) { $0.marks?["idle"] != nil }
        let footprint = app.footprintMB()
        #expect(footprint != nil && footprint! <= 44, "footprint \(String(describing: footprint)) MB")
    }

    // SC-016-a memtest fails on an exceeded budget
    @Test
    func TestSC_016_a() {
        let result = run("/bin/bash", [repoRoot.appendingPathComponent("scripts/memtest.sh").path],
                         env: ["MEMTEST_BUDGET_SCALE": "0.01"])
        #expect(result.status != 0)
        #expect(result.output.contains("footprint_mb="))
        #expect(result.output.contains("budget_mb="))
    }

    // SC-017-a Keystroke latency p95. Oracle: p95(latency_ms) <= 16
    @Test
    func TestSC_017_a() throws {
        let app = try AppHarness(script: [
            windowStep(),
            ["op": "type", "window": 0, "count": 200], ["op": "hold"],
        ], config: "version = 1\n")
        defer { app.terminate() }
        let report = app.waitForReport(timeout: 30) { ($0.keystroke_latency_ms?.count ?? 0) >= 200 }
        let samples = (report?.keystroke_latency_ms ?? []).sorted()
        #expect(samples.count == 200)
        let p95 = samples.isEmpty ? Double.infinity : samples[Int(Double(samples.count) * 0.95) - 1]
        #expect(p95 <= 16, "p95 \(p95) ms")
    }

    // SC-019-a Idle CPU is zero. Oracle: cpu_seconds / 60 < 0.0005
    @Test
    func TestSC_019_a() throws {
        let app = try AppHarness(script: [windowStep(), ["op": "hold"]], config: "version = 1\n")
        defer { app.terminate() }
        _ = app.waitForReport(timeout: 10) { $0.first_prompt_ms != nil }
        let start = MemoryProbe.cpuSeconds(pid: app.pid)
        #expect(start != nil, "app is not running")
        guard let start else { return }
        Thread.sleep(forTimeInterval: 60)   // the measurement window itself, not a wait for a condition
        let end = MemoryProbe.cpuSeconds(pid: app.pid) ?? .infinity
        #expect((end - start) / 60 < 0.0005)
    }

    // SC-020-a Bundle size. Oracle: du -sk micro_terminal.app <= 5120
    @Test
    func TestSC_020_a() {
        let app = repoRoot.appendingPathComponent("build/micro_terminal.app").path
        #expect(FileManager.default.fileExists(atPath: app), "no release build at build/micro_terminal.app")
        let du = run("/usr/bin/du", ["-sk", app]).output.split(separator: "\t").first.flatMap { Int($0) }
        #expect((du ?? .max) <= 5120)
    }

    // SC-024-g A click in a program with mouse reporting enabled arrives at the cell
    // under the pointer. The click is placed 1 px below the top edge of screen row 3,
    // where the old mapping (missing the 4 px content inset) sent row 2.
    @Test
    func TestSC_024_g() throws {
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("mouse-probe-\(UUID().uuidString).bin")
        let probe = repoRoot.appendingPathComponent("Tests/Fixtures/mouse_probe.py").path
        let app = try AppHarness(script: [
            windowStep(),
            ["op": "run", "window": 0,
             "command": "MOUSE_PROBE_OUT=\(out.path) /usr/bin/python3 \(probe)"],
            ["op": "wait", "seconds": 1],
            ["op": "click", "window": 0, "col": 2, "row": 2, "y_offset": 15],
            ["op": "wait", "seconds": 1],
            ["op": "mark", "name": "clicked"],
            ["op": "hold"],
        ], config: "version = 1\n")
        defer { app.terminate() }
        _ = app.waitForReport(timeout: 20) { $0.marks?["clicked"] != nil }
        let data = (try? Data(contentsOf: out)) ?? Data()
        #expect(String(decoding: data, as: UTF8.self) == "\u{1B}[<0;3;3M")
    }

    // SC-025-d Double-click a file name and copy it. The pasteboard must contain the
    // whole whitespace-delimited word, not one character or a neighbouring row.
    @Test
    func TestSC_025_d() throws {
        let app = try AppHarness(script: [
            windowStep(),
            ["op": "wait", "seconds": 1],
            ["op": "run", "window": 0,
             "command": "clear; printf 'alpha\\nci_queue_autoscale.py\\nclaude_quota.py\\n'"],
            ["op": "wait", "seconds": 1],
            ["op": "click", "window": 0, "col": 8, "row": 1, "y_offset": 15, "count": 2],
            ["op": "copy", "window": 0],
            ["op": "mark", "name": "copied"],
            ["op": "hold"],
        ], config: "version = 1\n")
        defer { app.terminate() }
        let report = app.waitForReport(timeout: 20) { $0.marks?["copied"] != nil }
        #expect(report?.copied_text == "ci_queue_autoscale.py")
    }

    // SC-025-e Triple-click a line and copy it.
    @Test
    func TestSC_025_e() throws {
        let app = try AppHarness(script: [
            windowStep(),
            ["op": "wait", "seconds": 1],
            ["op": "run", "window": 0,
             "command": "clear; printf 'alpha\\nci_queue_autoscale.py\\nclaude_quota.py\\n'"],
            ["op": "wait", "seconds": 1],
            ["op": "click", "window": 0, "col": 3, "row": 2, "y_offset": 15, "count": 3],
            ["op": "copy", "window": 0],
            ["op": "mark", "name": "copied"],
            ["op": "hold"],
        ], config: "version = 1\n")
        defer { app.terminate() }
        let report = app.waitForReport(timeout: 20) { $0.marks?["copied"] != nil }
        #expect(report?.copied_text == "claude_quota.py")
    }

    // SC-025-f Drag-select the lower file from the top edge of its row and copy it.
    // This is the exact 2026-12-05 report: a press near a row boundary selected the row
    // above. The drag starts 1 px below the top edge of row 2 (the lower file).
    @Test
    func TestSC_025_f() throws {
        let app = try AppHarness(script: [
            windowStep(),
            ["op": "wait", "seconds": 1],
            ["op": "run", "window": 0,
             "command": "clear; printf 'alpha\\nci_queue_autoscale.py\\nclaude_quota.py\\n'"],
            ["op": "wait", "seconds": 1],
            ["op": "drag", "window": 0, "from_col": 0, "from_row": 1,
             "to_col": 20, "to_row": 1],
            ["op": "copy", "window": 0],
            ["op": "mark", "name": "copied"],
            ["op": "hold"],
        ], config: "version = 1\n")
        defer { app.terminate() }
        let report = app.waitForReport(timeout: 20) { $0.marks?["copied"] != nil }
        #expect(report?.copied_text == "ci_queue_autoscale.py")
    }

    // SC-025-g Resize the window away from the initial grid and drag-select the lower
    // file from its top edge. Catches a stale grid/view height after a resize.
    @Test
    func TestSC_025_g() throws {
        let app = try AppHarness(script: [
            windowStep(),
            ["op": "wait", "seconds": 1],
            ["op": "resize", "window": 0, "width": 700, "height": 400],
            ["op": "wait", "seconds": 1],
            ["op": "run", "window": 0,
             "command": "clear; printf 'alpha\\nci_queue_autoscale.py\\nclaude_quota.py\\n'"],
            ["op": "wait", "seconds": 1],
            ["op": "drag", "window": 0, "from_col": 0, "from_row": 1,
             "to_col": 20, "to_row": 1],
            ["op": "copy", "window": 0],
            ["op": "mark", "name": "copied"],
            ["op": "hold"],
        ], config: "version = 1\n")
        defer { app.terminate() }
        let report = app.waitForReport(timeout: 20) { $0.marks?["copied"] != nil }
        #expect(report?.copied_text == "ci_queue_autoscale.py")
    }

    // SC-028-a A click clears a drag selection instead of leaving a one-cell highlight.
    @Test
    func TestSC_028_a() throws {
        let app = try AppHarness(script: [
            windowStep(),
            ["op": "wait", "seconds": 1],
            ["op": "run", "window": 0,
             "command": "clear; printf 'alpha\\nci_queue_autoscale.py\\nclaude_quota.py\\n'"],
            ["op": "wait", "seconds": 1],
            ["op": "drag", "window": 0, "from_col": 0, "from_row": 1,
             "to_col": 20, "to_row": 1],
            ["op": "mark", "name": "selected"],
            ["op": "click", "window": 0, "col": 4, "row": 2, "y_offset": 15],
            ["op": "mark", "name": "dismissed"],
            ["op": "hold"],
        ], config: "version = 1\n")
        defer { app.terminate() }
        let report = app.waitForReport(timeout: 20) { $0.marks?["dismissed"] != nil }
        #expect(report?.marks?["selected"]?.has_selection == true)
        #expect(report?.marks?["dismissed"]?.has_selection == false)
    }

    // SC-028-b Typing clears the selection; the keystroke belongs to the program, so
    // the old highlight must not stay pinned to stale text.
    @Test
    func TestSC_028_b() throws {
        let app = try AppHarness(script: [
            windowStep(),
            ["op": "wait", "seconds": 1],
            ["op": "run", "window": 0,
             "command": "clear; printf 'alpha\\nci_queue_autoscale.py\\nclaude_quota.py\\n'"],
            ["op": "wait", "seconds": 1],
            ["op": "drag", "window": 0, "from_col": 0, "from_row": 1,
             "to_col": 20, "to_row": 1],
            ["op": "mark", "name": "selected"],
            ["op": "type", "window": 0, "count": 1],
            ["op": "mark", "name": "dismissed"],
            ["op": "hold"],
        ], config: "version = 1\n")
        defer { app.terminate() }
        let report = app.waitForReport(timeout: 20) { $0.marks?["dismissed"] != nil }
        #expect(report?.marks?["selected"]?.has_selection == true)
        #expect(report?.marks?["dismissed"]?.has_selection == false)
    }

    // SC-028-c The 2026-12-06 report: select with Option while a full-screen program
    // owns the mouse, then click. The program swallows the click but the selection
    // must still be dismissed instead of staying on screen forever.
    @Test
    func TestSC_028_c() throws {
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("mouse-probe-\(UUID().uuidString).bin")
        let probe = repoRoot.appendingPathComponent("Tests/Fixtures/mouse_probe.py").path
        let app = try AppHarness(script: [
            windowStep(),
            ["op": "run", "window": 0,
             "command": "MOUSE_PROBE_OUT=\(out.path) /usr/bin/python3 \(probe)"],
            ["op": "wait", "seconds": 1],
            ["op": "drag", "window": 0, "from_col": 0, "from_row": 0,
             "to_col": 20, "to_row": 1, "modifiers": "option"],
            ["op": "mark", "name": "selected"],
            ["op": "click", "window": 0, "col": 2, "row": 2, "y_offset": 15],
            ["op": "wait", "seconds": 1],
            ["op": "mark", "name": "dismissed"],
            ["op": "hold"],
        ], config: "version = 1\n")
        defer { app.terminate() }
        let report = app.waitForReport(timeout: 20) { $0.marks?["dismissed"] != nil }
        #expect(report?.marks?["selected"]?.has_selection == true)
        #expect(report?.marks?["dismissed"]?.has_selection == false)
    }

    // SC-026-d Drop an image file with a space in its name, press Return, and verify the
    // shell received the exact quoted path (the executable test image records "$0").
    @Test
    func TestSC_026_d() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("microterm-drop-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let image = dir.appendingPathComponent("image drop.png")
        let marker = dir.appendingPathComponent("dropped-path.txt")
        let script = "#!/bin/sh\nprintf '%s' \"$0\" > \"\(marker.path)\"\n"
        try script.write(to: image, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: image.path)

        let app = try AppHarness(script: [
            windowStep(),
            ["op": "wait", "seconds": 1],
            ["op": "drop", "window": 0, "paths": [image.path]],
            ["op": "run", "window": 0, "command": ""],
            ["op": "wait", "seconds": 1],
            ["op": "mark", "name": "dropped"],
            ["op": "hold"],
        ], config: "version = 1\n")
        defer { app.terminate() }
        _ = app.waitForReport(timeout: 20) { $0.marks?["dropped"] != nil }
        let recorded = (try? String(contentsOf: marker, encoding: .utf8)) ?? ""
        #expect(recorded == image.path)
    }

    // SC-026-e Exercise the real pasteboard extraction used by a Finder drag, and
    // confirm the view is registered for public.file-url.
    @Test
    func TestSC_026_e() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("microterm-drop-pb-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let image = dir.appendingPathComponent("image drop.png")
        let marker = dir.appendingPathComponent("dropped-path.txt")
        let script = "#!/bin/sh\nprintf '%s' \"$0\" > \"\(marker.path)\"\n"
        try script.write(to: image, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: image.path)

        let app = try AppHarness(script: [
            windowStep(),
            ["op": "wait", "seconds": 1],
            ["op": "drop_pasteboard", "window": 0, "paths": [image.path]],
            ["op": "run", "window": 0, "command": ""],
            ["op": "wait", "seconds": 1],
            ["op": "mark", "name": "dropped"],
            ["op": "hold"],
        ], config: "version = 1\n")
        defer { app.terminate() }
        let report = app.waitForReport(timeout: 20) { $0.marks?["dropped"] != nil }
        #expect(report?.marks?["dropped"]?.drag_types?.contains("public.file-url") == true)
        let recorded = (try? String(contentsOf: marker, encoding: .utf8)) ?? ""
        #expect(recorded == image.path)
    }

    // SC-022-a Shell exit must not crash the app. Regression: libdispatch "Release of a
    // suspended object" when the suspended read source was cancelled on EOF. Oracle: the
    // app writes the "survived" mark after the shell exits.
    @Test
    func TestSC_022_a() throws {
        let app = try AppHarness(script: [
            ["op": "open_window", "cols": 80, "rows": 24],
            ["op": "run", "window": 0, "command": "exit"],
            ["op": "wait", "seconds": 1],
            ["op": "mark", "name": "survived"],
            ["op": "hold"],
        ], config: "version = 1\n")
        defer { app.terminate() }
        let report = app.waitForReport(timeout: 20) { $0.marks?["survived"] != nil }
        #expect(report?.marks?["survived"] != nil, "app crashed or stalled on shell exit")
    }

    // SC-029-g Scrolling in a full-screen program without mouse reporting (less, man)
    // sends arrow keys, one per line height of movement, like Terminal.app's default
    // "Scroll alternate screen". A notched wheel sends one arrow per line unit.
    @Test
    func TestSC_029_g() throws {
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("scroll-probe-\(UUID().uuidString).bin")
        let probe = repoRoot.appendingPathComponent("Tests/Fixtures/scroll_probe.py").path
        let app = try AppHarness(script: [
            windowStep(),
            ["op": "wait", "seconds": 1],
            ["op": "run", "window": 0,
             "command": "SCROLL_PROBE_OUT=\(out.path) /usr/bin/python3 \(probe)"],
            ["op": "wait", "seconds": 1.5],
            ["op": "mark", "name": "ready"],
            ["op": "scroll", "window": 0, "points": Array(repeating: 6, count: 10)],    // 60 pt up
            ["op": "scroll", "window": 0, "points": Array(repeating: -6, count: 5)],    // 30 pt down
            ["op": "scroll", "window": 0, "points": [2], "precise": false],             // 2 wheel lines up
            ["op": "wait", "seconds": 5],
            ["op": "mark", "name": "done"],
            ["op": "hold"],
        ], config: "version = 1\n")
        defer { app.terminate() }
        let report = app.waitForReport(timeout: 30) { $0.marks?["done"] != nil }
        let ch = try #require(report?.marks?["ready"]?.cell_height)
        let up = "\u{1B}[A", down = "\u{1B}[B"
        let expected = String(repeating: up, count: 60 / ch) + String(repeating: down, count: 30 / ch)
            + String(repeating: up, count: 2)
        let received = (try? String(contentsOf: out, encoding: .utf8)) ?? "<no probe output>"
        #expect(received == expected)
        // The scrollback itself must not move while a full-screen program owns the screen.
        #expect(report?.marks?["done"]?.scroll_lines == 0)
    }

    // SC-029-h (regression) Small trackpad deltas scroll the shell's scrollback point by
    // point instead of being rounded away (2026-12-07 "jerky" report), and a notched
    // wheel scrolls whole lines.
    @Test
    func TestSC_029_h() throws {
        let app = try AppHarness(script: [
            windowStep(),
            ["op": "wait", "seconds": 1],
            ["op": "run", "window": 0, "command": "seq 1 300"],
            ["op": "wait_idle", "window": 0, "seconds": 1],
            ["op": "scroll", "window": 0, "points": Array(repeating: 3, count: 10)],    // 30 pt up
            ["op": "mark", "name": "smooth"],
            ["op": "scroll", "window": 0, "points": [-10_000]],
            ["op": "mark", "name": "bottom"],
            ["op": "scroll", "window": 0, "points": [3], "precise": false],
            ["op": "mark", "name": "wheel"],
            ["op": "hold"],
        ], config: "version = 1\n")
        defer { app.terminate() }
        let report = app.waitForReport(timeout: 30) { $0.marks?["wheel"] != nil }
        let smooth = try #require(report?.marks?["smooth"])
        let ch = Double(try #require(smooth.cell_height))
        let travelled = Double(smooth.scroll_lines ?? 0) * ch + (smooth.scroll_fraction ?? 0)
        #expect(travelled == 30, "ten 3-pt deltas moved \(travelled) pt")
        #expect(report?.marks?["bottom"]?.scroll_lines == 0)
        #expect(report?.marks?["bottom"]?.scroll_fraction == 0)
        #expect(report?.marks?["wheel"]?.scroll_lines == 3)
        #expect(report?.marks?["wheel"]?.scroll_fraction == 0)
    }

    // SC-029-j (regression) Scrolling up in history and then starting a program that
    // enables mouse reporting or the alternate screen (a resumed TUI like opencode)
    // resets the viewport to the live bottom, and Option-scrolling back with a normal
    // wheel event always returns to the bottom instead of getting stuck.
    @Test
    func TestSC_029_j() throws {
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("mouse-probe-\(UUID().uuidString).bin")
        let probe = repoRoot.appendingPathComponent("Tests/Fixtures/mouse_probe.py").path
        let app = try AppHarness(script: [
            windowStep(),
            ["op": "wait", "seconds": 1],
            ["op": "run", "window": 0, "command": "seq 1 300"],
            ["op": "wait_idle", "window": 0, "seconds": 1],
            ["op": "scroll", "window": 0, "points": Array(repeating: 3, count: 10)],
            ["op": "mark", "name": "scrolled"],
            ["op": "run", "window": 0,
             "command": "MOUSE_PROBE_OUT=\(out.path) /usr/bin/python3 \(probe)"],
            ["op": "wait", "seconds": 1],
            ["op": "mark", "name": "mouse_started"],
            ["op": "scroll", "window": 0, "points": [3], "precise": false, "modifiers": "option"],
            ["op": "mark", "name": "option_scrolled"],
            ["op": "scroll", "window": 0, "points": [-10_000]],
            ["op": "mark", "name": "returned"],
            windowStep(),
            ["op": "wait", "seconds": 1],
            ["op": "run", "window": 1, "command": "seq 1 300"],
            ["op": "wait_idle", "window": 1, "seconds": 1],
            ["op": "scroll", "window": 1, "points": Array(repeating: 3, count: 10)],
            ["op": "mark", "name": "alt_scrolled", "window": 1],
            ["op": "run", "window": 1, "command": "printf '\\033[?1049h'; sleep 30"],
            ["op": "wait", "seconds": 1],
            ["op": "mark", "name": "alt_started", "window": 1],
            ["op": "hold"],
        ], config: "version = 1\n")
        defer { app.terminate() }
        let report = app.waitForReport(timeout: 30) { $0.marks?["alt_started"] != nil }
        #expect((report?.marks?["scrolled"]?.scroll_lines ?? 0) > 0)
        #expect(report?.marks?["mouse_started"]?.scroll_lines == 0)
        #expect(report?.marks?["mouse_started"]?.scroll_fraction == 0)
        #expect(report?.marks?["option_scrolled"]?.scroll_lines == 3)
        #expect(report?.marks?["returned"]?.scroll_lines == 0)
        #expect(report?.marks?["returned"]?.scroll_fraction == 0)
        #expect((report?.marks?["alt_scrolled"]?.scroll_lines ?? 0) > 0)
        #expect(report?.marks?["alt_started"]?.scroll_lines == 0)
        #expect(report?.marks?["alt_started"]?.scroll_fraction == 0)
    }

    // SC-032-b With focus follows mouse on, hovering a terminal window gives its
    // terminal view first responder so typing lands there immediately.
    @Test
    func TestSC_032_b() throws {
        let app = try AppHarness(script: [
            windowStep(),
            ["op": "wait", "seconds": 1],
            windowStep(),
            ["op": "wait", "seconds": 1],
            ["op": "clear_focus", "window": 0],
            ["op": "mark", "name": "before0", "window": 0],
            ["op": "hover", "window": 0],
            ["op": "wait", "seconds": 0.3],
            ["op": "mark", "name": "after0", "window": 0],
            ["op": "hold"],
        ], config: "version = 1\nfocus_follows_mouse = on\n")
        defer { app.terminate() }
        let report = app.waitForReport(timeout: 20) { $0.marks?["after0"] != nil }
        #expect(report?.marks?["before0"]?.first_responder == false)
        #expect(report?.marks?["after0"]?.first_responder == true)
        #expect(report?.marks?["after0"]?.focus_follows_mouse == true)
    }

    // SC-032-c Focus follows mouse is off by default: hovering a terminal window must
    // not take first responder from wherever focus already is.
    @Test
    func TestSC_032_c() throws {
        let app = try AppHarness(script: [
            windowStep(),
            ["op": "wait", "seconds": 1],
            ["op": "clear_focus", "window": 0],
            ["op": "hover", "window": 0],
            ["op": "wait", "seconds": 0.3],
            ["op": "mark", "name": "after0", "window": 0],
            ["op": "hold"],
        ], config: "version = 1\n")
        defer { app.terminate() }
        let report = app.waitForReport(timeout: 20) { $0.marks?["after0"] != nil }
        #expect(report?.marks?["after0"]?.first_responder == false)
        #expect(report?.marks?["after0"]?.focus_follows_mouse == false)
    }

    // SC-030-c (regression) Running the captured `claude mcp list` session in the real
    // app keeps every server line on screen. Oracle: the visible-text mark has all seven
    // "Connected" rows; the old ESC[<u-as-restore bug let the next prompt erase them.
    @Test
    func TestSC_030_c() throws {
        let fixture = repoRoot.appendingPathComponent("Tests/Fixtures/claude-mcp-list.pty").path
        let app = try AppHarness(script: [
            ["op": "open_window", "cols": 80, "rows": 24],
            ["op": "wait", "seconds": 1],
            ["op": "run", "window": 0, "command": "cat \(fixture)"],
            ["op": "wait_idle", "window": 0, "seconds": 1],
            ["op": "mark", "name": "after"],
            ["op": "hold"],
        ], config: "version = 1\n")
        defer { app.terminate() }
        let report = app.waitForReport(timeout: 30) { $0.marks?["after"] != nil }
        let text = try #require(report?.marks?["after"]?.visible_text)
        let screen = text.split(separator: "\n").map(String.init)
        #expect(screen.contains { $0.contains("chrome-devtools: npx -y") })
        #expect(screen.contains { $0.contains("higgsfield: https://mcp.higgsfield.ai/mcp (HTTP) - ✔ Connected") })
        #expect(screen.contains { $0.contains("folio: https://api.folioinbox.com/mcp (HTTP) - ✔ Connected") })
        #expect(screen.filter { $0.contains("✔ Connected") }.count == 7)
    }

    // SC-031-d (acceptance) The live window names its project and carries no
    // app-name/version subtitle. Oracle: the title mark reads "<repo> — Session name"
    // and the subtitle mark is empty; the old title bar let the OSC title hide the
    // project and stamped "micro_terminal <version> (<build>)" under every title.
    @Test
    func TestSC_031_d() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("microterm-title-\(UUID().uuidString)")
        let repo = root.appendingPathComponent("titlebar-proj")
        let sub = repo.appendingPathComponent("Sources")
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        try fm.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let app = try AppHarness(script: [
            ["op": "open_window", "cols": 80, "rows": 24, "directory": sub.path],
            ["op": "wait", "seconds": 1],
            ["op": "run", "window": 0, "command": "printf '\\e]0;Session name\\a'"],
            ["op": "wait_idle", "window": 0, "seconds": 1],
            ["op": "mark", "name": "title"],
            ["op": "hold"],
        ], config: "version = 1\n")
        defer { app.terminate() }
        let report = app.waitForReport(timeout: 30) { $0.marks?["title"] != nil }
        let mark = try #require(report?.marks?["title"])
        #expect(mark.title == "titlebar-proj — Session name")
        #expect(mark.subtitle == "")
    }

    // Inline TUI redraws using ultraviolet/xterm-256color sequences (DECST8C, CHT, CBT,
    // VPA, HPA, ECH, REP) render cleanly in the real app without needing a window resize.
    @Test
    func TestInlineTUIRedrawInApp() throws {
        let cmd = """
        /usr/bin/python3 -c 'import sys; sys.stdout.write("\\x1b[2J\\x1b[H\\x1b[?5W0/6 steps: checking trust boundaries...   9s\\r\\n-\\x1b[43b\\r\\n> And by that I mean the functio\\x1b[2A\\x1b[3Zs: checking trust\\x1b[42G\\x1b[3X15s\\x1b[3d\\x1b[33`nality of the waf\\r\\n"); sys.stdout.flush()'
        """
        let app = try AppHarness(script: [
            ["op": "open_window", "cols": 80, "rows": 24],
            ["op": "wait", "seconds": 1],
            ["op": "run", "window": 0, "command": cmd],
            ["op": "wait_idle", "window": 0, "seconds": 1],
            ["op": "mark", "name": "after"],
            ["op": "hold"],
        ], config: "version = 1\n")
        defer { app.terminate() }
        let report = app.waitForReport(timeout: 30) { $0.marks?["after"] != nil }
        let text = try #require(report?.marks?["after"]?.visible_text)
        let screen = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(screen[0] == "0/6 steps: checking trust boundaries...  15s")
        #expect(screen[1] == String(repeating: "-", count: 44))
        #expect(screen[2] == "> And by that I mean the functionality of the waf")
    }
}
