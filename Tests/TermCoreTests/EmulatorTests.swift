import Foundation
import Testing
@testable import TermCore

@Suite struct EmulatorTests {
    // SC-004-a CUP positions the cursor. Oracle: cursor == (row 4, col 9) zero-based
    @Test
    func TestSC_004_a() {
        let t = Terminal(cols: 80, rows: 24)
        t.feed("\(ESC)[5;10H")
        #expect(t.cursor == CursorPosition(row: 4, col: 9))
    }

    // SC-004-b Erase in line and erase in display clear cells
    @Test
    func TestSC_004_b() {
        let t = Terminal(cols: 80, rows: 24)
        t.feed("hello world")
        #expect(t.text(row: 0) == "hello world")
        t.feed("\(ESC)[1;6H\(ESC)[K")
        #expect(t.text(row: 0) == "hello")
        t.feed("\(ESC)[2J")
        #expect((0..<24).allSatisfy { t.text(row: $0) == "" })
    }

    // SC-004-c SGR 256-color foreground. Oracle: style(0,0).fg == .palette(196)
    @Test
    func TestSC_004_c() {
        let t = Terminal(cols: 80, rows: 24)
        t.feed("\(ESC)[38;5;196mX")
        #expect(t.text(row: 0) == "X")
        #expect(t.style(row: 0, col: 0).fg == .palette(196))
    }

    // SC-004-d SGR 24-bit foreground and background
    @Test
    func TestSC_004_d() {
        let t = Terminal(cols: 80, rows: 24)
        t.feed("\(ESC)[38;2;10;20;30;48;2;200;100;50mX")
        #expect(t.style(row: 0, col: 0).fg == .rgb(10, 20, 30))
        #expect(t.style(row: 0, col: 0).bg == .rgb(200, 100, 50))
    }

    // SC-004-e Alternate screen restores the primary screen and scrollback
    @Test
    func TestSC_004_e() {
        let t = Terminal(cols: 80, rows: 24)
        for i in 1...(50 + 23) { t.feed("history \(i)\r\n") }
        t.feed("prompt$ vim")
        let screenBefore = t.visibleText
        let historyBefore = (0..<t.scrollback.count).map { t.scrollback.line($0) }
        #expect(historyBefore.count == 50)
        #expect(screenBefore.last == "prompt$ vim")

        t.feed("\(ESC)[?1049h\(ESC)[2J\(ESC)[HVIM")
        #expect(t.isAlternateScreen)
        #expect(t.text(row: 0) == "VIM")
        t.feed("\(ESC)[?1049l")

        #expect(!t.isAlternateScreen)
        #expect(t.visibleText == screenBefore)
        #expect((0..<t.scrollback.count).map { t.scrollback.line($0) } == historyBefore)
    }

    // SC-004-f Lines scrolled off the top go to scrollback in order
    @Test
    func TestSC_004_f() {
        let t = Terminal(cols: 80, rows: 24)
        for i in 1...30 { t.feed("line \(i)\r\n") }
        #expect(t.scrollback.count == 7)
        #expect(t.scrollback.line(0).text == "line 1")
        #expect(t.scrollback.line(6).text == "line 7")
        #expect(t.text(row: 0) == "line 8")
        #expect(t.text(row: 22) == "line 30")
    }

    // SC-004-g UTF-8 and wide characters. Oracle: cursor.col == 6 AND text(row 0) == "➜ 日本"
    @Test
    func TestSC_004_g() {
        let t = Terminal(cols: 80, rows: 24)
        t.feed("➜ 日本")
        #expect(t.cursor.col == 6)
        #expect(t.text(row: 0) == "➜ 日本")
    }

    // SC-004-h Scroll region confines scrolling (DECSTBM)
    @Test
    func TestSC_004_h() {
        let t = Terminal(cols: 80, rows: 24)
        for i in 1...24 { t.feed("\(ESC)[\(i);1Hr\(i)") }
        t.feed("\(ESC)[2;5r\(ESC)[5;1H\n")
        #expect(t.text(row: 0) == "r1")
        #expect(t.text(row: 1) == "r3")
        #expect(t.text(row: 4) == "")
        #expect(t.text(row: 5) == "r6")
        #expect(t.scrollback.count == 0)
    }

