// follow <windowId> <ms> [intervalMs]: samples the pointer and a window's frame together, printing a line whenever
// either changes: "tMs pointerX pointerY windowX windowY w h". For checking a dragged window keeps up with the pointer.
import AppKit
let a = CommandLine.arguments; let wid = CGWindowID(a[1])!, total = Double(a[2])! / 1000, step = (a.count > 3 ? Double(a[3])! : 2) / 1000
let mainH = CGDisplayBounds(CGMainDisplayID()).height
func frame() -> CGRect? {
    guard let l = CGWindowListCopyWindowInfo([.optionIncludingWindow], wid) as? [[String: Any]], let b = l.first?[kCGWindowBounds as String] else { return nil }
    return CGRect(dictionaryRepresentation: b as! CFDictionary)
}
let t0 = CFAbsoluteTimeGetCurrent(); var last = ""
while CFAbsoluteTimeGetCurrent() - t0 < total {
    let p = NSEvent.mouseLocation, f = frame() ?? .zero
    let line = String(format: "%.0f %.0f %.0f %.0f %.0f %.0f", p.x, mainH - p.y, f.minX, f.minY, f.width, f.height)
    if line != last { print(String(format: "%.1f ", (CFAbsoluteTimeGetCurrent() - t0) * 1000) + line); fflush(stdout); last = line }
    usleep(UInt32(step * 1e6))
}
