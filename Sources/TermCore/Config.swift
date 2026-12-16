import Foundation

/// Plain key = value config at ~/.config/micro_terminal/config (A-007, REQ-014).
public struct Config: Equatable, Sendable {
    public var fontName = "SF Mono"
    public var fontSize: Double = 13
    public var theme = "dark"
    public var scrollbackLines = 10_000
    public var blur = false
    public var blurOpacity: Double = 0.85
    public var optionAsMeta = false
    public var focusFollowsMouse = false
    public init() {}

    /// Parse ~/.config/micro_terminal/config. Returns the config and one message per
    /// ignored line: an invalid value falls back to the default and the first window
    /// shows the warning (S11 error criterion, SC-014-a).
    public static func parse(_ text: String) -> (config: Config, warnings: [String]) {
        var config = Config()
        var warnings: [String] = []
        for (index, rawLine) in text.components(separatedBy: "\n").enumerated() {
            let lineNo = index + 1
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let eq = line.firstIndex(of: "=") else {
                warnings.append("micro_terminal: ignored invalid config line \(lineNo): \(rawLine)")
                continue
            }
            let key = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            func invalid() {
                warnings.append("micro_terminal: ignored invalid config line \(lineNo): \(rawLine)")
            }
            switch key {
            case "version":
                if Int(value) != 1 { invalid() }
            case "font_name":
                if value.isEmpty { invalid() } else { config.fontName = value }
            case "font_size":
                if let v = Double(value), v > 0, v <= 200 { config.fontSize = v } else { invalid() }
            case "theme":
                if value == "dark" || value == "light" { config.theme = value } else { invalid() }
            case "scrollback_lines":
                if let v = Int(value), v >= 0, v <= 1_000_000 { config.scrollbackLines = v } else { invalid() }
            case "blur":
                switch value {
                case "on": config.blur = true
                case "off": config.blur = false
                default: invalid()
                }
            case "blur_opacity":
                if let v = Double(value), v > 0, v <= 1 { config.blurOpacity = v } else { invalid() }
            case "option_as_meta":
                switch value {
                case "on": config.optionAsMeta = true
                case "off": config.optionAsMeta = false
                default: invalid()
                }
            case "focus_follows_mouse":
                switch value {
                case "on": config.focusFollowsMouse = true
                case "off": config.focusFollowsMouse = false
                default: invalid()
                }
            default:
                invalid()
            }
        }
        return (config, warnings)
    }

    public func serialized() -> String {
        """
        version = 1
        font_name = \(fontName)
        font_size = \(fontSize)
        theme = \(theme)
        scrollback_lines = \(scrollbackLines)
        blur = \(blur ? "on" : "off")
        blur_opacity = \(blurOpacity)
        option_as_meta = \(optionAsMeta ? "on" : "off")
        focus_follows_mouse = \(focusFollowsMouse ? "on" : "off")
        """
    }
}

/// Settings store: windows subscribe and every change notifies all of them (SC-014-c).
public final class ConfigStore {
    public private(set) var config: Config
    private var observers: [Int: (Config) -> Void] = [:]
    private var nextToken = 0
    public init(config: Config = Config()) { self.config = config }

    @discardableResult
    public func subscribe(_ observer: @escaping (Config) -> Void) -> Int {
        let token = nextToken
        nextToken += 1
        observers[token] = observer
        return token
    }

    public func unsubscribe(_ token: Int) {
        observers[token] = nil
    }

    public func update(_ change: (inout Config) -> Void) {
        change(&config)
        let snapshot = config
        for observer in observers.values { observer(snapshot) }
    }
}

public struct WindowAppearance: Equatable, Sendable {
    public var isTranslucent = false
    public var opacity: Double = 1.0
    public init(config: Config) {
        isTranslucent = config.blur
        opacity = config.blur ? config.blurOpacity : 1.0
    }
}
