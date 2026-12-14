// closebutton <window id>: prints the centre of that window's red button (screen coordinates from the top left), for
// click tests.
import AppKit
@_silgen_name("_AXUIElementGetWindow") func axWindowId(_ e: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError
let all = (CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]]) ?? []
guard let id = CGWindowID(CommandLine.arguments[1]), let info = all.first(where: { ($0[kCGWindowNumber as String] as? Int) == Int(id) }),
      let pid = info[kCGWindowOwnerPID as String] as? Int32 else { exit(1) }
var v: CFTypeRef?; AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXWindowsAttribute as CFString, &v)
guard let window = ((v as? [AXUIElement]) ?? []).first(where: { var w: CGWindowID = 0; return axWindowId($0, &w) == .success && w == id }) else { exit(1) }
var b: CFTypeRef?; AXUIElementCopyAttributeValue(window, kAXCloseButtonAttribute as CFString, &b)
guard let b, CFGetTypeID(b) == AXUIElementGetTypeID() else { exit(1) }
let button = b as! AXUIElement
var p: CFTypeRef?, s: CFTypeRef?; AXUIElementCopyAttributeValue(button, kAXPositionAttribute as CFString, &p); AXUIElementCopyAttributeValue(button, kAXSizeAttribute as CFString, &s)
var pt = CGPoint.zero, sz = CGSize.zero; AXValueGetValue(p as! AXValue, .cgPoint, &pt); AXValueGetValue(s as! AXValue, .cgSize, &sz)
print(Int(pt.x + sz.width / 2), Int(pt.y + sz.height / 2))