    // DECALN (ESC # 8) fills the screen with E and homes the cursor. Vttest's
    // cursor-movement screen relies on this screen-alignment pattern.
    @Test
    func TestSC_004_i_decaln() {
        let t = Terminal(cols: 10, rows: 3)
        t.feed("\(ESC)#8")
        #expect(t.visibleText == ["EEEEEEEEEE", "EEEEEEEEEE", "EEEEEEEEEE"])
        #expect(t.cursor == CursorPosition(row: 0, col: 0))
    }

    // DECAWM (?7) controls the xterm newline glitch. With wrap off, a full row
    // overwrites its last cell instead of moving to the next line.
    @Test
    func TestSC_004_i_decawm() {
        let t = Terminal(cols: 5, rows: 3)
        t.feed("\(ESC)[?7h" + String(repeating: "*", count: 10))
        #expect(t.text(row: 0) == "*****")
        #expect(t.text(row: 1) == "*****")
        t.feed("\(ESC)[?7l\(ESC)[3;1H" + String(repeating: "*", count: 10))
        #expect(t.text(row: 2) == "*****")
        #expect(t.text(row: 0) == "*****")
    }

    // SC-005-c A cell is 8 bytes. Oracle: MemoryLayout<Cell>.size == 8 AND stride == 8
    @Test
    func TestSC_005_c() {
        #expect(MemoryLayout<Cell>.size == 8)
        #expect(MemoryLayout<Cell>.stride == 8)
    }

    // SC-010-a Selection text trims trailing spaces and joins soft wraps
    @Test
    func TestSC_010_a() {
        let t = Terminal(cols: 10, rows: 5)
        t.feed("abcdefghijkl\r\nx   ")
        let copied = t.selectedText(from: CursorPosition(row: 0, col: 0), to: CursorPosition(row: 2, col: 9))
        #expect(copied == "abcdefghijkl\nx")
    }

    // SC-010-b Paste is bracketed when the program enabled mode 2004
    @Test
    func TestSC_010_b() {
        let t = Terminal(cols: 80, rows: 24)
        t.feed("\(ESC)[?2004h")
        #expect(t.bracketedPaste)
        #expect(t.encodePaste("ls") == Array("\(ESC)[200~ls\(ESC)[201~".utf8))
    }

    // SC-010-c (negative) Paste is not bracketed when mode 2004 is off. Oracle: bytes == "ls"
    @Test
    func TestSC_010_c() {
        let t = Terminal(cols: 80, rows: 24)
        #expect(t.encodePaste("ls") == Array("ls".utf8))
    }

    // SC-030-a CSI with a `>`, `<`, or `=` marker selects a terminal extension
    // (modifyOtherKeys, kitty keyboard), not the unmarked command. Oracle: the cursor
    // stays at 5,10 after ESC[<u / ESC[<1u / ESC[=1u / ESC[?u; ESC[>4m leaves the style
    // un-underlined; plain ESC[u still restores the cursor.
    @Test
    func TestSC_030_a() {
        let t = Terminal(cols: 80, rows: 24)
        t.feed("\(ESC)7\(ESC)[6;11H")
        t.feed("\(ESC)[<u\(ESC)[<1u\(ESC)[=1u\(ESC)[?u")
        #expect(t.cursor == CursorPosition(row: 5, col: 10))
        t.feed("\(ESC)[>4mX")
        #expect(t.text(row: 5) == "          X")
        #expect(!t.style(row: 5, col: 10).underline)
        t.feed("\(ESC)[2;3H\(ESC)7\(ESC)[9;9H\(ESC)[u")
        #expect(t.cursor == CursorPosition(row: 1, col: 2))
    }

