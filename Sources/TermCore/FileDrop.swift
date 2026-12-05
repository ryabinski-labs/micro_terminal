import Foundation

/// Formatting for paths dropped onto the terminal. The path is typed into the shell's
/// input line, so it must be shell-quoted; the user can then run any command with it.
/// An image dropped from Finder is a file URL; an image dragged from a browser is
/// written to a temporary PNG first by `TerminalView`.
public enum FileDrop {
    /// POSIX-shell-safe characters. Anything else is single-quoted. `'` itself becomes
    /// `'\''`, the standard way to embed a quote inside single quotes.
    public static func quote(_ path: String) -> String {
        guard !path.isEmpty else { return "''" }
        let safe = path.unicodeScalars.allSatisfy { scalar -> Bool in
            let value = scalar.value
            return (48...57).contains(value)      // 0-9
                || (65...90).contains(value)      // A-Z
                || (97...122).contains(value)     // a-z
                || value == 95                    // _
                || value == 45                    // -
                || value == 46                    // .
                || value == 47                    // /
        }
        if safe { return path }
        return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Bytes to write to the PTY for a drop: paths joined by spaces with a trailing
    /// space so the user can continue typing. Empty input writes nothing.
    public static func encode(paths: [String]) -> [UInt8] {
        guard !paths.isEmpty else { return [] }
        let text = paths.map(quote).joined(separator: " ") + " "
        return Array(text.utf8)
    }
}
