import AppKit
import Darwin
import TermCore
import TermUI

/// One terminal window: pty session, emulator, renderer, trim policy wiring (A-002).
/// Each window is an independent, separately trimmable unit (DL-003: no tabs).
@MainActor
final class TerminalWindowController: NSObject, NSWindowDelegate {
    let appDelegate: AppDelegate
    let store: ConfigStore
    let terminal: Terminal
    let session: PTYSession
    let window: NSWindow
    let view: TerminalView
    let windowID: Int
    /// Directory the shell was spawned in; the project fallback until the shell
    /// reports its cwd via OSC 7 (REQ-031).
    private let initialDirectory: String

    var renderer: Renderer
    var blurEnabled = false
    var backgroundAlpha: Double = 1.0

    // Activity tracking for the trim policy (A-002).
    var occludedSince: Double?
    var appInactiveSince: Double?
    var lastActivity: Double = CFAbsoluteTimeGetCurrent()
    var lastTrimReason: TrimReason?
    var lastRedrawMs: Double?
    var lastCommandStart: Double?
    var lastOutput: Double = CFAbsoluteTimeGetCurrent()
    private var didRecordFirstPrompt = false

    // Selection (absolute line indices: scrollback lines first, then screen rows).
    var selectionStart: (line: Int, col: Int)?
    var selectionEnd: (line: Int, col: Int)?

    // Scrolling: 0 = live at the bottom; N = N scrollback lines from the bottom, plus
    // `scrollFraction` points of the line above for point-precise trackpad scrolling.
    var scrollPosition = ScrollPosition()
    var scrollOffset: Int {
        get { scrollPosition.lines }
        set { scrollPosition.jump(toLines: newValue) }
    }

    private var readSource: DispatchSourceRead?
    /// Tracks the suspend/resume balance. A dispatch source must be resumed before it is
    /// cancelled/released, or libdispatch aborts with "Release of a suspended object".
    private var readSourceSuspended = false
    /// The hierarchy assigned as `window.contentView` (terminal view, or the blur
    /// container). Swapped out while miniaturized so CoreAnimation releases the
    /// backing surface — `layer.contents = nil` alone does not (SC-006-e).
    private var realContentView: NSView?
    private var trimWorkItem: DispatchWorkItem?
    private var configToken: Int?
    private var debugPanel: NSPanel?
    private var findField: NSTextField?
    private var findStatusLabel: NSTextField?
    private var findController: FindController?
    /// Reused across read events: a fresh 1 MB buffer per event was pure churn on a
    /// 100 MB cat (SC-018-a / SC-006-e footprint).
    private var readBuffer: [UInt8] = []

    // Flood-path instrumentation (SC-018-a diagnostics): accumulate where the wall
    // time of a 100 MB cat goes — read() syscalls vs terminal.feed() parsing — and
    // how many drain wakeups the main queue had to service. Dumped at EOF.
    private var floodReadNs: UInt64 = 0
    private var floodFeedNs: UInt64 = 0
    private var floodRedrawNs: UInt64 = 0
    private var floodDrainCalls = 0
    private var floodBytes = 0

    // Output redraw throttling (SC-018-a): a burst invalidates the view on every PTY
    // read event; coalescing to ~30 Hz keeps the main thread for feeding. Keystroke
    // echoes redraw immediately so typing feels instant (SC-017-a path is unaffected:
    // it drives view.display() directly).
    private static let redrawInterval: Double = 1.0 / 30.0
    private var lastOutputRedraw: Double = 0
    private var outputRedrawPending = false
    private var lastKeyWrite: Double = 0