    // SC-030-b Replaying the captured `claude mcp list` session keeps every server line
    // on screen. Regression: ESC[<u (kitty keyboard pop) was read as ESC[u (restore
    // cursor); the cursor jumped into the output and the shell prompt's ESC[J erased it.
    @Test
    func TestSC_030_b() throws {
        let url = repoRoot.appendingPathComponent("Tests/Fixtures/claude-mcp-list.pty")
        let data = try Data(contentsOf: url)
        let t = Terminal(cols: 80, rows: 24)
        t.feed([UInt8](data))
        let expected = [
            "alice@mac ~ % claude mcp list",
            "chrome-devtools: npx -y chrome-devtools-mcp@latest --isolated - ✔ Connected",
            "chrome-pilot: /opt/homebrew/bin/python3",
            "/Users/alice/skills/browser-pilot/scripts/pilot_guard.py serve -- npx -y",
            "chrome-devtools-mcp@latest --autoConnect --channel stable --no-usage-statistics",
            "- ✔ Connected",
            "skills-discovery: /Users/alice/.claude/skills/start.sh  - ✔ Connected",
            "higgsfield: https://mcp.higgsfield.ai/mcp (HTTP) - ✔ Connected",
            "siftfy: https://api.siftfy.io/mcp (HTTP) - ✔ Connected",
            "nightlamp: https://api.nightlamp.app/mcp (HTTP) - ✔ Connected",
            "folio: https://api.folioinbox.com/mcp (HTTP) - ✔ Connected",
            "alice@mac ~ %",
        ]
        #expect(Array(t.visibleText.prefix(expected.count)) == expected)
        #expect(t.cursor == CursorPosition(row: 11, col: 14))
        #expect(t.scrollback.count == 0)
    }

    // Ultraviolet / Bubbletea v2 (used by agy) relies on xterm-256color cursor/edit
    // optimizations: VPA (CSI d), HPA (CSI `), HPR (CSI a), VPR (CSI e), CHT (CSI I),
    // CBT (CSI Z), DECST8C (CSI ? 5 W), ECH (CSI X), and REP (CSI b). Missing any of
    // these desynchronizes the TUI's cursor tracker from the emulator and causes lines
    // to overwrite each other.
    @Test
    func TestUltravioletPositioningAndEditSequences() {
        let t = Terminal(cols: 80, rows: 10)
        // VPA (CSI d) moves vertically while keeping column; HPA (CSI `) moves horizontally.
        t.feed("\(ESC)[1;15H\(ESC)[4dX\(ESC)[3`Y")
        #expect(t.text(row: 3) == "  Y           X")
        #expect(t.cursor == CursorPosition(row: 3, col: 3))

        // HPR (CSI a) and VPR (CSI e) move relatively like CUF / CUD.
        t.feed("\(ESC)[5a\(ESC)[2eZ")
        #expect(t.cursor == CursorPosition(row: 5, col: 9))
        #expect(t.text(row: 5) == "        Z")

        // CHT (CSI I) and CBT (CSI Z) jump across 8-column tab stops (reset by DECST8C).
        t.feed("\(ESC)[?5W\(ESC)[1;1H\(ESC)[3IA\(ESC)[2ZB")
        // Start col 0 -> 3 tabs forward = col 24 -> write A (col 25) -> 2 tabs back: 24, 16 -> write B
        #expect(t.text(row: 0) == "                B       A")
        #expect(t.cursor == CursorPosition(row: 0, col: 17))

        // REP (CSI b) repeats the preceding graphic character and advances the cursor.
        t.feed("\(ESC)[2;1H-\(ESC)[9b>")
        #expect(t.text(row: 1) == "---------->")
        #expect(t.cursor == CursorPosition(row: 1, col: 11))

        // ECH (CSI X) erases N cells at cursor without moving cursor.
        t.feed("\(ESC)[2;3H\(ESC)[4X")
        #expect(t.text(row: 1) == "--    ---->")
        #expect(t.cursor == CursorPosition(row: 1, col: 2))
    }

    // Inline TUI redraw simulation (agy): a full-width status line updates via CBT/CHT/ECH/REP
    // while typing on a prompt below must keep every line in place without wrapping or drifting.
    @Test
    func TestInlineTUIRedrawDoesNotDriftOrOverlap() {
        let t = Terminal(cols: 60, rows: 10)
        // Draw spinner row, divider (using REP), and prompt row.
        t.feed("\(ESC)[?5W")
        t.feed("0/6 steps: checking server trust boundaries...          9s\r\n")
        t.feed("-\(ESC)[59b\r\n")
        t.feed("> And by that I mean the functio")
        #expect(t.cursor == CursorPosition(row: 2, col: 32))

        // Redraw spinner: jump up 2 rows (still col 32), jump back 3 tab stops (col 8) with CBT,
        // update text, jump forward 6 tab stops with CHT, erase old suffix with ECH, write "15s".
        t.feed("\(ESC)[2A\(ESC)[3Z") // row 0, col 8
        #expect(t.cursor == CursorPosition(row: 0, col: 8))
        t.feed("s: checking server trust")
        t.feed("\(ESC)[56G\(ESC)[4X15s")

        // Jump back down to prompt row using VPA + HPA and finish typing.
        t.feed("\(ESC)[3d\(ESC)[33`nality of the waf")

        #expect(t.text(row: 0) == "0/6 steps: checking server trust boundaries...         15s")
        #expect(t.text(row: 1) == String(repeating: "-", count: 60))
        #expect(t.text(row: 2) == "> And by that I mean the functionality of the waf")
        #expect(t.text(row: 3) == "")
        #expect(t.cursor == CursorPosition(row: 2, col: 49))
    }

