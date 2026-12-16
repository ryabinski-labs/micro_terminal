import AppKit
import Foundation
import TermCore

/// Test-mode script runner (AppHarness contract): MICROTERM_TEST_SCRIPT steps are run
/// in order, no default window is opened, and MICROTERM_TEST_REPORT receives the JSON
/// report after every step and every notable event.
@MainActor
final class TestRunner {
    private let appDelegate: AppDelegate
    private let reportPath: String?
    private var firstPromptMs: Double?
    private var marks: [String: [String: Any]] = [:]
    private var keystrokeLatencies: [Double] = []
    private var copiedText: String?

    init(appDelegate: AppDelegate) {
        self.appDelegate = appDelegate
        reportPath = ProcessInfo.processInfo.environment["MICROTERM_TEST_REPORT"]
    }

    func recordFirstPrompt(ms: Double) {
        firstPromptMs = ms
        writeReport()
    }

    /// SC-007-b waits for marks["pressure-warn"] with elapsed_s ≤ 1.0.
    func recordPressureMark(level: PressureLevel, elapsed: Double) {
        guard level == .warning else { return }
        var entry: [String: Any] = [
            "footprint_bytes": MemoryProbe.footprintBytes() ?? 0,
            "elapsed_s": elapsed,
        ]
        if let window = appDelegate.windows.first {
            entry["scrollback_lines"] = [window.terminal.scrollback.count + window.terminal.rows]
        }
        marks["pressure-warn"] = entry
        writeReport()
    }

