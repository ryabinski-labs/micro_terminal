import Darwin

public enum PressureLevel: Sendable { case warning, critical }

private struct ScreenState {
    var grid: [Cell]
    var cursorRow: Int
    var cursorCol: Int
    var pendingWrap: Bool
    var wrappedRows: [Bool]
}

/// xterm-256color subset emulator (A-001, REQ-004): CUP/CHA/HPA/VPA/CUU/CUD/CUF/CUB/
/// HPR/VPR/CPL/CNL, CHT/CBT/HTS/TBC/DECST8C, ED/EL/ECH/REP, IL/DL/ICH/DCH, SGR with
/// 256-color, 24-bit color and colon subparameters, DECSTBM, origin mode, IRM insert
/// mode, save/restore cursor, DECSTR, alternate screen (1047/1049/47), cursor visibility
/// (?25), application cursor keys (?1), bracketed paste (?2004), DSR/DA1, OSC 0/2/7,
/// UTF-8 with wide and zero-width characters, and scrollback for lines pushed off the top.
public final class Terminal {
    public private(set) var cols: Int
    public private(set) var rows: Int
    public private(set) var scrollback: Scrollback

    private var grid: [Cell]
    private var styleTable: [Style] = [Style()]
    private var styleIDs: [Style: UInt32] = [Style(): 0]
    private var currentStyleID: UInt32 = 0
    private var currentStyle = Style()

    private var cursorRow = 0
    private var cursorCol = 0
    private var pendingWrap = false
    /// DECAWM (``?7``): xterm's newline-glitch behavior depends on this mode. With
    /// auto-wrap off, a full row keeps overwriting its last cell instead of wrapping.
    private var autoWrap = true
    private var wrappedRows: [Bool]

    private var scrollTop = 0
    private var scrollBottom: Int
    private var originMode = false
    private var insertMode = false
    private var cursorVisible = true
    private var appCursorKeys = false

    private var savedCursorRow = 0
    private var savedCursorCol = 0
    private var savedPendingWrap = false
    private var savedStyle = Style()
    private var savedOriginMode = false
    private var savedAutoWrap = true

    private var tabStops: [Bool]
    private var lastGraphicChar: UInt32?

    private var primaryScreen: ScreenState?
    private var altScreen: ScreenState?

    public private(set) var isAlternateScreen = false
    public private(set) var bracketedPaste = false

    /// xterm mouse reporting (?1000 click, ?1002 drag, ?1003 motion). Programs such as
    /// fzf, htop, and vim enable it to receive clicks and wheel events.
    public enum MouseMode: Sendable {
        case off, click, drag, motion
    }
    public private(set) var mouseMode: MouseMode = .off
    /// SGR extended mouse coordinates (?1006), 1-based; the format fzf uses.
    public private(set) var sgrMouse = false
    public var mouseReportingEnabled: Bool { mouseMode != .off }
    public var mouseDragEnabled: Bool { mouseMode == .drag || mouseMode == .motion }
    public var mouseMotionEnabled: Bool { mouseMode == .motion }
    /// Directory the shell last reported with OSC 7, percent-decoded.
    public private(set) var reportedDirectory: String?
    public private(set) var currentTitle: String?
    /// Lines dropped by the most recent critical-pressure history release (for logging).
    public private(set) var lastReleasedHistoryLines = 0

    /// Responses the terminal sends back to the program (DSR, CPR). The app wires
    /// this to the PTY.
    public var onResponse: (([UInt8]) -> Void)?

    // Parser state.
    private enum ParserState: Equatable { case ground, escape, csi, osc, dcs, charset, hash }
    private var parserState: ParserState = .ground
    private var csiParams: [Int] = []
    private var csiParamIsSub: [Bool] = []
    private var csiCurrent = 0
    private var csiNextIsSub = false
    private var csiPrivate = false
    /// The private marker byte after `CSI` (`?`, `>`, `<`, `=`), if any. Only `?`
    /// switches on the DEC-private command set; the others select terminal extensions
    /// (xterm modifyOtherKeys, kitty keyboard protocol) that this emulator does not
    /// implement. They must never be dispatched as their unmarked counterpart: a
    /// program's `CSI < u` (kitty keyboard pop) is not `CSI u` (restore cursor).
    private var csiMarker: UInt8?
    /// Intermediate byte in `0x20...0x2F` (`$`, ` `, `!`, etc.) before the CSI final byte.
    /// Sequences carrying an intermediate select a different command family (e.g. DECRQM
    /// `CSI ? Ps $ p`, DECSTR `CSI ! p`, SL/SR `CSI Ps SP @/A`) and must not fall through
    /// to the unmarked final byte.
    private var csiIntermediate: UInt8?
    private var oscBuffer: [UInt8] = []
    private var oscPendingST = false
    private var dcsPendingST = false
    private var utf8Start: UInt32 = 0
    private var utf8Need = 0
    private var utf8Got: [UInt8] = []

    public init(cols: Int, rows: Int, scrollbackLines: Int = 10_000) {
        self.cols = cols
        self.rows = rows
        self.scrollback = Scrollback(capacityLines: scrollbackLines)
        self.grid = Array(repeating: Cell(), count: cols * rows)
        self.wrappedRows = Array(repeating: false, count: rows)
        self.tabStops = Self.defaultTabStops(cols: cols)
        self.scrollBottom = rows - 1
    }

    private static func defaultTabStops(cols: Int) -> [Bool] {
        (0..<cols).map { $0 > 0 && $0 % 8 == 0 }
    }

    // MARK: - Public state

    public var cursor: CursorPosition { CursorPosition(row: cursorRow, col: min(cursorCol, cols - 1)) }
    public var isCursorVisible: Bool { cursorVisible }

    public func cell(row: Int, col: Int) -> Cell {
        guard row >= 0, row < rows, col >= 0, col < cols else { return Cell() }
        return grid[row * cols + col]
    }

    public func style(forStyleID id: UInt32) -> Style {
        Int(id) < styleTable.count ? styleTable[Int(id)] : Style()
    }

    public func style(row: Int, col: Int) -> Style {
        style(forStyleID: cell(row: row, col: col).styleID)
    }

    public func text(row: Int) -> String {
        guard row >= 0, row < rows else { return "" }
        return rowText(row)
    }

    public var visibleText: [String] { (0..<rows).map { text(row: $0) } }

    /// The screen row as a history Line (trailing blanks trimmed, styles per column,
    /// soft-wrap flag preserved). Used for scrollback and for mixed scrollback views.
    public func line(row: Int) -> Line {
        guard row >= 0, row < rows else { return Line() }
        return lineFromRow(row, wrapped: wrappedRows[row])
    }

    /// Drop all history (Cmd-K / Clear Scrollback).
    public func clearScrollback(scrollbackLines: Int) {
        scrollback = Scrollback(capacityLines: scrollbackLines)
    }

