import Testing
@testable import TermCore

/// Regression tests for the selection viewport clamp. The 2026-12-05 crash
/// (`Range requires lowerBound <= upperBound` in `TerminalView.drawSelection`) happened
/// when a selection lay entirely outside the viewport and the code built an inverted
/// range. `SelectionGeometry.visibleRows` must return nil in those cases.
///
/// Viewport convention: `top` is the topmost visible line, `rows` the viewport height,
/// so visible lines are `top ..< top + rows`.
@Suite struct SelectionGeometryTests {
    // SC-021-a (negative) A selection scrolled entirely above the viewport yields no
    // rows instead of an inverted range.
    @Test
    func TestSC_021_a() {
        #expect(SelectionGeometry.visibleRows(first: 0, last: 0, top: 5, rows: 54) == nil)
        #expect(SelectionGeometry.visibleRows(first: 0, last: 10, top: 30, rows: 10) == nil)
        #expect(SelectionGeometry.visibleRows(first: 5, last: 5, top: 30, rows: 10) == nil)
    }

    // SC-021-b (negative) A selection entirely below the viewport yields no rows.
    @Test
    func TestSC_021_b() {
        #expect(SelectionGeometry.visibleRows(first: 50, last: 60, top: 30, rows: 10) == nil)
    }

    // SC-021-c A selection overlapping the top edge clamps to the visible rows.
    @Test
    func TestSC_021_c() {
        #expect(SelectionGeometry.visibleRows(first: 25, last: 35, top: 30, rows: 10) == 30..<36)
    }

    // SC-021-d A selection overlapping the bottom edge clamps to the visible rows.
    @Test
    func TestSC_021_d() {
        #expect(SelectionGeometry.visibleRows(first: 35, last: 45, top: 30, rows: 10) == 35..<40)
    }

    // SC-021-e A selection spanning the whole viewport returns the full viewport.
    @Test
    func TestSC_021_e() {
        #expect(SelectionGeometry.visibleRows(first: 0, last: 100, top: 30, rows: 10) == 30..<40)
    }

    // SC-021-f A zero-length selection inside the viewport highlights one row.
    @Test
    func TestSC_021_f() {
        #expect(SelectionGeometry.visibleRows(first: 35, last: 35, top: 30, rows: 10) == 35..<36)
    }

    // SC-021-g A reversed selection is normalised before clamping.
    @Test
    func TestSC_021_g() {
        #expect(SelectionGeometry.visibleRows(first: 10, last: 3, top: 5, rows: 54) == 5..<11)
    }

    // SC-021-h An empty viewport yields no rows.
    @Test
    func TestSC_021_h() {
        #expect(SelectionGeometry.visibleRows(first: 0, last: 10, top: 0, rows: 0) == nil)
    }

    // SC-023-a A click near the top edge of a row selects that row, not the row above.
    // Regression: cellFor divided the view point by the cell size without subtracting
    // the 4 px content inset, so the top 4 px of every row mapped one row up.
    @Test
    func TestSC_023_a() {
        let cell = SelectionGeometry.cell(x: 46, y: 130, cellWidth: 8, cellHeight: 16,
                                          padding: 4, cols: 80, rows: 10, topLine: 30)
        #expect(cell == .init(line: 32, col: 5))
    }

    // SC-023-b A click at the bottom edge of a row still selects that row.
    @Test
    func TestSC_023_b() {
        let cell = SelectionGeometry.cell(x: 46, y: 117, cellWidth: 8, cellHeight: 16,
                                          padding: 4, cols: 80, rows: 10, topLine: 30)
        #expect(cell == .init(line: 32, col: 5))
    }

    // SC-023-c A click left of a column boundary picks the column it is actually in.
    @Test
    func TestSC_023_c() {
        let cell = SelectionGeometry.cell(x: 42, y: 120, cellWidth: 8, cellHeight: 16,
                                          padding: 4, cols: 80, rows: 10, topLine: 0)
        #expect(cell.col == 4)
    }

    // SC-023-d A click in the content padding clamps to the nearest cell.
    @Test
    func TestSC_023_d() {
        let cell = SelectionGeometry.cell(x: 1, y: 1, cellWidth: 8, cellHeight: 16,
                                          padding: 4, cols: 80, rows: 10, topLine: 0)
        #expect(cell == .init(line: 9, col: 0))
    }

    // SC-023-e A scrolled viewport offsets the line by the visible top line.
    @Test
    func TestSC_023_e() {
        let cell = SelectionGeometry.cell(x: 46, y: 130, cellWidth: 8, cellHeight: 16,
                                          padding: 4, cols: 80, rows: 10, topLine: 500)
        #expect(cell.line == 502)
    }

    // SC-025-a Double-click word range covers the whole file name.
    @Test
    func TestSC_025_a() {
        let text = "ci_queue_autoscale.py"
        #expect(SelectionGeometry.wordRange(in: text, atColumn: 5) == 0..<text.unicodeScalars.count)
        #expect(SelectionGeometry.wordRange(in: text, atColumn: 99) == 0..<text.unicodeScalars.count)
    }

    // SC-025-b Word range respects whitespace boundaries and ignores whitespace clicks.
    @Test
    func TestSC_025_b() {
        #expect(SelectionGeometry.wordRange(in: "alpha beta", atColumn: 8) == 6..<10)
        #expect(SelectionGeometry.wordRange(in: "alpha beta", atColumn: 5) == nil)
        #expect(SelectionGeometry.wordRange(in: "   ", atColumn: 1) == nil)
    }

    // SC-027-a The selection highlight uses the grid's bottom-aligned height, not the
    // full inset height, when a restored window leaves a remainder. Copy was already
    // correct; this is the blue highlight one row above the selected text.
    @Test
    func TestSC_027_a() {
        #expect(SelectionGeometry.gridHeight(rows: 30, cellHeight: 13, canvasHeight: 401) == 390)
        #expect(SelectionGeometry.rowY(row: 1, cellHeight: 13, gridHeight: 390) == 364)
        // The old highlight used the full 401 height: 11 px too high, nearly a row.
        #expect(SelectionGeometry.rowY(row: 1, cellHeight: 13, gridHeight: 401) == 375)
        #expect(SelectionGeometry.gridHeight(rows: 35, cellHeight: 16, canvasHeight: 560) == 560)
        #expect(SelectionGeometry.rowY(row: 1, cellHeight: 16, gridHeight: 560) == 528)
    }

    // SC-025-c Triple-click line ranges trim trailing spaces.
    @Test
    func TestSC_025_c() {
        #expect(SelectionGeometry.lineRange(in: "line   ") == 0..<4)
        #expect(SelectionGeometry.lineRange(in: "   ") == nil)
    }
}
