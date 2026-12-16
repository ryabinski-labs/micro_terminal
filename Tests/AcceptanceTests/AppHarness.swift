import Darwin
import Foundation
import TermCore

/// Launches the built MicroTerminal binary in test mode and reads its JSON report.
///
/// Test-mode contract the app must implement (env vars):
///   MICROTERM_TEST_SCRIPT  JSON array of steps, run in order; the app opens no default window.
///     {"op":"open_window","cols":120,"rows":40}  open a 900x600-point window
///       optional "directory": spawn the shell there instead of home (SC-031-d)
///     {"op":"run","window":0,"command":"..."}   type a command + Return into a window's shell
///     {"op":"wait_idle","window":0,"seconds":5}  wait until no output for `seconds`
///     {"op":"minimize","window":0} / {"op":"show","window":0}
///     {"op":"wait","seconds":15}
///     {"op":"type","window":0,"count":200}       synthetic keystrokes, latency recorded
///     {"op":"mark","name":"..."}                 record footprint + window stats under `name`,
///                                                including the window title and subtitle
///     {"op":"hold"}                              stay alive until terminated
///   MICROTERM_TEST_REPORT  path of the JSON report the app writes after each step.
///   MICROTERM_CONFIG_PATH  config file to use instead of ~/.config/micro_terminal/config.
struct AppReport: Decodable {
    struct Mark: Decodable {
        let footprint_bytes: UInt64
        let scrollback_lines: [Int]?
        let redraw_ms: Double?
        let elapsed_s: Double?
        let drag_types: [String]?
        let has_selection: Bool?
        let scroll_lines: Int?
        let scroll_fraction: Double?
        let is_key: Bool?
        let first_responder: Bool?
        let focus_follows_mouse: Bool?
        let cell_height: Int?
        let visible_text: String?
        let title: String?
        let subtitle: String?
    }
    let first_prompt_ms: Double?
    let marks: [String: Mark]?
    let keystroke_latency_ms: [Double]?
    let copied_text: String?
    let done: Bool?
}

final class AppHarness {
    let process = Process()
    let reportURL: URL
    /// The app under test is the RELEASE binary. The PRD §13 guardrails (A-008) describe
    /// the shipping product, and a debug build runs ~15x slower without the optimizer or
    /// inlining — SC-018-a's 100 MB cat in ≤ 4 s is unmeetable in debug by design.
    /// Build it first: `swift build -c release`.
    static let binary = repoRoot.appendingPathComponent(".build/release/MicroTerminal")

    init(script: [[String: Any]]? = nil, config: String? = nil) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("microterm-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        reportURL = dir.appendingPathComponent("report.json")
        var env = ProcessInfo.processInfo.environment
        // Swift Testing injects DYLD paths into Xcode's toolchain and the debug build
        // products. The app under test must run against the same system frameworks as
        // the shipped app (and the same memory profile); a toolchain Swift runtime made
        // the 40 MB footprint scenario read ~1.5 MB high and flaky.
        for key in ["DYLD_LIBRARY_PATH", "DYLD_FRAMEWORK_PATH", "DYLD_INSERT_LIBRARIES"] {
            env.removeValue(forKey: key)
        }
        env["MICROTERM_TEST_REPORT"] = reportURL.path
        if let script {
            env["MICROTERM_TEST_SCRIPT"] = String(decoding: try JSONSerialization.data(withJSONObject: script), as: UTF8.self)
        }
        if let config {
            let configURL = dir.appendingPathComponent("config")
            try config.write(to: configURL, atomically: true, encoding: .utf8)
            env["MICROTERM_CONFIG_PATH"] = configURL.path
        }
        // Isolate the login shell's startup files. The memory scenarios measure the
        // terminal's 10,000-line workload; the maintainer's zsh theme can load a Nerd
        // Font for its prompt glyphs (CoreText cascade), which adds ~10 MB and made the
        // sample depend on the machine. The shell, argv0, and TERM are unchanged.
        let zshDir = dir.appendingPathComponent("zsh")
        try FileManager.default.createDirectory(at: zshDir, withIntermediateDirectories: true)
        for file in [".zshenv", ".zprofile", ".zshrc"] {
            try "".write(to: zshDir.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
        env["ZDOTDIR"] = zshDir.path
        process.executableURL = Self.binary
        process.environment = env
        try process.run()
    }

    var pid: pid_t { process.processIdentifier }

    /// Poll the report until `condition` holds or `timeout` passes.
    func waitForReport(timeout: Double, until condition: (AppReport) -> Bool) -> AppReport? {
        let deadline = Date().addingTimeInterval(timeout)
        var last: AppReport?
        while Date() < deadline {
            if let data = try? Data(contentsOf: reportURL),
               let report = try? JSONDecoder().decode(AppReport.self, from: data) {
                last = report
                if condition(report) { return report }
            }
            if !process.isRunning { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return last.flatMap { condition($0) ? $0 : nil }
    }

    /// Footprint in MB via the `footprint` tool (same number as MemoryProbe), nil if not running.
    func footprintMB() -> Double? {
        guard process.isRunning else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/footprint")
        p.arguments = ["-p", "\(pid)"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        guard (try? p.run()) != nil else { return nil }
        p.waitUntilExit()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard let range = out.range(of: #"Footprint:\s+([0-9.]+)\s+(KB|MB|GB)"#, options: .regularExpression) else { return nil }
        let parts = out[range].split(whereSeparator: { $0 == " " })
        guard parts.count >= 3, let value = Double(parts[1]) else { return nil }
        switch parts[2] { case "KB": return value / 1024; case "GB": return value * 1024; default: return value }
    }

    func terminate() {
        guard process.isRunning else { return }
        process.terminate()
        // Wait for the process to actually exit so the next scenario does not start a
        // second instance while the WindowServer still holds the previous one's surfaces
        // (memory scenarios measure a single app; overlapping instances add ~2 MB).
        let deadline = Date().addingTimeInterval(5)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
    }
}

func mb(_ bytes: UInt64?) -> Double { bytes.map { Double($0) / 1_048_576 } ?? .infinity }

/// Writes a 10,000-line, 120-column text file for the memory scenarios.
func tenThousandLineFile() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("microterm-10k.txt")
    let lines = try fixtureLines()
    try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    return url
}

func run(_ path: String, _ args: [String], env: [String: String] = [:]) -> (status: Int32, output: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.environment = ProcessInfo.processInfo.environment.merging(env) { $1 }
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    guard (try? p.run()) != nil else { return (-1, "could not launch \(path)") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
}