    /// Resize the grid, preserving the top-left content.
    public func resize(cols newCols: Int, rows newRows: Int) {
        guard newCols > 0, newRows > 0 else { return }
        guard newCols != cols || newRows != rows else { return }
        grid = Self.resizedGrid(grid, fromCols: cols, fromRows: rows, toCols: newCols, toRows: newRows)
        var newWrapped = Array(repeating: false, count: newRows)
        for row in 0..<min(rows, newRows) { newWrapped[row] = wrappedRows[row] }
        wrappedRows = newWrapped
        var newTabs = Self.defaultTabStops(cols: newCols)
        for col in 0..<min(tabStops.count, newCols) { newTabs[col] = tabStops[col] }
        tabStops = newTabs
        if var primary = primaryScreen {
            primary.grid = Self.resizedGrid(primary.grid, fromCols: cols, fromRows: rows,
                                            toCols: newCols, toRows: newRows)
            var pw = Array(repeating: false, count: newRows)
            for row in 0..<min(rows, newRows) { pw[row] = primary.wrappedRows[row] }
            primary.wrappedRows = pw
            primary.cursorRow = min(primary.cursorRow, newRows - 1)
            primary.cursorCol = min(primary.cursorCol, newCols - 1)
            primary.pendingWrap = false
            primaryScreen = primary
        }
        altScreen = nil
        cols = newCols
        rows = newRows
        scrollTop = 0
        scrollBottom = newRows - 1
        cursorRow = min(cursorRow, newRows - 1)
        cursorCol = min(cursorCol, newCols - 1)
        pendingWrap = false
    }

    private static func resizedGrid(_ oldGrid: [Cell], fromCols: Int, fromRows: Int,
                                    toCols: Int, toRows: Int) -> [Cell] {
        var newGrid = Array(repeating: Cell(), count: toCols * toRows)
        let copyCols = min(fromCols, toCols)
        let copyRows = min(fromRows, toRows)
        for row in 0..<copyRows {
            for col in 0..<copyCols {
                newGrid[row * toCols + col] = oldGrid[row * fromCols + col]
            }
        }
        return newGrid
    }

    // MARK: - Selection and paste

    /// Plain text of the selection between two inclusive cell positions (screen
    /// coordinates): trailing spaces trimmed per row, soft-wrapped rows joined,
    /// trailing empty rows dropped (SC-010-a).
    public func selectedText(from start: CursorPosition, to end: CursorPosition) -> String {
        var a = start, b = end
        if a.row > b.row || (a.row == b.row && a.col > b.col) { swap(&a, &b) }
        a.row = max(0, min(a.row, rows - 1)); a.col = max(0, min(a.col, cols - 1))
        b.row = max(0, min(b.row, rows - 1)); b.col = max(0, min(b.col, cols - 1))
        var parts: [String] = []
        for row in a.row...b.row {
            let fromCol = row == a.row ? a.col : 0
            let toCol = row == b.row ? b.col : cols - 1
            var text = ""
            text.reserveCapacity(toCol - fromCol + 1)
            for col in fromCol...toCol {
                let codepoint = grid[row * cols + col].codepoint
                if codepoint == 0 { continue }
                if let scalar = UnicodeScalar(UInt32(codepoint)) { text.unicodeScalars.append(scalar) }
            }
            while text.hasSuffix(" ") { text.removeLast() }
            parts.append(text)
        }
        var result = ""
        for (i, part) in parts.enumerated() {
            if i > 0 && !wrappedRows[a.row + i - 1] { result += "\n" }
            result += part
        }
        while result.hasSuffix("\n") { result.removeLast() }
        return result
    }

    /// Bytes to send to the PTY for a paste of `text` (bracketed when mode 2004 is on).
    public func encodePaste(_ text: String) -> [UInt8] {
        guard bracketedPaste else { return Array(text.utf8) }
        var out: [UInt8] = [0x1B, 0x5B, 0x32, 0x30, 0x30, 0x7E] // ESC [ 2 0 0 ~
        out.append(contentsOf: text.utf8)
        out.append(contentsOf: [0x1B, 0x5B, 0x32, 0x30, 0x31, 0x7E]) // ESC [ 2 0 1 ~
        return out
    }

    /// Encode a mouse event for the program when it enabled mouse reporting. `col` and
    /// `row` are zero-based screen cells; the wire format is one-based. `button` is the
    /// xterm button code (0 left, 1 middle, 2 right, 64 wheel up, 65 wheel down) and may
    /// already include the motion bit (+32) or modifiers (+4 shift, +8 option, +16
    /// control). Returns nil when the program did not enable reporting.
    public func encodeMouse(button: Int, col: Int, row: Int, press: Bool) -> [UInt8]? {
        guard mouseReportingEnabled else { return nil }
        let x = max(0, min(cols - 1, col)) + 1
        let y = max(0, min(rows - 1, row)) + 1
        if sgrMouse {
            let terminator = press ? "M" : "m"
            return Array("\u{1B}[<\(button);\(x);\(y)\(terminator)".utf8)
        }
        // X10/Normal encoding: release is button 3, everything is offset by 32.
        let b = press ? button : 3
        return [0x1B, 0x5B, 0x4D,
                UInt8(clamping: 32 + b),
                UInt8(clamping: 32 + x),
                UInt8(clamping: 32 + y)]
    }

    // MARK: - Memory pressure

    public func handlePressure(_ level: PressureLevel) {
        switch level {
        case .warning:
            // A warning trims (compresses) but never drops history (SC-008-b).
            scrollback.trim()
        case .critical:
            scrollback.trim()
            let dropped = scrollback.releaseHistory(keepingNewest: 1_000)
            lastReleasedHistoryLines = dropped
            if dropped > 0 {
                // The marker must sit at the top of history (SC-008-a), so it is
                // prepended rather than appended (an append would evict it from hot).
                scrollback.prepend(Scrollback.markerLine(dropped: dropped))
            }
        }
    }

    /// Whether the program enabled application cursor keys (mode ?1).
    public var usesApplicationCursorKeys: Bool { appCursorKeys }

    // MARK: - Feeding bytes

    /// Concrete overloads, not a generic Sequence: the PTY hot path feeds through
    /// here and cross-module generic dispatch (witness-table `next()` per byte)
    /// cost ~3x throughput on a 100 MB cat (SC-018-a).
    public func feed(_ bytes: [UInt8]) {
        feed(bytes[...])
    }

    /// Slice overload: lets the controller feed a reusable read buffer without copying.
    /// Printable ASCII runs (the bulk of a `cat` flood) bypass the parser's per-byte
    /// state machine and go straight to `printChar`, which is ~2x faster (SC-018-a).
    public func feed(_ bytes: ArraySlice<UInt8>) {
        var index = bytes.startIndex
        let end = bytes.endIndex
        while index < end {
            if parserState == .ground, utf8Need == 0 {
                let start = index
                while index < end {
                    let byte = bytes[index]
                    if byte < 0x20 || byte > 0x7E { break }
                    index += 1
                }
                if index > start {
                    printASCIIRun(bytes[start..<index])
                    continue
                }
            }
            feedByte(bytes[index])
            index += 1
        }
    }

    public func feed(_ string: String) { feed(Array(string.utf8)) }

    private func feedByte(_ b: UInt8) {
        switch parserState {
        case .ground: groundByte(b)
        case .escape: escapeByte(b)
        case .csi: csiByte(b)
        case .osc: oscByte(b)
        case .dcs: dcsByte(b)
        case .hash: hashByte(b)
        case .charset: parserState = .ground
        }
    }

