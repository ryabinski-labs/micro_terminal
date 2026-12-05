public enum TermColor: Equatable, Hashable, Sendable {
    case defaultColor
    case palette(UInt8)
    case rgb(UInt8, UInt8, UInt8)
}

public struct Style: Equatable, Hashable, Sendable {
    public var fg: TermColor = .defaultColor
    public var bg: TermColor = .defaultColor
    public var bold = false
    public var italic = false
    public var underline = false
    public var inverse = false
    public init() {}
}

/// One terminal cell — exactly 8 bytes (REQ-005 / SC-005-c): a Unicode scalar plus
/// an index into the terminal's interned style table. A cell never owns a Style,
/// so the grid stays a flat buffer of packed structs (PRD §7 constraint).
public struct Cell: Equatable, Sendable {
    /// Unicode scalar of the character; 0 marks the trailing half of a wide
    /// character; 32 (space) is an empty cell.
    public var codepoint: UInt32
    /// Index into the style table; 0 is the default style.
    public var styleID: UInt32

    public init(codepoint: UInt32 = 32, styleID: UInt32 = 0) {
        self.codepoint = codepoint
        self.styleID = styleID
    }
}

public struct CursorPosition: Equatable, Sendable {
    public var row: Int
    public var col: Int
    public init(row: Int, col: Int) { self.row = row; self.col = col }
}

/// A line read back from the screen or from scrollback, with one resolved style
/// per column. `wrapped` marks a line whose content continues on the next line
/// because it overflowed the terminal width (soft wrap).
public struct Line: Equatable, Sendable {
    public var text: String
    public var styles: [Style]
    public var wrapped: Bool
    public init(text: String = "", styles: [Style] = [], wrapped: Bool = false) {
        self.text = text; self.styles = styles; self.wrapped = wrapped
    }
}
