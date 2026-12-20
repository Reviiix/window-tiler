import AppKit
import Common

// ---------- Frame animation patch: autolayout shapes ----------
// Keeps every visible screen in one of Leon's shapes, built straight from the tree just
// before each layout pass, so a change re-tiles (and slides) once:
//   1 window: full screen   2: side by side   3: one big on the left, two stacked on the right
//   4: one in each corner
// A new window goes to the screen the Dock is on, unless that's full or has no room for it beside its windows. Such a
// window, and one restored from the Dock, goes to the visible screen with the fewest windows that has room for it;
// when that's a tie with the screen it opened on, it stays there. A window dropped on a screen by the mouse (a tab torn
// off) stays where it was dropped.
// A fifth window arriving on a screen moves to the visible screen with the fewest windows, if one has fewer than 4;
// when every screen is full it floats instead.
// A window that has just arrived on a screen its windows can't all fit on (windows that won't go narrower than half a
// laptop screen, side by side) moves to the visible screen with the fewest windows that has room for it; with none,
// they overlap as before.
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
    moveNewWindowsThatDontFit()
    for workspace in Workspace.all where workspace.isVisible {
        let root = workspace.rootTilingContainer
        let windows = root.allInhabitedLeafWindowsRecursive
        let ids = Set(windows.map(\.windowId))
        // First sight of a screen (Window Tiler just started, or a workspace was renamed): build the shape in tree order.
        // A screen that's already in shape doesn't move.
        guard let previous = tiledWindowsByWorkspace[workspace.name] else {
            tiledWindowsByWorkspace[workspace.name] = ids
            noteArrivals(ids)
            if (2...maxWindowsPerScreen).contains(windows.count) { arrange(root, slotOrder(root)) }
            continue
        }
        if previous == ids { continue }
        tiledWindowsByWorkspace[workspace.name] = ids
        noteArrivals(ids.subtracting(previous))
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
    let tiled = tiledWindowsByWorkspace.values.reduce(into: Set<OpaqueWindowId>()) { $0.formUnion($1) }
    arrivals = arrivals.filter { tiled.contains($0.key) }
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
/// minimised on, even beside a window of its own app), if that screen has a free slot and room for it beside its
/// windows: that's where Leon is looking when he clicks the Dock. Otherwise it goes to the visible screen with the
/// fewest windows that has room for it, unless the screen it opened on has room for it too and no more windows than
/// that. (Left on a screen it doesn't fit, it was only moved on a pass
/// later, by moveNewWindowsThatDontFit, after lying over its neighbour.) Only tiled windows: a dialog stays by the window it belongs to. Room is judged from the sizes
/// windows have shown they need (WindowLeastSizes): a Unity editor (875 wide at least) sent into a half of the laptop
/// (736) lay over its neighbour, then squeezed it.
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
            func others(_ screen: Workspace) -> [Window] {
                screen.rootTilingContainer.allInhabitedLeafWindowsRecursive.filter { $0 != window }
            }
            func takes(_ screen: Workspace) -> Bool {
                others(screen).count < maxWindowsPerScreen && hasRoom(on: screen, for: window)
            }
            let countHere = others(workspace).count
            let fitsHere = takes(workspace)
            let target: Workspace
            if let dock, dock != workspace, takes(dock) {
                target = dock
            } else if dock == workspace, fitsHere {
                continue
            } else if let emptiest = screens.filter({ $0 != workspace && takes($0) }).min(by: { others($0).count < others($1).count }),
                      !fitsHere || others(emptiest).count < countHere
            {
                target = emptiest
            } else {
                if let dock, dock != workspace {
                    let slots = slotsWithNewcomer(dock.rootTilingContainer, window).map(\.windowId)
                    logAnimated("window=\(window.windowId) \(isNew ? "opened" : "restored") on \(workspace.name) (\(countHere) others); no room on the Dock's screen \(dock.name) in \(slots); stays")
                }
                continue
            }
            logAnimated("window=\(window.windowId) \(isNew ? "opened" : "restored") on \(workspace.name) (\(countHere) others); moving it to \(target.name) (\(others(target).count))\(target == dock ? ", the Dock's screen" : "")")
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

/// When each window arrived on the screen it's on (or was first seen there), and in what order.
@MainActor private var arrivals: [OpaqueWindowId: (at: CFAbsoluteTime, order: Int)] = [:]
@MainActor private var arrivalCount = 0
/// How long a window that arrived on a screen it doesn't fit on is still taken for a newcomer there: what it needs is
/// only known once it has refused its tile, a second or two after it arrives.
private let newcomerTime: CFTimeInterval = 30

@MainActor
private func noteArrivals(_ ids: Set<OpaqueWindowId>) {
    // Ones that came together share their number.
    let now = CFAbsoluteTimeGetCurrent()
    arrivalCount += 1
    for id in ids { arrivals[id] = (now, arrivalCount) }
}

/// Two windows that won't go narrower than 800 can't be side by side on a 1496 wide laptop screen, and were left
/// overlapping by half their width. The newest of a screen's windows moves to a screen that has room for it, the way a
/// fifth window does; so does one that needs more than the share a new window would get there (hasRoom). Only a newcomer, and only once: it's not taken for a newcomer on the screen it went to, so it
/// can't be passed back and forth, and windows that had been fitting on a screen aren't moved away from the user.
@MainActor
private func moveNewWindowsThatDontFit() {
    let now = CFAbsoluteTimeGetCurrent()
    let screens = Workspace.all.filter { $0.isVisible && tiledWindowsByWorkspace[$0.name] != nil }
    for workspace in screens {
        let windows = workspace.rootTilingContainer.allInhabitedLeafWindowsRecursive
        // Not a screen a window has just been sent to: it isn't in its shape yet (the window is in a column of its own
        // at the end), and judged like that it didn't fit when it would once arranged, and another window was moved
        // away. It's judged on the next pass.
        let tiled = tiledWindowsByWorkspace[workspace.name] ?? []
        guard windows.count > 1, windows.allSatisfy({ tiled.contains($0.windowId) }) else { continue }
        // The newest; of ones that came together (Window Tiler starting), the last in slot order.
        guard let window = windows.reversed()
            .filter({ arrivals[$0.windowId].map { now - $0.at < newcomerTime } ?? false })
            .max(by: { (arrivals[$0.windowId]?.order ?? 0) < (arrivals[$1.windowId]?.order ?? 0) })
        else { continue }
        // It's also judged as it was when it came: a window that turns out to need more than its share (a first window
        // of 1196 wide on the laptop, where all it was known to need was nothing) wouldn't have been sent here. The
        // screen as a whole still "fit", by squeezing its neighbours to 276, so it stayed and they were crushed.
        guard !doWindowsFit(on: workspace) || !hasRoom(on: workspace, for: window) else { continue }
        let target = screens
            .filter({ $0 != workspace })
            .map({ ($0, $0.rootTilingContainer.allInhabitedLeafWindowsRecursive) })
            .filter({ $0.1.count < maxWindowsPerScreen && hasRoom(on: $0.0, for: window) })
            .min(by: { $0.1.count < $1.1.count })?.0
        guard let target else { continue }
        logAnimated("window=\(window.windowId) doesn't fit on \(workspace.name) beside the others; moving it to \(target.name)")
        let wasFocused = window == globalFocus.windowOrNil
        window.bind(to: target.rootTilingContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
        tiledWindowsByWorkspace[target.name]?.remove(window.windowId) // a newcomer there, so the shape takes it in
        arrivals[window.windowId] = nil // but not one that may be moved on again
        returningSlots[window.windowId] = nil
        if wasFocused { _ = window.focusWindow() }
    }
}

/// Whether the windows on `workspace` can all be as small as they'd have to be to sit side by side (or one above the
/// other) without overlapping. A window that's a little too big for the screen on its own (Terminal, rounding its
/// height up to whole lines) only runs off its edge, and doesn't count.
@MainActor
private func doWindowsFit(on workspace: Workspace) -> Bool {
    let gaps = ResolvedGaps(gaps: config.gaps, monitor: workspace.workspaceMonitorInfo)
    let room = workspace.workspaceMonitorInfo.visibleRectPaddedByOuterGaps
    func gap(_ orientation: Orientation) -> CGFloat { CGFloat(gaps.inner.get(orientation)) }
    // Each child is taken to get an equal share, as the shapes give them.
    func fits(_ node: TreeNode, width: CGFloat, height: CGFloat) -> Bool {
        guard let container = node as? TilingContainer, container.layout == .tiles else { return true }
        let children = container.inhabitedChildren
        guard !children.isEmpty else { return true }
        let orientation = container.orientation
        let along = orientation == .h ? width : height
        if children.count > 1 && container.leastSize(orientation, rawGap: gap(orientation)) > along + 1 { return false }
        let share = (along - gap(orientation) * CGFloat(children.count - 1)) / CGFloat(children.count)
        return children.allSatisfy {
            fits($0, width: orientation == .h ? share : width, height: orientation == .v ? share : height)
        }
    }
    return fits(workspace.rootTilingContainer, width: room.width, height: room.height)
}

/// Whether `newcomer` would fit on `workspace` beside the windows there, in the slot the next pass would give it
/// (`slotsWithNewcomer`). The newcomer needs no more than its equal share, judged also by what its app's windows have
/// needed: given less, it would lie over its neighbour until what it needs had been found out. The others need no more
/// than they've shown they need, and at least what the layout leaves any window: a Fork that won't go narrower than 752
/// (16 more than half the laptop) still leaves room for a window beside it.
@MainActor
private func hasRoom(on workspace: Workspace, for newcomer: Window) -> Bool {
    let slots = slotsWithNewcomer(workspace.rootTilingContainer, newcomer)
    guard slots.count <= maxWindowsPerScreen else { return false }
    let gaps = ResolvedGaps(gaps: config.gaps, monitor: workspace.workspaceMonitorInfo)
    let room = workspace.workspaceMonitorInfo.visibleRectPaddedByOuterGaps
    let gapAcross = CGFloat(gaps.inner.horizontal), gapDown = CGFloat(gaps.inner.vertical)
    // The columns `arrange` builds.
    let columns: [[Window]] = switch slots.count {
        case 1: [slots]
        case 2: [[slots[0]], [slots[1]]]
        case 3: [[slots[0]], [slots[1], slots[2]]]
        default: [[slots[0], slots[1]], [slots[2], slots[3]]]
    }
    let newcomerColumn = columns.first { $0.contains(newcomer) } ?? []
    let shareAcross = (room.width - gapAcross * CGFloat(columns.count - 1)) / CGFloat(columns.count)
    let shareDown = (room.height - gapDown * CGFloat(newcomerColumn.count - 1)) / CGFloat(newcomerColumn.count)
    // What its app's windows have needed counts for it too: a Unity editor that has just opened hasn't shown its 875 yet.
    let app = (newcomer as? MacWindow).map { WindowLeastSizes.shared.appLeastSize(pid: $0.macApp.pid) } ?? .zero
    func own(_ window: Window, _ orientation: Orientation) -> CGFloat {
        max(window.leastSize(orientation, rawGap: 0), window == newcomer ? (orientation == .h ? app.width : app.height) : 0)
    }
    guard own(newcomer, .h) <= shareAcross + 1, own(newcomer, .v) <= shareDown + 1 else { return false }
    // A window already there that needs more than the whole screen one way is left as big as it is by the layout,
    // taking nothing from the others (fittedSizes), so it doesn't keep every other window off the screen.
    func least(_ window: Window, _ orientation: Orientation) -> CGFloat {
        let own = own(window, orientation)
        return window != newcomer && own > (orientation == .h ? room.width : room.height) ? leastSizeOfAnyWindow : max(own, leastSizeOfAnyWindow)
    }
    let width = columns.reduce(CGFloat(0)) { $0 + ($1.map { least($0, .h) }.max() ?? 0) } + gapAcross * CGFloat(columns.count - 1)
    return width <= room.width + 1 && columns.allSatisfy { column in
        column.reduce(CGFloat(0)) { $0 + least($1, .v) } + gapDown * CGFloat(column.count - 1) <= room.height + 1
    }
}

/// The windows of `root` in slot order with `newcomer` where the next pass would put it (applyAutolayoutShapes): back
/// in the slot it left, for one coming back to its screen; the fourth under whichever window has a column to itself; otherwise last.
@MainActor
private func slotsWithNewcomer(_ root: TilingContainer, _ newcomer: Window) -> [Window] {
    let ignored: Set<OpaqueWindowId> = [newcomer.windowId]
    var order = slotOrder(root, ignoring: ignored)
    if let returning = returningSlots[newcomer.windowId], newcomer.nodeWorkspace === root.nodeWorkspace { // its home
        order.insert(newcomer, at: min(returning.slot, order.count))
    } else if order.count == 3 {
        order.insert(newcomer, at: isFirstColumnStacked(root, ignoring: ignored) ? 3 : 1)
    } else {
        order.append(newcomer)
    }
    return order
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
