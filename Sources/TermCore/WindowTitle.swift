import Foundation

/// Title-bar text (REQ-031): the project leads so a shell- or agent-set OSC 0/2
/// title adds context instead of hiding which directory the window is in.
/// Red-phase scaffold: signatures with wrong defaults, replaced at green.
public enum WindowTitle {
    /// Project label for a working directory.
    public static func project(in cwd: String) -> String {
        (cwd as NSString).lastPathComponent
    }

    /// Full title bar string for one window.
    public static func compose(project: String, oscTitle: String?,
                               user: String, host: String, cols: Int, rows: Int) -> String {
        oscTitle ?? ""
    }
}