    private func groundByte(_ b: UInt8) {
        // Mid UTF-8 sequence: this byte is a continuation byte (0x80...0xBF), which
        // overlaps the C1 control range. Route it to the UTF-8 assembler first so
        // multi-byte characters are not mistaken for C1 controls (SC-004-g).
        if utf8Need > 0 {
            utf8Byte(b)
            return
        }
        switch b {
        case 0x1B:
            parserState = .escape
        case 0x07:
            break // BEL
        case 0x08:
            cursorCol = max(0, cursorCol - 1)
            pendingWrap = false
        case 0x09:
            tabForward(1)
        case 0x0A, 0x0B, 0x0C:
            newline()
            pendingWrap = false
        case 0x0D:
            cursorCol = 0
            pendingWrap = false
        case 0x0E, 0x0F:
            break // SO/SI: charset shifts, unused
        case 0x18, 0x1A:
            break // CAN/SUB
        case 0x9B:
            resetCSI()
            parserState = .csi
        case 0x90:
            parserState = .dcs
        case 0x9D:
            oscBuffer = []
            parserState = .osc
        case 0x80...0x9F, 0x00...0x1F, 0x7F:
            break // other C0/C1/DEL: ignored
        default:
            if b < 0x20 { break }
            utf8Byte(b)
        }
    }

    private func escapeByte(_ b: UInt8) {
        parserState = .ground
        switch b {
        case UInt8(ascii: "["):
            resetCSI()
            parserState = .csi
        case UInt8(ascii: "]"):
            oscBuffer = []
            oscPendingST = false
            parserState = .osc
        case UInt8(ascii: "P"), UInt8(ascii: "X"), UInt8(ascii: "^"), UInt8(ascii: "_"):
            dcsPendingST = false
            parserState = .dcs
        case UInt8(ascii: "#"):
            parserState = .hash
        case 0x20...0x2F:
            parserState = .charset
        case UInt8(ascii: "="), UInt8(ascii: ">"):
            break // keypad modes
        case UInt8(ascii: "7"):
            saveCursor()
        case UInt8(ascii: "8"):
            restoreCursor(full: true)
        case UInt8(ascii: "D"):
            newline() // IND
            pendingWrap = false
        case UInt8(ascii: "M"):
            reverseIndex() // RI
        case UInt8(ascii: "E"):
            cursorCol = 0
            newline() // NEL
            pendingWrap = false
        case UInt8(ascii: "H"):
            if cursorCol >= 0 && cursorCol < tabStops.count {
                tabStops[cursorCol] = true // HTS
            }
        case UInt8(ascii: "c"):
            reset() // RIS
        default:
            break
        }
    }

    /// ESC # 8 (DECALN): the screen-alignment pattern. Vttest's cursor-movement
    /// screen uses it to paint the E frame before drawing the border.
    private func hashByte(_ b: UInt8) {
        parserState = .ground
        guard b == UInt8(ascii: "8") else { return }
        for row in 0..<rows {
            for col in 0..<cols {
                grid[row * cols + col] = Cell(codepoint: 0x45, styleID: 0)
            }
            wrappedRows[row] = false
        }
        moveHome()
    }

    private func resetCSI() {
        csiParams = []
        csiParamIsSub = []
        csiCurrent = 0
        csiNextIsSub = false
        csiPrivate = false
        csiMarker = nil
        csiIntermediate = nil
    }

    private func csiByte(_ b: UInt8) {
        switch b {
        case 0x30...0x39:
            if csiCurrent < 1_000_000 { csiCurrent = csiCurrent * 10 + Int(b - 0x30) }
        case UInt8(ascii: ";"):
            csiParams.append(csiCurrent)
            csiParamIsSub.append(csiNextIsSub)
            csiCurrent = 0
            csiNextIsSub = false
        case UInt8(ascii: ":"):
            csiParams.append(csiCurrent)
            csiParamIsSub.append(csiNextIsSub)
            csiCurrent = 0
            csiNextIsSub = true
        case UInt8(ascii: "?"):
            csiPrivate = true
            csiMarker = b
        case UInt8(ascii: ">"), UInt8(ascii: "<"), UInt8(ascii: "="):
            csiMarker = b // private/extension marker; see dispatchCSI
        case 0x20...0x2F:
            csiIntermediate = b
        case 0x40...0x7E:
            csiParams.append(csiCurrent)
            csiParamIsSub.append(csiNextIsSub)
            dispatchCSI(final: b)
            parserState = .ground
        case 0x18, 0x1A:
            parserState = .ground
        case 0x1B:
            parserState = .escape
        default:
            parserState = .ground
        }
    }

    private func oscByte(_ b: UInt8) {
        if oscPendingST {
            if b == 0x1B { return }
            oscPendingST = false
            if b == UInt8(ascii: "\\") {
                finishOSC()
                parserState = .ground
            } else {
                oscBuffer.append(0x1B)
                oscBuffer.append(b)
            }
            return
        }
        switch b {
        case 0x07:
            finishOSC()
            parserState = .ground
        case 0x1B:
            oscPendingST = true
        default:
            if oscBuffer.count < 4_096 { oscBuffer.append(b) }
        }
    }

    private func dcsByte(_ b: UInt8) {
        if dcsPendingST {
            if b == 0x1B { return }
            dcsPendingST = false
            if b == UInt8(ascii: "\\") { parserState = .ground }
            return
        }
        if b == 0x1B { dcsPendingST = true }
        // DCS payloads (sixel, kitty graphics, ...) are consumed and ignored (A-001).
    }

    private func finishOSC() {
        let text = String(decoding: oscBuffer, as: UTF8.self)
        oscBuffer = []
        guard let semi = text.firstIndex(of: ";") else { return }
        let code = text[text.startIndex..<semi]
        let payload = String(text[text.index(after: semi)...])
        switch code {
        case "0", "2":
            currentTitle = payload
        case "7":
            reportedDirectory = decodeOSC7(payload)
        case "52":
            break // clipboard access disabled (A-001)
        default:
            break
        }
    }

    private func decodeOSC7(_ payload: String) -> String {
        var path = payload
        if path.hasPrefix("file://") {
            let rest = path.dropFirst("file://".count)
            if let slash = rest.firstIndex(of: "/") {
                path = String(rest[slash...])
            } else {
                path = "/"
            }
        }
        return percentDecode(path)
    }

    private func percentDecode(_ s: String) -> String {
        var bytes: [UInt8] = []
        var iterator = s.utf8.makeIterator()
        while let b = iterator.next() {
            if b == 0x25, let h1 = iterator.next(), let h2 = iterator.next(),
               let d1 = Self.hexValue(h1), let d2 = Self.hexValue(h2) {
                bytes.append(UInt8(d1 * 16 + d2))
            } else {
                bytes.append(b)
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func hexValue(_ byte: UInt8) -> Int? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return Int(byte - UInt8(ascii: "0"))
        case UInt8(ascii: "a")...UInt8(ascii: "f"): return Int(byte - UInt8(ascii: "a")) + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): return Int(byte - UInt8(ascii: "A")) + 10
        default: return nil
        }
    }

    // MARK: - UTF-8

