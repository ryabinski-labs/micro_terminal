import AppKit
import TermCore

/// The terminal surface: draws the grid or the scrolled history, handles keys,
/// mouse selection, and scrolling. Backed by a layer so a hidden window's backing
/// surface can be released (A-002).
@MainActor
final class TerminalView: NSView {
    private weak var controller: TerminalWindowController?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.contentsScale = 1.0
        registerForDraggedTypes([.fileURL, .png, .tiff])
    }

    /// Called by the window controller once `super.init()` has completed.
    func attach(controller: TerminalWindowController) {
        self.controller = controller
        let bg = controller.renderer.defaultBackground
        layer?.backgroundColor = NSColor(red: CGFloat(bg.r) / 255.0, green: CGFloat(bg.g) / 255.0,
                                         blue: CGFloat(bg.b) / 255.0, alpha: 1).cgColor
    }

    // MARK: - Hover focus

    private var hoverTrackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        // activeAlways so hovering a terminal window focuses it even while another app
        // or another micro_terminal window is active; the controller checks the config.
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .mouseMoved,
                                            .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        controller?.focusOnHover()
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        controller?.focusOnHover()
    }

    /// Test hook: run the same hover-focus path as `mouseEntered`/`mouseMoved`.
    func debugHover() {
        controller?.focusOnHover()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // The window is always layer-composited and non-opaque (even with blur off, the
    // renderer paints an opaque background). Declaring the view opaque here makes AppKit
    // allocate an extra opaque backing surface (~1.3 MB, SC-005-a); the renderer already
    // fills every pixel, so reporting false costs nothing visually.
    override var isOpaque: Bool { false }
    // Not flipped: the renderer and the overlays both compute rows top-down with
    // y = bounds.height - (row + 1) * cellHeight, matching the bitmap layout.

    // MARK: - Drawing

    /// Padding between the window content edge and the cell grid (S12 polish): gives the
    /// first row breathing room and keeps glyph ink clear of the content-top edge.
    static let contentPadding: CGFloat = 4

    override func draw(_ dirtyRect: NSRect) {
        // A miniaturized window has had its backing surface released (A-002);
        // never rebuild it while hidden.
        guard let controller, !(window?.isMiniaturized ?? false),
              let context = NSGraphicsContext.current?.cgContext else { return }
        let cw = Int(controller.renderer.cellSize.width)
        let ch = Int(controller.renderer.cellSize.height)
        let alpha = controller.blurEnabled ? controller.backgroundAlpha : 1.0
        let pad = Self.contentPadding
        let inner = CGSize(width: bounds.width - 2 * pad, height: bounds.height - 2 * pad)
        context.saveGState()
        context.translateBy(x: pad, y: pad)
        // The renderer draws the grid bottom-aligned in min(rows*ch, inner.height).
        // A restored window can leave a remainder; the selection/find overlays must use
        // the same height as the grid or they sit above the selected row (UAT 2026-12-05).
        // History uses the same geometry as the live screen, so leaving the bottom does
        // not jump by that remainder (REQ-029).
        let gridHeight = CGFloat(SelectionGeometry.gridHeight(rows: controller.terminal.rows,
                                                              cellHeight: ch,
                                                              canvasHeight: Double(inner.height)))
        let shift = controller.scrollShift
        if controller.scrollOffset == 0 && shift == 0 {
            controller.renderer.draw(controller.terminal, in: context, backgroundAlpha: alpha,
                                     canvasHeight: inner.height)
        } else {
            // Point-precise scrolling: draw one extra line above the grid and slide the
            // whole stack down by `shift`, clipped to the grid.
            context.clip(to: CGRect(x: 0, y: 0, width: inner.width, height: gridHeight))
            context.translateBy(x: 0, y: -shift)
            var lines = controller.visibleLines()
            if shift > 0 { lines.insert(controller.lineAboveViewport(), at: 0) }
            let canvas = CGSize(width: inner.width, height: gridHeight + (shift > 0 ? CGFloat(ch) : 0))
            controller.renderer.draw(lines, cols: controller.terminal.cols,
                                     in: context, backgroundAlpha: alpha, canvasSize: canvas)
        }
        drawFindHighlight(in: context, cw: cw, ch: ch, gridHeight: gridHeight, partial: shift > 0)
        drawSelection(in: context, cw: cw, ch: ch, gridHeight: gridHeight, partial: shift > 0)
        context.restoreGState()
        if isDropTarget {
            context.setStrokeColor(CGColor(red: 0.35, green: 0.55, blue: 0.9, alpha: 0.9))
            context.setLineWidth(2)
            context.stroke(bounds.insetBy(dx: 1.5, dy: 1.5))
        }
    }

    /// `partial`: a pixel-smooth scroll shows part of the line above `top` (row -1).
    private func drawFindHighlight(in context: CGContext, cw: Int, ch: Int, gridHeight: CGFloat,
                                   partial: Bool) {
        guard let controller, let match = controller.currentFindMatch else { return }
        let top = controller.topVisibleLine
        guard match.line >= top - (partial ? 1 : 0), match.line < top + controller.terminal.rows
        else { return }
        let row = match.line - top
        let y = CGFloat(SelectionGeometry.rowY(row: row, cellHeight: ch,
                                               gridHeight: Double(gridHeight)))
        let x = CGFloat(min(match.column, controller.terminal.cols - 1) * cw)
        let length = max(1, min(controller.terminal.cols - min(match.column, controller.terminal.cols - 1), 32))
        context.setFillColor(CGColor(red: 1.0, green: 0.85, blue: 0.2, alpha: 0.35))
        context.fill(CGRect(x: x, y: y, width: CGFloat(length * cw), height: CGFloat(ch)))
    }

    private func drawSelection(in context: CGContext, cw: Int, ch: Int, gridHeight: CGFloat,
                               partial: Bool) {
        guard let controller, let start = controller.selectionStart, let end = controller.selectionEnd else { return }
        var first = start, last = end
        if first.line > last.line || (first.line == last.line && first.col > last.col) {
            swap(&first, &last)
        }
        let top = controller.topVisibleLine
        let cols = controller.terminal.cols
        // Clamp to the visible viewport (SC-021): a selection made before a scroll or
        // resize can lie entirely outside it; SelectionGeometry returns nil then instead
        // of building an inverted range that traps ("lowerBound <= upperBound").
        let extra = partial ? 1 : 0
        guard let visible = SelectionGeometry.visibleRows(
            first: first.line, last: last.line, top: top - extra,
            rows: controller.terminal.rows + extra)
        else { return }
        context.setFillColor(CGColor(red: 0.35, green: 0.55, blue: 0.9, alpha: 0.4))
        for lineIndex in visible {
            let row = lineIndex - top
            let y = CGFloat(SelectionGeometry.rowY(row: row, cellHeight: ch,
                                                   gridHeight: Double(gridHeight)))
            let fromCol = lineIndex == first.line ? first.col : 0
            let toCol = lineIndex == last.line ? last.col : cols - 1
            let x = CGFloat(max(fromCol, 0) * cw)
            let spanCols = min(toCol, cols - 1) - max(fromCol, 0) + 1
            let width = CGFloat(spanCols * cw)
            context.fill(CGRect(x: x, y: y, width: width, height: CGFloat(ch)))
        }
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        guard let controller else { super.keyDown(with: event); return }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == [.option, .command], let chars = event.characters, chars == "m" || chars == "M" {
            controller.toggleDebugOverlay()
            return
        }
        controller.handleKey(event)
    }

    // MARK: - Drag and drop

    private func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: options) ?? []
        var urls: [URL] = []
        for object in objects {
            if let url = object as? URL {
                urls.append(url)
            } else if let nsurl = object as? NSURL {
                urls.append(nsurl as URL)
            }
        }
        urls = urls.filter(\.isFileURL)
        if !urls.isEmpty { return urls }
        // Single-file URL strings (some Finder drags expose only the raw string).
        if let string = pasteboard.string(forType: .fileURL),
           let url = URL(string: string), url.isFileURL {
            return [url]
        }
        // Legacy Finder filenames pasteboard.
        if let names = pasteboard.propertyList(
            forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String] {
            return names.map { URL(fileURLWithPath: $0) }
        }
        return []
    }

    /// A browser image drag has pixels, not a file. Save it as a temporary PNG and insert
    /// that path; the shell can then hand it to any tool. Finder image drops are file URLs.
    private func imageFile(from pasteboard: NSPasteboard) -> URL? {
        let data: Data?
        if let png = pasteboard.data(forType: .png) {
            data = png
        } else if let tiff = pasteboard.data(forType: .tiff),
                  let rep = NSBitmapImageRep(data: tiff) {
            data = rep.representation(using: .png, properties: [:])
        } else {
            data = nil
        }
        guard let data else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("microterm-drop-\(UUID().uuidString).png")
        do {
            try data.write(to: url)
            return url
        } catch {
            return nil
        }
    }

    private func canAccept(_ pasteboard: NSPasteboard) -> Bool {
        // Do not call imageFile here: draggingUpdated fires continuously, and saving the
        // PNG on every update would litter the temporary directory. Write it only on drop.
        !fileURLs(from: pasteboard).isEmpty
            || pasteboard.data(forType: .png) != nil
            || pasteboard.data(forType: .tiff) != nil
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard canAccept(sender.draggingPasteboard) else {
            isDropTarget = false
            needsDisplay = true
            return []
        }
        isDropTarget = true
        needsDisplay = true
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        canAccept(sender.draggingPasteboard) ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isDropTarget = false
        needsDisplay = true
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        canAccept(sender.draggingPasteboard)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDropTarget = false
        needsDisplay = true
        return acceptDrop(from: sender.draggingPasteboard)
    }

    /// The production drop path after drag registration has handed us a pasteboard.
    @discardableResult
    private func acceptDrop(from pasteboard: NSPasteboard) -> Bool {
        let urls = fileURLs(from: pasteboard)
        if !urls.isEmpty {
            handleDroppedURLs(urls)
            return true
        }
        if let image = imageFile(from: pasteboard) {
            handleDroppedURLs([image])
            return true
        }
        return false
    }

    private func handleDroppedURLs(_ urls: [URL]) {
        guard let controller, !urls.isEmpty else { return }
        controller.insertDropped(paths: urls.map(\.path))
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    /// Test hook: insert dropped paths without constructing an NSDraggingInfo.
    func debugDrop(paths: [String]) {
        handleDroppedURLs(paths.map { URL(fileURLWithPath: $0) })
    }

    /// Test hook: exercise the same pasteboard extraction as a real Finder drag.
    func debugPasteboardDrop(paths: [String]) {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("microterm-drop-\(UUID().uuidString)"))
        pasteboard.clearContents()
        pasteboard.writeObjects(paths.map { URL(fileURLWithPath: $0) as NSURL })
        _ = acceptDrop(from: pasteboard)
    }

    // MARK: - Mouse selection

    /// Button currently reported to the program (0 left, 1 middle, 2 right), used to
    /// pair the release and to send drag motion. nil when the click is a text selection.
    private var mouseReportButton: Int?
    private var lastMouseCell: (line: Int, col: Int)?
    /// Cell where the current drag selection began. A plain click only sets this;
    /// the selection itself is created by the first `mouseDragged`, so clicking to
    /// dismiss a selection does not leave a one-cell highlight behind.
    private var selectionAnchor: (line: Int, col: Int)?
    /// Draws an accent border while a file or image is dragged over the terminal.
    private var isDropTarget = false

    override func mouseDown(with event: NSEvent) {
        guard let controller else { return }
        // Clicking the terminal must reclaim first responder so keys and Cmd-C work
        // after interacting with another window or the menu.
        window?.makeFirstResponder(self)
        // Every click dismisses the previous selection, including clicks forwarded to
        // a program with mouse reporting on. In a full-screen TUI those clicks never
        // reach the selection code below, which left a selection made before or with
        // Option stuck on screen with no way to clear it (2026-12-06 report).
        controller.clearSelection()
        selectionAnchor = nil
        let cell = cellFor(event)
        if sendMouse(event, button: 0, press: true) {
            mouseReportButton = 0
            lastMouseCell = cell
            return
        }
        switch event.clickCount {
        case 2:
            controller.selectWord(atLine: cell.line, column: cell.col)
        case 3...:
            controller.selectLine(atLine: cell.line)
        default:
            selectionAnchor = cell
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let controller else { return }
        if let button = mouseReportButton {
            let cell = cellFor(event)
            if let last = lastMouseCell, last.line == cell.line, last.col == cell.col { return }
            guard controller.terminal.mouseDragEnabled else { return }
            _ = sendMouse(event, button: button + 32, press: true)
            lastMouseCell = cell
            return
        }
        if controller.selectionStart == nil, let anchor = selectionAnchor {
            controller.selectionStart = anchor
        }
        controller.selectionEnd = cellFor(event)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        selectionAnchor = nil
        guard let button = mouseReportButton else { return }
        _ = sendMouse(event, button: button, press: false)
        mouseReportButton = nil
        lastMouseCell = nil
    }

    override func rightMouseDown(with event: NSEvent) {
        controller?.clearSelection()
        if sendMouse(event, button: 2, press: true) {
            mouseReportButton = 2
            lastMouseCell = cellFor(event)
        } else {
            super.rightMouseDown(with: event)
        }
    }

    override func rightMouseUp(with event: NSEvent) {
        guard mouseReportButton == 2 else { return super.rightMouseUp(with: event) }
        _ = sendMouse(event, button: 2, press: false)
        mouseReportButton = nil
        lastMouseCell = nil
    }

    /// Forward a mouse event to the PTY when the program enabled xterm mouse reporting.
    /// Option-click is reserved for text selection (the Terminal.app convention), so it
    /// never reaches the program.
    @discardableResult
    private func sendMouse(_ event: NSEvent, button: Int, press: Bool) -> Bool {
        guard let controller, controller.terminal.mouseReportingEnabled else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard !flags.contains(.option) else { return false }
        var code = button
        if flags.contains(.shift) { code += 4 }
        if flags.contains(.control) { code += 16 }
        let cell = cellFor(event)
        let (col, row) = screenCell(for: cell)
        guard let bytes = controller.terminal.encodeMouse(button: code, col: col, row: row,
                                                          press: press) else { return false }
        controller.session.write(bytes)
        return true
    }

    private func screenCell(for cell: (line: Int, col: Int)) -> (col: Int, row: Int) {
        guard let controller else { return (0, 0) }
        let row = max(0, min(controller.terminal.rows - 1, cell.line - controller.topVisibleLine))
        let col = max(0, min(controller.terminal.cols - 1, cell.col))
        return (col, row)
    }

    private func cellFor(_ event: NSEvent) -> (line: Int, col: Int) {
        guard let controller else { return (line: 0, col: 0) }
        let point = convert(event.locationInWindow, from: nil)
        let ch = max(1, Int(controller.renderer.cellSize.height))
        let cw = max(1, Int(controller.renderer.cellSize.width))
        // The grid is drawn inside `contentPadding`; the pointer must lose that inset
        // before it is divided by the cell size (2026-12-05: a click in the top 4 px of
        // a row selected the row above).
        let cell = SelectionGeometry.cell(
            x: Double(point.x), y: Double(point.y),
            cellWidth: cw, cellHeight: ch, padding: Int(Self.contentPadding),
            cols: controller.terminal.cols, rows: controller.terminal.rows,
            topLine: controller.topVisibleLine,
            scrollFraction: Double(controller.scrollShift))
        return (line: cell.line, col: cell.col)
    }

    /// Point in window coordinates for a grid cell (row from the top). `yOffset` is
    /// measured from the bottom of the cell; `cellHeight - 1` is the top edge.
    private func debugPoint(col: Int, row: Int, yOffset: Int?) -> NSPoint? {
        guard let controller else { return nil }
        let cw = max(1, Int(controller.renderer.cellSize.width))
        let ch = max(1, Int(controller.renderer.cellSize.height))
        let pad = Int(Self.contentPadding)
        let clampedCol = max(0, min(controller.terminal.cols - 1, col))
        let clampedRow = max(0, min(controller.terminal.rows - 1, row))
        let x = CGFloat(pad + clampedCol * cw + cw / 2)
        let y = CGFloat(pad + (controller.terminal.rows - 1 - clampedRow) * ch + (yOffset ?? ch / 2))
        return convert(NSPoint(x: x, y: y), to: nil)
    }

    /// Test hook: synthesize a click at a grid cell (row from the top).
    func debugClick(col: Int, row: Int, yOffset: Int? = nil, clickCount: Int = 1) {
        guard let window, let point = debugPoint(col: col, row: row, yOffset: yOffset) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard let down = NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [], timestamp: now,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0,
            clickCount: clickCount, pressure: 1),
            let up = NSEvent.mouseEvent(
                with: .leftMouseUp, location: point, modifierFlags: [], timestamp: now,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: clickCount, pressure: 0)
        else { return }
        mouseDown(with: down)
        mouseUp(with: up)
    }

    /// Test hook: synthesize a press-drag-release selection from one cell to another.
    /// `modifiers` carries Option so the drag still selects while the program has
    /// xterm mouse reporting enabled (SC-028-c).
    func debugDrag(fromCol: Int, fromRow: Int, toCol: Int, toRow: Int,
                   modifiers: NSEvent.ModifierFlags = []) {
        guard let window,
              let start = debugPoint(col: fromCol, row: fromRow, yOffset: 15),
              let end = debugPoint(col: toCol, row: toRow, yOffset: 8) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        func event(_ type: NSEvent.EventType, _ point: NSPoint, _ pressure: Float) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers, timestamp: now,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                               clickCount: 1, pressure: pressure)
        }
        guard let down = event(.leftMouseDown, start, 1),
              let drag = event(.leftMouseDragged, end, 1),
              let up = event(.leftMouseUp, end, 0) else { return }
        mouseDown(with: down)
        mouseDragged(with: drag)
        mouseUp(with: up)
    }

    // MARK: - Scrolling

    /// Carries sub-line movement between events for wheel reports and arrow keys.
    private var scrollStepper = ScrollStepper()

    /// Scrolling matches Terminal.app (REQ-029). `scrollingDeltaY` already follows the
    /// Natural Scrolling setting (positive = older content), so direction is never
    /// inverted here. Trackpad deltas are applied to the point; the old per-event
    /// rounding to whole lines dropped small deltas and made scrolling jerky.
    override func scrollWheel(with event: NSEvent) {
        guard let controller else { return }
        if event.phase == .began || event.phase == .mayBegin { scrollStepper.reset() }
        let ch = Double(max(Int(controller.renderer.cellSize.height), 1))
        let points = ScrollInput.points(deltaY: Double(event.scrollingDeltaY),
                                        precise: event.hasPreciseScrollingDeltas, lineHeight: ch)
        guard points != 0 else { return }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch ScrollInput.target(mouseReporting: controller.terminal.mouseReportingEnabled,
                                  alternateScreen: controller.terminal.isAlternateScreen,
                                  optionHeld: flags.contains(.option),
                                  scrolledBack: controller.isScrolledBack) {
        case .mouseReports:
            let steps = scrollStepper.steps(addingPoints: points, lineHeight: ch)
            let button = steps > 0 ? 64 : 65
            for _ in 0..<abs(steps) { _ = sendMouse(event, button: button, press: true) }
        case .arrowKeys:
            controller.sendScrollArrows(scrollStepper.steps(addingPoints: points, lineHeight: ch))
        case .scrollback:
            controller.scroll(byPoints: points)
        }
    }

    /// Test hook: deliver one synthetic scroll event through `scrollWheel(with:)`.
    /// `points` follows the `scrollingDeltaY` convention (positive = older content);
    /// `precise: false` sends line units, like a notched mouse wheel.
    func debugScroll(points: Int, precise: Bool, modifiers: NSEvent.ModifierFlags = []) {
        guard let cgEvent = CGEvent(scrollWheelEvent2Source: nil,
                                    units: precise ? .pixel : .line, wheelCount: 1,
                                    wheel1: Int32(points), wheel2: 0, wheel3: 0) else { return }
        cgEvent.setIntegerValueField(.scrollWheelEventIsContinuous, value: precise ? 1 : 0)
        var flags: CGEventFlags = []
        if modifiers.contains(.option) { flags.insert(.maskAlternate) }
        cgEvent.flags = flags
        guard let event = NSEvent(cgEvent: cgEvent) else { return }
        scrollWheel(with: event)
    }

    // MARK: - Menu actions (responder chain)

    @objc func copy(_ sender: Any?) {
        controller?.copySelection()
    }

    @objc func paste(_ sender: Any?) {
        controller?.pasteClipboard()
    }

    @objc override func selectAll(_ sender: Any?) {
        controller?.selectAll()
    }

    @objc func findText(_ sender: Any?) {
        controller?.toggleFindBar()
    }

    @objc func clearScrollback(_ sender: Any?) {
        controller?.clearScrollback()
    }

    // MARK: - Accessibility (PRD §6 baseline)

    override func accessibilityRole() -> NSAccessibility.Role? { .textArea }

    override func accessibilityLabel() -> String? {
        controller?.terminal.visibleText.joined(separator: "\n")
    }
}
