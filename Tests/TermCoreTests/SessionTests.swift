import Foundation
import Testing
@testable import TermCore

@Suite struct SessionTests {
    // SC-001-a (integration) Login shell is spawned on a PTY with argv0 dash-prefixed, TERM set, cwd home
    // Oracle: PTY output contains "-zsh|xterm-256color|" followed by H
    @Test
    func TestSC_001_a() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let session = PTYSession.start(shell: "/bin/zsh",
                                       arguments: ["-c", "echo \"$0|$TERM|$PWD\""],
                                       directory: home)
        defer { session.terminate() }
        let output = String(decoding: session.readOutput(timeout: 3), as: UTF8.self)
        #expect(output.contains("-zsh|xterm-256color|\(home)"))
    }

    // SC-002-a (unit) Exit status 0 closes the window
    @Test
    func TestSC_002_a() {
        #expect(ExitPolicy.action(forStatus: 0) == .close)
    }

    // SC-002-b (unit) Non-zero exit keeps the window open with a status line
    @Test
    func TestSC_002_b() {
        #expect(ExitPolicy.action(forStatus: 3) == .keepOpen("[Process exited with status 3]"))
    }

    // SC-003-a (integration, negative) Unexecutable shell falls back to /bin/zsh with a message
    @Test
    func TestSC_003_a() {
        let session = PTYSession.start(shell: "/nonexistent/sh", arguments: ["-c", "echo ok"],
                                       directory: NSTemporaryDirectory())
        defer { session.terminate() }
        let output = String(decoding: session.readOutput(timeout: 3), as: UTF8.self)
        let firstLine = output.split(whereSeparator: { $0 == "\r" || $0 == "\n" }).first.map(String.init)
        #expect(firstLine == "micro_terminal: could not start /nonexistent/sh: No such file or directory; using /bin/zsh")
        #expect(session.shellPath == "/bin/zsh")
    }

    // SC-012-a (unit) OSC 7 sets the reported working directory, percent-decoded
    @Test
    func TestSC_012_a() {
        let t = Terminal(cols: 80, rows: 24)
        t.feed("\(ESC)]7;file://mac/Users/x/My%20Dir\u{07}")
        #expect(t.reportedDirectory == "/Users/x/My Dir")
    }

    // SC-012-b (unit) New window falls back to home without OSC 7
    @Test
    func TestSC_012_b() {
        #expect(WindowDirectory.resolve(reported: nil, home: "/Users/x") == "/Users/x")
    }
}
