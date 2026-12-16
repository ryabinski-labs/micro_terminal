import AppKit
import Foundation
import Testing
@testable import TermCore
@testable import TermUI

@Suite struct ConfigTests {
    // SC-014-a (negative) Invalid config line falls back to default with a message
    @Test
    func TestSC_014_a() {
        let (config, warnings) = Config.parse("version = 1\nfont_size = big\nscrollback_lines = 5000")
        #expect(config.fontSize == 13)
        #expect(config.scrollbackLines == 5000)
        #expect(warnings == ["micro_terminal: ignored invalid config line 2: font_size = big"])
    }

    // SC-014-b Changed settings serialize with a version line
    @Test
    func TestSC_014_b() {
        var config = Config()
        config.fontSize = 15
        let text = config.serialized()
        #expect(text.contains("version = 1"))
        #expect(text.contains("font_size = 15"))
        #expect(Config.parse(text).config == config)
    }

    // SC-014-c A settings change notifies every open window. Oracle: each subscriber.received == [15]
    @Test
    func TestSC_014_c() {
        let store = ConfigStore()
        var received: [[Double]] = [[], [], []]
        for i in 0..<3 { store.subscribe { received[i].append($0.fontSize) } }
        store.update { $0.fontSize = 15 }
        #expect(received == [[15], [15], [15]])
    }

    // SC-014-d (integration) Closing the settings window frees it
    @Test
    @MainActor
    func TestSC_014_d() {
        weak var weakController: SettingsWindowController?
        autoreleasepool {
            let controller = SettingsWindowController.open(store: ConfigStore())
            weakController = controller
            controller.close()
        }
        #expect(weakController == nil)
    }

    // SC-032-a Focus follows mouse defaults off and round-trips through the config file.
    @Test
    func TestSC_032_a() {
        #expect(Config().focusFollowsMouse == false)
        var on = Config()
        on.focusFollowsMouse = true
        let text = on.serialized()
        #expect(text.contains("focus_follows_mouse = on"))
        #expect(Config.parse(text).config.focusFollowsMouse == true)
        #expect(Config.parse("version = 1\nfocus_follows_mouse = off\n").config.focusFollowsMouse == false)
        let bad = Config.parse("version = 1\nfocus_follows_mouse = maybe\n")
        #expect(bad.config.focusFollowsMouse == false)
        #expect(bad.warnings.count == 1)
    }

    // SC-015-a Blur setting maps to translucent appearance with default opacity 0.85
    @Test
    func TestSC_015_a() {
        var on = Config()
        on.blur = true
        let appearance = WindowAppearance(config: on)
        #expect(appearance.isTranslucent)
        #expect(appearance.opacity == 0.85)
        #expect(WindowAppearance(config: Config()).isTranslucent == false)
    }
}

@Suite struct RenderTests {
    // SC-004-j (integration) Rendered palette and 24-bit colors match expected RGB within 2 per channel
    @Test
    func TestSC_004_j() {
        let t = Terminal(cols: 32, rows: 9)
        for i in 0..<256 { t.feed("\(ESC)[48;5;\(i)m ") }   // rows 0-7: palette 0-255
        var expected: [(row: Int, col: Int, rgb: (UInt8, UInt8, UInt8))] = []
        for c in 0..<32 {
            let v = UInt8(c * 8)
            t.feed("\(ESC)[48;2;\(v);\(255 - Int(v));128m ")    // row 8: 24-bit gradient
            expected.append((8, c, (v, 255 - v, 128)))
        }
        let r = Renderer(fontSize: 13)
        for i in 0..<256 {
            expected.append((i / 32, i % 32, r.rgb(for: .palette(UInt8(i)), isBackground: true)))
        }
        // Palette anchors from the xterm defaults (A-001): index 196 is pure red, 21 pure blue.
        #expect(r.rgb(for: .palette(196), isBackground: true) == (255, 0, 0))
        #expect(r.rgb(for: .palette(21), isBackground: true) == (0, 0, 255))

        let cw = Int(r.cellSize.width), ch = Int(r.cellSize.height)
        let w = cw * 32, h = ch * 9
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        r.draw(t, in: ctx)
        let px = ctx.data!.assumingMemoryBound(to: UInt8.self)
        var bad = 0
        for e in expected {
            let x = e.col * cw + cw / 2
            let y = e.row * ch + ch / 2          // bitmap memory is top-down
            let o = (y * w + x) * 4
            let got = (px[o], px[o + 1], px[o + 2])
            if abs(Int(got.0) - Int(e.rgb.0)) > 2 || abs(Int(got.1) - Int(e.rgb.1)) > 2
                || abs(Int(got.2) - Int(e.rgb.2)) > 2 { bad += 1 }
        }
        #expect(bad == 0, "\(bad) of \(expected.count) sampled cells off by more than 2")
    }

    // Supplementary characters have two UTF-16 code units. The glyph lookup used to
    // give CoreText one CGGlyph of output space, which overflowed the stack when a
    // prompt or program printed an emoji-class character.
    @Test
    func TestSC_004_l() {
        let t = Terminal(cols: 8, rows: 2)
        t.feed("😀➜")
        let r = Renderer(fontSize: 13)
        let cw = Int(r.cellSize.width), ch = Int(r.cellSize.height)
        let ctx = CGContext(data: nil, width: cw * 8, height: ch * 2, bitsPerComponent: 8,
                            bytesPerRow: cw * 8 * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        r.draw(t, in: ctx)
        #expect(t.text(row: 0).hasPrefix("😀"))
    }

    // SC-004-k The default "SF Mono" face resolves to a real monospaced font. Missing
    // "SF Mono" used to fall back to proportional Helvetica, misaligning the grid and
    // widening the window by ~35%.
    @Test
    func TestSC_004_k() {
        let r = Renderer(fontSize: 13, fontName: "SF Mono")
        #expect(r.advance(for: "M") > 0)
        #expect(r.advance(for: "M") == r.advance(for: "i"),
                "default terminal font must be monospaced")
        #expect(Double(r.cellSize.width) == r.advance(for: "M").rounded(),
                "cell width must match the monospaced advance")
    }
}