    private func utf8Byte(_ b: UInt8) {
        if utf8Need > 0 {
            if b & 0xC0 == 0x80 {
                utf8Got.append(b)
                if utf8Got.count == utf8Need {
                    emitUTF8()
                }
                return
            }
            // Invalid continuation: restart with this byte.
            utf8Need = 0
            utf8Got = []
            utf8Byte(b)
            return
        }
        if b < 0x80 {
            printChar(UInt32(b))
            return
        }
        switch b {
        case 0xC0...0xDF:
            utf8Start = UInt32(b & 0x1F); utf8Need = 2
        case 0xE0...0xEF:
            utf8Start = UInt32(b & 0x0F); utf8Need = 3
        case 0xF0...0xF7:
            utf8Start = UInt32(b & 0x07); utf8Need = 4
        default:
            return // invalid leading byte
        }
        utf8Got = [b]
    }

    private func emitUTF8() {
        var codepoint = utf8Start
        for byte in utf8Got.dropFirst() {
            codepoint = (codepoint << 6) | UInt32(byte & 0x3F)
        }
        let need = utf8Need
        utf8Need = 0
        utf8Got = []
        // Reject overlong encodings, surrogates, and out-of-range values.
        let minimum: UInt32 = need == 2 ? 0x80 : need == 3 ? 0x800 : need == 4 ? 0x10000 : 0
        if codepoint < minimum || codepoint > 0x10FFFF { return }
        if codepoint >= 0xD800 && codepoint <= 0xDFFF { return }
        printChar(codepoint)
    }

    // MARK: - Printing

    /// Fast path for a run of printable ASCII bytes. The general `printChar`
    /// path resolves width, insert mode and UTF-8 state for every byte; a `cat`
    /// flood is almost entirely single-width ASCII, so filling the grid directly
    /// removes that per-byte overhead (SC-018-a).
    private func printASCIIRun(_ run: ArraySlice<UInt8>) {
        var index = run.startIndex
        while index < run.endIndex {
            if insertMode {
                printChar(UInt32(run[index]))
                index += 1
                continue
            }
            if pendingWrap || cursorCol >= cols {
                if autoWrap {
                    if pendingWrap { wrappedRows[cursorRow] = true }
                    newline()
                    cursorCol = 0
                } else {
                    cursorCol = cols - 1
                }
                pendingWrap = false
            }
            let count = min(cols - cursorCol, run.endIndex - index)
            let base = cursorRow * cols + cursorCol
            // If overwriting the trailing half of a wide char at the start of the run,
            // or the lead half of a wide char at the end, clear its orphaned partner.
            if cursorCol > 0 && grid[base].codepoint == 0 {
                grid[base - 1] = Cell(codepoint: 32, styleID: grid[base - 1].styleID)
            }
            if cursorCol + count < cols && grid[base + count].codepoint == 0 {
                grid[base + count] = Cell(codepoint: 32, styleID: grid[base + count].styleID)
            }
            for offset in 0..<count {
                grid[base + offset] = Cell(codepoint: UInt32(run[index + offset]),
                                           styleID: currentStyleID)
            }
            cursorCol += count
            index += count
            if cursorCol >= cols {
                cursorCol = cols - 1
                pendingWrap = true
            }
        }
        if let last = run.last {
            lastGraphicChar = UInt32(last)
        }
    }

    private func printChar(_ codepoint: UInt32) {
        guard codepoint >= 0x20, codepoint != 0x7F else { return }
        let width = Self.width(of: codepoint)
        guard width > 0 else { return }
        lastGraphicChar = codepoint
        if pendingWrap || cursorCol + width > cols {
            if autoWrap {
                if pendingWrap { wrappedRows[cursorRow] = true }
                newline()
                cursorCol = 0
                pendingWrap = false
            } else {
                // DECAWM off: overwrite the last cell instead of wrapping.
                cursorCol = max(0, cols - width)
                pendingWrap = false
            }
        }
        if insertMode {
            var col = cols - 1
            while col >= cursorCol + width {
                grid[cursorRow * cols + col] = grid[cursorRow * cols + col - width]
                col -= 1
            }
            for col in cursorCol..<min(cursorCol + width, cols) {
                grid[cursorRow * cols + col] = Cell()
            }
        }
        let index = cursorRow * cols + cursorCol
        // Clear orphaned halves if overwriting part of an existing wide character.
        if cursorCol > 0 && grid[index].codepoint == 0 {
            grid[index - 1] = Cell(codepoint: 32, styleID: grid[index - 1].styleID)
        }
        if width == 1 && cursorCol + 1 < cols && grid[index + 1].codepoint == 0 {
            grid[index + 1] = Cell(codepoint: 32, styleID: grid[index + 1].styleID)
        } else if width == 2 && cursorCol + 2 < cols && grid[index + 2].codepoint == 0 {
            grid[index + 2] = Cell(codepoint: 32, styleID: grid[index + 2].styleID)
        }
        grid[index] = Cell(codepoint: codepoint, styleID: currentStyleID)
        if width == 2 && cursorCol + 1 < cols {
            grid[index + 1] = Cell(codepoint: 0, styleID: currentStyleID)
        }
        cursorCol += width
        if cursorCol >= cols {
            cursorCol = cols - 1
            pendingWrap = true
        }
    }

    /// East Asian Wide/Fullwidth widths (SC-004-g): ➜ (U+2794, ambiguous) is narrow;
    /// CJK, Hangul, and emoji presentation blocks are wide; combining marks and
    /// variation selectors are zero-width so they do not shift the cursor column.
    public static func width(of codepoint: UInt32) -> Int {
        let cp = Int(codepoint)
        // Fast path: ASCII and Latin-1/Extended below U+0300 are always narrow.
        if cp < 0x0300 { return 1 }
        // Zero-width combining marks, format characters, and variation selectors.
        if (0x0300...0x036F).contains(cp)
            || (0x1AB0...0x1AFF).contains(cp)
            || (0x1DC0...0x1DFF).contains(cp)
            || (0x200B...0x200F).contains(cp)
            || (0x202A...0x202E).contains(cp)
            || (0x2060...0x206F).contains(cp)
            || (0x20D0...0x20FF).contains(cp)
            || (0xFE00...0xFE0F).contains(cp)
            || (0xFE20...0xFE2F).contains(cp)
            || cp == 0xFEFF
            || (0xE0100...0xE01EF).contains(cp)
        {
            return 0
        }
        if cp < 0x1100 { return 1 }
        if (0x1100...0x115F).contains(cp)
            || (0x231A...0x231B).contains(cp)
            || (0x23E9...0x23EC).contains(cp)
            || cp == 0x23F0 || cp == 0x23F3
            || (0x25FD...0x25FE).contains(cp)
            || (0x2614...0x2615).contains(cp)
            || (0x2648...0x2653).contains(cp)
            || cp == 0x267F || cp == 0x2693 || cp == 0x26A1
            || (0x26AA...0x26AB).contains(cp)
            || (0x26BD...0x26BE).contains(cp)
            || (0x26C4...0x26C5).contains(cp)
            || cp == 0x26CE || cp == 0x26D4 || cp == 0x26EA
            || (0x26F2...0x26F3).contains(cp)
            || cp == 0x26F5 || cp == 0x26FA || cp == 0x26FD
            || cp == 0x2705 || (0x270A...0x270B).contains(cp)
            || cp == 0x2728 || cp == 0x274C || cp == 0x274E
            || (0x2753...0x2755).contains(cp) || cp == 0x2757
            || (0x2795...0x2797).contains(cp) || cp == 0x27B0 || cp == 0x27BF
            || (0x2B1B...0x2B1C).contains(cp) || cp == 0x2B50 || cp == 0x2B55
            || (0x2E80...0x303E).contains(cp)
            || (0x3041...0x33FF).contains(cp)
            || (0x3400...0x4DBF).contains(cp)
            || (0x4E00...0x9FFF).contains(cp)
            || (0xA000...0xA4CF).contains(cp)
            || (0xA960...0xA97F).contains(cp)
            || (0xAC00...0xD7A3).contains(cp)
            || (0xF900...0xFAFF).contains(cp)
            || (0xFE10...0xFE19).contains(cp)
            || (0xFF00...0xFF60).contains(cp)
            || (0xFFE0...0xFFE6).contains(cp)
            || cp == 0x1F004 || cp == 0x1F0CF || cp == 0x1F18E
            || (0x1F191...0x1F19A).contains(cp)
            || (0x1F200...0x1F2FF).contains(cp)
            || (0x1F300...0x1F64F).contains(cp)
            // Transport block: only the East Asian Wide ranges. Regional indicators
            // (U+1F1E6...1F1FF) and text-presentation symbols such as 🛠 stay narrow,
            // matching libc wcwidth, or a flag would take 4 cells and shift the line.
            || (0x1F680...0x1F6C5).contains(cp) || cp == 0x1F6CC
            || (0x1F6D0...0x1F6D2).contains(cp)
            || (0x1F6D5...0x1F6D7).contains(cp)
            || (0x1F6DC...0x1F6DF).contains(cp)
            || (0x1F6EB...0x1F6EC).contains(cp)
            || (0x1F6F4...0x1F6FC).contains(cp)
            || (0x1F900...0x1F9FF).contains(cp)
            || (0x1FA70...0x1FAFF).contains(cp)
            || (0x20000...0x2FFFD).contains(cp)
            || (0x30000...0x3FFFD).contains(cp)
        {
            return 2
        }
        return 1
    }

