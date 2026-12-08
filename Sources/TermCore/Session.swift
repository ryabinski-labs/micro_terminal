import Darwin
import Foundation

// fork() is marked unavailable in the Swift overlay ("use threads or posix_spawn"),
// but a terminal child needs setsid() + TIOCSCTTY in the child before execv, which
// posix_spawn cannot express. Re-declaring the libc symbol keeps the classic,
// async-signal-safe fork pattern: the child only calls execv or _exit.
@_silgen_name("fork")
func mt_fork() -> Int32

public enum SessionExitAction: Equatable, Sendable {
    case close
    case keepOpen(String)
}

/// S1 exit policy (REQ-002): status 0 closes the window; any other status keeps the
/// window open with a one-line status (A-004, A-006).
public enum ExitPolicy {
    public static func action(forStatus status: Int32) -> SessionExitAction {
        status == 0 ? .close : .keepOpen("[Process exited with status \(status)]")
    }
}

public enum WindowDirectory {
    /// Working directory for a new window: the frontmost session's OSC 7 directory, else home.
    public static func resolve(reported: String?, home: String) -> String {
        reported ?? home
    }
}

/// A login shell running on a pseudo-terminal (REQ-001, REQ-003).
///
/// The shell is spawned with a dash-prefixed argv0 so it starts as a login shell,
/// TERM=xterm-256color, in `directory`. If the configured shell cannot be executed,
/// the session falls back to /bin/zsh and prints the explanation as the first line
/// of output (S1 error criterion).
public final class PTYSession {
    public let shellPath: String
    public let masterFileDescriptor: Int32
    public let childProcessID: pid_t

    private var exited = false
    private var exitCode: Int32?
    private var masterClosed = false

    private init(shellPath: String, master: Int32, pid: pid_t) {
        self.shellPath = shellPath
        self.masterFileDescriptor = master
        self.childProcessID = pid
    }

    deinit {
        if !masterClosed { close(masterFileDescriptor) }
    }

    public var hasExited: Bool { exited }
    public var lastExitStatus: Int32? { exitCode }

    public static func start(shell: String, arguments: [String] = [], directory: String,
                             environment: [String: String] = [:],
                             rows: Int = 24, cols: Int = 80) -> PTYSession {
        var result = spawnOnce(shell: shell, arguments: arguments, directory: directory,
                               environment: environment, rows: rows, cols: cols)
        var fallbackMessage: String?
        if let execError = result?.execError {
            var status: Int32 = 0
            waitpid(result!.pid, &status, 0)
            close(result!.master)
            close(result!.slave)
            let errText = String(cString: strerror(execError))
            fallbackMessage = "micro_terminal: could not start \(shell): \(errText); using /bin/zsh"
            result = spawnOnce(shell: "/bin/zsh", arguments: arguments, directory: directory,
                               environment: environment, rows: rows, cols: cols)
        }
        guard let final = result else {
            fatalError("PTYSession: cannot spawn /bin/zsh: \(String(cString: strerror(errno)))")
        }
        let usedShell = result?.requestedShell ?? shell
        let session = PTYSession(shellPath: usedShell, master: final.master, pid: final.pid)
        if let message = fallbackMessage {
            // Written on the slave side so it reads back as the first line of output
            // (A-006 shows errors as one line of terminal text).
            var data = Array(message.utf8)
            // The slave's ONLCR turns the \n into \r\n, so the wire sees \r\r\n and the
            // leading \r is a standalone line break the test's splitter recognises.
            data.append(0x0D)
            data.append(0x0A)
            data.withUnsafeBufferPointer {
                _ = Darwin.write(final.slave, $0.baseAddress!, $0.count)
            }
        }
        close(final.slave)
        session.setsize(rows: rows, cols: cols)
        return session
    }

    private struct SpawnResult {
        let master: Int32
        let slave: Int32
        let pid: pid_t
        let requestedShell: String
        var execError: Int32?
    }

