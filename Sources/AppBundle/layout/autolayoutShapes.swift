import AppKit
import Common

// ---------- Frame animation patch: autolayout shapes ----------
// Keeps every visible screen in one of Leon's shapes, built straight from the tree just
// before each layout pass, so a change re-tiles (and slides) once:
//   1 window: full screen   2: side by side   3: one big on the left, two stacked on the right
//   4: one in each corner
// A new window, and one restored from the Dock, goes to the screen the Dock is on, unless that already has four.
// Then it goes to the visible screen with the fewest windows; when that's a tie with the screen it opened on, it
// stays there. A window dropped on a screen by the mouse (a tab torn
// off) stays where it was dropped.
// A fifth window arriving on a screen moves to the visible screen with the fewest windows, if one has fewer than 4;
// when every screen is full it floats instead.
// A window that needs more than its share (a Unity editor won't go narrower than 875, more than half the laptop) takes
// what it needs and its neighbours get narrower (TilingContainer.fittedSizes); it isn't sent to another screen.
// Only runs when the window set of a screen changes. A newly arrived window (opened, dropped from another monitor, or
// moved here) gets the slot that moves the others least: 2 -> right, 3 -> bottom right, 4 -> bottom left.
// When windows only go away, the layout Window Tiler collapses to is kept, except two windows left
// stacked are put side by side. Manual changes with the same windows are left alone.
// Only shown windows count: a background macOS tab (with experimental-native-tabs) or a window on another macOS Space
// doesn't take a slot.
// Always on in this build. (It used to depend on a helper program, ~/.config/window-tiler/bin/autolayout, which also
// renamed workspaces to label empty screens and pulled windows back after a monitor was unplugged. The renaming
// fought Window Tiler and is gone; the menu bar numbers the screens itself, and gatherStrandedWindows() does the rest.)

let isAutolayoutOn = !isUnitTest

private let maxWindowsPerScreen = 4

@MainActor private var tiledWindowsByWorkspace: [String: Set<OpaqueWindowId>] = [:]

@MainActor
func applyAutolayoutShapes() {
    guard isAutolayoutOn else { return }
    // Brings the containers' life status up to date, so only windows that are shown count (with
    // experimental-native-tabs, a macOS tab group is one window: its background tabs are invisible).
    for workspace in Workspace.all { workspace.normalizeContainers() }
    gatherStrandedWindows()
    moveOpeningWindowsToEmptiestScreen()
    moveOverflowingNewWindows()
    for workspace in Workspace.all where workspace.isVisible {
        let root = workspace.rootTilingContainer
        let windows = root.allInhabitedLeafWindowsRecursive
        let ids = Set(windows.map(\.windowId))
        // First sight of a screen (Window Tiler just started, or a workspace was renamed): build the shape in tree order.
        // A screen that's already in shape doesn't move.
        guard let previous = tiledWindowsByWorkspace[workspace.name] else {
            tiledWindowsByWorkspace[workspace.name] = ids
            if (2...maxWindowsPerScreen).contains(windows.count) { arrange(root, slotOrder(root)) }
            continue
        }
        if previous == ids { continue }
        tiledWindowsByWorkspace[workspace.name] = ids
        if ids.isSubset(of: previous) {
            // Two left are always side by side and the same size, whatever the shape they're left over from: the
            // survivor of a column takes the column's width with it, so a divider that had been moved (by hand, or by
            // an app resizing itself with the mouse button down) left the two unequal for good.
            if windows.count == 2 { arrange(root, windows) }
            continue
        }
        guard (2...maxWindowsPerScreen).contains(windows.count) else { continue }
        let newcomers = windows.filter { !previous.contains($0.windowId) }
        let ignored = Set(newcomers.map(\.windowId))
        var order = slotOrder(root, ignoring: ignored)
        // Windows coming back (restored from the Dock, their app unhidden) go back to the slots they left.
        // The last to leave goes back first: each slot was counted without the windows that had left before it
        // (an app's two windows, hidden together, both left slot 0), so undoing them in reverse rebuilds the shape.
        let returning = newcomers.filter { returningSlots[$0.windowId] != nil }
            .sorted { (returningSlots[$0.windowId]?.leftAt ?? 0) > (returningSlots[$1.windowId]?.leftAt ?? 0) }
        if !returning.isEmpty {
            order += newcomers.filter { returningSlots[$0.windowId] == nil }
            for window in returning { order.insert(window, at: min(returningSlots[window.windowId]?.slot ?? 0, order.count)) }
        } else if newcomers.count == 1 && windows.count == 4 {
            // The fourth window goes under whichever window has a column to itself, so the two already stacked stay
            // where they are: [a | b/c] -> [a/new | b/c], and the mirrored [a/b | c] -> [a/b | c/new].
            order.insert(newcomers[0], at: isFirstColumnStacked(root, ignoring: ignored) ? 3 : 1)
        } else if newcomers.count == 2 && order.count == 2 {
            order = [order[0], newcomers[0], order[1], newcomers[1]] // [a | b] -> [a/new | b/new]: nobody changes side
        } else {
            order += newcomers
        }
        arrange(root, order)
    }
    returningSlots.removeAll()
    for workspace in Workspace.all { workspace.normalizeContainers() }
}