    // MARK: - Cursor and scrolling

    private func moveCursor(row: Int, col: Int) {
        let top = originMode ? scrollTop : 0
        let bottom = originMode ? scrollBottom : rows - 1
        cursorRow = min(max(row, top), max(bottom, top))
        cursorCol = min(max(col, 0), cols - 1)
        pendingWrap = false
    }

    private func moveCursorUp(_ n: Int) {
        let minRow = cursorRow >= scrollTop ? scrollTop : 0
        cursorRow = max(minRow, cursorRow - n)
        pendingWrap = false
    }

    private func moveCursorDown(_ n: Int) {
        let maxRow = cursorRow <= scrollBottom ? scrollBottom : rows - 1
        cursorRow = min(maxRow, cursorRow + n)
        pendingWrap = false
    }

    private func tabForward(_ n: Int) {
        guard cols > 0, n > 0 else { return }
        var col = cursorCol
        for _ in 0..<n {
            var next = col + 1
            while next < cols - 1 && !tabStops[next] {
                next += 1
            }
            col = min(next, cols - 1)
            if col == cols - 1 { break }
        }
        cursorCol = col
        pendingWrap = false
    }

    private func tabBackward(_ n: Int) {
        guard cols > 0, n > 0 else { return }
        var col = cursorCol
        for _ in 0..<n {
            if col == 0 { break }
            var prev = col - 1
            while prev > 0 && !tabStops[prev] {
                prev -= 1
            }
            col = prev
        }
        cursorCol = col
        pendingWrap = false
    }

    private func saveCursor() {
        savedCursorRow = cursorRow
        savedCursorCol = cursorCol
        savedPendingWrap = pendingWrap
        savedStyle = currentStyle
        savedOriginMode = originMode
        savedAutoWrap = autoWrap
    }

    private func restoreCursor(full: Bool) {
        if full {
            currentStyle = savedStyle
            currentStyleID = styleID(for: currentStyle)
            originMode = savedOriginMode
            autoWrap = savedAutoWrap
        }
        moveCursor(row: savedCursorRow, col: savedCursorCol)
        if full && savedPendingWrap && cursorCol == cols - 1 {
            pendingWrap = true
        }
    }

    private func moveHome() {
        cursorRow = originMode ? scrollTop : 0
        cursorCol = 0
        pendingWrap = false
    }

    private func newline() {
        if cursorRow == scrollBottom {
            let fullScreen = scrollTop == 0 && scrollBottom == rows - 1
            scrollUp(from: scrollTop, to: scrollBottom, toScrollback: fullScreen)
        } else if cursorRow < rows - 1 {
            cursorRow += 1
        }
    }

    private func reverseIndex() {
        if cursorRow == scrollTop {
            scrollDown(from: scrollTop, to: scrollBottom)
        } else if cursorRow > 0 {
            cursorRow -= 1
        }
        pendingWrap = false
    }

    private func scrollUp(from top: Int, to bottom: Int, toScrollback: Bool) {
        if toScrollback && scrollback.capacityLines > 0 {
            scrollback.append(lineFromRow(top, wrapped: wrappedRows[top]))
        }
        // One memmove shifts the whole region. Per-row copyRow calls cost 39
        // exclusivity checks and short copies per scroll line (SC-018-a).
        let cellCount = (bottom - top) * cols
        if cellCount > 0 {
            grid.withUnsafeMutableBufferPointer { buf -> Void in
                memmove(buf.baseAddress! + top * cols,
                        buf.baseAddress! + (top + 1) * cols,
                        cellCount * MemoryLayout<Cell>.size)
            }
        }
        for row in top..<bottom {
            wrappedRows[row] = wrappedRows[row + 1]
        }
        clearRow(bottom)
        wrappedRows[bottom] = false
    }

    private func scrollDown(from top: Int, to bottom: Int) {
        let cellCount = (bottom - top) * cols
        if cellCount > 0 {
            grid.withUnsafeMutableBufferPointer { buf -> Void in
                memmove(buf.baseAddress! + (top + 1) * cols,
                        buf.baseAddress! + top * cols,
                        cellCount * MemoryLayout<Cell>.size)
            }
        }
        for row in stride(from: bottom, through: top + 1, by: -1) {
            wrappedRows[row] = wrappedRows[row - 1]
        }
        clearRow(top)
        wrappedRows[top] = false
    }

    /// Single-row copy, used by the insert/delete-line CSI paths (IL/DL).
    private func copyRow(from src: Int, to dst: Int) {
        let byteCount = cols * MemoryLayout<Cell>.size
        grid.withUnsafeMutableBufferPointer { buf in
            _ = memmove(buf.baseAddress! + dst * cols, buf.baseAddress! + src * cols, byteCount)
        }
    }

    private func clearRow(_ row: Int) {
        let blank = Cell(codepoint: 32, styleID: eraseStyleID)
        let start = row * cols
        for col in 0..<cols { grid[start + col] = blank }
    }

    /// Erased cells keep the current background color (DECSED behavior).
    private var eraseStyleID: UInt32 {
        var style = Style()
        style.bg = currentStyle.bg
        return styleID(for: style)
    }

    private func eraseCells(row: Int, from: Int, to: Int) {
        let lo = max(from, 0)
        let hi = min(to, cols - 1)
        guard lo <= hi else { return }
        let blank = Cell(codepoint: 32, styleID: eraseStyleID)
        let start = row * cols
        if lo > 0 && grid[start + lo].codepoint == 0 {
            grid[start + lo - 1] = blank
        }
        if hi + 1 < cols && grid[start + hi + 1].codepoint == 0 {
            grid[start + hi + 1] = blank
        }
        for col in lo...hi { grid[start + col] = blank }
    }