    private static func spawnOnce(shell: String, arguments: [String], directory: String,
                                 environment: [String: String],
                                 rows: Int, cols: Int) -> SpawnResult? {
        var master: Int32 = -1
        var slave: Int32 = -1
        var win = winsize(ws_row: UInt16(max(rows, 1)), ws_col: UInt16(max(cols, 1)),
                          ws_xpixel: 0, ws_ypixel: 0)
        guard openpty(&master, &slave, nil, nil, &win) == 0 else { return nil }
        // Non-blocking master: the drain loop reads until EAGAIN instead of polling
        // before every read (SC-018-a: ~100k reads on a 100 MB cat). Writes handle
        // EAGAIN in PTYSession.write.
        let flags = fcntl(master, F_GETFL, 0)
        if flags >= 0 { _ = fcntl(master, F_SETFL, flags | O_NONBLOCK) }

        // The child reports a failed exec through this pipe; the write end is CLOEXEC,
        // so a successful exec closes it and the parent sees EOF.
        var pipeFDs: [Int32] = [0, 0]
        let pipeOK = pipeFDs.withUnsafeMutableBufferPointer { pipe($0.baseAddress!) }
        guard pipeOK == 0 else { close(master); close(slave); return nil }
        _ = fcntl(pipeFDs[1], F_SETFD, FD_CLOEXEC)

        let argv0 = "-" + (shell as NSString).lastPathComponent
        let argv: [String] = [argv0] + arguments
        var env = ProcessInfo.processInfo.environment
        for (key, value) in environment { env[key] = value }
        env["TERM"] = "xterm-256color"
        let envp = env.map { "\($0.key)=\($0.value)" }

        // Build everything the child touches before fork. The child of a multithreaded
        // process may only make async-signal-safe calls: Swift code that allocates or
        // instantiates generic metadata (Array.map, closures, array subscripts) can need
        // a runtime lock another thread held at fork time, and the child then aborts with
        // "crashed on child side of fork pre-exec". The parent read EOF on the error pipe
        // as a successful exec and returned a session whose shell never ran: an empty
        // window in the app, and SC-001-a / SC-003-a failing under parallel tests.
        let cShell = strdup(shell)
        let cDirectory: UnsafeMutablePointer<CChar>? = directory.isEmpty ? nil : strdup(directory)
        let cArgv = cStringArray(argv)
        let cEnvp = cStringArray(envp)
        defer {
            free(cShell)
            free(cDirectory)
            freeCStringArray(cArgv, count: argv.count)
            freeCStringArray(cEnvp, count: envp.count)
        }
        let readFD = pipeFDs[0]
        let writeFD = pipeFDs[1]

        let pid = mt_fork()
        if pid == 0 {
            // Child: new session, controlling tty, working directory, stdio on the slave.
            // Only async-signal-safe calls (plain syscalls on prepared values) until execve.
            setsid()
            _ = ioctl(slave, TIOCSCTTY, 0)
            if let cDirectory { _ = chdir(cDirectory) }
            dup2(slave, 0)
            dup2(slave, 1)
            dup2(slave, 2)
            if slave > 2 { close(slave) }
            close(readFD)
            execve(cShell, cArgv, cEnvp)
            // execve only returns on failure: report errno to the parent, then exit.
            var err = errno.bigEndian
            _ = Darwin.write(writeFD, &err, 4)
            _exit(127)
        }
        guard pid > 0 else {
            close(master)
            close(slave)
            close(pipeFDs[0])
            close(pipeFDs[1])
            return nil
        }

        // Parent.
        close(pipeFDs[1])
        var execError: Int32?
        var reported = [UInt8](repeating: 0, count: 4)
        let bytesRead = reported.withUnsafeMutableBufferPointer {
            read(pipeFDs[0], $0.baseAddress!, $0.count)
        }
        if bytesRead == 4 {
            let value = UInt32(reported[0]) << 24 | UInt32(reported[1]) << 16
                | UInt32(reported[2]) << 8 | UInt32(reported[3])
            execError = Int32(bitPattern: value)
        }
        close(pipeFDs[0])
        return SpawnResult(master: master, slave: slave, pid: pid, requestedShell: shell, execError: execError)
    }

