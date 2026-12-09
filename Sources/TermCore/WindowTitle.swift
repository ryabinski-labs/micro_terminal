import Foundation

/// Title-bar text (REQ-031): the project leads so a shell- or agent-set OSC 0/2
/// title adds context instead of hiding which directory the window is in.
public enum WindowTitle {
    /// Project label for a working directory: the enclosing git repository's
    /// directory name, so a subdirectory still names its project; outside a
    /// repository the directory's own name. Empty cwd yields "" (callers show "~").
    public static func project(in cwd: String) -> String {
        guard !cwd.isEmpty else { return "" }
        let fm = FileManager.default
        var dir = cwd
        while true {
            if fm.fileExists(atPath: (dir as NSString).appendingPathComponent(".git")) {
                return (dir as NSString).lastPathComponent
            }
            let parent = (dir as NSString).deletingLastPathComponent
            if parent == dir { break }
            dir = parent
        }
        return (cwd as NSString).lastPathComponent
    }

    /// Full title: project first, then the OSC 0/2 title when a program set one,
    /// else the Terminal.app-style user@host and grid size.
    public static func compose(project: String, oscTitle: String?,
                               user: String, host: String, cols: Int, rows: Int) -> String {
        let base = project.isEmpty ? "~" : project
        if let oscTitle, !oscTitle.isEmpty {
            return "\(base) — \(oscTitle)"
        }
        return "\(base) — \(user)@\(host) — \(cols)x\(rows)"
    }
}
