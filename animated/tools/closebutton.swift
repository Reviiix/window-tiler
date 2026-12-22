// closebutton <window id> [tab <n>]: prints the centre of that window's red button (screen coordinates from the top
// left), or of the close button of tab n (from 1) in Brave's or Chrome's tab strip, for click tests. With tab 0, how many
// tabs there are.
import AppKit
@_silgen_name("_AXUIElementGetWindow") func axWindowId(_ e: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError
let all = (CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]]) ?? []
guard let id = CGWindowID(CommandLine.arguments[1]), let info = all.first(where: { ($0[kCGWindowNumber as String] as? Int) == Int(id) }),
      let pid = info[kCGWindowOwnerPID as String] as? Int32 else { exit(1) }
var v: CFTypeRef?; AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXWindowsAttribute as CFString, &v)
guard let window = ((v as? [AXUIElement]) ?? []).first(where: { var w: CGWindowID = 0; return axWindowId($0, &w) == .success && w == id }) else { exit(1) }
func read(_ e: AXUIElement, _ a: String) -> CFTypeRef? { var v: CFTypeRef?; AXUIElementCopyAttributeValue(e, a as CFString, &v); return v }
func children(_ e: AXUIElement) -> [AXUIElement] { (read(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }
func role(_ e: AXUIElement) -> String { (read(e, kAXRoleAttribute) as? String) ?? "" }
func tabStrip(_ e: AXUIElement) -> AXUIElement? {
    if role(e) == "AXTabGroup" { return e }
    if role(e) == "AXWebArea" { return nil }
    for c in children(e) { if let found = tabStrip(c) { return found } }
    return nil
}
let button: AXUIElement
if CommandLine.arguments.count > 3, CommandLine.arguments[2] == "tab", let n = Int(CommandLine.arguments[3]) {
    let tabs = tabStrip(window).map { children($0).filter { (read($0, kAXSubroleAttribute) as? String) == "AXTabButton" } } ?? []
    if n == 0 { print(tabs.count); exit(0) }
    guard n >= 1, n <= tabs.count, let close = children(tabs[n - 1]).last(where: { role($0) == "AXButton" }) else { exit(1) }
    button = close
} else {
    guard let b = read(window, kAXCloseButtonAttribute), CFGetTypeID(b) == AXUIElementGetTypeID() else { exit(1) }
    button = b as! AXUIElement
}
var p: CFTypeRef?, s: CFTypeRef?; AXUIElementCopyAttributeValue(button, kAXPositionAttribute as CFString, &p); AXUIElementCopyAttributeValue(button, kAXSizeAttribute as CFString, &s)
var pt = CGPoint.zero, sz = CGSize.zero; AXValueGetValue(p as! AXValue, .cgPoint, &pt); AXValueGetValue(s as! AXValue, .cgSize, &sz)
print(Int(pt.x + sz.width / 2), Int(pt.y + sz.height / 2))
