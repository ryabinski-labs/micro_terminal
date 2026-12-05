import Testing
@testable import TermCore

/// Regression tests for xterm mouse reporting (A-001): programs such as fzf and htop
/// enable ?1000/?1002/?1003 with ?1006 for SGR coordinates. Before this, clicks in
/// micro_terminal only started a text selection, so clicking a file in fzf did nothing
/// (the user saw the terminal's selection on the wrong row instead).
@Suite struct MouseReportingTests {
    private func terminal(_ modes: String) -> Terminal {
        let t = Terminal(cols: 80, rows: 24)
        t.feed(Array("\u{1B}[\(modes)".utf8))
        return t
    }

    // SC-024-a Click mode with SGR encodes a 1-based press and release.
    @Test
    func TestSC_024_a() {
        let t = terminal("?1000h\u{1B}[?1006h")
        #expect(t.mouseReportingEnabled)
        #expect(t.sgrMouse)
        #expect(t.encodeMouse(button: 0, col: 4, row: 2, press: true)
            == Array("\u{1B}[<0;5;3M".utf8))
        #expect(t.encodeMouse(button: 0, col: 4, row: 2, press: false)
            == Array("\u{1B}[<0;5;3m".utf8))
    }

    // SC-024-b Drag and motion modes expose their flags.
    @Test
    func TestSC_024_b() {
        let drag = terminal("?1002h\u{1B}[?1006h")
        #expect(drag.mouseReportingEnabled)
        #expect(drag.mouseDragEnabled)
        #expect(!drag.mouseMotionEnabled)
        #expect(drag.encodeMouse(button: 32, col: 0, row: 0, press: true)
            == Array("\u{1B}[<32;1;1M".utf8))

        let motion = terminal("?1003h\u{1B}[?1006h")
        #expect(motion.mouseDragEnabled)
        #expect(motion.mouseMotionEnabled)
    }

    // SC-024-c Wheel events use buttons 64 (up) and 65 (down).
    @Test
    func TestSC_024_c() {
        let t = terminal("?1000h\u{1B}[?1006h")
        #expect(t.encodeMouse(button: 64, col: 10, row: 7, press: true)
            == Array("\u{1B}[<64;11;8M".utf8))
        #expect(t.encodeMouse(button: 65, col: 10, row: 7, press: true)
            == Array("\u{1B}[<65;11;8M".utf8))
    }

    // SC-024-d (negative) No reporting without ?1000, and ?1000l turns it off.
    @Test
    func TestSC_024_d() {
        let none = Terminal(cols: 80, rows: 24)
        #expect(none.encodeMouse(button: 0, col: 0, row: 0, press: true) == nil)

        let sgrOnly = terminal("?1006h")
        #expect(sgrOnly.encodeMouse(button: 0, col: 0, row: 0, press: true) == nil)

        let off = terminal("?1000h\u{1B}[?1000l\u{1B}[?1006h")
        #expect(off.encodeMouse(button: 0, col: 0, row: 0, press: true) == nil)
    }

    // SC-024-e The X10 fallback uses ESC [ M with 32-biased bytes and button 3 on release.
    @Test
    func TestSC_024_e() {
        let t = terminal("?1000h")
        #expect(!t.sgrMouse)
        #expect(t.encodeMouse(button: 0, col: 0, row: 0, press: true)
            == [0x1B, 0x5B, 0x4D, 32, 33, 33])
        #expect(t.encodeMouse(button: 0, col: 0, row: 0, press: false)
            == [0x1B, 0x5B, 0x4D, 35, 33, 33])
    }

    // SC-024-f Coordinates are clamped to the screen, not sent out of range.
    @Test
    func TestSC_024_f() {
        let t = terminal("?1000h\u{1B}[?1006h")
        #expect(t.encodeMouse(button: 0, col: 999, row: 999, press: true)
            == Array("\u{1B}[<0;80;24M".utf8))
        #expect(t.encodeMouse(button: 0, col: -5, row: -5, press: true)
            == Array("\u{1B}[<0;1;1M".utf8))
    }
}
