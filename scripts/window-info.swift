// Prints "<window id> <x> <y> <width> <height>" (points, from the top left of
// the main display) for the frontmost ordinary window of the process whose id
// is given, for `screencapture -l` and `-R` in scripts/feature-shots.sh.
// Window numbers and bounds don't need Screen Recording permission; window
// titles would, so this doesn't read them.
import CoreGraphics
import Foundation

let pid = Int(CommandLine.arguments.dropFirst().first ?? "") ?? -1
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    as? [[String: Any]] ?? []
// Layer 0 is ordinary windows, but the address suggestions and the ⌃Tab
// list are ordinary windows too, in front: take the biggest, the browser's.
var best: (id: Int, x: Double, y: Double, w: Double, h: Double)?
for window in windows where window[kCGWindowOwnerPID as String] as? Int == pid
    && window[kCGWindowLayer as String] as? Int == 0 {
    guard let id = window[kCGWindowNumber as String] as? Int,
          let bounds = window[kCGWindowBounds as String] as? [String: Double],
          let w = bounds["Width"], let h = bounds["Height"] else { continue }
    if w * h > (best.map { $0.w * $0.h } ?? 0) { best = (id, bounds["X"] ?? 0, bounds["Y"] ?? 0, w, h) }
}
if let best {
    print(best.id, Int(best.x), Int(best.y), Int(best.w), Int(best.h))
    exit(0)
}
FileHandle.standardError.write("No window of process \(pid) on screen.\n".data(using: .utf8)!)
exit(1)