/// Where the windows that have left the tiles for a while were (minimised, or their app hidden): the screen, and the
/// slot in `slotOrder`, and a count that says in what order they left. `returningSlots` holds the slots of the ones
/// that came back since the last pass.
@MainActor private var savedSlots: [OpaqueWindowId: (workspace: String, slot: Int, leftAt: Int)] = [:]
@MainActor private var returningSlots: [OpaqueWindowId: (slot: Int, leftAt: Int)] = [:]
@MainActor private var leavingCount = 0

@MainActor
func autolayoutRememberSlot(of window: Window, on workspace: Workspace) {
    guard isAutolayoutOn, let slot = slotOrder(workspace.rootTilingContainer).firstIndex(of: window) else { return }
    leavingCount += 1
    savedSlots[window.windowId] = (workspace.name, slot, leavingCount)
}

/// The screen a window that left the tiles should come back to, if it's still showing.
@MainActor
func autolayoutHome(of window: Window) -> Workspace? {
    guard let saved = savedSlots[window.windowId] else { return nil }
    return Workspace.all.first { $0.name == saved.workspace && $0.isVisible }
}

/// A window that closes while it's away isn't coming back.
@MainActor
func autolayoutWindowClosed(_ windowId: OpaqueWindowId) {
    savedSlots[windowId] = nil
    returningSlots[windowId] = nil
    newWindowsTakenForTabs = newWindowsTakenForTabs.filter { $0.key != windowId && $0.value.window != windowId }
}

/// New windows that took another window's tile as soon as they opened, taken for the tab that came to the front of its
/// group, by the window whose tile they took.
@MainActor private var newWindowsTakenForTabs: [OpaqueWindowId: (window: OpaqueWindowId, at: CFAbsoluteTime)] = [:]

/// `windowId`, taken for a tab that went to the back, is still listed: it wasn't a tab (MacApp.applyWindowStatuses). A
/// JetBrains IDE opens a second project's window exactly on top of the first, so the new window was taken for a tab
/// and kept the first one's tile and screen. It's a new window after all, and goes where new windows go.
@MainActor
func autolayoutNotATab(_ windowId: OpaqueWindowId) {
    // Found out a second after the hand-over; a later one is a real tab torn out of its group, or slow going to the back.
    guard let (new, at) = newWindowsTakenForTabs.removeValue(forKey: windowId), CFAbsoluteTimeGetCurrent() - at < 3 else { return }
    logAnimated("window=\(new) took the tile of window=\(windowId), which wasn't a tab: it's a new window")
    openingWindows[new] = true
}

@MainActor
func autolayoutWindowReturned(_ window: Window, to workspace: Workspace) {
    guard let saved = savedSlots.removeValue(forKey: window.windowId), saved.workspace == workspace.name else { return }
    returningSlots[window.windowId] = (saved.slot, saved.leftAt)
}

/// The screen is built into its shape again on the next pass, in tree order (after `flatten-workspace-tree`, which is
/// how the layout is reset by hand).
@MainActor
func autolayoutForgetShape(of workspace: Workspace) {
    // And what this screen's windows (and their apps) were taken to need: found out again if it's still so.
    for case let window as MacWindow in workspace.rootTilingContainer.allLeafWindowsRecursive {
        if let id = window.macApp.nativeWindowId(of: window.windowId) { WindowLeastSizes.shared.forgetWithApp(pid: window.macApp.pid, id: id) }
    }
    tiledWindowsByWorkspace[workspace.name] = nil
}