    func run(scriptJSON: String) {
        guard let data = scriptJSON.data(using: .utf8),
              let steps = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            exit(1)
        }
        for step in steps {
            runStep(step)
        }
        writeReport(done: true)
        exit(0)
    }

    private func runStep(_ step: [String: Any]) {
        let op = step["op"] as? String ?? ""
        switch op {
        case "open_window":
            let directory = step["directory"] as? String ?? NSHomeDirectory()
            if let width = step["width"] as? Double, let height = step["height"] as? Double {
                appDelegate.openWindow(frameWidth: width, frameHeight: height, directory: directory)
            } else {
                let cols = step["cols"] as? Int ?? 111
                let rows = step["rows"] as? Int ?? 36
                appDelegate.openWindow(cols: cols, rows: rows, directory: directory)
            }
        case "run":
            guard let window = window(step), let command = step["command"] as? String else { return }
            let now = CFAbsoluteTimeGetCurrent()
            window.lastCommandStart = now
            window.lastOutput = now
            var bytes = Array(command.utf8)
            bytes.append(0x0D)
            window.session.write(bytes)
        case "wait_idle":
            guard let window = window(step), let seconds = step["seconds"] as? Double else { return }
            pumpUntil(cap: 120) {
                CFAbsoluteTimeGetCurrent() - max(window.lastOutput, window.lastCommandStart ?? 0) >= seconds
            }
        case "minimize":
            window(step)?.window.miniaturize(nil)
        case "show":
            window(step)?.showAndMeasure()
        case "wait":
            if let seconds = step["seconds"] as? Double {
                pumpFor(seconds)
            }
        case "type":
            guard let window = window(step), let count = step["count"] as? Int else { return }
            typeKeys(window, count: count)
        case "click":
            guard let window = window(step), let col = step["col"] as? Int,
                  let row = step["row"] as? Int else { return }
            window.view.debugClick(col: col, row: row, yOffset: step["y_offset"] as? Int,
                                   clickCount: step["count"] as? Int ?? 1)
        case "resize":
            guard let window = window(step), let width = step["width"] as? Double,
                  let height = step["height"] as? Double else { return }
            window.window.setContentSize(NSSize(width: width, height: height))
        case "drag":
            guard let window = window(step), let fc = step["from_col"] as? Int,
                  let fr = step["from_row"] as? Int, let tc = step["to_col"] as? Int,
                  let tr = step["to_row"] as? Int else { return }
            let modifiers: NSEvent.ModifierFlags = (step["modifiers"] as? String) == "option" ? [.option] : []
            window.view.debugDrag(fromCol: fc, fromRow: fr, toCol: tc, toRow: tr,
                                  modifiers: modifiers)
        case "scroll":
            // One synthetic scroll event per entry of "points" (REQ-029).
            guard let window = window(step), let points = step["points"] as? [Int] else { return }
            let modifiers: NSEvent.ModifierFlags = (step["modifiers"] as? String) == "option" ? [.option] : []
            for delta in points {
                window.view.debugScroll(points: delta, precise: step["precise"] as? Bool ?? true,
                                        modifiers: modifiers)
            }
            pumpFor(0.2)
        case "drop":
            guard let window = window(step), let paths = step["paths"] as? [String] else { return }
            window.view.debugDrop(paths: paths)
        case "drop_pasteboard":
            guard let window = window(step), let paths = step["paths"] as? [String] else { return }
            window.view.debugPasteboardDrop(paths: paths)
        case "copy":
            guard let window = window(step) else { return }
            window.copySelection()
            copiedText = NSPasteboard.general.string(forType: .string) ?? ""
        case "mark":
            if let name = step["name"] as? String {
                mark(name, window: window(step))
            }
        case "hover":
            window(step)?.view.debugHover()
        case "clear_focus":
            window(step)?.window.makeFirstResponder(nil)
        case "relief":
            let released = malloc_zone_pressure_relief(nil, 0)
            marks["relief"] = ["footprint_bytes": MemoryProbe.footprintBytes() ?? 0,
                               "released_bytes": released]
            writeReport()
        case "hold":
            RunLoop.current.run() // block until terminated
        default:
            break
        }
        writeReport()
    }

    private func window(_ step: [String: Any]) -> TerminalWindowController? {
        guard let index = step["window"] as? Int, index >= 0, index < appDelegate.windows.count else {
            return appDelegate.windows.first
        }
        return appDelegate.windows[index]
    }

    private func mark(_ name: String, window selected: TerminalWindowController? = nil) {
        // Settle the window before sampling: compress hot rows, drop render caches, and
        // return free malloc pages. Without this, the 5 s sample depends on whether the
        // allocator happened to reuse or return the last burst's pages (39.5 vs 40.8 MB).
        if !appDelegate.windows.isEmpty {
            for window in appDelegate.windows { _ = window.trim(reason: .idle) }
        }
        var entry: [String: Any] = ["footprint_bytes": MemoryProbe.footprintBytes() ?? 0]
        appDelegate.windows.first?.dumpFloodStats()
        if let window = selected ?? appDelegate.windows.first {
            // Lines retained: scrollback plus the visible screen (SC-005-a / SC-006-e
            // expect the full 10,000-line workload to be present).
            entry["scrollback_lines"] = [window.terminal.scrollback.count + window.terminal.rows]
            entry["scrollback_storage_bytes"] = window.terminal.scrollback.storageBytes
            entry["scrollback_hot_bytes"] = window.terminal.scrollback.hotBytes
            entry["window_frame"] = NSStringFromRect(window.window.frame)
            entry["view_frame"] = NSStringFromRect(window.view.frame)
            entry["view_bounds"] = NSStringFromRect(window.view.bounds)
            entry["view_origin_in_window"] = NSStringFromPoint(window.view.convert(.zero, to: nil))
            entry["content_view_frame"] = NSStringFromRect(window.window.contentView?.frame ?? .zero)
            entry["content_layout"] = NSStringFromRect(window.window.contentLayoutRect)
            entry["drag_types"] = window.view.registeredDraggedTypes.map(\.rawValue)
            entry["has_selection"] = window.selectionStart != nil && window.selectionEnd != nil
            entry["visible_text"] = window.terminal.visibleText.joined(separator: "\n")
            entry["scroll_lines"] = window.scrollPosition.lines
            entry["scroll_fraction"] = window.scrollPosition.fraction
            entry["is_key"] = window.window.isKeyWindow
            entry["first_responder"] = window.window.firstResponder === window.view
            entry["focus_follows_mouse"] = window.store.config.focusFollowsMouse
            entry["cell_height"] = Int(window.renderer.cellSize.height)
            entry["title"] = window.window.title
            entry["subtitle"] = window.window.subtitle
            if let start = window.lastCommandStart {
                // Time from the command starting to its last output, not to the mark:
                // wait_idle and the settle trim are test overhead, not cat time.
                entry["elapsed_s"] = max(0, window.lastOutput - start)
            }
            if let redraw = window.lastRedrawMs {
                entry["redraw_ms"] = redraw
            }
        }
        marks[name] = entry
        writeReport()
    }

    /// SC-017-a: 200 synthetic keystrokes, each measured keypress-to-frame.
    private func typeKeys(_ window: TerminalWindowController, count: Int) {
        window.window.makeKey()
        window.window.makeFirstResponder(window.view)
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        var latencies: [Double] = []
        latencies.reserveCapacity(count)
        for i in 0..<count {
            let character = String(alphabet[i % alphabet.count])
            let keyCode = UInt16(7 + (i % 26)) // arbitrary but stable key codes
            let t0 = CACurrentMediaTime()
            window.injectTestKey(character, keyCode: keyCode)
            window.view.display()
            latencies.append((CACurrentMediaTime() - t0) * 1000)
        }
        keystrokeLatencies = latencies
        writeReport()
    }

    private func pumpFor(_ seconds: Double) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.1))
        }
    }

    private func pumpUntil(cap: Double, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(cap)
        while Date() < deadline, !condition() {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
    }

    private func writeReport(done: Bool = false) {
        guard let reportPath else { return }
        var report: [String: Any] = ["marks": marks]
        if let firstPromptMs { report["first_prompt_ms"] = firstPromptMs }
        if !keystrokeLatencies.isEmpty { report["keystroke_latency_ms"] = keystrokeLatencies }
        if let copiedText { report["copied_text"] = copiedText }
        if done { report["done"] = true }
        guard let data = try? JSONSerialization.data(withJSONObject: report) else { return }
        let url = URL(fileURLWithPath: reportPath)
        let tmp = URL(fileURLWithPath: reportPath + ".tmp")
        do {
            try data.write(to: tmp)
            if FileManager.default.fileExists(atPath: reportPath) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
            } else {
                try FileManager.default.moveItem(at: tmp, to: url)
            }
        } catch {
            try? data.write(to: url)
        }
    }
}