    // Delete-line (CSI M) and insert-line (CSI L) must not trap when deleting/inserting
    // the entire remaining scroll region (including from the bottom row).
    @Test
    func TestInsertDeleteLinesBoundaryAndFullRegion() {
        let t = Terminal(cols: 20, rows: 5)
        for i in 0..<5 { t.feed("\(ESC)[\(i + 1);1Hrow\(i)") }
        // Deleting from the bottom row previously trapped on inverted range cursorRow...(scrollBottom - count).
        t.feed("\(ESC)[5;1H\(ESC)[M")
        #expect(t.text(row: 4) == "")
        // Deleting more lines than remain in the region clears through scrollBottom cleanly.
        t.feed("\(ESC)[3;5H\(ESC)[10M")
        #expect(t.text(row: 0) == "row0")
        #expect(t.text(row: 1) == "row1")
        #expect(t.text(row: 2) == "")
        #expect(t.text(row: 3) == "")
        #expect(t.cursor == CursorPosition(row: 2, col: 0))

        // Insert lines shifts down without pushing bottom lines into scrollback.
        t.feed("\(ESC)[1;1H\(ESC)[2L")
        #expect(t.text(row: 0) == "")
        #expect(t.text(row: 1) == "")
        #expect(t.text(row: 2) == "row0")
        #expect(t.text(row: 3) == "row1")
        #expect(t.scrollback.count == 0)
    }

    // CSI intermediate bytes (e.g. DECRQM `$ p`, SL/SR `SP @`/`SP A`) and DEC-private `?`
    // sequences (`?r`, `?s`) must not fall through to the unmarked command; ANSI mode 4
    // (CSI 4 h/l) controls insert mode while DEC private `?4` does not.
    @Test
    func TestCSIIntermediatesPrivateGuardsAndIRM() {
        let t = Terminal(cols: 40, rows: 10)
        t.feed("\(ESC)[4;10Hhello")
        let pos = t.cursor
        // Intermediate SP before A/B/@ must be ignored, not run as CUU/CUD/ICH.
        t.feed("\(ESC)[2 A\(ESC)[3 @\(ESC)[?2026$p\(ESC)[?1000r\(ESC)[?1000s")
        #expect(t.cursor == pos)
        #expect(t.text(row: 3) == "         hello")

        // CSI ? 4 h is DECSCLM (not insert mode); CSI 4 h is IRM (insert mode).
        t.feed("\(ESC)[1;1Habc\(ESC)[1;2H\(ESC)[?4hX\(ESC)[?4l")
        #expect(t.text(row: 0) == "aXc")
        t.feed("\(ESC)[1;2H\(ESC)[4hY\(ESC)[4l")
        #expect(t.text(row: 0) == "aYXc")
    }

    // Colon-separated SGR subparameters (curly underline `4:3`, ITU T.416 RGB `38:2::r:g:b`,
    // underline color `58:2::...`) must not leak subparameters as standalone SGR codes.
    @Test
    func TestSGRColonSubparameters() {
        let t = Terminal(cols: 40, rows: 5)
        t.feed("\(ESC)[4:3;38:2::10:20:30;58:2::255:0:0mX\(ESC)[4:0mY")
        let sx = t.style(row: 0, col: 0)
        #expect(sx.underline)
        #expect(!sx.italic)
        #expect(sx.fg == .rgb(10, 20, 30))
        let sy = t.style(row: 0, col: 1)
        #expect(!sy.underline)
        #expect(sy.fg == .rgb(10, 20, 30))
    }

