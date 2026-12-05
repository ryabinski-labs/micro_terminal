import Foundation
import Testing
@testable import TermCore

/// Drag-and-drop path formatting (user request 2026-12-05): a dropped file or image must
/// arrive at the shell as a correctly quoted path, with a trailing space for typing.
@Suite struct FileDropTests {
    // SC-026-a A plain path is inserted bare.
    @Test
    func TestSC_026_a() {
        #expect(FileDrop.quote("/Users/x/image.png") == "/Users/x/image.png")
        #expect(String(decoding: FileDrop.encode(paths: ["/Users/x/image.png"]), as: UTF8.self)
            == "/Users/x/image.png ")
    }

    // SC-026-b Spaces and single quotes are shell-quoted safely.
    @Test
    func TestSC_026_b() {
        #expect(FileDrop.quote("/Users/x/my image.png") == "'/Users/x/my image.png'")
        #expect(FileDrop.quote("/Users/x/it's.png") == "'/Users/x/it'\\''s.png'")
        #expect(FileDrop.quote("$HOME/photo.png") == "'$HOME/photo.png'")
    }

    // SC-026-c Multiple paths are space-separated with one trailing space; empty is a no-op.
    @Test
    func TestSC_026_c() {
        let bytes = FileDrop.encode(paths: ["/a.png", "/b c.png"])
        #expect(String(decoding: bytes, as: UTF8.self) == "/a.png '/b c.png' ")
        #expect(FileDrop.encode(paths: []).isEmpty)
    }
}
