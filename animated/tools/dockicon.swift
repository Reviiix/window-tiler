// dockicon <app name>: prints the centre of that app's Dock icon (screen coordinates from the top left), for click tests.
// Two copies of one app have an icon each: one line per icon, left to right.
import AppKit
guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { exit(1) }
let app = AXUIElementCreateApplication(dock.processIdentifier)
func children(_ e: AXUIElement) -> [AXUIElement] { var v: CFTypeRef?; AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &v); return (v as? [AXUIElement]) ?? [] }
func str(_ e: AXUIElement, _ a: String) -> String? { var v: CFTypeRef?; AXUIElementCopyAttributeValue(e, a as CFString, &v); return v as? String }
var found = false
for list in children(app) { for item in children(list) where str(item, kAXTitleAttribute) == CommandLine.arguments[1] {
    var p: CFTypeRef?, s: CFTypeRef?; AXUIElementCopyAttributeValue(item, kAXPositionAttribute as CFString, &p); AXUIElementCopyAttributeValue(item, kAXSizeAttribute as CFString, &s)
    var pt = CGPoint.zero, sz = CGSize.zero; AXValueGetValue(p as! AXValue, .cgPoint, &pt); AXValueGetValue(s as! AXValue, .cgSize, &sz)
    print(Int(pt.x + sz.width / 2), Int(pt.y + sz.height / 2), str(item, kAXSubroleAttribute) ?? ""); found = true
} }
exit(found ? 0 : 1)
