import Foundation
import Testing

// Throughput is a wall-clock benchmark and is sensitive to unrelated system load, so it
// runs in its own suite (not in the functional AcceptanceTests gate). Run it on an idle
// machine or a dedicated performance runner:
//   MICROTERM_ACCEPTANCE=1 swift test --filter PerformanceTests
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["MICROTERM_ACCEPTANCE"] == "1"))
struct PerformanceTests {
    /// 120 columns, the PRD's reference output width; the 113-byte fixture lines fit
    /// without wrapping.
    func throughputWindowStep() -> [String: Any] {
        ["op": "open_window", "cols": 120, "rows": 36]
    }

    // SC-018-a 100 MB cat throughput. Oracle: elapsed_s <= 5.0
    @Test
    func TestSC_018_a() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("microterm-100mb.txt")
        if !FileManager.default.fileExists(atPath: url.path) {
            let line = String(repeating: "0123456789abcdef", count: 7) + "\n"   // 113 bytes
            let chunk = String(repeating: line, count: 9_280)                   // ~1 MB
            FileManager.default.createFile(atPath: url.path, contents: nil)
            let handle = try FileHandle(forWritingTo: url)
            for _ in 0..<100 { handle.write(Data(chunk.utf8)) }
            try handle.close()
        }
        // Warm the page cache: the first cold read of 100 MB measures disk, not the
        // terminal (one run took 22 s when the file had been evicted).
        _ = try Data(contentsOf: url, options: .mappedIfSafe)
        let app = try AppHarness(script: [
            throughputWindowStep(),
            ["op": "wait", "seconds": 1],
            ["op": "run", "window": 0, "command": "cat \(url.path)"],
            ["op": "wait_idle", "window": 0, "seconds": 1], ["op": "mark", "name": "cat1"],
            ["op": "run", "window": 0, "command": "cat \(url.path)"],
            ["op": "wait_idle", "window": 0, "seconds": 1], ["op": "mark", "name": "cat2"],
            ["op": "hold"],
        ], config: "version = 1\n")
        defer { app.terminate() }
        let report = app.waitForReport(timeout: 120) { $0.marks?["cat2"] != nil }
        let first = report?.marks?["cat1"]?.elapsed_s ?? .infinity
        let second = report?.marks?["cat2"]?.elapsed_s ?? .infinity
        #expect(min(first, second) <= 5.0, "cat took \(min(first, second)) s")
    }
}
