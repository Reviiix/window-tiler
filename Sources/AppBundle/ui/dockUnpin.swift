import AppKit
import Common

// ---------- Frame animation patch: no pinned apps in the Dock ----------
// Leon's rule: nothing is pinned, so an app that's closed leaves the Dock. macOS pins an app again by itself (dragging
// its icon along the Dock is enough), and a pinned one stays when it quits, even with the Dock set to show only running
// apps. The Dock takes no notice of its settings being changed while it runs, and restarting it brings every minimised
// window back. So an icon left by an app that isn't running is taken out as it would be by hand, with "Remove from
// Dock" in its menu. The menu is open for less than a tenth of a second.

/// When each icon was first seen with its app not running, and whether it has been dealt with.
@MainActor private var closedIcons: [URL: (since: ContinuousClock.Instant, isHandled: Bool)] = [:]

/// Called with each look at the Dock: the apps that have an icon and aren't running.
@MainActor
func unpinClosedApps(_ urls: Set<URL>) {
    // (One still starting has an icon too, and isn't running yet as far as the Dock is concerned.)
    let running = urls.isEmpty ? [] : Set(NSWorkspace.shared.runningApplications.compactMap { ($0.bundleURL ?? $0.executableURL)?.standardizedFileURL })
    let urls = urls.subtracting(running)
    closedIcons = closedIcons.filter { urls.contains($0.key) }
    for url in urls where closedIcons[url] == nil { closedIcons[url] = (.now, false) }
    // Not in the first second (an app restarting itself), nor with the mouse button down (an icon being dragged).
    guard !isLeftMouseButtonDown, let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first,
          let url = closedIcons.first(where: { !$0.value.isHandled && $0.value.since.duration(to: .now) > .seconds(1) })?.key
    else { return }
    closedIcons[url]?.isHandled = true
    let pid = dock.processIdentifier
    Task.startUnstructured { @MainActor in
        let isAsked = await Task.detached { removeFromDock(url, dock: pid) }.value
        logAnimated("\(url.lastPathComponent) isn't running and is pinned to the Dock; \(isAsked ? "unpinned it" : "couldn't unpin it")")
        try await Task.sleep(for: .seconds(2))
        if await !dockIcons(of: url, pid: nil, isRunning: false).isEmpty {
            logAnimated("\(url.lastPathComponent) is still in the Dock; flashing it")
            flashDockIcon(of: url, pid: nil, isRunning: false)
        }
    }
}

/// Chooses "Remove from Dock" in the menu of the icon of the app at `url`. Whether it could.
private func removeFromDock(_ url: URL, dock: pid_t) -> Bool {
    let app = AXUIElementCreateApplication(dock)
    AXUIElementSetMessagingTimeout(app, 1)
    guard let icon = children(app).flatMap(children).first(where: {
        attribute($0, kAXSubroleAttribute) as? String == "AXApplicationDockItem" &&
            (attribute($0, kAXURLAttribute) as? NSURL)?.standardizedFileURL() == url &&
            attribute($0, "AXIsApplicationRunning") as? Bool == false
    }), AXUIElementPerformAction(icon, kAXShowMenuAction as CFString) == .success
    else { return false }
    for _ in 0 ..< 25 {
        if let menu = children(icon).first, let item = menuItem("Remove from Dock", in: menu) {
            if AXUIElementPerformAction(item, kAXPressAction as CFString) == .success { return true }
            break
        }
        usleep(20000)
    }
    for menu in children(icon) { AXUIElementPerformAction(menu, kAXCancelAction as CFString) }
    return false
}

private func menuItem(_ title: String, in menu: AXUIElement) -> AXUIElement? {
    for item in children(menu) {
        if attribute(item, kAXTitleAttribute) as? String == title { return item }
        if let found = children(item).lazy.compactMap({ menuItem(title, in: $0) }).first { return found }
    }
    return nil
}

private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return unsafe AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

private func children(_ element: AXUIElement) -> [AXUIElement] { (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }

extension NSURL {
    fileprivate func standardizedFileURL() -> URL { (self as URL).standardizedFileURL }
}
