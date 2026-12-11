import AppKit
import Common

// ---------- Frame animation patch: autolayout shapes ----------
// Not part of upstream AeroSpace. Keeps every visible screen in one of Leon's four shapes, built straight from the tree
// just before each layout pass, so a change re-tiles (and slides) once:
//   1 window: full screen   2: side by side   3: one big on the left, two stacked on the right   4: one in each corner
// Only runs when the window set of a screen changes. A newly arrived window (opened, dropped from another monitor, or
// moved here) gets the slot that moves the others least: 2 -> right, 3 -> bottom right, 4 -> bottom left. When windows
// only go away, the layout AeroSpace collapses to is kept (it's always one of the shapes), except two windows left
// stacked are put side by side. 5 or more windows are left alone, as are manual changes with the same windows.
// On for as long as ~/.config/aerospace/bin/autolayout exists (Leon's program for "Empty" labels and monitor changes).

let isAutolayoutInstalled = FileManager.default.fileExists(atPath: NSHomeDirectory() + "/.config/aerospace/bin/autolayout")

@MainActor private var tiledWindowsByWorkspace: [String: Set<OpaqueWindowId>] = [:]

@MainActor
func applyAutolayoutShapes() {
    guard isAutolayoutInstalled else { return }
    for workspace in Workspace.all where workspace.isVisible {
        let root = workspace.rootTilingContainer
        let windows = root.allLeafWindowsRecursive
        let ids = Set(windows.map(\.windowId))
        // First sight of a screen (AeroSpace just started, or a workspace was renamed): build the shape in tree order.
        // A screen that's already in shape doesn't move.
        guard let previous = tiledWindowsByWorkspace[workspace.name] else {
            tiledWindowsByWorkspace[workspace.name] = ids
            if (2...4).contains(windows.count) { arrange(root, windows) }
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
        guard (2...4).contains(windows.count) else { continue }
        let newcomers = windows.filter { !previous.contains($0.windowId) }
        var order = windows
        if newcomers.count == 1 {
            order = windows.filter { previous.contains($0.windowId) }
            order.insert(newcomers[0], at: windows.count == 4 ? 1 : order.count) // [a, new, b, c] -> [a/new | b/c]
        }
        arrange(root, order)
    }
    for workspace in Workspace.all { workspace.normalizeContainers() }
}

/// Same steps as `flatten-workspace-tree`, `layout --root h_tiles` and `join-with left`, without moving focus.
@MainActor
private func arrange(_ root: TilingContainer, _ windows: [Window]) {
    for window in windows { window.bind(to: root, adaptiveWeight: 1, index: INDEX_BIND_LAST) }
    root.layout = .tiles
    root.changeOrientation(.h)
    func joinIntoColumn(_ top: Window, _ bottom: Window) {
        let binding = top.unbindFromParent()
        let column = TilingContainer(parent: root, adaptiveWeight: binding.adaptiveWeight, .v, .tiles, index: binding.index)
        bottom.unbindFromParent()
        top.bind(to: column, adaptiveWeight: WEIGHT_AUTO, index: 0)
        bottom.bind(to: column, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
    }
    switch windows.count {
        case 3: joinIntoColumn(windows[1], windows[2])
        case 4: joinIntoColumn(windows[0], windows[1]); joinIntoColumn(windows[2], windows[3])
        default: break
    }
}
