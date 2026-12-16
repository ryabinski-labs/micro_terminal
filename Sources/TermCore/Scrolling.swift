import Foundation

/// Scroll-wheel and trackpad handling, matched to Terminal.app (REQ-029).
///
/// Deltas use AppKit's `scrollingDeltaY` convention, which already applies the user's
/// Natural Scrolling setting: positive means "show older content" (scroll up). Nothing
/// here inverts it, so direction always follows System Settings, as in Terminal.app.
public enum ScrollInput {
    public enum Target: Equatable, Sendable {
        /// The program enabled xterm mouse reporting: send wheel button reports.
        case mouseReports
        /// A full-screen program on the alternate screen without mouse reporting
        /// (less, man, git log): send Up/Down arrows, like Terminal.app's default
        /// "Scroll alternate screen".
        case arrowKeys
        /// The shell's scrollback.
        case scrollback
    }

    /// Where a scroll gesture goes. Option always scrolls the scrollback, the same
    /// escape hatch Option-drag gives selection in mouse-reporting programs. A viewport
    /// that is already scrolled back into history also stays on the scrollback path so
    /// the wheel can always return to the live bottom, even after a program enables
    /// mouse reporting or the alternate screen.
    public static func target(mouseReporting: Bool, alternateScreen: Bool,
                              optionHeld: Bool, scrolledBack: Bool = false) -> Target {
        if optionHeld || scrolledBack { return .scrollback }
        if mouseReporting { return .mouseReports }
        if alternateScreen { return .arrowKeys }
        return .scrollback
    }

    /// A trackpad or Magic Mouse sends precise deltas in points. A notched wheel sends
    /// line counts (already accelerated by macOS), so one unit is one text line.
    public static func points(deltaY: Double, precise: Bool, lineHeight: Double) -> Double {
        precise ? deltaY : deltaY * lineHeight
    }
}

/// Scrollback position at point precision. `lines` whole lines plus `fraction` points
/// of the line above are scrolled off the bottom, so the view can move by a single
/// point instead of jumping a line at a time. `fraction` is always in
/// `0 ..< lineHeight` and is 0 at both ends of the range.
public struct ScrollPosition: Equatable, Sendable {
    public private(set) var lines = 0
    public private(set) var fraction = 0.0
    private var lineHeight = 1.0

    public init() {}

    /// Total distance from the live bottom, in points.
    public var points: Double { Double(lines) * lineHeight + fraction }

    /// Move by `delta` points (positive = toward older lines), clamped to
    /// `0 ... maxLines` lines.
    public mutating func scroll(byPoints delta: Double, lineHeight: Double, maxLines: Int) {
        guard lineHeight > 0 else { return }
        let total = Double(lines) * lineHeight + fraction + delta
        let clamped = min(max(0, total), Double(max(0, maxLines)) * lineHeight)
        var whole = Int((clamped / lineHeight).rounded(.down))
        var rest = clamped - Double(whole) * lineHeight
        // Floating-point drift must not leave a sliver of a line showing.
        if rest >= lineHeight - 1e-9 { whole += 1; rest = 0 }
        if rest < 1e-9 { rest = 0 }
        self.lineHeight = lineHeight
        lines = whole
        fraction = rest
    }

    /// Jump to a whole-line offset (find, clear, live bottom); drops any partial line.
    public mutating func jump(toLines target: Int) {
        lines = max(0, target)
        fraction = 0
    }
}

/// Turns continuous deltas into discrete steps (wheel reports or arrow keys): one step
/// per line height of movement. The remainder carries to the next event so slow
/// trackpad motion still steps, and it is dropped when the direction flips so a
/// reversal responds at once.
public struct ScrollStepper: Equatable, Sendable {
    public private(set) var pending = 0.0

    public init() {}

    /// Signed step count: positive = up (older content), negative = down.
    public mutating func steps(addingPoints delta: Double, lineHeight: Double) -> Int {
        guard lineHeight > 0, delta != 0 else { return 0 }
        if pending != 0, (pending > 0) != (delta > 0) { pending = 0 }
        pending += delta
        let steps = Int(pending / lineHeight)   // truncates toward zero
        pending -= Double(steps) * lineHeight
        return steps
    }

    public mutating func reset() { pending = 0 }
}