    // MARK: - Line extraction

    private func rowText(_ row: Int) -> String {
        var last = -1
        let start = row * cols
        for col in 0..<cols {
            if grid[start + col].codepoint != 32 { last = col }
        }
        guard last >= 0 else { return "" }
        var text = ""
        text.reserveCapacity(last + 1)
        for col in 0...last {
            let codepoint = grid[start + col].codepoint
            if codepoint == 0 { continue }
            if let scalar = UnicodeScalar(UInt32(codepoint)) { text.unicodeScalars.append(scalar) }
        }
        return text
    }

    /// Reusable UTF-8 scratch for line extraction: avoids a per-cell String append
    /// and keeps the scroll path allocation-light (SC-018-a throughput).
    private var lineTextScratch: [UInt8] = []

    private func lineFromRow(_ row: Int, wrapped: Bool) -> Line {
        let start = row * cols
        var last = -1
        var uniformDefault = true
        for col in 0..<cols {
            let cell = grid[start + col]
            if cell.codepoint != 32 { last = col }
            if cell.styleID != 0 { uniformDefault = false }
        }
        guard last >= 0 else { return Line(text: "", styles: [], wrapped: wrapped) }
        lineTextScratch.removeAll(keepingCapacity: true)
        var styles: [Style] = []
        if !uniformDefault { styles.reserveCapacity(last + 1) }
        for col in 0...last {
            let cell = grid[start + col]
            let codepoint = cell.codepoint
            if codepoint == 0 { continue }
            appendUTF8(codepoint, into: &lineTextScratch)
            if !uniformDefault { styles.append(styleTable[Int(cell.styleID)]) }
        }
        let text = String(decoding: lineTextScratch, as: UTF8.self)
        return Line(text: text, styles: styles, wrapped: wrapped)
    }

    private func appendUTF8(_ codepoint: UInt32, into buffer: inout [UInt8]) {
        if codepoint < 0x80 {
            buffer.append(UInt8(codepoint))
        } else if codepoint < 0x800 {
            buffer.append(UInt8(0xC0 | (codepoint >> 6)))
            buffer.append(UInt8(0x80 | (codepoint & 0x3F)))
        } else if codepoint < 0x10000 {
            buffer.append(UInt8(0xE0 | (codepoint >> 12)))
            buffer.append(UInt8(0x80 | ((codepoint >> 6) & 0x3F)))
            buffer.append(UInt8(0x80 | (codepoint & 0x3F)))
        } else {
            buffer.append(UInt8(0xF0 | (codepoint >> 18)))
            buffer.append(UInt8(0x80 | ((codepoint >> 12) & 0x3F)))
            buffer.append(UInt8(0x80 | ((codepoint >> 6) & 0x3F)))
            buffer.append(UInt8(0x80 | (codepoint & 0x3F)))
        }
    }

    // MARK: - CSI dispatch

    private func param(_ i: Int, _ fallback: Int) -> Int {
        i < csiParams.count && csiParams[i] > 0 ? csiParams[i] : fallback
    }

    private func dispatchCSI(final: UInt8) {
        // Sequences with an intermediate byte (e.g. DECRQM `CSI ? Ps $ p`, DECSCUSR
        // `CSI Ps SP q`, SL/SR `CSI Ps SP @/A`) belong to a different command family.
        // Only DECSTR (`CSI ! p`) is handled; everything else is ignored instead of
        // running the unmarked final byte.
        if let intermediate = csiIntermediate {
            if csiMarker == nil && intermediate == UInt8(ascii: "!") && final == UInt8(ascii: "p") {
                softReset()
            }
            return
        }
        // Only `?` selects the DEC-private command set. Sequences with a `>`, `<`, or
        // `=` marker are terminal extensions (xterm modifyOtherKeys, kitty keyboard)
        // that this emulator does not implement; they must be ignored rather than
        // dispatched as the unmarked command. `ESC[<u` is kitty keyboard pop, not
        // cursor restore — treating it as restore moved the cursor into the output and
        // the shell prompt's `ESC[J` then erased the command's output (2026-12-07).
        if let marker = csiMarker {
            guard marker == UInt8(ascii: "?") else { return }
            switch final {
            case UInt8(ascii: "h"), UInt8(ascii: "l"):
                applyModes(set: final == UInt8(ascii: "h"))
            case UInt8(ascii: "J"):
                eraseDisplay(param(0, 0))
            case UInt8(ascii: "K"):
                eraseLine(param(0, 0))
            case UInt8(ascii: "n"):
                if param(0, 0) == 6 {
                    let reportedRow = originMode ? (cursorRow - scrollTop + 1) : (cursorRow + 1)
                    respond(Array("\u{1B}[?\(reportedRow);\(cursorCol + 1)R".utf8))
                }
            case UInt8(ascii: "W"):
                // DECST8C: reset tab stops to every 8 columns.
                if param(0, 0) == 5 {
                    tabStops = Self.defaultTabStops(cols: cols)
                }
            default:
                break
            }
            return
        }
        switch final {
        case UInt8(ascii: "A"): moveCursorUp(param(0, 1))
        case UInt8(ascii: "B"), UInt8(ascii: "e"): moveCursorDown(param(0, 1))
        case UInt8(ascii: "C"), UInt8(ascii: "a"): moveCursor(row: cursorRow, col: cursorCol + param(0, 1))
        case UInt8(ascii: "D"): moveCursor(row: cursorRow, col: cursorCol - param(0, 1))
        case UInt8(ascii: "E"):
            moveCursorDown(param(0, 1))
            cursorCol = 0
        case UInt8(ascii: "F"):
            moveCursorUp(param(0, 1))
            cursorCol = 0
        case UInt8(ascii: "G"), UInt8(ascii: "`"):
            moveCursor(row: cursorRow, col: param(0, 1) - 1)
        case UInt8(ascii: "d"):
            let base = originMode ? scrollTop : 0
            moveCursor(row: base + param(0, 1) - 1, col: cursorCol)
        case UInt8(ascii: "H"), UInt8(ascii: "f"):
            let base = originMode ? scrollTop : 0
            let row = base + param(0, 1) - 1
            let col = csiParams.count > 1 && csiParams[1] > 0 ? csiParams[1] - 1 : 0
            moveCursor(row: row, col: col)
        case UInt8(ascii: "I"): tabForward(param(0, 1))
        case UInt8(ascii: "Z"): tabBackward(param(0, 1))
        case UInt8(ascii: "g"):
            switch param(0, 0) {
            case 0:
                if cursorCol >= 0 && cursorCol < tabStops.count { tabStops[cursorCol] = false }
            case 3:
                tabStops = Array(repeating: false, count: cols)
            default: break
            }
        case UInt8(ascii: "J"): eraseDisplay(param(0, 0))
        case UInt8(ascii: "K"): eraseLine(param(0, 0))
        case UInt8(ascii: "X"): eraseCharacters(param(0, 1))
        case UInt8(ascii: "b"): repeatLastChar(param(0, 1))
        case UInt8(ascii: "L"): insertLines(param(0, 1))
        case UInt8(ascii: "M"): deleteLines(param(0, 1))
        case UInt8(ascii: "@"): insertCells(param(0, 1))
        case UInt8(ascii: "P"): deleteCells(param(0, 1))
        case UInt8(ascii: "S"): scrollRegionUp(param(0, 1))
        case UInt8(ascii: "T"): scrollRegionDown(param(0, 1))
        case UInt8(ascii: "r"): setScrollRegion()
        case UInt8(ascii: "s"):
            savedCursorRow = cursorRow
            savedCursorCol = cursorCol
            savedPendingWrap = pendingWrap
        case UInt8(ascii: "u"):
            restoreCursor(full: false)
        case UInt8(ascii: "m"):
            applySGR(csiParams.isEmpty ? [0] : csiParams,
                     isSub: csiParams.isEmpty ? [false] : csiParamIsSub)
        case UInt8(ascii: "c"):
            if param(0, 0) == 0 {
                respond(Array("\u{1B}[?1;2c".utf8))
            }
        case UInt8(ascii: "n"):
            switch param(0, 0) {
            case 5: respond([0x1B, 0x5B, 0x30, 0x6E]) // ESC [ 0 n
            case 6:
                let reportedRow = originMode ? (cursorRow - scrollTop + 1) : (cursorRow + 1)
                respond(Array("\u{1B}[\(reportedRow);\(cursorCol + 1)R".utf8))
            default: break
            }
        case UInt8(ascii: "h"), UInt8(ascii: "l"):
            applyModes(set: final == UInt8(ascii: "h"))
        default:
            break
        }
    }

