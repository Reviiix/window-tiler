// unmin <window id>...: un-minimises those windows, whichever app they belong to, so a test that minimises windows it
// didn't open can put them back.
import AppKit
@_silgen_name("_AXUIElementGetWindow") func axWindowId(_ e: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError
let all = (CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]]) ?? []
for arg in CommandLine.arguments.dropFirst() {
    guard let id = CGWindowID(arg), let info = all.first(where: { ($0[kCGWindowNumber as String] as? Int) == Int(id) }),
          let pid = info[kCGWindowOwnerPID as String] as? Int32 else { print("\(arg): no such window"); continue }
    var v: CFTypeRef?; AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXWindowsAttribute as CFString, &v)
    let window = ((v as? [AXUIElement]) ?? []).first { var w: CGWindowID = 0; return axWindowId($0, &w) == .success && w == id }
    guard let window else { print("\(arg): not found in its app"); continue }
    print("\(arg): \(AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse) == .success ? "restored" : "failed")")
}
