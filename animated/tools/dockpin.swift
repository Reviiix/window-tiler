// dockpin <app name>: pins that app's Dock icon, with Keep in Dock in its menu.
import AppKit
func value(_ e: AXUIElement, _ n: String) -> CFTypeRef? { var v: CFTypeRef?; AXUIElementCopyAttributeValue(e, n as CFString, &v); return v }
func children(_ e: AXUIElement) -> [AXUIElement] { value(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
func item(_ e: AXUIElement) -> AXUIElement? { for k in children(e) { if value(k, kAXTitleAttribute) as? String == "Keep in Dock" { return k }; if let f = item(k) { return f } }; return nil }
let dock = AXUIElementCreateApplication(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first!.processIdentifier)
guard let icon = children(dock).flatMap(children).first(where: { value($0, kAXTitleAttribute) as? String == CommandLine.arguments[1] }) else { print("no icon"); exit(1) }
AXUIElementPerformAction(icon, kAXShowMenuAction as CFString)
for _ in 0..<25 { if let i = item(icon) { exit(AXUIElementPerformAction(i, kAXPressAction as CFString) == .success ? 0 : 1) }; usleep(20000) }
exit(1)
