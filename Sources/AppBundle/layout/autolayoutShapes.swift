import AppKit
import Common

// ---------- Frame animation patch: autolayout shapes ----------
// Not part of upstream AeroSpace. Keeps every visible screen in one of Leon's shapes, built straight from the tree just
// before each layout pass, so a change re-tiles (and slides) once:
//   1 window: full screen   2: side by side   3: one big on the left, two stacked on the right
//   4: one in each corner   5-8: the corners split side by side in turn (bottom right, bottom left, top right, top left)
// A ninth window opened on a full screen moves to the visible screen with the fewest windows (if one has room).
// Only runs when the window set of a screen changes. A newly arrived window (opened, dropped from another monitor, or
// moved here) gets the slot that moves the others least: 2 -> right, 3 -> bottom right, 4 -> bottom left, then the
// corner splits above. When windows only go away, the layout AeroSpace collapses to is kept, except two windows left
// stacked are put side by side. Manual changes with the same windows are left alone.
// On for as long as ~/.config/aerospace/bin/autolayout exists (Leon's program for "Empty" labels and monitor changes).

let isAutolayoutInstalled = FileManager.default.fileExists(atPath: NSHomeDirectory() + "/.config/aerospace/bin/autolayout")

private let maxWindowsPerScreen = 8
/// Which corner the 5th, 6th, 7th and 8th windows split: indexes into [top left, bottom left, top right, bottom right].
private let cornerSplitOrder = [3, 1, 2, 0]

@MainActor private var tiledWindowsByWorkspace: [String: Set<OpaqueWindowId>] = [:]

@MainActor
func applyAutolayoutShapes() {
    guard isAutolayoutInstalled else { return }
    moveOverflowingNewWindows()
    for workspace in Workspace.all where workspace.isVisible {
        let root = workspace.rootTilingContainer
        let windows = root.allLeafWindowsRecursive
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

/// A window that just arrived on a screen already holding 8 moves to the visible screen with the fewest windows.
@MainActor
private func moveOverflowingNewWindows() {
    let screens = Workspace.all.filter { $0.isVisible && tiledWindowsByWorkspace[$0.name] != nil }
    for workspace in screens {
        let windows = workspace.rootTilingContainer.allLeafWindowsRecursive
        guard windows.count > maxWindowsPerScreen, let previous = tiledWindowsByWorkspace[workspace.name] else { continue }
        let newcomers = windows.filter { !previous.contains($0.windowId) }
        for window in newcomers.suffix(windows.count - maxWindowsPerScreen) {
            guard let target = screens
                .filter({ $0 != workspace })
                .map({ ($0, $0.rootTilingContainer.allLeafWindowsRecursive.count) })
                .filter({ $0.1 < maxWindowsPerScreen })
                .min(by: { $0.1 < $1.1 })?.0
            else { return }
            let wasFocused = window == globalFocus.windowOrNil
            window.bind(to: target.rootTilingContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
            if wasFocused { _ = window.focusWindow() }
        }
    }
}

/// The windows in slot order: [top left, bottom left, top right, bottom right, then the corner splits in order] when the
/// screen is in a corners shape, otherwise depth-first tree order (which is slot order for 1-3 windows).
/// `ignored` windows (ones that just arrived, which AeroSpace binds next to the focused window) are left out, so they
/// don't hide the shape the others are in.
@MainActor
private func slotOrder(_ root: TilingContainer, ignoring ignored: Set<OpaqueWindowId> = []) -> [Window] {
    func isKept(_ node: TreeNode) -> Bool { (node as? Window).map { !ignored.contains($0.windowId) } ?? true }
    let treeOrder = root.allLeafWindowsRecursive.filter(isKept)
    let rootChildren = root.children.filter(isKept)
    let columns = rootChildren.compactMap { $0 as? TilingContainer }
    guard root.orientation == .h, rootChildren.count == 2, columns.count == 2,
          columns.allSatisfy({ $0.orientation == .v && $0.children.filter(isKept).count == 2 })
    else { return treeOrder }
    let corners: [[Window]] = columns.flatMap { $0.children.filter(isKept) }.map { node in
        if let window = node as? Window { return [window] }
        return (node as? TilingContainer)?.children.compactMap { $0 as? Window }.filter(isKept) ?? []
    }
    guard corners.allSatisfy({ (1...2).contains($0.count) }), corners.joined().count == treeOrder.count else { return treeOrder }
    return corners.map { $0[0] } + cornerSplitOrder.compactMap { corners[$0].count == 2 ? corners[$0][1] : nil }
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
        case 4...maxWindowsPerScreen:
            var corners = windows.prefix(4).map { [$0] } // top left, bottom left, top right, bottom right
            for (index, window) in windows.dropFirst(4).enumerated() { corners[cornerSplitOrder[index]].append(window) }
            for windowsInColumn in [corners[0...1], corners[2...3]] {
                let column = TilingContainer(parent: root, adaptiveWeight: 1, .v, .tiles, index: INDEX_BIND_LAST)
                for corner in windowsInColumn {
                    if corner.count == 1 {
                        corner[0].bind(to: column, adaptiveWeight: 1, index: INDEX_BIND_LAST)
                    } else {
                        let row = TilingContainer(parent: column, adaptiveWeight: 1, .h, .tiles, index: INDEX_BIND_LAST)
                        for window in corner { window.bind(to: row, adaptiveWeight: 1, index: INDEX_BIND_LAST) }
                    }
                }
            }
        default:
            break
    }
}
