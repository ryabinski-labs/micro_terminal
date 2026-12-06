import CoreGraphics
import Foundation

let pid = Int32(CommandLine.arguments[1])!
let windows = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
var bestID = 0
var bestArea = 0
for window in windows {
    guard let owner = window[kCGWindowOwnerPID as String] as? Int32, owner == pid,
          let layer = window[kCGWindowLayer as String] as? Int, layer == 0,
          let bounds = window[kCGWindowBounds as String] as? [String: Any],
          let width = bounds["Width"] as? Int, let height = bounds["Height"] as? Int
    else { continue }
    let area = width * height
    if area > bestArea {
        bestArea = area
        bestID = window[kCGWindowNumber as String] as? Int ?? 0
    }
}
print(bestID)
