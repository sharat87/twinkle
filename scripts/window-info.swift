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
// Front to back; layer 0 is ordinary windows (sheets and panels sit above).
for window in windows where window[kCGWindowOwnerPID as String] as? Int == pid
    && window[kCGWindowLayer as String] as? Int == 0 {
    guard let id = window[kCGWindowNumber as String] as? Int,
          let bounds = window[kCGWindowBounds as String] as? [String: Double],
          let w = bounds["Width"], let h = bounds["Height"], w > 200, h > 200 else { continue }
    print(id, Int(bounds["X"] ?? 0), Int(bounds["Y"] ?? 0), Int(w), Int(h))
    exit(0)
}
FileHandle.standardError.write("No window of process \(pid) on screen.\n".data(using: .utf8)!)
exit(1)
