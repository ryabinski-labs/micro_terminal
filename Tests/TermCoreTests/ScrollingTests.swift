import Testing
@testable import TermCore

/// Scroll input handling, matched to Terminal.app (REQ-029, user report 2026-12-07:
/// "scrolling is jerky"). Delta convention: AppKit's `scrollingDeltaY`, which already
/// honours the Natural Scrolling setting — positive means "show older content".
@Suite struct ScrollingTests {
    // SC-029-a Routing matches Terminal.app: a mouse-reporting program gets wheel
    // reports, a full-screen program without mouse reporting gets arrow keys, and the
    // shell gets scrollback. Option always scrolls the scrollback.
    @Test
    func TestSC_029_a() {
        #expect(ScrollInput.target(mouseReporting: true, alternateScreen: true, optionHeld: false) == .mouseReports)
        #expect(ScrollInput.target(mouseReporting: true, alternateScreen: false, optionHeld: false) == .mouseReports)
        #expect(ScrollInput.target(mouseReporting: false, alternateScreen: true, optionHeld: false) == .arrowKeys)
        #expect(ScrollInput.target(mouseReporting: false, alternateScreen: false, optionHeld: false) == .scrollback)
        #expect(ScrollInput.target(mouseReporting: true, alternateScreen: true, optionHeld: true) == .scrollback)
        #expect(ScrollInput.target(mouseReporting: false, alternateScreen: true, optionHeld: true) == .scrollback)
    }

    // SC-029-i A viewport already scrolled back must stay on the scrollback path so the
    // user can always wheel back down, even when a program owns wheel reports or the
    // alternate screen. Otherwise resuming a TUI while scrolled up stranded the view.
    @Test
    func TestSC_029_i() {
        #expect(ScrollInput.target(mouseReporting: true, alternateScreen: true,
                                   optionHeld: false, scrolledBack: true) == .scrollback)
        #expect(ScrollInput.target(mouseReporting: true, alternateScreen: false,
                                   optionHeld: false, scrolledBack: true) == .scrollback)
        #expect(ScrollInput.target(mouseReporting: false, alternateScreen: true,
                                   optionHeld: false, scrolledBack: true) == .scrollback)
        #expect(ScrollInput.target(mouseReporting: false, alternateScreen: false,
                                   optionHeld: false, scrolledBack: true) == .scrollback)
        #expect(ScrollInput.target(mouseReporting: true, alternateScreen: true,
                                   optionHeld: false, scrolledBack: false) == .mouseReports)
    }

    // SC-029-b A trackpad's precise deltas are points; a notched wheel's are lines.
    @Test
    func TestSC_029_b() {
        #expect(ScrollInput.points(deltaY: 3.5, precise: true, lineHeight: 17) == 3.5)
        #expect(ScrollInput.points(deltaY: -2, precise: false, lineHeight: 17) == -34)
    }

    // SC-029-c (regression) Small trackpad deltas add up instead of rounding to zero:
    // ten 3-point events at a 17-point line height scroll 30 points, not 0.
    @Test
    func TestSC_029_c() {
        var position = ScrollPosition()
        for _ in 0..<10 { position.scroll(byPoints: 3, lineHeight: 17, maxLines: 100) }
        #expect(position.points == 30)
        #expect(position.lines == 1)
        #expect(position.fraction == 13)
    }

    // SC-029-d The scrollback position is clamped to the live bottom and the oldest line,
    // with no partial line left showing at either end.
    @Test
    func TestSC_029_d() {
        var position = ScrollPosition()
        position.scroll(byPoints: -50, lineHeight: 17, maxLines: 10)
        #expect(position.points == 0)
        position.scroll(byPoints: 10_000, lineHeight: 17, maxLines: 10)
        #expect(position.lines == 10)
        #expect(position.fraction == 0)
        position.scroll(byPoints: -8.5, lineHeight: 17, maxLines: 10)
        #expect(position.lines == 9)
        #expect(position.fraction == 8.5)
    }

    // SC-029-e Wheel reports and arrow keys step once per line height of movement, carry
    // the remainder, and drop it when the direction flips.
    @Test
    func TestSC_029_e() {
        var stepper = ScrollStepper()
        #expect(stepper.steps(addingPoints: 10, lineHeight: 17) == 0)
        #expect(stepper.steps(addingPoints: 10, lineHeight: 17) == 1)   // 20 → 1 step, 3 left
        #expect(stepper.steps(addingPoints: 30, lineHeight: 17) == 1)   // 33 → 1 step, 16 left
        #expect(stepper.steps(addingPoints: -5, lineHeight: 17) == 0)   // flip: the 16 is dropped
        #expect(stepper.steps(addingPoints: -12, lineHeight: 17) == -1)
        stepper.reset()
        #expect(stepper.steps(addingPoints: 16, lineHeight: 17) == 0)
    }

    // SC-029-f (regression) A pointer in the partly revealed line above the viewport maps
    // to that line, not to the first full row.
    @Test
    func TestSC_029_f() {
        // 10 rows of 17 pt, no padding, top line 50, content shifted down 8 pt.
        let top = SelectionGeometry.cell(x: 0, y: 169, cellWidth: 8, cellHeight: 17, padding: 0,
                                         cols: 80, rows: 10, topLine: 50, scrollFraction: 8)
        #expect(top.line == 49)
        let bottom = SelectionGeometry.cell(x: 0, y: 0, cellWidth: 8, cellHeight: 17, padding: 0,
                                            cols: 80, rows: 10, topLine: 50, scrollFraction: 8)
        #expect(bottom.line == 59)
        let firstFull = SelectionGeometry.cell(x: 0, y: 150, cellWidth: 8, cellHeight: 17, padding: 0,
                                               cols: 80, rows: 10, topLine: 50, scrollFraction: 8)
        #expect(firstFull.line == 50)
    }
}
