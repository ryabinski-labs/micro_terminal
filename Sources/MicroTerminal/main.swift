// micro_terminal: memory-lean macOS terminal (docs/prd/micro-terminal.md).
import AppKit
import TermCore
import TermUI

/// Process-start timestamp for the first-prompt measurement (SC-001-b).
let appStart = CFAbsoluteTimeGetCurrent()

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate(start: appStart)
app.delegate = delegate
app.run()