    private func eraseDisplay(_ mode: Int) {
        switch mode {
        case 0:
            eraseCells(row: cursorRow, from: cursorCol, to: cols - 1)
            wrappedRows[cursorRow] = false
            for row in (cursorRow + 1)..<rows { clearRow(row); wrappedRows[row] = false }
        case 1:
            for row in 0..<cursorRow { clearRow(row); wrappedRows[row] = false }
            eraseCells(row: cursorRow, from: 0, to: cursorCol)
        case 2, 3:
            for row in 0..<rows { clearRow(row); wrappedRows[row] = false }
            if mode == 3 { scrollback = Scrollback(capacityLines: scrollback.capacityLines) }
        default:
            break
        }
    }

    private func eraseLine(_ mode: Int) {
        switch mode {
        case 0:
            eraseCells(row: cursorRow, from: cursorCol, to: cols - 1)
            wrappedRows[cursorRow] = false
        case 1:
            eraseCells(row: cursorRow, from: 0, to: cursorCol)
        case 2:
            eraseCells(row: cursorRow, from: 0, to: cols - 1)
            wrappedRows[cursorRow] = false
        default:
            break
        }
    }

    private func eraseCharacters(_ n: Int) {
        let count = min(n, cols - cursorCol)
        guard count > 0 else { return }
        eraseCells(row: cursorRow, from: cursorCol, to: cursorCol + count - 1)
        if cursorCol + count >= cols {
            wrappedRows[cursorRow] = false
        }
        pendingWrap = false
    }

    private func repeatLastChar(_ n: Int) {
        guard let cp = lastGraphicChar, n > 0 else { return }
        let count = min(n, cols * rows)
        for _ in 0..<count {
            printChar(cp)
        }
    }

    private func respond(_ bytes: [UInt8]) {
        onResponse?(bytes)
    }

    private func insertLines(_ n: Int) {
        guard cursorRow >= scrollTop, cursorRow <= scrollBottom else { return }
        let count = min(n, scrollBottom - cursorRow + 1)
        guard count > 0 else { return }
        if scrollBottom >= cursorRow + count {
            for row in stride(from: scrollBottom, through: cursorRow + count, by: -1) {
                copyRow(from: row - count, to: row)
                wrappedRows[row] = wrappedRows[row - count]
            }
        }
        for row in cursorRow..<(cursorRow + count) {
            clearRow(row)
            wrappedRows[row] = false
        }
        cursorCol = 0
        pendingWrap = false
    }

    private func deleteLines(_ n: Int) {
        guard cursorRow >= scrollTop, cursorRow <= scrollBottom else { return }
        let count = min(n, scrollBottom - cursorRow + 1)
        guard count > 0 else { return }
        if cursorRow <= scrollBottom - count {
            for row in cursorRow...(scrollBottom - count) {
                copyRow(from: row + count, to: row)
                wrappedRows[row] = wrappedRows[row + count]
            }
        }
        for row in (scrollBottom - count + 1)...scrollBottom {
            clearRow(row)
            wrappedRows[row] = false
        }
        cursorCol = 0
        pendingWrap = false
    }

    private func insertCells(_ n: Int) {
        let count = min(n, cols - cursorCol)
        guard count > 0 else { return }
        var col = cols - 1
        while col >= cursorCol + count {
            grid[cursorRow * cols + col] = grid[cursorRow * cols + col - count]
            col -= 1
        }
        for col in cursorCol..<min(cursorCol + count, cols) {
            grid[cursorRow * cols + col] = Cell(codepoint: 32, styleID: eraseStyleID)
        }
        wrappedRows[cursorRow] = false
        pendingWrap = false
    }

    private func deleteCells(_ n: Int) {
        let count = min(n, cols - cursorCol)
        guard count > 0 else { return }
        for col in cursorCol..<max(cols - count, cursorCol) {
            grid[cursorRow * cols + col] = grid[cursorRow * cols + col + count]
        }
        for col in max(cursorCol, cols - count)..<cols {
            grid[cursorRow * cols + col] = Cell(codepoint: 32, styleID: eraseStyleID)
        }
        wrappedRows[cursorRow] = false
        pendingWrap = false
    }

    private func scrollRegionUp(_ n: Int) {
        let count = min(n, scrollBottom - scrollTop + 1)
        for _ in 0..<count { scrollUp(from: scrollTop, to: scrollBottom, toScrollback: false) }
    }

    private func scrollRegionDown(_ n: Int) {
        let count = min(n, scrollBottom - scrollTop + 1)
        for _ in 0..<count { scrollDown(from: scrollTop, to: scrollBottom) }
    }

    private func setScrollRegion() {
        let top = param(0, 1) - 1
        let bottomRaw = csiParams.count > 1 && csiParams[1] > 0 ? csiParams[1] : rows
        let bottom = min(bottomRaw, rows) - 1
        guard top >= 0, bottom < rows, top < bottom else { return }
        scrollTop = top
        scrollBottom = bottom
        moveHome()
    }

    private func applyModes(set: Bool) {
        if !csiPrivate {
            for p in csiParams {
                switch p {
                case 4: insertMode = set // IRM (smir/rmir)
                default: break
                }
            }
            return
        }
        for p in csiParams {
            switch p {
            case 1: appCursorKeys = set
            case 6:
                originMode = set
                moveHome()
            case 7:
                autoWrap = set
            case 25: cursorVisible = set
            case 1000: mouseMode = set ? .click : (mouseMode == .click ? .off : mouseMode)
            case 1002: mouseMode = set ? .drag : (mouseMode == .drag ? .off : mouseMode)
            case 1003: mouseMode = set ? .motion : (mouseMode == .motion ? .off : mouseMode)
            case 1006: sgrMouse = set
            case 1049:
                if set { enterAlternateScreen(clear: true) } else { exitAlternateScreen() }
            case 1047, 47:
                if set { enterAlternateScreen(clear: false) } else { exitAlternateScreen() }
            case 2004: bracketedPaste = set
            default: break
            }
        }
    }