    // Zero-width combining marks and variation selectors must not advance the cursor column.
    @Test
    func TestZeroWidthCharactersDoNotShiftCursor() {
        let t = Terminal(cols: 40, rows: 5)
        t.feed("e\u{0301}!\u{FE0F}x")
        #expect(t.cursor == CursorPosition(row: 0, col: 3))
        #expect(t.text(row: 0) == "e!x")
    }

    // Resizing while in alternate screen keeps alternate screen active and restores
    // primary screen on exit.
    @Test
    func TestResizePreservesAlternateScreen() {
        let t = Terminal(cols: 40, rows: 10)
        t.feed("primary")
        t.feed("\(ESC)[?1049h\(ESC)[2J\(ESC)[Halt")
        #expect(t.isAlternateScreen)
        t.resize(cols: 50, rows: 12)
        #expect(t.isAlternateScreen)
        #expect(t.text(row: 0) == "alt")
        t.feed("\(ESC)[?1049l")
        #expect(!t.isAlternateScreen)
        #expect(t.text(row: 0) == "primary")
    }

    // Overwriting either half of a wide character clears the orphaned partner cell so
    // wide glyphs do not visually overlap adjacent ASCII text; BMP emoji presentation
    // characters have width 2 while narrow arrows/checkmarks stay width 1.
    @Test
    func TestWideCharOverwriteAndEmojiWidths() {
        let t = Terminal(cols: 20, rows: 4)
        t.feed("日本")
        // Overwrite trailing half of 日 (col 1) with 'X' -> col 0 becomes space.
        t.feed("\(ESC)[1;2HX")
        #expect(t.text(row: 0) == " X本")
        // Overwrite lead half of 本 (col 2) with 'Y' -> col 3 becomes space (not ghost NUL).
        t.feed("\(ESC)[1;3HY")
        #expect(t.text(row: 0) == " XY")
        #expect(t.cell(row: 0, col: 3).codepoint == 32)

        // Emoji presentation width 2 vs narrow UI glyphs width 1.
        #expect(Terminal.width(of: 0x2705) == 2) // ✅
        #expect(Terminal.width(of: 0x26A1) == 2) // ⚡
        #expect(Terminal.width(of: 0x2794) == 1) // ➜
        #expect(Terminal.width(of: 0x2714) == 1) // ✔
        #expect(Terminal.width(of: 0x283F) == 1) // ⠿

        // Regional indicators and text-presentation symbols are narrow, as libc
        // wcwidth (which zsh uses) counts them: a flag is 2 cells, not 4.
        #expect(Terminal.width(of: 0x1F1FA) == 1) // regional indicator U
        #expect(Terminal.width(of: 0x1F6E0) == 1) // 🛠 (text presentation)
        #expect(Terminal.width(of: 0x1F680) == 2) // 🚀
        let flag = Terminal(cols: 20, rows: 1)
        flag.feed("🇺🇸X")
        #expect(flag.cell(row: 0, col: 2).codepoint == 0x58)
    }

    // DECSTBM clamps out-of-range bottom margin; origin mode offsets CUP/VPA/CPR;
    // DECSTR (CSI ! p) resets modes and scroll margins cleanly.
    @Test
    func TestScrollRegionOriginModeAndDECSTR() {
        let t = Terminal(cols: 40, rows: 10)
        var replies: [String] = []
        t.onResponse = { replies.append(String(decoding: $0, as: UTF8.self)) }

        t.feed("\(ESC)[3;999r") // clamped to rows 3..10 (indices 2..9)
        t.feed("\(ESC)[?6h")    // DECOM on -> home at row index 2
        #expect(t.cursor == CursorPosition(row: 2, col: 0))
        t.feed("\(ESC)[2;5H\(ESC)[6n") // row 2 inside region = screen row index 3
        #expect(t.cursor == CursorPosition(row: 3, col: 4))
        #expect(replies.last == "\(ESC)[2;5R")
        t.feed("\(ESC)[4d") // VPA 4 inside region = screen row index 5
        #expect(t.cursor == CursorPosition(row: 5, col: 4))

        // DECSTR soft reset turns off origin mode and resets scroll margins.
        t.feed("\(ESC)[!p\(ESC)[1;1H")
        #expect(t.cursor == CursorPosition(row: 0, col: 0))
    }
}
