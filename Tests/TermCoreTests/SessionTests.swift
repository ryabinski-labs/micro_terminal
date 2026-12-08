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

    // SC-003-b (integration, negative) Spawning while other threads run Swift code never
    // yields a dead shell. The forked child used to run Swift (Array.map, closures)
    // before execve; when another thread held a runtime lock at fork time the child
    // aborted ("crashed on child side of fork pre-exec") and the session read "".
    // Oracle: 40 spawns while 2 threads keep creating new Array types all print "ok"
    @Test
    func TestSC_003_b() {
        let workers = MetadataChurn(threads: 2)
        var dead = 0
        for _ in 0..<40 {
            let session = PTYSession.start(shell: "/bin/zsh", arguments: ["-c", "echo ok"],
                                           directory: NSTemporaryDirectory())
            let output = String(decoding: session.readOutput(timeout: 3), as: UTF8.self)
            if !output.contains("ok") { dead += 1 }
            session.terminate()
        }
        workers.stop()
        #expect(dead == 0, "\(dead) of 40 spawned shells printed nothing")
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

/// Threads that keep instantiating Swift generic metadata nobody has asked for before.
/// The runtime's metadata cache is lock-free on a hit and takes a per-type lock on a
/// miss, so each step (`Nest<T>` -> `Nest<[T]>`) holds Array's cache lock, the one a
/// forked child that runs `Array.map` before execve needs.
private final class MetadataChurn: @unchecked Sendable {
    private let lock = NSLock()
    private var running = true
    private let group = DispatchGroup()

    init(threads: Int) {
        for _ in 0..<threads {
            group.enter()
            Thread.detachNewThread { [self] in
                defer { group.leave() }
                var current: any NestStep = Nest<Int>()
                var steps = 0
                // Bounded: each new type's metadata stays allocated for the process.
                while steps < 200_000 && isRunning {
                    current = current.next()
                    steps += 1
                }
            }
        }
        Thread.sleep(forTimeInterval: 0.01) // let the threads start churning
    }

    private var isRunning: Bool { lock.withLock { running } }

    func stop() {
        lock.withLock { running = false }
        group.wait()
    }
}

private protocol NestStep { func next() -> any NestStep }
private struct Nest<T>: NestStep { func next() -> any NestStep { Nest<[T]>() } }
