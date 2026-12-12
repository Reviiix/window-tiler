import AppKit
import Common

// ---------- Frame animation patch: a click on an app's Dock icon brings back its minimised window ----------
// With "Minimise windows into application icon" on, a minimised window has no Dock tile of its own, and macOS only
// brings one back from a click on its app's icon when the app has no other window showing. In this setup every other
// window is always showing on one of the screens, so the click did nothing, however often it was repeated.
// A click on an app's Dock icon that macOS doesn't answer by restoring a window now restores the one the app minimised
// last.

@MainActor
func restoreMinimizedWindowAfterDockClick(at click: Point, heldFor: TimeInterval, modifiers: NSEvent.ModifierFlags) {
    guard isAutolayoutOn, macosMinimizedWindowsContainer.children.contains(where: { $0 is MacWindow }) else { return }
    // A click, not the end of a drag; and outside the part of the screen windows use (the Dock or the menu bar: the
    // look at what was clicked tells them apart).
    guard let down = lastLeftMouseDownLocation, abs(down.x - click.x) + abs(down.y - click.y) < 10,
          !click.monitorApproximation.visibleRect.contains(click)
    else { return }
    // A plain, short click. A press that's held, or made with ctrl, opens the icon's menu, where a minimised window
    // is picked by name; with cmd or alt the click asks the Dock for something else altogether.
    guard heldFor < 0.3, modifiers.intersection([.control, .command, .option]).isEmpty else { return }
    let point = CGPoint(x: click.x, y: click.y)
    Task.startUnstructured { @MainActor in
        guard let app = await Task.detached(operation: { dockApplicationUrl(at: point) }).value else { return }
        var minimized = macosMinimizedWindowsContainer.children.compactMap { $0 as? MacWindow }
            .filter { $0.macApp.nsApp.bundleURL?.standardizedFileURL == app.standardizedFileURL }
        guard !minimized.isEmpty else { return }
        try await Task.sleep(for: .milliseconds(350)) // macOS first: it restores one itself when no other window is showing
        // Two copies of one app (two Unity editors) each have a Dock icon, and nothing says which was clicked but
        // the one that came to the front. If that can't be told, nothing is restored.
        let copies = NSWorkspace.shared.runningApplications.count { $0.bundleURL?.standardizedFileURL == app.standardizedFileURL }
        if copies > 1 {
            guard let front = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
            minimized = minimized.filter { $0.macApp.pid == front }
            guard !minimized.isEmpty else { return }
        }
        var stillMinimized: [MacWindow] = []
        for window in minimized where try await window.isMacosMinimized(.cancellable) { stillMinimized.append(window) }
        guard stillMinimized.count == minimized.count, let window = stillMinimized.last else { return }
        window.macApp.setNativeMinimized(window.windowId, false)
    }
}

/// The app whose Dock icon is at `point` (in screen coordinates from the top left), if that's what is there.
private func dockApplicationUrl(at point: CGPoint) -> URL? {
    // Asked of the Dock itself, not of the whole system: that would ask whichever app is in front (a busy one, for a
    // click on the menu bar), and a timeout set on the system-wide element is set for every element in the process.
    guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return nil }
    let dockElement = AXUIElementCreateApplication(dock.processIdentifier)
    AXUIElementSetMessagingTimeout(dockElement, 0.5)
    var element: AXUIElement?
    guard AXUIElementCopyElementAtPosition(dockElement, Float(point.x), Float(point.y), &element) == .success, let element else { return nil }
    var subrole: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole) == .success,
          subrole as? String == "AXApplicationDockItem"
    else { return nil }
    var url: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXURLAttribute as CFString, &url) == .success else { return nil }
    return (url as? NSURL) as URL?
}
