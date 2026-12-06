import AppKit
import CoreGraphics
import CoreText
import Foundation
import TermCore

/// CoreText renderer (REQ-004, SC-004-j).
///
/// The cell grid is integer-sized at scale 1 so `draw` and callers agree on cell
/// boundaries (the render test samples cell centers). Palette entries follow the
/// xterm-256color defaults: index 196 is pure red, index 21 pure blue.
public final class Renderer {
    public let fontSize: Double
    public let fontName: String

    private let font: CTFont
    private let boldFont: CTFont
    private let italicFont: CTFont
    private var glyphCache: [UInt32: CGGlyph] = [:]

    public let defaultBackground: (r: UInt8, g: UInt8, b: UInt8)
    public let defaultForeground: (r: UInt8, g: UInt8, b: UInt8)

    /// Fill colors are created in sRGB so CoreGraphics copies them verbatim into an
    /// sRGB destination context instead of color-converting (SC-004-j samples exact RGB).
    /// Colors are cached by packed (r, g, b, alpha) — a frame used to allocate one
    /// CGColor per cell (~6,800 mallocs), which dominated the hidden-window footprint.
    private let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private var colorCache: [UInt32: CGColor] = [:]

    private func srgb(_ r: UInt8, _ g: UInt8, _ b: UInt8, _ a: Double) -> CGColor {
        let alphaKey = UInt32(min(255, max(0, Int((a * 255).rounded()))))
        let key = (UInt32(r) << 24) | (UInt32(g) << 16) | (UInt32(b) << 8) | alphaKey
        if let cached = colorCache[key] { return cached }
        let color = CGColor(colorSpace: srgbSpace,
                            components: [CGFloat(r) / 255.0, CGFloat(g) / 255.0, CGFloat(b) / 255.0, a])!
        colorCache[key] = color
        return color
    }

    /// xterm-256color default palette (A-001).
    public static let palette: [(r: UInt8, g: UInt8, b: UInt8)] = {
        var colors: [(r: UInt8, g: UInt8, b: UInt8)] = [
            (0, 0, 0), (205, 0, 0), (0, 205, 0), (205, 205, 0), (0, 0, 238), (205, 0, 205), (0, 205, 205), (229, 229, 229),
            (76, 76, 76), (255, 0, 0), (0, 255, 0), (255, 255, 0), (92, 92, 255), (255, 0, 255), (0, 255, 255), (255, 255, 255),
        ]
        let levels: [UInt8] = [0, 95, 135, 175, 215, 255]
        for i in 16...231 {
            let n = i - 16
            colors.append((levels[n / 36], levels[(n % 36) / 6], levels[n % 6]))
        }
        for i in 232...255 {
            let gray = UInt8(8 + 10 * (i - 232))
            colors.append((gray, gray, gray))
        }
        return colors
    }()

    /// Size of one cell in pixels at scale 1 (integer, so callers can floor it).
    public private(set) var cellSize: CGSize = CGSize(width: 8, height: 17)

