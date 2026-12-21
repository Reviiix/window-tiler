// trackall <ms> [intervalMs]: every change of any normal on-screen window's frame, as "tMs id owner x y w h"
// With TRACKALL_START set, the first line is "# start <s>": when it started, in the debug log's clock (epoch seconds
// mod 100000), to line its times up with the log's.
import Foundation
import CoreGraphics
let total = Double(CommandLine.arguments[1])! / 1000
let interval = useconds_t((CommandLine.arguments.count > 2 ? Double(CommandLine.arguments[2])! : 4) * 1000)
let t0 = Date(); var last: [UInt32: CGRect] = [:]; var seen = Set<UInt32>()
setvbuf(stdout, nil, _IOFBF, 1 << 16)
if ProcessInfo.processInfo.environment["TRACKALL_START"] != nil {
    print(String(format: "# start %.3f", t0.timeIntervalSince1970.truncatingRemainder(dividingBy: 100000)))
}
while Date().timeIntervalSince(t0) < total {
    let t = Date().timeIntervalSince(t0) * 1000
    var now = Set<UInt32>()
    for w in (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? [] where (w[kCGWindowLayer as String] as? Int) == 0 {
        let id = (w[kCGWindowNumber as String] as! NSNumber).uint32Value
        guard let f = CGRect(dictionaryRepresentation: w[kCGWindowBounds as String] as! CFDictionary) else { continue }
        now.insert(id)
        if last[id] != f {
            last[id] = f
            let owner = ((w[kCGWindowOwnerName as String] as? String) ?? "?").replacingOccurrences(of: " ", with: "_")
            print(String(format: "%.1f %u %@ %.0f %.0f %.0f %.0f", t, id, owner, f.minX, f.minY, f.width, f.height))
        }
    }
    for id in seen.subtracting(now) { print(String(format: "%.1f %u GONE 0 0 0 0", t, id)); last[id] = nil }
    seen = now
    usleep(interval)
}
