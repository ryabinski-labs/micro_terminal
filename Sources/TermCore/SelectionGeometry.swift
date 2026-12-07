import Foundation

/// Pure geometry for drawing a text selection, extracted from `TerminalView` so the
/// viewport-clamping logic can be tested without AppKit.
///
/// The 2026-12-05 crash (`Range requires lowerBound <= upperBound` in
/// `TerminalView.drawSelection`) came from building `max(first, top)..<min(last+1, top+rows)`
/// directly: when a selection scrolled entirely out of the viewport the lower bound
/// exceeded the upper one and Swift trapped. This helper returns `nil` in that case.
public enum SelectionGeometry {
    /// A cell in the terminal grid: an absolute line index (scrollback first, then
    /// screen rows) and a column.
    public struct Cell: Equatable, Sendable {
        public let line: Int
        public let col: Int
        public init(line: Int, col: Int) { self.line = line; self.col = col }
    }

    /// Map a point in view coordinates (origin bottom-left, as `NSView` uses it) to the
    /// grid cell under it. The renderer draws the grid inset by `padding` on every side,
    /// so the point must lose that inset before being divided by the cell size. The
    /// 2026-12-05 report ("select the file, the wrong one is selected") was this
    /// omission: a click in the top 4 px of a row mapped to the row above.
    ///
    /// `scrollFraction` is how far (in points) a pixel-smooth scroll has moved the content
    /// down past `topLine`; the partly revealed line above `topLine` is then hit-testable.
    public static func cell(x: Double, y: Double, cellWidth: Int, cellHeight: Int,
                            padding: Int, cols: Int, rows: Int, topLine: Int,
                            scrollFraction: Double = 0) -> Cell {
        guard cols > 0, rows > 0, cellWidth > 0, cellHeight > 0 else {
            return Cell(line: topLine, col: 0)
        }
        let localX = x - Double(padding)
        let localY = y - Double(padding) + scrollFraction
        let col = min(max(Int((localX / Double(cellWidth)).rounded(.down)), 0), cols - 1)
        let highestRow = scrollFraction > 0 && topLine > 0 ? rows : rows - 1
        let rowFromBottom = min(max(Int((localY / Double(cellHeight)).rounded(.down)), 0), highestRow)
        return Cell(line: topLine + (rows - 1 - rowFromBottom), col: col)
    }

    /// Height actually occupied by the grid inside the view. The renderer draws
    /// `rows * cellHeight` pixels bottom-aligned; when the inset height has a remainder
    /// (a restored window with a non-multiple height), the selection highlight must use
    /// this height, not the full inset, or it appears above the row (2026-12-05 UAT).
    public static func gridHeight(rows: Int, cellHeight: Int, canvasHeight: Double) -> Double {
        guard rows > 0, cellHeight > 0 else { return 0 }
        return min(Double(rows * cellHeight), canvasHeight)
    }

    /// Top edge of a grid row, measured from the bottom of the inset area.
    public static func rowY(row: Int, cellHeight: Int, gridHeight: Double) -> Double {
        gridHeight - Double((row + 1) * cellHeight)
    }

    /// Scalar range of the word under `column` in `text`, whitespace-delimited so a
    /// double-click on `ci_queue_autoscale.py` selects the whole file name. Returns nil
    /// for a click on whitespace or an empty line.
    public static func wordRange(in text: String, atColumn column: Int) -> Range<Int>? {
        let scalars = Array(text.unicodeScalars)
        guard !scalars.isEmpty else { return nil }
        func isWhitespace(_ scalar: UnicodeScalar) -> Bool {
            scalar == " " || scalar == "\t"
        }
        let index = min(max(column, 0), scalars.count - 1)
        guard !isWhitespace(scalars[index]) else { return nil }
        var start = index
        while start > 0, !isWhitespace(scalars[start - 1]) { start -= 1 }
        var end = index + 1
        while end < scalars.count, !isWhitespace(scalars[end]) { end += 1 }
        return start..<end
    }

    /// Scalar range covered by the whole line (for triple-click). Nil for an empty line.
    public static func lineRange(in text: String) -> Range<Int>? {
        let scalars = Array(text.unicodeScalars)
        guard !scalars.isEmpty else { return nil }
        var last = scalars.count - 1
        while last > 0, scalars[last] == " " || scalars[last] == "\t" { last -= 1 }
        guard !(scalars[last] == " " || scalars[last] == "\t") else { return nil }
        return 0..<(last + 1)
    }

    /// Rows (inclusive line range `first...last`, in any order) that intersect the
    /// visible viewport `[top, top + rows)`. Returns `nil` when nothing is visible, in
    /// which case callers must skip drawing.
    public static func visibleRows(first: Int, last: Int, top: Int, rows: Int) -> Range<Int>? {
        guard rows > 0 else { return nil }
        let low = min(first, last)
        let high = max(first, last)
        let lower = max(low, top)
        let upper = min(high + 1, top + rows)
        guard lower < upper else { return nil }
        return lower..<upper
    }
}