/// Workspaces aren't switched in this setup, so a window on a workspace no screen is showing can't be reached (its
/// monitor was unplugged or switched off). Such windows come to the focused screen; from there the usual rules apply
/// (a full screen passes them on, then they float). Only once the monitors have been as they are for a while: when the
/// Mac wakes, the monitors come back one at a time, and their windows should be left for them.
@MainActor private var strandedSince: CFAbsoluteTime? = nil
@MainActor private var gatherTask: Task<(), any Error>? = nil
private let strandedGracePeriod: CFTimeInterval = 8
@MainActor
private func gatherStrandedWindows() {
    let stranded = Workspace.all.filter { !$0.isVisible }
        .flatMap { $0.rootTilingContainer.allLeafWindowsRecursive + $0.floatingWindows }
    guard !stranded.isEmpty, NSWorkspace.shared.frontmostApplication?.bundleIdentifier != lockScreenAppBundleId else {
        strandedSince = nil
        return
    }
    let now = CFAbsoluteTimeGetCurrent()
    guard let since = strandedSince, now - since >= strandedGracePeriod else {
        if strandedSince == nil { strandedSince = now }
        if gatherTask == nil {
            gatherTask = Task.startUnstructured { @MainActor in
                try? await Task.sleep(for: .milliseconds(Int(strandedGracePeriod * 1000) + 200))
                gatherTask = nil
                scheduleCancellableCompleteRefreshSession(.ax("gatherStrandedWindows"))
            }
        }
        return
    }
    strandedSince = nil
    let target = globalFocus.workspace.isVisible ? globalFocus.workspace : mainMonitorInfo.visibleWorkspace
    for window in stranded {
        if window.isFloating {
            window.bindAsFloatingWindow(to: target)
        } else {
            window.bind(to: target.rootTilingContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
        }
    }
}

/// A macOS tab that came to the front took the tile of `old` (MacApp.applyWindowStatuses): the screen's window set
/// hasn't really changed, so nothing moves.
@MainActor
func autolayoutWindowReplaced(_ old: OpaqueWindowId, by new: OpaqueWindowId) {
    newWindowsTakenForTabs = newWindowsTakenForTabs.filter { CFAbsoluteTimeGetCurrent() - $0.value.at < 3 }
    if openingWindows[new] == true { newWindowsTakenForTabs[old] = (new, CFAbsoluteTimeGetCurrent()) }
    openingWindows[new] = nil // a tab keeps its group's tile rather than going to another screen
    var wasStillCounted = false
    for (name, ids) in tiledWindowsByWorkspace where ids.contains(old) {
        tiledWindowsByWorkspace[name] = ids.subtracting([old]).union([new])
        wasStillCounted = true
    }
    // The old tab can go to the back a moment before its successor is known for one (a tab opened in a group on a
    // screen that doesn't have focus), and its screen is laid out without either in between. The successor then
    // arrives as a newcomer: it goes to the slot the old tab left, not to the end of the shape.
    // (If it was itself tiled on that screen in between, it's uncounted there, so the next pass takes it for the
    // returning newcomer it is and rebuilds the shape with it at the slot, rather than leaving three columns.)
    if let saved = savedSlots.removeValue(forKey: old), !wasStillCounted {
        returningSlots[new] = (saved.slot, saved.leftAt)
        tiledWindowsByWorkspace[saved.workspace]?.remove(new)
    }
}

/// Windows that have just opened, and whether each is new (rather than restored from the Dock), until the next pass has
/// placed them.
@MainActor private var openingWindows: [OpaqueWindowId: Bool] = [:]

@MainActor
func autolayoutWindowOpened(_ window: Window, isNew: Bool) {
    guard isAutolayoutOn else { return }
    openingWindows[window.windowId] = isNew
}

/// A new window, or one restored from the Dock, goes to the screen the Dock is on (whichever screen it opened or was
/// minimised on, even beside a window of its own app), unless that screen already has four: that's where Leon is
/// looking when he clicks the Dock. One that needs more than its share there gets it, and its neighbours get narrower.
/// With the Dock's screen full, it goes to the visible screen with the fewest windows, unless the screen it opened on
/// has no more than that. Only tiled windows: a dialog stays by the window it belongs to.
@MainActor
private func moveOpeningWindowsToEmptiestScreen() {
    defer { openingWindows = [:] }
    guard !openingWindows.isEmpty else { return }
    let screens = Workspace.all.filter { $0.isVisible && tiledWindowsByWorkspace[$0.name] != nil }
    let dock = dockScreen(among: screens)
    for workspace in screens {
        let windows = workspace.rootTilingContainer.allInhabitedLeafWindowsRecursive
        for window in windows {
            guard let isNew = openingWindows[window.windowId] else { continue }
            func others(_ screen: Workspace) -> Int {
                screen.rootTilingContainer.allInhabitedLeafWindowsRecursive.count { $0 != window }
            }
            let countHere = others(workspace)
            let target: Workspace
            if let dock, others(dock) < maxWindowsPerScreen {
                if dock == workspace { continue }
                target = dock
            } else if let emptiest = screens.filter({ $0 != workspace && others($0) < maxWindowsPerScreen }).min(by: { others($0) < others($1) }),
                      others(emptiest) < countHere
            {
                target = emptiest
            } else {
                if let dock, dock != workspace {
                    logAnimated("window=\(window.windowId) \(isNew ? "opened" : "restored") on \(workspace.name) (\(countHere) others); the Dock's screen \(dock.name) is full; stays")
                }
                continue
            }
            logAnimated("window=\(window.windowId) \(isNew ? "opened" : "restored") on \(workspace.name) (\(countHere) others); moving it to \(target.name) (\(others(target)))\(target == dock ? ", the Dock's screen" : "")")
            let wasFocused = window == globalFocus.windowOrNil
            window.bind(to: target.rootTilingContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
            tiledWindowsByWorkspace[target.name]?.remove(window.windowId) // a newcomer there, so the shape takes it in
            returningSlots[window.windowId] = nil // its slot was on the screen it left
            if wasFocused { _ = window.focusWindow() }
        }
    }
}

/// The visible screen the Dock is on: the one whose usable room stops short of its bottom, left or right edge (the menu
/// bar only takes the top; a hidden Dock still keeps a few points). With none (the Dock out of sight for a macOS full
/// screen Space), the main screen, where the Dock is unless "Displays have separate Spaces" lets it move.
@MainActor
private func dockScreen(among screens: [Workspace]) -> Workspace? {
    screens.first { screen in
        let info = screen.workspaceMonitorInfo
        return info.visibleRect.maxY < info.rect.maxY - 0.5 || info.visibleRect.minX > info.rect.minX + 0.5 ||
            info.visibleRect.maxX < info.rect.maxX - 0.5
    } ?? screens.first { $0.workspaceMonitorInfo.isMain }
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
                // It's a newcomer there, even if that's the screen it just left (which hasn't been laid out since):
                // the shape is rebuilt around it rather than left with a third column.
                tiledWindowsByWorkspace[target.name]?.remove(window.windowId)
                returningSlots[window.windowId] = nil // its slot was on the screen it couldn't go back to
            } else {
                _ = window.bindAsFloatingWindow(to: workspace)
            }
            if wasFocused { _ = window.focusWindow() }
        }
    }
}

