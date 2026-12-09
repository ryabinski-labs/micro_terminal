import Foundation
import Testing
@testable import TermCore

@Suite struct WindowTitleTests {
    // SC-031-a (unit) An OSC 0/2 title adds context without hiding the project
    // Oracle: compose(...) == "waf — One-click service onboarding"
    @Test
    func TestSC_031_a() {
        let title = WindowTitle.compose(project: "waf", oscTitle: "One-click service onboarding",
                                        user: "x", host: "mac", cols: 120, rows: 40)
        #expect(title == "waf — One-click service onboarding")
    }

    // SC-031-b (unit) Without an OSC title the Terminal.app-style fallback survives,
    // and an unknown directory shows ~
    // Oracle: "waf — x@mac — 120x40" and "~ — x@mac — 120x40"
    @Test
    func TestSC_031_b() {
        let fallback = WindowTitle.compose(project: "waf", oscTitle: nil,
                                           user: "x", host: "mac", cols: 120, rows: 40)
        #expect(fallback == "waf — x@mac — 120x40")
        let unknown = WindowTitle.compose(project: "", oscTitle: nil,
                                          user: "x", host: "mac", cols: 120, rows: 40)
        #expect(unknown == "~ — x@mac — 120x40")
    }

    // SC-031-c (unit) A subdirectory names its git repository, a plain directory names itself
    // Oracle: project(in: R + "/Sources") == basename(R) AND project(in: P) == basename(P)
    @Test
    func TestSC_031_c() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("microterm-title-\(UUID().uuidString)")
        let repo = root.appendingPathComponent("titlebar-proj")
        let sub = URL(fileURLWithPath: repo.path + "/Sources")
        let plain = root.appendingPathComponent("plain-dir")
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        try fm.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try fm.createDirectory(at: plain, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        #expect(WindowTitle.project(in: sub.path) == "titlebar-proj")
        #expect(WindowTitle.project(in: plain.path) == "plain-dir")
    }
}