    private func enterAlternateScreen(clear: Bool) {
        guard !isAlternateScreen else { return }
        primaryScreen = ScreenState(grid: grid, cursorRow: cursorRow, cursorCol: cursorCol,
                                    pendingWrap: pendingWrap, wrappedRows: wrappedRows)
        if clear || altScreen == nil {
            altScreen = ScreenState(grid: Array(repeating: Cell(), count: cols * rows),
                                    cursorRow: 0, cursorCol: 0, pendingWrap: false,
                                    wrappedRows: Array(repeating: false, count: rows))
        }
        if let alt = altScreen {
            grid = alt.grid
            cursorRow = alt.cursorRow
            cursorCol = alt.cursorCol
            pendingWrap = alt.pendingWrap
            wrappedRows = alt.wrappedRows
        }
        scrollTop = 0
        scrollBottom = rows - 1
        isAlternateScreen = true
    }

    private func exitAlternateScreen() {
        guard isAlternateScreen, let primary = primaryScreen else { return }
        if altScreen != nil {
            altScreen = ScreenState(grid: grid, cursorRow: cursorRow, cursorCol: cursorCol,
                                    pendingWrap: pendingWrap, wrappedRows: wrappedRows)
        }
        grid = primary.grid
        cursorRow = primary.cursorRow
        cursorCol = primary.cursorCol
        pendingWrap = primary.pendingWrap
        wrappedRows = primary.wrappedRows
        primaryScreen = nil
        scrollTop = 0
        scrollBottom = rows - 1
        isAlternateScreen = false
    }

    // MARK: - SGR

    private func applySGR(_ params: [Int], isSub: [Bool]) {
        var i = 0
        while i < params.count {
            let p = params[i]
            // Collect any colon-separated subparameters belonging to this attribute.
            var subEnd = i + 1
            while subEnd < params.count && subEnd < isSub.count && isSub[subEnd] {
                subEnd += 1
            }
            let hasSub = subEnd > i + 1
            switch p {
            case 0:
                currentStyle = Style()
            case 1: currentStyle.bold = true
            case 2: break // dim: no style flag
            case 3: currentStyle.italic = true
            case 4:
                currentStyle.underline = hasSub ? params[i + 1] != 0 : true
            case 5, 6: break // blink: no style flag
            case 7: currentStyle.inverse = true
            case 8: break // conceal
            case 9: break // crossed out
            case 21, 22: currentStyle.bold = false
            case 23: currentStyle.italic = false
            case 24: currentStyle.underline = false
            case 25, 26: break
            case 27: currentStyle.inverse = false
            case 29: currentStyle.inverse = false
            case 30...37: currentStyle.fg = .palette(UInt8(p - 30))
            case 38:
                if hasSub {
                    if let color = parseColonColor(params[(i + 1)..<subEnd]) {
                        currentStyle.fg = color
                    }
                } else if i + 1 < params.count {
                    if params[i + 1] == 5, i + 2 < params.count {
                        currentStyle.fg = .palette(UInt8(clamping: params[i + 2])); i += 2
                    } else if params[i + 1] == 2, i + 4 < params.count {
                        currentStyle.fg = .rgb(UInt8(clamping: params[i + 2]),
                                               UInt8(clamping: params[i + 3]),
                                               UInt8(clamping: params[i + 4]))
                        i += 4
                    } else {
                        i += 1
                    }
                }
            case 39: currentStyle.fg = .defaultColor
            case 40...47: currentStyle.bg = .palette(UInt8(p - 40))
            case 48:
                if hasSub {
                    if let color = parseColonColor(params[(i + 1)..<subEnd]) {
                        currentStyle.bg = color
                    }
                } else if i + 1 < params.count {
                    if params[i + 1] == 5, i + 2 < params.count {
                        currentStyle.bg = .palette(UInt8(clamping: params[i + 2])); i += 2
                    } else if params[i + 1] == 2, i + 4 < params.count {
                        currentStyle.bg = .rgb(UInt8(clamping: params[i + 2]),
                                               UInt8(clamping: params[i + 3]),
                                               UInt8(clamping: params[i + 4]))
                        i += 4
                    } else {
                        i += 1
                    }
                }
            case 49: currentStyle.bg = .defaultColor
            case 90...97: currentStyle.fg = .palette(UInt8(p - 90 + 8))
            case 100...107: currentStyle.bg = .palette(UInt8(p - 100 + 8))
            default: break
            }
            i = hasSub ? subEnd : i + 1
        }
        currentStyleID = styleID(for: currentStyle)
    }

    private func parseColonColor(_ sub: ArraySlice<Int>) -> TermColor? {
        let count = sub.count
        let s = sub.startIndex
        guard count >= 2 else { return nil }
        if sub[s] == 5 {
            return .palette(UInt8(clamping: sub[s + 1]))
        }
        if sub[s] == 2 {
            // ITU T.416 `38:2:cs:r:g:b` (5 subparams) or short `38:2:r:g:b` (4 subparams).
            if count >= 5 {
                return .rgb(UInt8(clamping: sub[s + 2]),
                            UInt8(clamping: sub[s + 3]),
                            UInt8(clamping: sub[s + 4]))
            } else if count == 4 {
                return .rgb(UInt8(clamping: sub[s + 1]),
                            UInt8(clamping: sub[s + 2]),
                            UInt8(clamping: sub[s + 3]))
            }
        }
        return nil
    }

    private func styleID(for style: Style) -> UInt32 {
        if let id = styleIDs[style] { return id }
        let id = UInt32(styleTable.count)
        styleTable.append(style)
        styleIDs[style] = id
        return id
    }

    // MARK: - Reset

    private func softReset() {
        currentStyle = Style()
        currentStyleID = 0
        pendingWrap = false
        autoWrap = true
        scrollTop = 0
        scrollBottom = rows - 1
        originMode = false
        insertMode = false
        cursorVisible = true
        appCursorKeys = false
        savedCursorRow = 0
        savedCursorCol = 0
        savedPendingWrap = false
        savedStyle = Style()
        savedOriginMode = false
        savedAutoWrap = true
        lastGraphicChar = nil
    }

    private func reset() {
        grid = Array(repeating: Cell(), count: cols * rows)
        wrappedRows = Array(repeating: false, count: rows)
        tabStops = Self.defaultTabStops(cols: cols)
        scrollback = Scrollback(capacityLines: scrollback.capacityLines)
        currentStyle = Style()
        currentStyleID = 0
        cursorRow = 0
        cursorCol = 0
        pendingWrap = false
        autoWrap = true
        scrollTop = 0
        scrollBottom = rows - 1
        originMode = false
        insertMode = false
        cursorVisible = true
        appCursorKeys = false
        bracketedPaste = false
        savedCursorRow = 0
        savedCursorCol = 0
        savedPendingWrap = false
        savedStyle = Style()
        savedOriginMode = false
        savedAutoWrap = true
        lastGraphicChar = nil
        primaryScreen = nil
        altScreen = nil
        isAlternateScreen = false
        parserState = .ground
        resetCSI()
        lastReleasedHistoryLines = 0
    }
}
