public enum TrimReason: String, Equatable, Sendable {
    case hidden, appInactive, idle
    case pressureWarn = "pressure-warn"
    case pressureCritical = "pressure-critical"
}

public enum TrimDecision: Equatable, Sendable {
    case none
    case full(releaseSurface: Bool, reason: TrimReason)
}

/// What the policy knows about one window. Times are seconds on a monotonic clock.
public struct WindowActivity: Sendable {
    public var occludedSince: Double?
    public var appInactiveSince: Double?
    public var lastActivity: Double
    public init(occludedSince: Double? = nil, appInactiveSince: Double? = nil, lastActivity: Double) {
        self.occludedSince = occludedSince
        self.appInactiveSince = appInactiveSince
        self.lastActivity = lastActivity
    }
}

/// A-002 trim policy (REQ-006): hidden 10 s, app inactive 60 s, visible idle 120 s.
/// Hidden windows release their backing surface; visible-idle windows keep it.
public struct TrimPolicy: Sendable {
    public static let hiddenThreshold: Double = 10
    public static let appInactiveThreshold: Double = 60
    public static let idleThreshold: Double = 120

    public init() {}

    public func decide(_ activity: WindowActivity, now: Double) -> TrimDecision {
        if let since = activity.occludedSince, now - since >= Self.hiddenThreshold {
            return .full(releaseSurface: true, reason: .hidden)
        }
        if let since = activity.appInactiveSince, now - since >= Self.appInactiveThreshold {
            return .full(releaseSurface: false, reason: .appInactive)
        }
        if now - activity.lastActivity >= Self.idleThreshold {
            return .full(releaseSurface: false, reason: .idle)
        }
        return .none
    }
}

public protocol Trimmable: AnyObject {
    /// Run a full trim; returns kilobytes freed.
    func trim(reason: TrimReason) -> Int
}

/// Fans macOS memory-pressure events out to every window and returns the log lines
/// written (REQ-007, SC-007-a).
public final class PressureResponder {
    private let windows: () -> [Trimmable]
    public init(windows: @escaping () -> [Trimmable]) { self.windows = windows }

    @discardableResult
    public func handle(_ level: PressureLevel) -> [String] {
        let reason: TrimReason = level == .warning ? .pressureWarn : .pressureCritical
        return windows().map { window in
            let freedKB = window.trim(reason: reason)
            return "trim reason=\(reason.rawValue) freed_kb=\(freedKB)"
        }
    }
}
