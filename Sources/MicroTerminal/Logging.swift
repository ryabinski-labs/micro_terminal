import os.log
import TermCore

/// Unified log for memory events (PRD §9): subsystem dev.microterminal.
/// SC-007-b greps `log show` for "trim reason=pressure-warn".
let microTerminalLog = OSLog(subsystem: "dev.microterminal", category: "trim")

func logTrimLine(_ line: String) {
    os_log("%{public}@", log: microTerminalLog, line)
}

func logHistoryReleased(dropped: Int, windowID: Int) {
    os_log("history_released lines_dropped=%{public}d window_id=%{public}d",
           log: microTerminalLog, dropped, windowID)
}
