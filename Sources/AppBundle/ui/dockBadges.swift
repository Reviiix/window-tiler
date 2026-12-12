import AppKit
import Common

// ---------- Frame animation patch: screen numbers on the Dock icons ----------
// A small badge over each Dock icon says which screens that app's windows are on, numbered as the menu bar numbers
// them (by position, left to right): "2", or "1·3" for an app with windows on two. An app with no window showing (all
// minimised, hidden, or none open) gets no badge. macOS doesn't let one app badge another's Dock icon, so the badges
// are little windows of Window Tiler's own, laid over the Dock where its accessibility tree says each icon is.

/// Dock icons by app, as the Dock last reported them: the app's bundle and the icon's frame (from the top left).
private struct DockIcon: Sendable { let appUrl: URL; let frame: CGRect }

@MainActor private var badgeWindows: [URL: NSWindow] = [:]
@MainActor private var badgeUpdateTask: Task<(), any Error>? = nil
@MainActor private var badgeTimer: Timer? = nil

@MainActor
func initDockBadges() {
    // The Dock rearranges itself without telling anyone (an icon dragged, an app launched or quit), so it's looked
    // at now and then as well as after every change to the windows.
    badgeTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
        Task.startUnstructured { @MainActor in scheduleDockBadgeUpdate(after: 0) }
    }
    let nc = NSWorkspace.shared.notificationCenter
    for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                 NSWorkspace.activeSpaceDidChangeNotification]
    {
        // (An icon slides into place for about half a second when an app starts or quits.)
        nc.addObserver(forName: name, object: nil, queue: .main) { _ in
            Task.startUnstructured { @MainActor in scheduleDockBadgeUpdate(after: 0.6) }
        }
    }
    scheduleDockBadgeUpdate(after: 0)
}

/// Called after every refresh: windows moved, opened, closed or were minimised.
@MainActor
func scheduleDockBadgeUpdate(after delay: TimeInterval = 0.15) {
    badgeUpdateTask?.cancel()
    badgeUpdateTask = Task.startUnstructured { @MainActor in
        if delay > 0 { try await Task.sleep(for: .milliseconds(Int(delay * 1000))) }
        try checkCancellation(.cancellable)
        let icons = await Task.detached(operation: { readDockIcons() }).value
        try checkCancellation(.cancellable)
        updateDockBadges(icons)
    }
}

@MainActor
private func updateDockBadges(_ icons: [DockIcon]?) {
    guard TrayMenuModel.shared.isEnabled, let icons else {
        removeAllBadges()
        return
    }
    // The screens each app has a window showing on.
    var screens: [URL: Set<Int>] = [:]
    for window in MacWindow.allWindows where window.lifeStatus == .alive {
        switch window.windowParentCases {
            case .tilingContainer, .floatingWindowsContainer: break
            default: continue // minimised, hidden, in macOS full screen, or a popup
        }
        guard !window.isHiddenInCorner,
              let url = window.macApp.nsApp.bundleURL?.standardizedFileURL,
              let workspace = window.nodeWorkspace, workspace.isVisible,
              let number = workspace.workspaceMonitorInfo.monitorId_oneBased
        else { continue }
        screens[url, default: []].insert(number)
    }
    var shown: Set<URL> = []
    for icon in icons {
        guard let numbers = screens[icon.appUrl], !numbers.isEmpty else { continue }
        shown.insert(icon.appUrl)
        showBadge(numbers.sorted().map(String.init).joined(separator: "·"), for: icon)
    }
    for (url, badge) in badgeWindows where !shown.contains(url) {
        badge.orderOut(nil)
        badgeWindows[url] = nil
    }
}

@MainActor
private func removeAllBadges() {
    for badge in badgeWindows.values { badge.orderOut(nil) }
    badgeWindows = [:]
}

private let badgeHeight: CGFloat = 17

@MainActor
private func showBadge(_ text: String, for icon: DockIcon) {
    guard let mainScreenHeight = NSScreen.screens.first?.frame.height else { return }
    let font = NSFont.systemFont(ofSize: 11, weight: .bold)
    let textWidth = (text as NSString).size(withAttributes: [.font: font]).width
    let width = max(badgeHeight, ceil(textWidth) + 10)
    // Over the icon's top left corner (an app's own badge, like unread mail, is at the top right).
    let topLeft = CGPoint(x: icon.frame.minX - 1, y: icon.frame.minY + 3)
    let frame = NSRect(x: topLeft.x, y: mainScreenHeight - topLeft.y - badgeHeight, width: width, height: badgeHeight)
    let badge = badgeWindows[icon.appUrl] ?? makeBadgeWindow()
    badgeWindows[icon.appUrl] = badge
    if let view = badge.contentView as? BadgeView, view.text != text {
        view.text = text
        view.needsDisplay = true
    }
    if badge.frame != frame { badge.setFrame(frame, display: true) }
    if !badge.isVisible { badge.orderFrontRegardless() }
}

@MainActor
private func makeBadgeWindow() -> NSWindow {
    let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = true
    window.ignoresMouseEvents = true
    window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
    window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .transient]
    window.contentView = BadgeView(frame: .zero)
    return window
}

private final class BadgeView: NSView {
    var text = ""
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        NSColor(calibratedWhite: 0.12, alpha: 0.92).setFill()
        path.fill()
        NSColor(calibratedWhite: 1, alpha: 0.25).setStroke()
        path.lineWidth = 1
        path.stroke()
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .bold), .foregroundColor: NSColor.white]
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attributes)
    }
}

/// The Dock's app icons, or nil when the Dock isn't showing (an app in macOS full screen, or the Dock hidden).
private func readDockIcons() -> [DockIcon]? {
    guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return nil }
    // Shown only when the Dock's own window is on screen.
    let dockWindowLevel = Int(CGWindowLevelForKey(.dockWindow))
    let onScreen = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
    guard onScreen.contains(where: { ($0[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == dock.processIdentifier &&
        ($0[kCGWindowLayer as String] as? Int) == dockWindowLevel })
    else { return nil }
    let app = AXUIElementCreateApplication(dock.processIdentifier)
    AXUIElementSetMessagingTimeout(app, 0.5)
    func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
    var icons: [DockIcon] = []
    for list in (attribute(app, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
        for item in (attribute(list, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
            guard attribute(item, kAXSubroleAttribute) as? String == "AXApplicationDockItem",
                  let url = (attribute(item, kAXURLAttribute) as? NSURL) as URL?,
                  let positionValue = attribute(item, kAXPositionAttribute), let sizeValue = attribute(item, kAXSizeAttribute)
            else { continue }
            var position = CGPoint.zero, size = CGSize.zero
            AXValueGetValue(positionValue as! AXValue, .cgPoint, &position)
            AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
            icons.append(DockIcon(appUrl: url.standardizedFileURL, frame: CGRect(origin: position, size: size)))
        }
    }
    return icons
}
