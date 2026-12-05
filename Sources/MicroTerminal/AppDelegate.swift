import AppKit
import Darwin
import TermCore
import TermUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static private(set) var shared: AppDelegate?
    static var nextWindowID = 1000

    let start: CFAbsoluteTime
    let store: ConfigStore
    let configWarnings: [String]
    let configPath: String
    let isTestMode: Bool
    var windows: [TerminalWindowController] = []

    let trimPolicy = TrimPolicy()
    private var pressureSource: DispatchSourceMemoryPressure?
    /// Test-only warning injector (SIGUSR1) so CI does not need passwordless sudo.
    private var testPressureSource: DispatchSourceSignal?
    private var settingsController: SettingsWindowController?
    private var testRunner: TestRunner?
    private var firstWindowShown = false

    init(start: CFAbsoluteTime) {
        self.start = start
        let environment = ProcessInfo.processInfo.environment
        isTestMode = environment["MICROTERM_TEST_SCRIPT"] != nil
        let path = environment["MICROTERM_CONFIG_PATH"]
            ?? NSHomeDirectory() + "/.config/micro_terminal/config"
        configPath = path
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        let parsed = Config.parse(text)
        store = ConfigStore(config: parsed.config)
        configWarnings = parsed.warnings
        super.init()
        AppDelegate.shared = self
        store.subscribe { [weak self] _ in
            self?.saveConfig()
        }
    }

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenus()
        setupPressureSource()
        observeAppLifecycle()
        if isTestMode, let script = ProcessInfo.processInfo.environment["MICROTERM_TEST_SCRIPT"] {
            // The memory scenarios measure one active window. Without activating, the
            // test runner can keep the app inactive and the WindowServer may skip the
            // window's backing surface entirely (28 MB vs 42 MB, SC-005-a).
            NSApp.activate(ignoringOtherApps: true)
            let runner = TestRunner(appDelegate: self)
            testRunner = runner
            runner.run(scriptJSON: script)
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        // S1: a 900x600-point window with the login shell in the home directory.
        openWindow(frameWidth: 900, frameHeight: 600,
                   directory: WindowDirectory.resolve(reported: nil, home: NSHomeDirectory()))
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !isTestMode
    }

    // MARK: - Windows

    @discardableResult
    func openWindow(cols: Int, rows: Int, directory: String) -> TerminalWindowController {
        let controller = TerminalWindowController(appDelegate: self, cols: cols, rows: rows,
                                                  directory: directory)
        windows.append(controller)
        controller.window.makeKeyAndOrderFront(nil)
        controller.window.makeFirstResponder(controller.view)
        if !firstWindowShown {
            firstWindowShown = true
            for warning in configWarnings {
                controller.feedConfigWarning(warning)
            }
        }
        return controller
    }

    /// Open a window whose *frame* fills the given size in points. PRD budgets (S3, S4)
    /// are defined at a 900x600 window, so tests and the default launch size the window
    /// in points rather than in cells — cell size varies with the configured font.
    @discardableResult
    func openWindow(frameWidth: Double, frameHeight: Double, directory: String)
    -> TerminalWindowController {
        let renderer = Renderer(fontSize: store.config.fontSize, fontName: store.config.fontName)
        let cw = max(1.0, renderer.cellSize.width)
        let ch = max(1.0, renderer.cellSize.height)
        let style: NSWindow.StyleMask = [.titled, .closable, .resizable, .miniaturizable]
        let content = NSWindow.contentRect(
            forFrameRect: NSRect(x: 0, y: 0, width: frameWidth, height: frameHeight),
            styleMask: style)
        let pad2 = 2 * TerminalView.contentPadding
        let cols = max(1, Int((content.width - pad2) / cw))
        let rows = max(1, Int((content.height - pad2) / ch))
        return openWindow(cols: cols, rows: rows, directory: directory)
    }

    /// S9: Cmd-N opens a new window in the frontmost window's OSC 7 directory, else home.
    @objc func newWindow(_ sender: Any?) {
        let frontmost = NSApp.keyWindow?.delegate as? TerminalWindowController
            ?? windows.last
        let directory = WindowDirectory.resolve(reported: frontmost?.terminal.reportedDirectory,
                                                home: NSHomeDirectory())
        let cols = frontmost?.terminal.cols ?? 120
        let rows = frontmost?.terminal.rows ?? 40
        openWindow(cols: cols, rows: rows, directory: directory)
    }

    @objc func closeWindow(_ sender: Any?) {
        if let keyWindow = NSApp.keyWindow,
           let controller = keyWindow.delegate as? TerminalWindowController {
            controller.window.close()
        } else {
            windows.last?.window.close()
        }
    }

    func removeWindow(_ controller: TerminalWindowController) {
        windows.removeAll { $0 === controller }
    }

    func recordFirstPrompt(ms: Double) {
        testRunner?.recordFirstPrompt(ms: ms)
    }

    // MARK: - Config

    private func saveConfig() {
        let directory = (configPath as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let text = store.config.serialized() + "\n"
        try? text.write(toFile: configPath, atomically: true, encoding: .utf8)
    }

    @objc func openSettings(_ sender: Any?) {
        if settingsController == nil {
            settingsController = SettingsWindowController.open(store: store)
        }
        guard let controller = settingsController else { return }
        controller.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func showAbout(_ sender: Any?) {
        NSApp.orderFrontStandardAboutPanel(nil)
    }

    @objc func makeBigger(_ sender: Any?) {
        for window in windows { window.changeFontSize(by: 1) }
    }

    @objc func makeSmaller(_ sender: Any?) {
        for window in windows { window.changeFontSize(by: -1) }
    }

    // MARK: - Memory pressure (S5, REQ-007/008)

    private func setupPressureSource() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.handlePressureEvent(source: source)
            }
        }
        source.resume()
        pressureSource = source
        if isTestMode { setupTestPressureSignal() }
    }

    private func handlePressureEvent(source: DispatchSourceMemoryPressure) {
        let data = source.data
        respond(to: data.contains(.critical) ? .critical : .warning)
    }

    /// Test seam: a SIGUSR1 warning enters the same response path as a real
    /// DispatchSourceMemoryPressure warning, so the acceptance test can run on CI
    /// without passwordless `sudo memory_pressure` (SC-007-b).
    private func setupTestPressureSignal() {
        signal(SIGUSR1, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.respond(to: .warning) }
        }
        source.resume()
        testPressureSource = source
    }

    private func respond(to level: PressureLevel) {
        let reason: TrimReason = level == .warning ? .pressureWarn : .pressureCritical
        let t0 = CFAbsoluteTimeGetCurrent()
        // Full trim on every window within 1 second (A-002), one log line each (S5).
        for window in windows {
            let freedKB = window.trim(reason: reason)
            logTrimLine("trim reason=\(reason.rawValue) freed_kb=\(freedKB) window_id=\(window.windowID)")
        }
        if isTestMode {
            testRunner?.recordPressureMark(level: level, elapsed: CFAbsoluteTimeGetCurrent() - t0)
        }
    }

    // MARK: - App lifecycle -> window activity (A-002)

    private func observeAppLifecycle() {
        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = CFAbsoluteTimeGetCurrent()
                for window in self.windows {
                    window.appInactiveSince = now
                    window.scheduleTrimCheckPublic()
                }
            }
        }
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = CFAbsoluteTimeGetCurrent()
                for window in self.windows {
                    window.appInactiveSince = nil
                    window.lastActivity = now
                    window.scheduleTrimCheckPublic()
                }
            }
        }
        center.addObserver(forName: NSApplication.didHideNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = CFAbsoluteTimeGetCurrent()
                for window in self.windows {
                    window.occludedSince = now
                    window.scheduleTrimCheckPublic()
                }
            }
        }
        center.addObserver(forName: NSApplication.didUnhideNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = CFAbsoluteTimeGetCurrent()
                for window in self.windows {
                    window.occludedSince = nil
                    window.lastActivity = now
                    window.scheduleTrimCheckPublic()
                }
            }
        }
    }

    // MARK: - Menus (PRD §6)

    private func buildMenus() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About micro_terminal", action: #selector(showAbout(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Settings…", action: #selector(openSettings(_:)), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit micro_terminal", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu

        let shellMenuItem = NSMenuItem()
        mainMenu.addItem(shellMenuItem)
        let shellMenu = NSMenu(title: "Shell")
        shellMenu.addItem(withTitle: "New Window", action: #selector(newWindow(_:)), keyEquivalent: "n")
        shellMenu.addItem(withTitle: "Close Window", action: #selector(closeWindow(_:)), keyEquivalent: "w")
        shellMenuItem.submenu = shellMenu

        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Copy", action: #selector(TerminalView.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(TerminalView.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(TerminalView.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Find…", action: #selector(TerminalView.findText(_:)), keyEquivalent: "f")
        editMenu.addItem(withTitle: "Clear Scrollback", action: #selector(TerminalView.clearScrollback(_:)), keyEquivalent: "k")
        editMenuItem.submenu = editMenu

        let viewMenuItem = NSMenuItem()
        mainMenu.addItem(viewMenuItem)
        let viewMenu = NSMenu(title: "View")
        viewMenu.addItem(withTitle: "Bigger", action: #selector(makeBigger(_:)), keyEquivalent: "+")
        viewMenu.addItem(withTitle: "Smaller", action: #selector(makeSmaller(_:)), keyEquivalent: "-")
        viewMenuItem.submenu = viewMenu

        let windowMenuItem = NSMenuItem()
        mainMenu.addItem(windowMenuItem)
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenuItem.submenu = windowMenu
        NSApp.windowsMenu = windowMenu

        let helpMenuItem = NSMenuItem()
        mainMenu.addItem(helpMenuItem)
        let helpMenu = NSMenu(title: "Help")
        helpMenu.addItem(withTitle: "micro_terminal Help", action: #selector(NSApplication.showHelp(_:)), keyEquivalent: "?")
        helpMenuItem.submenu = helpMenu
        NSApp.helpMenu = helpMenu

        NSApp.mainMenu = mainMenu
    }

    // MARK: - Shell

    static func loginShell() -> String {
        if let shell = ProcessInfo.processInfo.environment["SHELL"], !shell.isEmpty {
            return shell
        }
        if let pw = getpwuid(getuid()) {
            let shell = String(cString: pw.pointee.pw_shell)
            if !shell.isEmpty { return shell }
        }
        return "/bin/zsh"
    }
}