    /// Advance width of one character in the resolved font. Used by SC-004-k to prove
    /// the default terminal face is actually monospaced (a missing "SF Mono" used to
    /// fall back to proportional Helvetica).
    public func advance(for character: Character) -> Double {
        var unichars = Array(String(character).utf16)
        var glyph: CGGlyph = 0
        guard CTFontGetGlyphsForCharacters(font, &unichars, &glyph, 1) else { return 0 }
        var advance = CGSize.zero
        _ = CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &advance, 1)
        return advance.width
    }

    public init(fontSize: Double = 13, fontName: String = "SF Mono", lightTheme: Bool = false) {
        self.fontSize = fontSize
        self.fontName = fontName
        // "SF Mono" is the system monospaced face but is not resolvable by name on every
        // macOS install (CTFontCreateWithName silently returns Helvetica, which is
        // proportional and 35% wider — a misaligned grid and a bigger window surface).
        // Resolve through AppKit, then fall back to the system monospaced font.
        let base: CTFont
        if let named = NSFont(name: fontName, size: CGFloat(fontSize)) {
            base = named
        } else {
            base = NSFont.monospacedSystemFont(ofSize: CGFloat(fontSize), weight: .regular)
        }
        font = base
        boldFont = CTFontCreateCopyWithSymbolicTraits(base, CGFloat(fontSize), nil, .boldTrait, .boldTrait) ?? base
        italicFont = CTFontCreateCopyWithSymbolicTraits(base, CGFloat(fontSize), nil, .italicTrait, .italicTrait) ?? base
        if lightTheme {
            defaultBackground = (246, 246, 246)
            defaultForeground = (30, 30, 30)
        } else {
            defaultBackground = (26, 26, 26)   // near-black (DL-004)
            defaultForeground = (222, 222, 222) // light gray
        }
        computeCellSize()
    }

    private func computeCellSize() {
        var unichar: UniChar = 77 // "M"
        var glyph: CGGlyph = 0
        var advance = CGSize(width: fontSize * 0.6, height: fontSize * 1.25)
        if CTFontGetGlyphsForCharacters(font, &unichar, &glyph, 1) {
            var advances = CGSize()
            _ = CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &advances, 1)
            if advances.width > 0 { advance = advances }
        }
        let ascent = CTFontGetAscent(font)
        let descent = CTFontGetDescent(font)
        let leading = CTFontGetLeading(font)
        cellSize = CGSize(width: CGFloat(Int(advance.width.rounded())),
                          height: CGFloat(Int(ceil(ascent + descent + leading))))
    }

    /// Number of cached glyphs (debug readout; trimmed on every full trim).
    public var cachedGlyphCount: Int { glyphCache.count }

    /// Empty the glyph caches (A-002 full trim).
    public func clearCache() {
        glyphCache = [:]
        glyphCacheBold = [:]
        glyphCacheItalic = [:]
        colorCache = [:]
        glyphRunGlyphs = []
        glyphRunPositions = []
    }

    /// Resolved RGB for a terminal color (default palette, near-black background).
    public func rgb(for color: TermColor, isBackground: Bool) -> (r: UInt8, g: UInt8, b: UInt8) {
        switch color {
        case .defaultColor:
            return isBackground ? defaultBackground : defaultForeground
        case .palette(let index):
            return Self.palette[Int(index)]
        case .rgb(let r, let g, let b):
            return (r, g, b)
        }
    }

    // MARK: - Drawing

    /// Reusable glyph-run buffers. A frame used to call CTFontDrawGlyphs once per
    /// glyph and allocate a unichar array + CGColor for each — thousands of mallocs
    /// per frame, which dominated the hidden-window footprint (SC-006-e). Runs of
    /// consecutive glyphs sharing foreground color and font variant are now drawn
    /// with a single call, and background spans with a single fill.
    private var glyphRunGlyphs: [CGGlyph] = []
    private var glyphRunPositions: [CGPoint] = []
    private var glyphCacheBold: [UInt32: CGGlyph] = [:]
    private var glyphCacheItalic: [UInt32: CGGlyph] = [:]

    /// Draw the visible screen into a bitmap context whose origin is the top-left cell.
    /// `backgroundAlpha` < 1 draws a translucent background for blurred windows (S12).
    /// `canvasHeight` must be passed for on-screen contexts: CGContext.width/height read
    /// 0 on non-bitmap (window) contexts, which collapsed every row below the origin.
    public func draw(_ terminal: Terminal, in context: CGContext, backgroundAlpha: Double = 1.0,
                     canvasHeight: CGFloat? = nil) {
        let cw = Int(cellSize.width)
        let ch = Int(cellSize.height)
        let height = canvasHeight.map { Int($0.rounded()) } ?? context.height
        let ascent = CTFontGetAscent(font)
        let descent = CTFontGetDescent(font)
        if glyphRunGlyphs.count < terminal.cols {
            glyphRunGlyphs = [CGGlyph](repeating: 0, count: terminal.cols)
            glyphRunPositions = [CGPoint](repeating: .zero, count: terminal.cols)
        }
        let gridHeight = min(terminal.rows * ch, height)
        for row in 0..<terminal.rows {
            let y = gridHeight - (row + 1) * ch // bitmap memory is top-down
            drawBackgrounds(of: terminal, row: row, y: CGFloat(y), cw: cw, ch: ch,
                            context: context, alpha: backgroundAlpha)
            drawGlyphs(of: terminal, row: row, y: CGFloat(y), cw: cw, ch: ch,
                       ascent: ascent, descent: descent, context: context)
        }
        // Cursor: an underline at the cell bottom. A block cursor would repaint the
        // cell center and break color sampling (SC-004-j).
        if terminal.isCursorVisible, terminal.cursor.row < terminal.rows {
            let cursorCol = min(terminal.cursor.col, terminal.cols - 1)
            let y = gridHeight - (terminal.cursor.row + 1) * ch
            let x = CGFloat(cursorCol * cw)
            let style = terminal.style(row: terminal.cursor.row, col: cursorCol)
            let fgColor = style.inverse ? style.bg : style.fg
            fill(context, x: x, y: CGFloat(y), width: cw, height: 2,
                 color: rgb(for: fgColor, isBackground: false), alpha: 1.0)
        }
    }

    /// One fill per contiguous span of cells sharing a resolved background color.
    private func drawBackgrounds(of terminal: Terminal, row: Int, y: CGFloat, cw: Int, ch: Int,
                                 context: CGContext, alpha: Double) {
        var col = 0
        while col < terminal.cols {
            let (color, end) = backgroundSpan(of: terminal, row: row, from: col)
            fill(context, x: CGFloat(col * cw), y: y, width: (end - col) * cw, height: ch,
                 color: color, alpha: alpha)
            col = end
        }
    }

    private func backgroundSpan(of terminal: Terminal, row: Int, from col: Int)
    -> ((r: UInt8, g: UInt8, b: UInt8), Int) {
        let style = terminal.style(forStyleID: terminal.cell(row: row, col: col).styleID)
        var fg = style.fg
        var bg = style.bg
        if style.inverse { swap(&fg, &bg) }
        let color = rgb(for: bg, isBackground: true)
        var end = col + 1
        while end < terminal.cols {
            let next = terminal.style(forStyleID: terminal.cell(row: row, col: end).styleID)
            var nextFg = next.fg
            var nextBg = next.bg
            if next.inverse { swap(&nextFg, &nextBg) }
            if rgb(for: nextBg, isBackground: true) != color { break }
            end += 1
        }
        return (color, end)
    }

    /// Batched glyph drawing: consecutive cells with the same foreground color and
    /// font variant go into one CTFontDrawGlyphs call via the reusable buffers.
    private func drawGlyphs(of terminal: Terminal, row: Int, y: CGFloat, cw: Int, ch: Int,
                            ascent: Double, descent: Double, context: CGContext) {
        var runCount = 0
        var runFg: (r: UInt8, g: UInt8, b: UInt8)?
        var runVariant: CTFont?
        // Baseline sits so the ascent+descent box is centred in the cell. The old
        // `y + ch - descent` put the baseline near the cell top, pushing every glyph
        // up by (ascent - descent) and clipping the top row (the shell prompt) above
        // the view — the blank-window bug. Centring keeps every row inside its cell.
        let baselineY = y + CGFloat(descent) + (CGFloat(ch) - CGFloat(ascent) - CGFloat(descent)) / 2
        for col in 0..<terminal.cols {
            let cell = terminal.cell(row: row, col: col)
            guard cell.codepoint != 0, cell.codepoint != 32 else { continue }
            let style = terminal.style(forStyleID: cell.styleID)
            var fg = style.fg
            var bg = style.bg
            if style.inverse { swap(&fg, &bg) }
            let fgColor = rgb(for: fg, isBackground: false)
            let variant = style.bold ? boldFont : (style.italic ? italicFont : font)
            // Resolve before the run-break check: a missing glyph may come from a
            // CoreText cascade font (e.g. Monaco has no ➜), which is a different font
            // within the same run.
            guard let (glyph, glyphFont) = resolvedGlyph(for: cell.codepoint, variant: variant)
            else { continue }
            if runCount > 0, let prevFg = runFg, prevFg != fgColor || glyphFont !== runVariant {
                flushGlyphRun(runVariant!, context: context, fg: prevFg, count: runCount)
                runCount = 0
            }
            glyphRunGlyphs[runCount] = glyph
            glyphRunPositions[runCount] = CGPoint(x: CGFloat(col * cw), y: baselineY)
            runCount += 1
            runFg = fgColor
            runVariant = glyphFont
            if style.underline {
                context.setFillColor(srgb(fgColor.r, fgColor.g, fgColor.b, 1.0))
                context.fill(CGRect(x: CGFloat(col * cw), y: baselineY - 2.5,
                                    width: cellSize.width, height: 1.5))
            }
        }
        if runCount > 0, let variant = runVariant, let fg = runFg {
            flushGlyphRun(variant, context: context, fg: fg, count: runCount)
        }
    }

    private func flushGlyphRun(_ variant: CTFont, context: CGContext,
                               fg: (r: UInt8, g: UInt8, b: UInt8), count: Int) {
        guard count > 0 else { return }
        context.setFillColor(srgb(fg.r, fg.g, fg.b, 1.0))
        glyphRunGlyphs.withUnsafeBufferPointer { glyphs in
            glyphRunPositions.withUnsafeBufferPointer { positions in
                CTFontDrawGlyphs(variant, glyphs.baseAddress!, positions.baseAddress!, count, context)
            }
        }
    }

    /// Draw history lines (scrollback + screen) top-down, for scrolled views.
    /// `canvasSize` must be passed for on-screen contexts (CGContext.width/height read
    /// 0 on non-bitmap contexts, see draw(_:in:canvasHeight:)).
    public func draw(_ lines: [Line], cols: Int, in context: CGContext, backgroundAlpha: Double = 1.0,
                     canvasSize: CGSize? = nil) {
        let cw = Int(cellSize.width)
        let ch = Int(cellSize.height)
        let size = canvasSize ?? CGSize(width: CGFloat(context.width), height: CGFloat(context.height))
        let height = Int(size.height.rounded())
        let ascent = CTFontGetAscent(font)
        let descent = CTFontGetDescent(font)
        fill(context, x: 0, y: 0, width: Int(size.width.rounded()), height: height,
             color: defaultBackground, alpha: backgroundAlpha)
        for (row, line) in lines.enumerated() {
            guard row * ch < height else { break }
            let y = height - (row + 1) * ch
            var col = 0
            for (index, scalar) in line.text.unicodeScalars.enumerated() {
                let style = index < line.styles.count ? line.styles[index] : Style()
                var fg = style.fg
                var bg = style.bg
                if style.inverse { swap(&fg, &bg) }
                let x = CGFloat(col * cw)
                if bg != .defaultColor {
                    fill(context, x: x, y: CGFloat(y), width: cw, height: ch,
                         color: rgb(for: bg, isBackground: true), alpha: backgroundAlpha)
                }
                if scalar.value != 32 {
                    drawHistoryGlyph(codepoint: scalar.value, fg: rgb(for: fg, isBackground: false),
                                     style: style, x: x,
                                     baselineY: CGFloat(y) + CGFloat(descent)
                                         + (CGFloat(ch) - CGFloat(ascent) - CGFloat(descent)) / 2,
                                     context: context)
                }
                col += Terminal.width(of: scalar.value)
                if col >= cols { break }
            }
        }
    }

    private func drawHistoryGlyph(codepoint: UInt32, fg: (r: UInt8, g: UInt8, b: UInt8), style: Style,
                                  x: CGFloat, baselineY: CGFloat, context: CGContext) {
        let variant = style.bold ? boldFont : (style.italic ? italicFont : font)
        guard let (glyph, glyphFont) = resolvedGlyph(for: codepoint, variant: variant) else { return }
        context.setFillColor(srgb(fg.r, fg.g, fg.b, 1.0))
        var position = CGPoint(x: x, y: baselineY)
        var drawnGlyph = glyph
        CTFontDrawGlyphs(glyphFont, &drawnGlyph, &position, 1, context)
        if style.underline {
            context.fill(CGRect(x: x, y: baselineY - 2.5, width: cellSize.width, height: 1.5))
        }
    }

    private func fill(_ context: CGContext, x: CGFloat, y: CGFloat, width: Int, height: Int,
                      color: (r: UInt8, g: UInt8, b: UInt8), alpha: Double) {
        guard width > 0, height > 0 else { return }
        context.setFillColor(srgb(color.r, color.g, color.b, alpha))
        context.fill(CGRect(x: x, y: y, width: CGFloat(width), height: CGFloat(height)))
    }

    /// Codepoint → glyph for `variant`, cached per font. Misses convert to UTF-16
    /// once; hits are a dictionary lookup with no heap allocation.
    private func glyph(for codepoint: UInt32, variant: CTFont) -> CGGlyph? {
        if variant === font { return cachedGlyph(codepoint, font, &glyphCache) }
        if variant === boldFont { return cachedGlyph(codepoint, boldFont, &glyphCacheBold) }
        return cachedGlyph(codepoint, italicFont, &glyphCacheItalic)
    }

    private func cachedGlyph(_ codepoint: UInt32, _ font: CTFont,
                             _ cache: inout [UInt32: CGGlyph]) -> CGGlyph? {
        if let cached = cache[codepoint] { return cached }
        guard let scalar = Unicode.Scalar(UInt32(codepoint)) else { return nil }
        var unichars: [UniChar]
        let value = scalar.value
        if value <= 0xFFFF {
            unichars = [UniChar(value)]
        } else {
            let adjusted = value - 0x10000
            unichars = [UniChar(0xD800 + (adjusted >> 10)), UniChar(0xDC00 + (adjusted & 0x3FF))]
        }
        // CTFontGetGlyphsForCharacters writes one glyph per UTF-16 code unit. A
        // supplementary character has two code units, so a single CGGlyph output
        // buffer overflows the stack. Give CoreText one output slot per unit.
        var glyphs = [CGGlyph](repeating: 0, count: unichars.count)
        let found = unichars.withUnsafeBufferPointer { chars in
            glyphs.withUnsafeMutableBufferPointer { output in
                CTFontGetGlyphsForCharacters(font, chars.baseAddress!,
                                             output.baseAddress!, unichars.count)
            }
        }
        guard found, let glyph = glyphs.first, glyph != 0 else { return nil }
        cache[codepoint] = glyph
        return glyph
    }

    /// Glyph for `codepoint` plus the font that actually contains it. Falls back to a
    /// CoreText cascade font when the terminal font lacks the glyph (e.g. Monaco has no
    /// `➜`, the zsh prompt arrow), so missing glyphs render instead of vanishing.
    private func resolvedGlyph(for codepoint: UInt32, variant: CTFont) -> (CGGlyph, CTFont)? {
        if let g = glyph(for: codepoint, variant: variant) { return (g, variant) }
        guard let scalar = UnicodeScalar(codepoint) else { return nil }
        let string = String(Character(scalar))
        let unichars = Array(string.utf16)
        let fallback = CTFontCreateForString(variant, string as CFString,
                                             CFRange(location: 0, length: unichars.count))
        var glyphs = [CGGlyph](repeating: 0, count: unichars.count)
        let found = unichars.withUnsafeBufferPointer { chars in
            glyphs.withUnsafeMutableBufferPointer { output in
                CTFontGetGlyphsForCharacters(fallback, chars.baseAddress!,
                                             output.baseAddress!, unichars.count)
            }
        }
        guard found, let glyph = glyphs.first, glyph != 0 else { return nil }
        return (glyph, fallback)
    }
}