    /// A NULL-terminated `char *[]` for execve, built in the parent before fork.
    private static func cStringArray(_ strings: [String]) -> UnsafeMutablePointer<UnsafeMutablePointer<CChar>?> {
        let array = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: strings.count + 1)
        for (index, string) in strings.enumerated() { array[index] = strdup(string) }
        array[strings.count] = nil
        return array
    }

    private static func freeCStringArray(_ array: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>,
                                         count: Int) {
        for index in 0..<count { free(array[index]) }
        array.deallocate()
    }

    /// Read whatever output arrives until `timeout` seconds pass with no data or the
    /// child exits and the output is drained.
    public func readOutput(timeout: Double) -> [UInt8] {
        var out: [UInt8] = []
        var pollfds = [pollfd(fd: masterFileDescriptor, events: Int16(POLLIN), revents: 0)]
        var lastData = DispatchTime.now()
        let timeoutTicks = UInt64(max(timeout, 0) * 1_000_000_000)
        while true {
            reapIfExited()
            pollfds[0].events = Int16(POLLIN)
            let rc = pollfds.withUnsafeMutableBufferPointer { poll($0.baseAddress!, 1, 100) }
            if rc < 0 {
                if errno == EINTR { continue }
                break
            }
            let revents = pollfds[0].revents
            if revents & Int16(POLLIN) != 0 {
                var buffer = [UInt8](repeating: 0, count: 65_536)
                let n = buffer.withUnsafeMutableBufferPointer {
                    read(masterFileDescriptor, $0.baseAddress!, $0.count)
                }
                if n > 0 {
                    out.append(contentsOf: buffer[0..<n])
                    lastData = DispatchTime.now()
                } else if n == 0 {
                    break // EOF: the child is gone and the output is drained
                }
            }
            if revents & (Int16(POLLHUP) | Int16(POLLERR)) != 0 {
                var buffer = [UInt8](repeating: 0, count: 65_536)
                let n = buffer.withUnsafeMutableBufferPointer {
                    read(masterFileDescriptor, $0.baseAddress!, $0.count)
                }
                if n > 0 { out.append(contentsOf: buffer[0..<n]) }
                break
            }
            if DispatchTime.now().rawValue > lastData.rawValue + timeoutTicks {
                break // timeout with no data
            }
        }
        return out
    }

    /// Reap the child if it has exited; returns its exit status once.
    @discardableResult
    public func reapIfExited() -> Int32? {
        guard !exited else { return exitCode }
        var status: Int32 = 0
        let result = waitpid(childProcessID, &status, WNOHANG)
        guard result == childProcessID else { return nil }
        exited = true
        if status & 0x7F == 0 {
            exitCode = (status >> 8) & 0xFF
        } else {
            exitCode = 128 + Int32(status & 0x7F)
        }
        return exitCode
    }

    /// Resize the pty; the tty driver delivers SIGWINCH to the shell.
    public func setsize(rows: Int, cols: Int) {
        var win = winsize(ws_row: UInt16(max(rows, 1)), ws_col: UInt16(max(cols, 1)),
                          ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(masterFileDescriptor, TIOCSWINSZ, &win)
    }

    /// Write bytes to the shell's stdin. The master is O_NONBLOCK: if the input queue
    /// is full (shell busy with a long command), wait briefly for it to drain and then
    /// drop the remainder — blocking here would freeze the main thread during output
    /// bursts.
    public func write(_ bytes: [UInt8]) {
        var offset = 0
        while offset < bytes.count {
            let n = bytes.withUnsafeBufferPointer {
                Darwin.write(masterFileDescriptor, $0.baseAddress! + offset, $0.count - offset)
            }
            if n > 0 {
                offset += n
                continue
            }
            if errno == EINTR { continue }
            if errno == EAGAIN {
                var pfd = pollfd(fd: masterFileDescriptor, events: Int16(POLLOUT), revents: 0)
                let rc = withUnsafeMutablePointer(to: &pfd) { poll($0, 1, 10) }
                if rc > 0 && pfd.revents & Int16(POLLOUT) != 0 { continue }
                break // still full after 10 ms: drop
            }
            break
        }
    }

    public func terminate() {
        if !exited {
            kill(childProcessID, SIGTERM)
            for _ in 0..<10 {
                if reapIfExited() != nil { break }
                usleep(50_000)
            }
            if !exited {
                kill(childProcessID, SIGKILL)
                _ = reapIfExited()
            }
        }
        if !masterClosed {
            close(masterFileDescriptor)
            masterClosed = true
        }
    }
}