    private func scheduleOutputRedraw() {
        let now = CFAbsoluteTimeGetCurrent()
        if now - lastKeyWrite < 0.05 {
            lastOutputRedraw = now
            view.needsDisplay = true
            return
        }
        let since = now - lastOutputRedraw
        if since >= Self.redrawInterval {
            lastOutputRedraw = now
            view.needsDisplay = true
        } else if !outputRedrawPending {
            outputRedrawPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + (Self.redrawInterval - since)) { [weak self] in
                guard let self else { return }
                self.outputRedrawPending = false
                self.lastOutputRedraw = CFAbsoluteTimeGetCurrent()
                self.view.needsDisplay = true
            }
        }
    }

    init(appDelegate: AppDelegate, cols: Int, rows: Int, directory: String) {
        self.appDelegate = appDelegate
        self.store = appDelegate.store
        self.initialDirectory = directory
        let config = store.config
        self.renderer = Renderer(fontSize: config.fontSize, fontName: config.fontName,
                                 lightTheme: config.theme == "light")
        self.terminal = Terminal(cols: cols, rows: rows, scrollbackLines: config.scrollbackLines)
        self.session = PTYSession.start(shell: AppDelegate.loginShell(), directory: directory,
                                        rows: rows, cols: cols)
        self.windowID = AppDelegate.nextWindowID
        AppDelegate.nextWindowID += 1

        let cw = Int(renderer.cellSize.width)
        let ch = Int(renderer.cellSize.height)
        // The grid is inset by TerminalView.contentPadding on every side (the renderer
        // draws inside that inset), so the content view is grid + 2*padding.
        let pad2 = 2 * TerminalView.contentPadding
        let contentSize = NSSize(width: CGFloat(cols * cw) + pad2, height: CGFloat(rows * ch) + pad2)
        window = NSWindow(contentRect: NSRect(origin: .zero, size: contentSize),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable],
                          backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 240, height: 120)
        // App name and build stamp live in the About panel, not the title bar:
        // the title carries session context (REQ-031). updateTitle() below sets it
        // before the window is shown.
        window.tabbingMode = .disallowed
        window.acceptsMouseMovedEvents = config.focusFollowsMouse
        view = TerminalView(frame: NSRect(origin: .zero, size: contentSize))

        super.init()

        window.delegate = self
        view.attach(controller: self)
        view.autoresizingMask = [.width, .height]

        blurEnabled = config.blur
        if blurEnabled {
            applyBlurAppearance()
        } else {
            // Use the same layer-composited hierarchy as the blurred window. The
            // terminal view still paints an opaque background, so the result is
            // visually identical, but NSWindow skips the extra opaque backing surface
            // (SC-005-a: ~1.4 MB).
            applyBlurAppearance()
            backgroundAlpha = 1.0
            window.isOpaque = false
            window.backgroundColor = NSColor(white: 0.1, alpha: 1)
        }

        terminal.onResponse = { [weak self] bytes in
            self?.session.write(bytes)
        }

        // PTY output.
        let source = DispatchSource.makeReadSource(fileDescriptor: session.masterFileDescriptor, queue: .main)
        source.setEventHandler { [weak self] in
            autoreleasepool {
                MainActor.assumeIsolated { self?.handlePTYReadable() }
            }
        }
        source.resume()
        readSource = source

        // Window lifecycle.
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(windowDidMiniaturize(_:)),
                           name: NSWindow.didMiniaturizeNotification, object: window)
        center.addObserver(self, selector: #selector(windowDidDeminiaturize(_:)),
                           name: NSWindow.didDeminiaturizeNotification, object: window)
        center.addObserver(self, selector: #selector(windowWillClose(_:)),
                           name: NSWindow.willCloseNotification, object: window)

        // Settings changes reach every open window (S11).
        configToken = store.subscribe { [weak self] newConfig in
            self?.applyConfigChange(newConfig)
        }

        realContentView = window.contentView
        // Persist and restore the last window size/position: AppKit saves the frame
        // under this name on move/resize/close and restores it here. The grid then
        // re-derives cols/rows from the restored content size in windowDidResize.
        // Tests must not inherit a previous test's resized frame (SC-005-a measured a
        // 700x428 window left by SC-025-g and counted 8,974 lines instead of 10,000).
        if !appDelegate.isTestMode {
            window.setFrameAutosaveName("MicroTerminalMainWindow")
        }
        syncGridToWindow()
        updateTitle()
        scheduleTrimCheck()
    }

    // MARK: - PTY I/O

    /// PTY output arrives in ~1 KB pty chunks (the line discipline's granularity), so a
    /// read source fired ~100k times on a 100 MB cat and per-event dispatch overhead
    /// dominated wall time (SC-018-a: 6.1 s vs 2.4 s of pure feed). Instead, the first
    /// arrival suspends the source and a 1 ms drain timer pulls everything buffered —
    /// ~1k dispatches per burst. Idle cost stays zero: no timer runs, the source waits.
    private var drainTimer: DispatchSourceTimer?
    /// Runs shortly after a burst of output stops: returns free malloc pages to the OS
    /// so an idle window's footprint reflects live data, not the peak of the last cat.
    private var reliefWorkItem: DispatchWorkItem?

    private func scheduleMemoryRelief() {
        reliefWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.reliefWorkItem = nil
            // Output has settled: compress the hot rows and drop render caches so an
            // idle visible window costs only what it is actually showing. No surface
            // release — the window is still on screen (A-002).
            self.terminal.scrollback.trim()
            self.renderer.clearCache()
            _ = malloc_zone_pressure_relief(nil, 0)
        }
        reliefWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: item)
    }

    private func handlePTYReadable() {
        suspendReadSource()
        let fed = drainPTY()
        if readSource != nil { // not EOF
            if fed {
                armDrainTimer()
            } else {
                resumeReadSource() // spurious wake with nothing buffered
            }
        }
    }

    private func suspendReadSource() {
        guard !readSourceSuspended else { return }
        readSource?.suspend()
        readSourceSuspended = true
    }

    private func resumeReadSource() {
        guard readSourceSuspended else { return }
        readSource?.resume()
        readSourceSuspended = false
    }

    /// Stop and release the read source. Must resume first so the suspend count is
    /// balanced — releasing a suspended dispatch source aborts the process.
    private func stopReadSource() {
        resumeReadSource()
        drainTimer?.cancel()
        drainTimer = nil
        readSource?.cancel()
        readSource = nil
    }

    private func armDrainTimer() {
        guard drainTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.setEventHandler { [weak self] in
            autoreleasepool {
                MainActor.assumeIsolated {
                    guard let self, self.drainTimer != nil else { return }
                    if !self.drainPTY() {
                        timer.cancel()
                        self.drainTimer = nil
                        self.resumeReadSource()
                        self.scheduleMemoryRelief()
                    }
                }
            }
        }
        timer.schedule(deadline: .now() + 0.001, repeating: 0.001)
        timer.resume()
        drainTimer = timer
    }

    /// Feed everything currently buffered. Returns true when data was fed (the caller
    /// keeps the drain timer armed); false when the fd is empty, at EOF, or errored.
    /// The master is O_NONBLOCK, so EAGAIN means "drained" — no poll syscall per read.
    @discardableResult
    private func drainPTY() -> Bool {
        if readBuffer.isEmpty {
            readBuffer = [UInt8](repeating: 0, count: 65_536)
        }
        var gotData = false
        var eof = false
        var readError: Int32?
        var readSec = 0.0
        var feedSec = 0.0
        // Durations must come from a monotonic clock: CFAbsoluteTimeGetCurrent is
        // wall time and steps backwards on NTP corrections and sleep/wake. One
        // negative delta made readSec < 0 and trapped the UInt64 conversion below
        // (SIGTRAP field crash on 1.0.5). CACurrentMediaTime never goes backwards
        // — the same source measureRedraw() uses.
        while true {
            let t0 = CACurrentMediaTime()
            let n = readBuffer.withUnsafeMutableBufferPointer {
                read(session.masterFileDescriptor, $0.baseAddress!, $0.count)
            }
            readSec += CACurrentMediaTime() - t0
            if n > 0 {
                let tf = CACurrentMediaTime()
                // The shell's output can allocate autoreleased Foundation/CoreText
                // objects per chunk; drain them here instead of letting the run loop
                // hold them until its next pass (memory budget, SC-005-a).
                autoreleasepool {
                    feedTerminal(readBuffer[0..<n])
                }
                feedSec += CACurrentMediaTime() - tf
                floodBytes += n
                gotData = true
            } else if n == 0 {
                eof = true // child gone and output drained
                break
            } else if errno == EINTR {
                continue
            } else if errno == EAGAIN {
                break // buffer empty right now
            } else {
                readError = errno
                break
            }
        }
        floodReadNs += UInt64(readSec * 1e9)
        floodFeedNs += UInt64(feedSec * 1e9)
        floodDrainCalls += 1
        if gotData {
            lastOutput = CFAbsoluteTimeGetCurrent()
            if !didRecordFirstPrompt {
                didRecordFirstPrompt = true
                appDelegate.recordFirstPrompt(ms: (lastOutput - appDelegate.start) * 1000)
            }
            let tr = CACurrentMediaTime()
            scheduleOutputRedraw()
            updateTitle()
            floodRedrawNs += UInt64((CACurrentMediaTime() - tr) * 1e9)
        }
        if eof {
            stopReadSource()
            dumpFloodStats()
            handleShellEnd(status: session.reapIfExited(), readError: readError)
            return false
        }
        return gotData
    }

    /// Write the flood-path split to MICROTERM_FLOODSTAT (diagnostics only).
    func dumpFloodStats() {
        guard let path = ProcessInfo.processInfo.environment["MICROTERM_FLOODSTAT"] else { return }
        let mb = Double(floodBytes) / 1_048_576.0
        let text = """
        flood_bytes=\(floodBytes) (\(String(format: "%.1f", mb)) MB) drain_calls=\(floodDrainCalls) \
        read_ms=\(String(format: "%.0f", Double(floodReadNs) / 1e6)) \
        feed_ms=\(String(format: "%.0f", Double(floodFeedNs) / 1e6)) \
        redraw_ms=\(String(format: "%.0f", Double(floodRedrawNs) / 1e6)) \
        feed_MBps=\(String(format: "%.0f", mb / (Double(floodFeedNs) / 1e9)))
        """
        try? text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    private func handleShellEnd(status: Int32?, readError: Int32?) {
        guard let status else {
            // PTY read error with no exit status (A-006).
            let text = readError.map { String(cString: strerror($0)) } ?? "unknown error"
            terminal.feed("[Session ended: \(text)]\r\n")
            view.needsDisplay = true
            return
        }
        switch ExitPolicy.action(forStatus: status) {
        case .close:
            window.close()
        case .keepOpen(let message):
            terminal.feed(Array(message.utf8))
            terminal.feed([0x0D, 0x0A])
            view.needsDisplay = true
        }
    }

    /// Feed PTY bytes and keep the scrollback viewport valid across terminal mode
    /// changes. Entering the alternate screen or enabling mouse reporting gives the
    /// pointer to the program, so a viewport left scrolled into history could never
    /// scroll back down (a suspended TUI like opencode resuming was the report).
    /// Shrinking history (a program's CSI 3 J, pressure trim, capacity change) also
    /// clamps the offset to the remaining lines.
    private func feedTerminal(_ bytes: ArraySlice<UInt8>) {
        let wasAlternate = terminal.isAlternateScreen
        let wasMouseReporting = terminal.mouseReportingEnabled
        terminal.feed(bytes)
        let enteredAlternate = terminal.isAlternateScreen && !wasAlternate
        let enabledMouseReporting = terminal.mouseReportingEnabled && !wasMouseReporting
        if enteredAlternate || enabledMouseReporting {
            scrollPosition = ScrollPosition()
        }
        clampScrollPosition()
    }

    /// Keep the saved scroll offset within the history that still exists.
    @discardableResult
    private func clampScrollPosition() -> Bool {
        let before = scrollPosition
        let maxLines = terminal.scrollback.count
        if scrollPosition.lines > maxLines {
            scrollPosition.jump(toLines: maxLines)
        }
        return scrollPosition != before
    }

    /// Whether the viewport is showing history above the live screen.
    var isScrolledBack: Bool {
        scrollPosition.lines != 0 || scrollPosition.fraction != 0
    }

    // MARK: - Keyboard

    func handleKey(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) { return } // menu shortcuts never reach the pty
        // A keystroke is aimed at the running program, so an old selection no longer
        // reflects what the user is interacting with. This is the keyboard escape
        // hatch when a mouse-reporting TUI owns the pointer (2026-12-06 report).
        clearSelection()
        if store.config.optionAsMeta && flags.contains(.option),
           let chars = event.charactersIgnoringModifiers, !chars.isEmpty {
            var bytes: [UInt8] = [0x1B]
            bytes.append(contentsOf: chars.utf8)
            session.write(bytes)
            noteActivity()
            return
        }
        switch event.keyCode {
        case 51: session.write([0x7F])                       // delete
        case 117: session.write([0x1B, 0x33, 0x7E])          // fn-delete
        case 123: session.write(arrowBytes(0x44))            // left
        case 124: session.write(arrowBytes(0x43))            // right
        case 125: session.write(arrowBytes(0x42))            // down
        case 126: session.write(arrowBytes(0x41))            // up
        case 36, 76: session.write([0x0D])                   // return / enter
        case 48: session.write([0x09])                       // tab
        case 53: session.write([0x1B])                       // escape
        case 115: session.write([0x1B, 0x5B, 0x48])          // home
        case 119: session.write([0x1B, 0x5B, 0x46])          // end
        case 116: session.write([0x1B, 0x5B, 0x35, 0x7E])    // page up
        case 121: session.write([0x1B, 0x5B, 0x36, 0x7E])    // page down
        default:
            if let chars = event.characters, !chars.isEmpty {
                session.write(Array(chars.utf8))
            }
        }
        noteActivity()
    }

    private func arrowBytes(_ final: UInt8) -> [UInt8] {
        if terminal.usesApplicationCursorKeys {
            return [0x1B, UInt8(ascii: "O"), final]
        }
        return [0x1B, UInt8(ascii: "["), final]
    }

    /// Synthetic keystroke used by the acceptance latency test (SC-017-a).
    func injectTestKey(_ character: String, keyCode: UInt16) {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                           timestamp: 0, windowNumber: window.windowNumber,
                                           context: nil, characters: character,
                                           charactersIgnoringModifiers: character,
                                           isARepeat: false, keyCode: keyCode) else { return }
        view.keyDown(with: event)
    }

    /// Insert shell-quoted paths for a file/image drop at the current prompt.
    func insertDropped(paths: [String]) {
        let bytes = FileDrop.encode(paths: paths)
        guard !bytes.isEmpty else { return }
        clearSelection()
        session.write(bytes)
        noteActivity()
        view.needsDisplay = true
    }

    func noteActivity() {
        lastActivity = CFAbsoluteTimeGetCurrent()
        lastKeyWrite = lastActivity
        scheduleTrimCheck()
    }

    // MARK: - Title

    /// Resolved once: Host.current() queries system configuration and was called on
    /// every PTY read event (SC-018-a).
    private static let cachedUserName = NSUserName()
    private static let cachedHostName = Host.current().localizedName ?? "localhost"

    private var lastTitle: String?
    /// Project label cache: the git-root walk touches the filesystem, so it runs
    /// only when the shell reports a new directory, not on every PTY drain tick.
    private var lastProjectCwd: String?
    private var cachedProject = ""

    func updateTitle() {
        let cwd = terminal.reportedDirectory ?? initialDirectory
        if cwd != lastProjectCwd {
            lastProjectCwd = cwd
            cachedProject = WindowTitle.project(in: cwd)
        }
        let title = WindowTitle.compose(project: cachedProject, oscTitle: terminal.currentTitle,
                                        user: Self.cachedUserName, host: Self.cachedHostName,
                                        cols: terminal.cols, rows: terminal.rows)
        // A 100 MB cat fires this ~1 kHz (once per drain tick); only the title
        // bar actually needs the assignment (SC-018-a main-thread margin).
        guard title != lastTitle else { return }
        lastTitle = title
        window.title = title
    }

    // MARK: - Memory trimming (A-002, REQ-006/007/008)

    func trim(reason: TrimReason) -> Int {
        let before = MemoryProbe.footprintBytes() ?? 0
        switch reason {
        case .pressureWarn:
            terminal.handlePressure(.warning)
        case .pressureCritical:
            terminal.handlePressure(.critical)
            if terminal.lastReleasedHistoryLines > 0 {
                logHistoryReleased(dropped: terminal.lastReleasedHistoryLines, windowID: windowID)
            }
        case .hidden, .appInactive, .idle:
            terminal.scrollback.trim()
        }
        if clampScrollPosition() { view.needsDisplay = true }
        renderer.clearCache()
        if reason == .hidden {
            releaseBackingSurface()
        }
        // Freed caches and sealed blocks stay dirty inside the malloc zones; telling the
        // allocator about the pressure returns those pages (SC-006-e hidden budget).
        // Repeat: one pass releases the free lists, later passes coalesce and release the
        // pages a single pass leaves behind (SC-005-a sample stability).
        var released = 0
        for _ in 0..<3 { released += malloc_zone_pressure_relief(nil, 0) }
        dumpMemStat(reason: reason, before: before, reliefReleased: released)
        lastTrimReason = reason
        let after = MemoryProbe.footprintBytes() ?? before
        return max(0, Int((Int64(before) - Int64(after)) / 1024))
    }

    /// Temporary SC-006-e forensics: written when MICROTERM_MEMSTAT points at a file.
    private func dumpMemStat(reason: TrimReason, before: UInt64?, reliefReleased: Int) {
        guard let path = ProcessInfo.processInfo.environment["MICROTERM_MEMSTAT"] else { return }
        let sb = terminal.scrollback
        let text = """
        trim reason=\(reason.rawValue) footprint_before_mb=\(before.map { Double($0) / 1048576 } ?? -1) \
        relief_released_kb=\(reliefReleased / 1024) scrollback_count=\(sb.count) \
        scrollback_storage_kb=\(sb.storageBytes / 1024) scrollback_hot_kb=\(sb.hotBytes / 1024) \
        cached_glyphs=\(renderer.cachedGlyphCount)
        """
        guard let data = text.data(using: .utf8) else { return }
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }

    private func releaseBackingSurface() {
        detachContent()
        // Drop pending commit buffers so orphaned surfaces are released with the
        // transaction (SC-006-e hidden budget). AppKit's deferred display handles
        // flushing the graphics context; flushIfNeeded() is deprecated since 10.14.
        CATransaction.flush()
    }

    private func scheduleTrimCheck() {
        trimWorkItem?.cancel()
        let now = CFAbsoluteTimeGetCurrent()
        var nextCheck = now + TrimPolicy.idleThreshold
        // Only a threshold still in the future can pull the check earlier. Once a
        // threshold has passed, min() would keep selecting the past time and the
        // max(now) clamp would re-fire the check immediately — a tight trim storm
        // (SC-006-e: thousands of trims/sec churning the malloc zones while hidden).
        if let since = occludedSince {
            let hiddenCheck = since + TrimPolicy.hiddenThreshold
            if hiddenCheck > now {
                nextCheck = min(nextCheck, hiddenCheck)
            }
        }
        if let since = appInactiveSince {
            let inactiveCheck = since + TrimPolicy.appInactiveThreshold
            if inactiveCheck > now {
                nextCheck = min(nextCheck, inactiveCheck)
            }
        }
        let item = DispatchWorkItem { [weak self] in
            self?.trimCheckFired()
        }
        trimWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + (nextCheck - now), execute: item)
    }

    /// Called by app-lifecycle observers (app hidden/inactive) to re-arm the trim timer.
    func scheduleTrimCheckPublic() {
        scheduleTrimCheck()
    }

    /// Config warnings are shown as the first lines of the first window (S11 error, A-006).
    func feedConfigWarning(_ warning: String) {
        terminal.feed(Array(warning.utf8))
        terminal.feed([0x0D, 0x0A])
        view.needsDisplay = true
    }

    private func trimCheckFired() {
        let now = CFAbsoluteTimeGetCurrent()
        let activity = WindowActivity(occludedSince: occludedSince, appInactiveSince: appInactiveSince,
                                      lastActivity: lastActivity)
        if case .full(_, let reason) = appDelegate.trimPolicy.decide(activity, now: now) {
            let freedKB = trim(reason: reason)
            logTrimLine("trim reason=\(reason.rawValue) freed_kb=\(freedKB) window_id=\(windowID)")
        }
        scheduleTrimCheck()
    }

    @objc func windowDidMiniaturize(_ notification: Notification) {
        occludedSince = CFAbsoluteTimeGetCurrent()
        detachContent()
        scheduleTrimCheck()
    }

    @objc func windowDidDeminiaturize(_ notification: Notification) {
        occludedSince = nil
        attachContent()
        measureRedraw()
        scheduleTrimCheck()
    }

    /// A miniaturized window keeps its backing surface owned unless the view
    /// hierarchy leaves the window: CoreAnimation only releases surfaces of
    /// detached layers (`layer.contents = nil` alone does not free them —
    /// SC-006-e hidden budget). Swapping the contentView out forces the release.
    private func detachContent() {
        guard let root = realContentView, window.contentView === root else { return }
        window.contentView = NSView(frame: window.contentLayoutRect)
        view.layer?.contents = nil
    }

    private func attachContent() {
        guard let root = realContentView, window.contentView !== root else { return }
        window.contentView = root
    }

    func measureRedraw() {
        let t0 = CACurrentMediaTime()
        view.display()
        lastRedrawMs = (CACurrentMediaTime() - t0) * 1000
    }

    /// Restore a minimized window and measure the redraw (SC-006-e).
    func showAndMeasure() {
        let t0 = CACurrentMediaTime()
        window.deminiaturize(nil)
        attachContent() // the deminiaturize notification may arrive after this returns
        view.display()
        lastRedrawMs = (CACurrentMediaTime() - t0) * 1000
        occludedSince = nil
        scheduleTrimCheck()
    }

    @objc func windowWillClose(_ notification: Notification) {
        stopReadSource()
        trimWorkItem?.cancel()
        if let token = configToken { store.unsubscribe(token) }
        session.terminate()
        appDelegate.removeWindow(self)
    }

    // MARK: - Window delegate

    func windowDidResize(_ notification: Notification) {
        syncGridToWindow()
    }

    private func syncGridToWindow() {
        let cw = Int(renderer.cellSize.width)
        let ch = Int(renderer.cellSize.height)
        let content = window.contentLayoutRect.size
        let pad2 = 2 * TerminalView.contentPadding
        let newCols = max(1, Int((content.width - pad2) / CGFloat(cw)))
        let newRows = max(1, Int((content.height - pad2) / CGFloat(ch)))
        guard newCols != terminal.cols || newRows != terminal.rows else { return }
        terminal.resize(cols: newCols, rows: newRows)
        session.setsize(rows: newRows, cols: newCols)
        view.needsDisplay = true
        updateTitle()
    }

    // MARK: - Config changes (S11)

    private func applyConfigChange(_ newConfig: Config) {
        let needsNewRenderer = newConfig.fontSize != renderer.fontSize
            || newConfig.fontName != renderer.fontName
            || (newConfig.theme == "light") != (renderer.defaultBackground.r > 128)
        if needsNewRenderer {
            renderer = Renderer(fontSize: newConfig.fontSize, fontName: newConfig.fontName,
                                lightTheme: newConfig.theme == "light")
            refitWindow()
        }
        if newConfig.scrollbackLines != terminal.scrollback.capacityLines {
            terminal.clearScrollback(scrollbackLines: newConfig.scrollbackLines)
            scrollOffset = 0
        }
        window.acceptsMouseMovedEvents = newConfig.focusFollowsMouse
        view.needsDisplay = true
    }

    func changeFontSize(by delta: Double) {
        let new = min(max(renderer.fontSize + delta, 6), 72)
        renderer = Renderer(fontSize: new, fontName: store.config.fontName,
                            lightTheme: store.config.theme == "light")
        refitWindow()
        view.needsDisplay = true
    }

    private func refitWindow() {
        let cw = Int(renderer.cellSize.width)
        let ch = Int(renderer.cellSize.height)
        let contentRect = NSRect(x: 0, y: 0,
                                 width: CGFloat(terminal.cols * cw) + 2 * TerminalView.contentPadding,
                                 height: CGFloat(terminal.rows * ch) + 2 * TerminalView.contentPadding)
        let frameRect = window.frameRect(forContentRect: contentRect)
        var origin = window.frame.origin
        // Keep the top-left corner stable while the window grows or shrinks.
        origin.y += window.frame.height - frameRect.height
        var newFrame = frameRect
        newFrame.origin = origin
        window.setFrame(newFrame, display: true, animate: false)
    }

    private func applyBlurAppearance() {
        let appearance = WindowAppearance(config: store.config)
        backgroundAlpha = appearance.isTranslucent ? appearance.opacity : 1.0
        window.isOpaque = !appearance.isTranslucent
        window.backgroundColor = appearance.isTranslucent ? NSColor(white: 0, alpha: 0.01) : NSColor(white: 0.1, alpha: 1)
        let container = NSView(frame: window.contentRect(forFrameRect: window.frame))
        let effect = NSVisualEffectView(frame: container.bounds)
        effect.autoresizingMask = [.width, .height]
        effect.material = .underWindowBackground
        effect.blendingMode = .behindWindow
        effect.state = .followsWindowActiveState
        container.addSubview(effect)
        view.frame = container.bounds
        container.addSubview(view)
        window.contentView = container
    }

    // MARK: - Hover focus

    /// Focus follows the pointer when enabled (Settings > Focus follows mouse).
    /// Hovering another terminal window makes it key and gives the terminal view first
    /// responder so typing lands in that shell immediately.
    func focusOnHover() {
        guard store.config.focusFollowsMouse, !window.isMiniaturized,
              NSApp.modalWindow == nil else { return }
        if NSApp.isActive && window.isKeyWindow { return }
        // Do not steal focus in the middle of a drag from another window.
        guard NSEvent.pressedMouseButtons == 0 else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        if findField == nil || window.firstResponder !== findField {
            window.makeFirstResponder(view)
        }
    }

    // MARK: - Scrolling and selection

    var topVisibleLine: Int {
        max(0, terminal.scrollback.count - scrollOffset)
    }

    /// How far, in whole points, the content is drawn below the line grid: the partly
    /// revealed line above `topVisibleLine`. Whole points keep glyphs crisp on the
    /// 1x backing layer.
    var scrollShift: CGFloat {
        let ch = CGFloat(max(1, Int(renderer.cellSize.height)))
        return min(CGFloat(scrollPosition.fraction).rounded(), ch)
    }

    func scroll(by lines: Int) {
        scroll(byPoints: Double(lines) * Double(max(1, Int(renderer.cellSize.height))))
    }

    /// Point-precise scrollback scroll (REQ-029). Positive = toward older lines.
    func scroll(byPoints points: Double) {
        let before = scrollPosition
        scrollPosition.scroll(byPoints: points,
                              lineHeight: Double(max(1, Int(renderer.cellSize.height))),
                              maxLines: terminal.scrollback.count)
        if scrollPosition != before { view.needsDisplay = true }
    }

    /// Alternate-screen scrolling without mouse reporting (less, man): Terminal.app's
    /// "Scroll alternate screen" sends one Up or Down arrow per line scrolled.
    func sendScrollArrows(_ steps: Int) {
        guard steps != 0 else { return }
        let one = arrowBytes(steps > 0 ? 0x41 : 0x42)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(one.count * abs(steps))
        for _ in 0..<abs(steps) { bytes += one }
        session.write(bytes)
    }

    /// The line drawn partly above the grid while `scrollShift > 0`.
    func lineAboveViewport() -> Line {
        let index = topVisibleLine - 1
        guard index >= 0, index < terminal.scrollback.count else { return Line() }
        return terminal.scrollback.line(index)
    }

    func visibleLines() -> [Line] {
        let sbCount = terminal.scrollback.count
        let top = topVisibleLine
        var lines: [Line] = []
        lines.reserveCapacity(terminal.rows)
        for index in top..<min(top + terminal.rows, sbCount + terminal.rows) {
            if index < sbCount {
                lines.append(terminal.scrollback.line(index))
            } else {
                lines.append(terminal.line(row: index - sbCount))
            }
        }
        return lines
    }

    func lineIsWrapped(_ lineIndex: Int) -> Bool {
        let sbCount = terminal.scrollback.count
        if lineIndex < sbCount {
            return terminal.scrollback.line(lineIndex).wrapped
        }
        return terminal.line(row: lineIndex - sbCount).wrapped
    }

    /// Plain text of the current selection: trailing spaces trimmed, soft-wrapped
    /// lines joined (S7, SC-010-a rules across the whole virtual buffer).
    private func lineText(at lineIndex: Int) -> String {
        if lineIndex < terminal.scrollback.count {
            return terminal.scrollback.line(lineIndex).text
        }
        return terminal.line(row: lineIndex - terminal.scrollback.count).text
    }

    /// Drop the current selection and repaint so the blue highlight disappears.
    func clearSelection() {
        guard selectionStart != nil || selectionEnd != nil else { return }
        selectionStart = nil
        selectionEnd = nil
        view.needsDisplay = true
    }

    /// Double-click: select the whitespace-delimited word under the pointer.
    func selectWord(atLine line: Int, column: Int) {
        let text = lineText(at: line)
        guard let range = SelectionGeometry.wordRange(in: text, atColumn: column) else {
            selectionStart = (line: line, col: column)
            selectionEnd = (line: line, col: column)
            view.needsDisplay = true
            return
        }
        selectionStart = (line: line, col: range.lowerBound)
        selectionEnd = (line: line, col: max(range.lowerBound, range.upperBound - 1))
        view.needsDisplay = true
    }

    /// Triple-click: select the whole line.
    func selectLine(atLine line: Int) {
        let text = lineText(at: line)
        guard let range = SelectionGeometry.lineRange(in: text) else {
            selectionStart = (line: line, col: 0)
            selectionEnd = (line: line, col: 0)
            view.needsDisplay = true
            return
        }
        selectionStart = (line: line, col: 0)
        selectionEnd = (line: line, col: max(0, range.upperBound - 1))
        view.needsDisplay = true
    }

    /// Plain text of the current selection: trailing spaces trimmed, soft-wrapped
    /// lines joined (S7, SC-010-a rules across the whole virtual buffer).
    func copySelection() {
        guard let start = selectionStart, let end = selectionEnd else { return }
        var first = start, last = end
        if first.line > last.line || (first.line == last.line && first.col > last.col) {
            swap(&first, &last)
        }
        var parts: [String] = []
        for lineIndex in first.line...last.line {
            let scalars = Array(lineText(at: lineIndex).unicodeScalars)
            let from = lineIndex == first.line ? min(first.col, scalars.count) : 0
            let to = lineIndex == last.line ? min(last.col + 1, scalars.count) : scalars.count
            var piece = ""
            if from < to {
                for scalar in scalars[from..<to] { piece.unicodeScalars.append(scalar) }
            }
            while piece.hasSuffix(" ") { piece.removeLast() }
            parts.append(piece)
        }
        var result = ""
        for (i, part) in parts.enumerated() {
            if i > 0 && !lineIsWrapped(first.line + i - 1) { result += "\n" }
            result += part
        }
        while result.hasSuffix("\n") { result.removeLast() }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(result, forType: .string)
    }

    func pasteClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        clearSelection()
        session.write(terminal.encodePaste(text))
        noteActivity()
    }

    func selectAll() {
        // Select the whole virtual buffer, not just the visible screen (Cmd-A then
        // Cmd-C should copy the scrollback too).
        selectionStart = (line: 0, col: 0)
        selectionEnd = (line: terminal.scrollback.count + terminal.rows - 1,
                        col: terminal.cols - 1)
        view.needsDisplay = true
    }

    func clearScrollback() {
        terminal.clearScrollback(scrollbackLines: store.config.scrollbackLines)
        scrollOffset = 0
        view.needsDisplay = true
    }

    // MARK: - Find (S10)

    func toggleFindBar() {
        if findField != nil {
            hideFindBar()
        } else {
            showFindBar()
        }
    }

    private func showFindBar() {
        findController = FindController(scrollback: terminal.scrollback, topLine: topVisibleLine)
        let field = NSTextField(frame: NSRect(x: view.bounds.width - 240, y: view.bounds.height - 32,
                                              width: 180, height: 22))
        field.placeholderString = "Find"
        field.font = NSFont.systemFont(ofSize: 12)
        field.target = self
        field.action = #selector(findNextAction(_:))
        field.delegate = self
        findField = field
        let status = NSTextField(labelWithString: "")
        status.font = NSFont.systemFont(ofSize: 11)
        status.textColor = .lightGray
        status.frame = NSRect(x: view.bounds.width - 58, y: view.bounds.height - 30, width: 56, height: 18)
        findStatusLabel = status
        view.addSubview(field)
        view.addSubview(status)
        view.window?.makeFirstResponder(field)
    }

    private func hideFindBar() {
        findField?.removeFromSuperview()
        findField = nil
        findStatusLabel?.removeFromSuperview()
        findStatusLabel = nil
        findController = nil
        view.window?.makeFirstResponder(view)
        view.needsDisplay = true
    }

    @objc private func findNextAction(_ sender: NSTextField) {
        findController?.next()
        if let match = findController?.currentMatch {
            scrollToMatch(match)
        }
        updateFindStatus()
        view.needsDisplay = true
    }

    private func updateFindStatus() {
        findStatusLabel?.stringValue = findController?.status ?? ""
    }

    func findChanged(_ text: String) {
        findController?.find(text)
        updateFindStatus()
        view.needsDisplay = true
    }

    func scrollToMatch(_ match: SearchMatch) {
        let targetTop = min(max(0, match.line - terminal.rows / 2), terminal.scrollback.count)
        scrollOffset = max(0, terminal.scrollback.count - targetTop)
        view.needsDisplay = true
    }

    var currentFindMatch: SearchMatch? { findController?.currentMatch }

    // MARK: - Debug readout (Option-Cmd-M, PRD §6)

    func toggleDebugOverlay() {
        if let panel = debugPanel {
            panel.orderOut(nil)
            debugPanel = nil
            return
        }
        let origin = window.frame.origin
        let panel = NSPanel(contentRect: NSRect(x: origin.x + 24, y: origin.y + window.frame.height - 150,
                                                width: 380, height: 130),
                            styleMask: [.titled, .closable], backing: .buffered, defer: true)
        panel.title = "Debug"
        let scroll = NSScrollView(frame: panel.contentView?.bounds ?? .zero)
        scroll.autoresizingMask = [.width, .height]
        let textView = NSTextView(frame: scroll.bounds)
        textView.isEditable = false
        textView.string = debugText()
        scroll.documentView = textView
        panel.contentView?.addSubview(scroll)
        panel.makeKeyAndOrderFront(nil)
        debugPanel = panel
    }

    private func debugText() -> String {
        let footprint = Double(MemoryProbe.footprintBytes() ?? 0) / 1_048_576
        let sb = terminal.scrollback
        let hot = Double(sb.hotBytes) / 1024
        let compressed = Double(max(0, sb.storageBytes - sb.hotBytes)) / 1024
        return """
        footprint: \(String(format: "%.1f", footprint)) MB
        scrollback: \(sb.count) lines, hot \(String(format: "%.1f", hot)) KB, compressed \(String(format: "%.1f", compressed)) KB
        glyph cache: \(renderer.cachedGlyphCount)
        last trim: \(lastTrimReason?.rawValue ?? "none")
        """
    }
}

extension TerminalWindowController: NSTextFieldDelegate {
    func controlTextDidChange(_ notification: Notification) {
        if let field = notification.object as? NSTextField, field === findField {
            findChanged(field.stringValue)
        }
    }
}
