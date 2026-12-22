// wins [floating]: every normal window the window server knows, one per line: "id pid onscreen x y w h owner". Also the screens:
// "screen <n> x y w h | visible x y w h | <hz>" in the top-left coordinates accessibility uses.
// With `floating`, the windows at the floating level instead.
import AppKit
let level = CommandLine.arguments.dropFirst().first == "floating" ? Int(CGWindowLevelForKey(.floatingWindow)) : 0
let main = NSScreen.screens.first!.frame.height
for (i, s) in NSScreen.screens.enumerated() {
    let f = s.frame, v = s.visibleFrame
    print(String(format: "screen %d %.0f %.0f %.0f %.0f | visible %.0f %.0f %.0f %.0f | %d", i + 1, f.minX, main - f.maxY, f.width, f.height, v.minX, main - v.maxY, v.width, v.height, s.maximumFramesPerSecond))
}
for w in (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? [] where (w[kCGWindowLayer as String] as? Int) == level {
    guard let f = CGRect(dictionaryRepresentation: w[kCGWindowBounds as String] as! CFDictionary), f.width > 60, f.height > 60 else { continue }
    let owner = ((w[kCGWindowOwnerName as String] as? String) ?? "?").replacingOccurrences(of: " ", with: "_")
    print(String(format: "%u %d %d %.0f %.0f %.0f %.0f %@", (w[kCGWindowNumber as String] as! NSNumber).uint32Value, (w[kCGWindowOwnerPID as String] as! NSNumber).int32Value, (w[kCGWindowIsOnscreen as String] as? Bool) == true ? 1 : 0, f.minX, f.minY, f.width, f.height, owner))
}
