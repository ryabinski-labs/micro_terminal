import Foundation
import Testing

// Strict expected-failure marker for red-phase scenarios (prd-to-tdd conventions).
// withKnownIssue records an issue when the body does NOT fail, so a scenario that starts
// passing turns the run red until the marker is removed. TDD_RED_CHECK=1 turns the marker
// off so verify-red sees the real assertion failure. Remove the tddRed wrapper, never the
// assertion, in the commit that implements the scenario.
let tddRedCheck = ProcessInfo.processInfo.environment["TDD_RED_CHECK"] == "1"

func tddRed(_ marker: Comment, _ body: () throws -> Void) {
    if tddRedCheck {
        do { try body() } catch { Issue.record(error) }
    } else {
        withKnownIssue(marker) { try body() }
    }
}

let ESC = "\u{1B}"

/// Repository root, from this file's path.
let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

func fixtureLines() throws -> [String] {
    let url = repoRoot.appendingPathComponent("Tests/Fixtures/ls-laR-usr-10k.txt")
    let text = try String(contentsOf: url, encoding: .utf8)
    return text.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
}
