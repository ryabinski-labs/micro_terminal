/// Find-in-scrollback controller (S10, REQ-013). Searches block by block through
/// Scrollback (bounded scratch), reports "No matches" without moving the view when
/// nothing matches (SC-013-c), and jumps to the next match on Return.
public final class FindController {
    public private(set) var status = ""
    public private(set) var topLine: Int

    private let scrollback: Scrollback
    private var matches: [SearchMatch] = []
    private var matchIndex = -1

    public init(scrollback: Scrollback, topLine: Int) {
        self.scrollback = scrollback
        self.topLine = topLine
    }

    public func find(_ query: String) {
        matchIndex = -1
        guard !query.isEmpty else {
            matches = []
            status = ""
            return
        }
        matches = scrollback.search(query).matches
        if matches.isEmpty {
            status = "No matches"
        } else {
            status = "\(matches.count) matches"
        }
    }

    /// Return key: jump to the next match.
    public func next() {
        guard !matches.isEmpty else {
            status = "No matches"
            return
        }
        matchIndex = (matchIndex + 1) % matches.count
        topLine = matches[matchIndex].line
        status = "\(matchIndex + 1) of \(matches.count)"
    }

    /// The match the view is currently centered on, for highlighting.
    public var currentMatch: SearchMatch? {
        matchIndex >= 0 && matchIndex < matches.count ? matches[matchIndex] : nil
    }
}
