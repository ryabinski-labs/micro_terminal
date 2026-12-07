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
}
