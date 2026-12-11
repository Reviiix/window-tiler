import AppKit
import Common

// ---------- Frame animation patch: autolayout shapes ----------
// Not part of upstream AeroSpace. Keeps every visible screen in one of Leon's shapes, built straight from the tree just
// before each layout pass, so a change re-tiles (and slides) once:
//   1 window: full screen   2: side by side   3: one big on the left, two stacked on the right
//   4: one in each corner
// A fifth window arriving on a screen moves to the visible screen with the fewest windows, if one has fewer than 4;
// when every screen is full it floats instead.
// Only runs when the window set of a screen changes. A newly arrived window (opened, dropped from another monitor, or
// moved here) gets the slot that moves the others least: 2 -> right, 3 -> bottom right, 4 -> bottom left.
// When windows only go away, the layout AeroSpace collapses to is kept, except two windows left
// stacked are put side by side. Manual changes with the same windows are left alone.
// Only shown windows count: a background macOS tab (with experimental-native-tabs) or a window on another macOS Space
// doesn't take a slot.
// On for as long as ~/.config/aerospace/bin/autolayout exists (Leon's program for "Empty" labels and monitor changes).

let isAutolayoutInstalled = FileManager.default.fileExists(atPath: NSHomeDirectory() + "/.config/aerospace/bin/autolayout")

private let maxWindowsPerScreen = 4

@MainActor private var tiledWindowsByWorkspace: [String: Set<OpaqueWindowId>] = [:]

@MainActor
func applyAutolayoutShapes() {
    guard isAutolayoutInstalled else { return }
    // Brings the containers' life status up to date, so only windows that are shown count (with
    // experimental-native-tabs, a macOS tab group is one window: its background tabs are invisible).
    for workspace in Workspace.all { workspace.normalizeContainers() }
    moveOverflowingNewWindows()
    for workspace in Workspace.all where workspace.isVisible {
        let root = workspace.rootTilingContainer
        let windows = root.allInhabitedLeafWindowsRecursive
        let ids = Set(windows.map(\.windowId))
        // First sight of a screen (AeroSpace just started, or a workspace was renamed): build the shape in tree order.
        // A screen that's already in shape doesn't move.
        guard let previous = tiledWindowsByWorkspace[workspace.name] else {
            tiledWindowsByWorkspace[workspace.name] = ids
            if (2...maxWindowsPerScreen).contains(windows.count) { arrange(root, slotOrder(root)) }
            continue
        }
        if previous == ids { continue }
        tiledWindowsByWorkspace[workspace.name] = ids
        if ids.isSubset(of: previous) {
            if windows.count == 2 && !(root.orientation == .h && root.children.count == 2) {
                arrange(root, windows)
            }
            continue
        }
        guard (2...maxWindowsPerScreen).contains(windows.count) else { continue }
        let newcomers = windows.filter { !previous.contains($0.windowId) }
        var order = slotOrder(root, ignoring: Set(newcomers.map(\.windowId)))
        if newcomers.count == 1 {
            order.insert(newcomers[0], at: windows.count == 4 ? 1 : order.count) // 4: [a, new, b, c] -> [a/new | b/c]
        } else {
            order += newcomers
        }
        arrange(root, order)
    }
    for workspace in Workspace.all { workspace.normalizeContainers() }
}

/// A macOS tab that came to the front took the tile of `old` (MacApp.applyWindowStatuses): the screen's window set
/// hasn't really changed, so nothing moves.
@MainActor
func autolayoutWindowReplaced(_ old: OpaqueWindowId, by new: OpaqueWindowId) {
    for (name, ids) in tiledWindowsByWorkspace where ids.contains(old) {
        tiledWindowsByWorkspace[name] = ids.subtracting([old]).union([new])
    }
}

/// A window that just arrived on a full screen moves to the visible screen with the fewest windows, or floats if every
/// screen is full.
@MainActor
private func moveOverflowingNewWindows() {
    let screens = Workspace.all.filter { $0.isVisible && tiledWindowsByWorkspace[$0.name] != nil }
    for workspace in screens {
        let windows = workspace.rootTilingContainer.allInhabitedLeafWindowsRecursive
        guard windows.count > maxWindowsPerScreen, let previous = tiledWindowsByWorkspace[workspace.name] else { continue }
        let newcomers = windows.filter { !previous.contains($0.windowId) }
        for window in newcomers.suffix(windows.count - maxWindowsPerScreen) {
            let target = screens
                .filter({ $0 != workspace })
                .map({ ($0, $0.rootTilingContainer.allInhabitedLeafWindowsRecursive.count) })
                .filter({ $0.1 < maxWindowsPerScreen })
                .min(by: { $0.1 < $1.1 })?.0
            let wasFocused = window == globalFocus.windowOrNil
            if let target {
                window.bind(to: target.rootTilingContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
            } else {
                _ = window.bindAsFloatingWindow(to: workspace)
            }
            if wasFocused { _ = window.focusWindow() }
        }
    }
}

/// The windows in slot order: [top left, bottom left, top right, bottom right] when the screen is in the corners shape,
/// otherwise depth-first tree order (which is slot order for 1-3 windows).
/// `ignored` windows (ones that just arrived, which AeroSpace binds next to the focused window) are left out, so they
/// don't hide the shape the others are in.
@MainActor
private func slotOrder(_ root: TilingContainer, ignoring ignored: Set<OpaqueWindowId> = []) -> [Window] {
    func isKept(_ node: TreeNode) -> Bool { (node as? Window).map { !ignored.contains($0.windowId) } ?? true }
    let treeOrder = root.allInhabitedLeafWindowsRecursive.filter(isKept)
    let rootChildren = root.inhabitedChildren.filter(isKept)
    let columns = rootChildren.compactMap { $0 as? TilingContainer }
    guard root.orientation == .h, rootChildren.count == 2, columns.count == 2,
          columns.allSatisfy({ $0.orientation == .v && $0.inhabitedChildren.filter(isKept).count == 2 })
    else { return treeOrder }
    let corners = columns.flatMap { $0.inhabitedChildren.filter(isKept) }.compactMap { $0 as? Window }
    return corners.count == treeOrder.count ? corners : treeOrder
}

/// Builds the shape for `windows` in slot order, the way `flatten-workspace-tree`, `layout --root h_tiles` and
/// `join-with` would, without moving focus.
@MainActor
private func arrange(_ root: TilingContainer, _ windows: [Window]) {
    for window in windows { window.bind(to: root, adaptiveWeight: 1, index: INDEX_BIND_LAST) }
    root.layout = .tiles
    root.changeOrientation(.h)
    switch windows.count {
        case 3:
            let column = TilingContainer(parent: root, adaptiveWeight: 1, .v, .tiles, index: INDEX_BIND_LAST)
            for window in windows[1...] { window.bind(to: column, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST) }
        case 4:
            for windowsInColumn in [windows[0...1], windows[2...3]] { // [top left, bottom left], [top right, bottom right]
                let column = TilingContainer(parent: root, adaptiveWeight: 1, .v, .tiles, index: INDEX_BIND_LAST)
                for window in windowsInColumn { window.bind(to: column, adaptiveWeight: 1, index: INDEX_BIND_LAST) }
            }
        default:
            break
    }
}
