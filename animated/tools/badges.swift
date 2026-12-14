// badges: Window Tiler's Dock badges as x y w h (screen coordinates from the top left), left to right. A badge for one
// screen is as wide as it is tall (17); one listing two screens ("1·3") is wider.
import AppKit
guard let tiler = NSWorkspace.shared.runningApplications.first(where: { $0.executableURL?.lastPathComponent == "WindowTiler" }) else { exit(1) }
let level = Int(CGWindowLevelForKey(.dockWindow)) + 1
let windows = (CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]) ?? []
let frames = windows.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == tiler.processIdentifier && ($0[kCGWindowLayer as String] as? Int) == level }
    .compactMap { CGRect(dictionaryRepresentation: $0[kCGWindowBounds as String] as! CFDictionary) }.sorted { $0.minX < $1.minX }
for f in frames { print(Int(f.minX), Int(f.minY), Int(f.width), Int(f.height)) }