/// Whether the first column of a screen of three is the one with two windows in it ([a/b | c] rather than [a | b/c]).
@MainActor
private func isFirstColumnStacked(_ root: TilingContainer, ignoring ignored: Set<OpaqueWindowId>) -> Bool {
    func isKept(_ node: TreeNode) -> Bool { (node as? Window).map { !ignored.contains($0.windowId) } ?? true }
    let firstColumn = root.inhabitedChildren.first(where: isKept) as? TilingContainer
    return (firstColumn?.inhabitedChildren.filter(isKept).count ?? 0) == 2
}

/// The windows in slot order: [top left, bottom left, top right, bottom right] when the screen is in the corners shape,
/// otherwise depth-first tree order (which is slot order for 1-3 windows).
/// `ignored` windows (ones that just arrived, which Window Tiler binds next to the focused window) are left out, so they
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
    logAnimated("arrange \(root.nodeWorkspace?.name ?? "?"): \(windows.map(\.windowId))")
    // Binding marks a window as the most recently used, so the order they were really used in is put back afterwards
    // (it decides where focus goes when a window closes).
    let mostRecentFirst = root.windowsMostRecentFirst
    defer { for window in mostRecentFirst.reversed() where window.parent != nil { window.markAsMostRecentChild() } }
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

private extension TreeNode {
    @MainActor var windowsMostRecentFirst: [Window] {
        (self as? Window).map { [$0] } ?? _mruChildren.flatMap(\.windowsMostRecentFirst)
    }
}
