import AppKit
import Common

// ---------- Frame animation patch: double-click a title bar to fill the screen ----------
// A double-click on a tiled window's title bar (or the bar its toolbar or tabs share with it) minimises every other
// window on that screen, so the window is left alone there and its shape becomes one window filling the screen. The
// others come back to their slots when they're restored from the Dock.
// macOS does its own title-bar double-click action too (System Settings > Desktop & Dock): with "Fill" or "Zoom" it
// resizes the window at the same moment, which the layout then takes over; with "Minimise" the window minimises itself,
// so nothing is done here.

/// How far below a window's top edge a double-click still counts as on its title bar: the tallest unified
/// toolbar (Finder, Xcode) and a browser's tab strip are within it.
private let titleBarBandHeight: CGFloat = 56

/// What under the pointer means the click was on a control, not the bar: double-clicking a tab, a button or a field
/// does what the control does.
private let controlRoles: Set<String> = [
    "AXButton", "AXRadioButton", "AXTab", "AXCheckBox", "AXPopUpButton", "AXMenuButton", "AXComboBox", "AXTextField",
    "AXTextArea", "AXSearchField", "AXSlider", "AXLink", "AXDisclosureTriangle", "AXIncrementor", "AXSegmentedControl",
    "AXMenuBar", "AXMenuBarItem", "AXRow", "AXCell", "AXOutline", "AXTable", "AXList", "AXWebArea",
]

@MainActor
func fillScreenAfterTitleBarDoubleClick(at click: Point, clickCount: Int, modifiers: NSEvent.ModifierFlags) {
    guard isAutolayoutOn, clickCount == 2, modifiers.intersection([.control, .command, .option, .shift]).isEmpty else { return }
    // A double-click, not the end of a drag.
    guard let down = lastLeftMouseDownLocation, abs(down.x - click.x) + abs(down.y - click.y) < 6 else { return }
    guard UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleActionOnDoubleClick"] as? String != "Minimize"
    else { return }
    let workspace = click.monitorApproximation.visibleWorkspace
    guard let window = click.findWindowRecursively(in: workspace.rootTilingContainer, virtual: false, fullscreenCoversAll: false) as? MacWindow,
          let tile = window.lastAppliedLayoutPhysicalRect,
          click.y >= tile.topLeftY, click.y - tile.topLeftY < titleBarBandHeight
    else { return }
    guard !otherWindows(sharingScreenWith: window, in: workspace).isEmpty else { return }
    let pid = window.macApp.pid
    let point = CGPoint(x: click.x, y: click.y)
    Task.startUnstructured { @MainActor in
        guard let role = await Task.detached(operation: { roleOfElement(at: point, pid: pid) }).value else { return }
        guard !controlRoles.contains(role) else {
            logAnimated("title bar double-click: window=\(window.windowId) on a \(role), left to the app")
            return
        }
        fillScreen(with: window, in: workspace, because: "title bar double-click (\(role))")
    }
}

/// Minimises every other window on `window`'s screen, so it's left alone there and fills it. Shared with a
/// command-click on a Dock icon (dockCommandClick.swift).
@MainActor
func fillScreen(with window: MacWindow, in workspace: Workspace, because reason: String) {
    let others = otherWindows(sharingScreenWith: window, in: workspace)
    guard !others.isEmpty else { return }
    logAnimated("\(reason): window=\(window.windowId) fills its screen; minimising \(others.map(\.windowId))")
    for other in others { other.setNativeMinimized(true) }
    scheduleCancellableCompleteRefreshSession(.globalObserverLeftMouseUp)
}

@MainActor
private func otherWindows(sharingScreenWith window: MacWindow, in workspace: Workspace) -> [MacWindow] {
    (workspace.rootTilingContainer.allLeafWindowsRecursive + workspace.floatingWindows)
        .compactMap { $0 as? MacWindow }
        .filter { $0 != window && $0.lifeStatus == .alive }
}

/// The accessibility role of what's at `point` in the app `pid`, asked of that app only (see dockApplicationUrl).
private func roleOfElement(at point: CGPoint, pid: pid_t) -> String? {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.5)
    var element: AXUIElement?
    guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &element) == .success, let element else { return nil }
    var role: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .success else { return nil }
    return role as? String
}
