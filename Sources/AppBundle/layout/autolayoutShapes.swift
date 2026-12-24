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
// when every screen is full it floats instead, until there's a slot for it. One that needs more than an even share
// doesn't float: it fills the screen, as below.
// A window that won't go as narrow as an even share (a Unity editor won't go below 875, more than half the laptop)
// doesn't share a screen with other apps' windows: arriving beside them it fills the screen and they're minimised
// (isTooWideToShare). It isn't sent to another screen. One too tall to be stacked gets a column to itself
// (arrangeToFit). An app's own windows do share, whatever they need: the wide one takes it and the others get narrower
// (TilingContainer.fittedSizes), two too wide to be side by side share a column, and two on their own are stacked.
// With no way to fit them all, the one that arrived last fills the screen and the others are minimised
// (fillWhenNothingFits.swift). Unity editors aren't stacked: if two can't be side by side, only the one that arrived
// last is shown.
// A window that won't go as small as an even share while another one arrives gets a red outline and is minimised, and
// the one that arrived gets its room (windowsToGiveWay).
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
    let wereFloating = tileFloatedWindowsWithRoom()
    moveOverflowingNewWindows()
    for workspace in Workspace.all where workspace.isVisible {
        let root = workspace.rootTilingContainer
        let windows = root.allInhabitedLeafWindowsRecursive
        let ids = Set(windows.map(\.windowId))
        // First sight of a screen (Window Tiler just started, or a workspace was renamed): build the shape in tree order.
        // A screen that's already in shape doesn't move.
        guard let previous = tiledWindowsByWorkspace[workspace.name] else {
            tiledWindowsByWorkspace[workspace.name] = ids
            if (2...maxWindowsPerScreen).contains(windows.count) {
                arrange(root, slotOrder(root))
                // One too big to share the screen doesn't here either: the window in use counts as the one that
                // arrived, so it stays and what doesn't fit beside it goes.
                if let inUse = windows.first(where: { $0 == globalFocus.windowOrNil }) ?? root.mostRecentWindowRecursive {
                    latestArrivals[workspace.name] = (inUse.windowId, CFAbsoluteTimeGetCurrent())
                }
            }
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
        let newcomers = windows.filter { !previous.contains($0.windowId) }
        let ignored = Set(newcomers.map(\.windowId))
        // Windows coming back (restored from the Dock, their app unhidden) go back to the slots they left. Worked out
        // for one on its own too, as those still away are then counted with it.
        let returning = newcomers.filter { returningSlots[$0.windowId] != nil }
        let orderWithReturned = returning.isEmpty ? nil : putBack(
            returning, among: slotOrder(root, ignoring: ignored) + newcomers.filter { returningSlots[$0.windowId] == nil },
            on: workspace,
        )
        guard (2...maxWindowsPerScreen).contains(windows.count) else { continue }
        // (One that was floating for want of a slot hasn't just arrived: nothing gives way to it.)
        let arrivals = newcomers.filter { !wereFloating.contains($0.windowId) }
        if let arrival = arrivals.first(where: { $0 == globalFocus.windowOrNil }) ?? arrivals.last, !wasJustMinimisedToMakeRoom(arrival) {
            latestArrivals[workspace.name] = (arrival.windowId, CFAbsoluteTimeGetCurrent())
        }
        var order = slotOrder(root, ignoring: ignored)
        if let orderWithReturned {
            order = orderWithReturned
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
    for workspace in Workspace.all where workspace.isVisible { arrangeToFit(workspace) }
    for workspace in Workspace.all { workspace.normalizeContainers() }
}

/// The window that arrived last on each screen, and when. If they can't all be fitted in there, it's the one that stays.
@MainActor private var latestArrivals: [String: (window: OpaqueWindowId, at: CFAbsoluteTime)] = [:]
/// How long a window counts as having just arrived. A new editor's limit is only found out once it has refused its
/// tile, and it can be too busy starting up to be asked for a while.
private let arrivalTime: CFTimeInterval = 30

/// Screens whose two windows are stacked because they don't fit side by side.
@MainActor private var stackedToFit: Set<String> = []

/// Two windows 875 wide at least don't fit side by side on the laptop (1480). One in each column, they lay over each
/// other or poked off the screen, though stacked in one column they both fit. Looked at on every pass, as a window's
/// limit is only found out once it has refused its tile. Heights count too: WhatsApp (600 high at least) stacked with
/// Claude (400) lay over it by 150. With no arrangement that fits (three wide windows), or with two Unity editors, which are no use at half height, the window that has just arrived is left alone there. So is one that's
/// too wide for an even share. If none has just arrived, two are stacked and three left as they are.
@MainActor
private func arrangeToFit(_ workspace: Workspace) {
    let root = workspace.rootTilingContainer
    let windows = slotOrder(root)
    guard root.layout == .tiles, (2...maxWindowsPerScreen).contains(windows.count), !isLeftMouseButtonDown else { return }
    var room = roomForColumns(on: workspace)
    var arrival: MacWindow? = nil
    if let (id, at) = latestArrivals[workspace.name], CFAbsoluteTimeGetCurrent() - at < arrivalTime {
        arrival = windows.first { $0.windowId == id } as? MacWindow
    }
    // Later, a tall window above or below a small one can be what was wanted (it was dragged there).
    if arrival != nil { room.leastHeight = usualLeastHeight }
    if let arrival, isEditorWithNoRoomBeside(arrival, in: windows, room: room) || isTooWideToShare(arrival, with: windows, room: room) {
        leaveAlone(arrival, on: workspace)
        return
    }
    let sizes = windows.map(\.leastSize)
    var tooBig = arrival.map { windowsToGiveWay(to: $0, among: windows, room: room) } ?? []
    // With no room for them all, somebody has to go. One that's only remembered to be too big (a tall window in a
    // column of its own isn't at its limit, so it never gets to show it) goes rather than everything but the arrival.
    if let arrival, tooBig.isEmpty, !canShareScreen(sizes: sizes, room: room) {
        tooBig = windowsToGiveWay(to: arrival, among: windows, room: room, trustingRemembered: true)
    }
    if giveWay(tooBig, on: workspace) {
        if isWaitingForWindowsToGiveWay(workspace) { return }
        let staying = windows.filter { window in !tooBig.contains { $0 == window } }
        arrange(root, staying)
        tiledWindowsByWorkspace[workspace.name] = Set(staying.map(\.windowId))
        arrangeToFit(workspace) // two tall ones may still have to change places
        return
    }
    if windows.count == 2 {
        let fits = doColumnsFit([[0], [1]], sizes: sizes, room: room)
        if !fits, let arrival, !doColumnsFit([[0, 1]], sizes: sizes, room: room) {
            leaveAlone(arrival, on: workspace)
        } else if !fits, root.orientation == .h {
            logAnimated("\(windows.map(\.windowId)) don't fit side by side on \(workspace.name) (\(sizes) in \(room)): stacked")
            arrange(root, windows)
            root.changeOrientation(.v)
            stackedToFit.insert(workspace.name)
        } else if fits, stackedToFit.remove(workspace.name) != nil, root.orientation == .v {
            arrange(root, windows)
        }
        return
    }
    stackedToFit.remove(workspace.name)
    // Only the shapes built here: two columns, of one or two windows.
    let columns = root.inhabitedChildren.map { ($0 as? Window).map { [$0] } ?? $0.allInhabitedLeafWindowsRecursive }
    guard root.orientation == .h, columns.count == 2, columns.allSatisfy({ $0.count <= 2 }),
          root.inhabitedChildren.allSatisfy({ ($0 as? TilingContainer).map { $0.orientation == .v && $0.layout == .tiles } ?? true })
    else { return }
    let slots = columns.map { $0.compactMap { windows.firstIndex(of: $0) } }
    // The window used last stays where it is if it can: it may just have been dropped there.
    let inUse = root.mostRecentWindowRecursive.flatMap { windows.firstIndex(of: $0) }
    guard !doColumnsFit(slots, sizes: sizes, room: room) else { return }
    guard let fitting = columnsThatFit(slots, sizes: sizes, room: room, keeping: inUse) else {
        if let arrival { leaveAlone(arrival, on: workspace) }
        return
    }
    logAnimated("\(windows.map(\.windowId)) don't fit in their columns on \(workspace.name) (\(sizes) in \(room)): \(fitting)")
    // (`arrange` puts the window that has a column to itself on the left.)
    arrange(root, fitting.sorted { $0.count < $1.count }.flatMap { $0 }.map { windows[$0] })
}

/// The windows that are in the way of `arrival`: they won't go as small as an even share of the screen. Leon's rule: a
/// Unity editor (875 of the laptop's 1480) kept that much when Claude opened, and Claude got what was left.
/// Not those of its own app (an editor's own panel or a second document would send its main window away), and not if
/// `arrival` is too wide itself: then it's left alone, as above.
@MainActor
private func windowsToGiveWay(
    to arrival: MacWindow, among windows: [Window], room: ColumnRoom, trustingRemembered: Bool = false,
) -> [MacWindow] {
    guard let index = windows.firstIndex(of: arrival) else { return [] }
    let sizes = windows.map { $0 == arrival || trustingRemembered ? $0.leastSize : sizeToGoBy(of: $0) }
    let canGo = windows.map { ($0 as? MacWindow).map { $0.macApp !== arrival.macApp && !$0.isNativeFullscreenInTile } ?? false }
    return tooBigForAnEvenShare(sizes: sizes, arrival: index, canGo: canGo, room: room).compactMap { windows[$0] as? MacWindow }
}

/// Whether `arrival` won't go as narrow as an even share of the screen, with another app's window there. Leon's rule: a
/// Unity editor restored beside two Claudes took 875 of the laptop's 1480 and squeezed them into what was left. It
/// fills the screen instead. Beside only its own app's windows (its own panels, a second document) it shares.
@MainActor
private func isTooWideToShare(_ arrival: MacWindow, with windows: [Window], room: ColumnRoom) -> Bool {
    windows.contains { ($0 as? MacWindow).map { $0.macApp !== arrival.macApp } ?? false } &&
        isTooWideForAnEvenShare(sizeToGoBy(of: arrival).width, room: room)
}

/// The least size a window is sent away for, or sends others away for. One only known from the last time its app ran is
/// asked first (MacApp.recheckLeastSize): it would be done for nothing if it had changed, and never be found out. A
/// Unity editor's isn't in doubt. (An editor's undocked panel, which can be small, has shown no limit.)
@MainActor
private func sizeToGoBy(of window: Window) -> CGSize {
    let proven = window.provenLeastSize
    guard proven.width == 0, let window = window as? MacWindow, window.macApp.rawAppBundleId == unityEditorBundleId,
          window.leastSize.width > 0 || !MacWindow.allWindows.contains(where: { $0 != window && $0.macApp === window.macApp })
    else { return proven }
    return CGSize(width: unityEditorLeastWidth, height: proven.height)
}

/// Every share is half as wide as the screen. A few points over is let go, as in doColumnsFit (Fork and Brave need 752
/// of 736).
func isTooWideForAnEvenShare(_ width: CGFloat, room: ColumnRoom) -> Bool { width > room.width / 2 + 24 }

/// Which windows (by index in `sizes`, their least sizes) have to go for the rest to have even shares, with the one at
/// `arrival` staying. Two windows have the screen's whole height, three have one share that does, and four none.
func tooBigForAnEvenShare(sizes: [CGSize], arrival: Int, canGo: [Bool], room: ColumnRoom) -> [Int] {
    let height = (room.height - room.gap) / 2 + 24
    guard !isTooWideForAnEvenShare(sizes[arrival].width, room: room) else { return [] }
    var going = sizes.indices.filter { $0 != arrival && canGo[$0] && isTooWideForAnEvenShare(sizes[$0].width, room: room) }
    while true {
        let staying = sizes.indices.filter { !going.contains($0) }
        let tall = staying.filter { sizes[$0].height > height && sizes[$0].height <= room.height }
        let sharesForTall = staying.count < 3 ? 2 : staying.count == 3 ? 1 : 0
        guard tall.count > sharesForTall, let next = tall.last(where: { $0 != arrival && canGo[$0] }) else { return going.sorted() }
        going.append(next)
    }
}

/// What a Unity editor is taken to need until it has shown it: the same in every version seen. Waiting to find out,
/// a new editor lay over the other for a second.
private let unityEditorLeastWidth: CGFloat = 875

/// Whether `window` is a Unity editor's, and it can't be side by side with another editor that's among `windows`. An
/// editor's own windows (one undocked from it) count as one.
@MainActor
private func isEditorWithNoRoomBeside(_ window: MacWindow, in windows: [Window], room: ColumnRoom) -> Bool {
    guard window.macApp.rawAppBundleId == unityEditorBundleId else { return false }
    var widths: [pid_t: CGFloat] = [:]
    for case let other as MacWindow in windows where other.macApp.rawAppBundleId == unityEditorBundleId {
        let width = other.leastSize.width > 0 ? other.leastSize.width : unityEditorLeastWidth
        widths[other.macApp.pid] = max(widths[other.macApp.pid] ?? 0, width)
    }
    guard let own = widths.removeValue(forKey: window.macApp.pid), let narrowest = widths.values.min() else { return false }
    return !doColumnsFit([[0], [1]], sizes: [CGSize(width: own, height: 0), CGSize(width: narrowest, height: 0)], room: room)
}

@MainActor
private func leaveAlone(_ window: MacWindow, on workspace: Workspace) {
    latestArrivals[workspace.name] = nil
    fillScreenAsNothingFits(with: window, in: workspace)
    arrange(workspace.rootTilingContainer, [window])
    tiledWindowsByWorkspace[workspace.name] = [window.windowId]
}

/// What a screen has for windows: the width for two columns side by side, and the height of one.
struct ColumnRoom: Equatable {
    var width: CGFloat
    var height: CGFloat
    /// Between two windows stacked in a column.
    var gap: CGFloat
    /// What a window that hasn't shown a limit is taken to need.
    var leastHeight: CGFloat = leastSizeOfAnyWindow
}

/// About the least height of an ordinary window (a Unity editor's is 328, Brave's 375, Claude's 400). Stacked with
/// WhatsApp, a window gets 248: taken to be enough until it had refused, each neighbour was tried in turn, lying over
/// the others for five seconds.
private let usualLeastHeight: CGFloat = 330

@MainActor
private func roomForColumns(on workspace: Workspace) -> ColumnRoom {
    let monitor = workspace.workspaceMonitorInfo
    let screen = monitor.visibleRectPaddedByOuterGaps
    let gaps = ResolvedGaps(gaps: config.gaps, monitor: monitor).inner
    return ColumnRoom(width: screen.width - CGFloat(gaps.get(.h)), height: screen.height, gap: CGFloat(gaps.get(.v)))
}

/// Whether windows of these least sizes can share a screen, in one of the shapes built here.
func canShareScreen(sizes: [CGSize], room: ColumnRoom) -> Bool {
    let columns: [[Int]]
    switch sizes.count {
        case ...1: return true
        case 2: return doColumnsFit([[0], [1]], sizes: sizes, room: room) || doColumnsFit([[0, 1]], sizes: sizes, room: room)
        case 3: columns = [[0], [1, 2]]
        case 4: columns = [[0, 1], [2, 3]]
        default: return false
    }
    return doColumnsFit(columns, sizes: sizes, room: room) || columnsThatFit(columns, sizes: sizes, room: room, keeping: nil) != nil
}

/// Whether columns of windows (by index in `sizes`, their least sizes) fit beside each other, and the windows of each
/// on top of each other. A few points over is let go: they overlap by less than anyone would notice, which is better
/// than another shape. A least height that's more than the whole screen isn't counted, as nothing would make it fit
/// (and a Terminal window that had been on a taller screen can have one that isn't so): see fittedSizes.
func doColumnsFit(_ columns: [[Int]], sizes: [CGSize], room: ColumnRoom) -> Bool {
    let width = columns.reduce(CGFloat(0)) { $0 + max(leastSizeOfAnyWindow, $1.map { sizes[$0].width }.max() ?? 0) }
    guard columns.count < 2 || width <= room.width + 24 else { return false }
    return columns.allSatisfy { column in
        let heights = column.map { sizes[$0].height > 0 && sizes[$0].height <= room.height ? sizes[$0].height : room.leastHeight }
        return heights.reduce(0, +) + room.gap * CGFloat(column.count - 1) <= room.height + 24
    }
}

/// `columns` (two) with one window of each swapped, so they fit beside each other. Nil if they do already, or if no
/// swap makes them. A swap that leaves the window `keeping` where it is comes first.
func columnsThatFit(_ columns: [[Int]], sizes: [CGSize], room: ColumnRoom, keeping: Int?) -> [[Int]]? {
    guard columns.count == 2, !doColumnsFit(columns, sizes: sizes, room: room) else { return nil }
    var fitting: [[Int]]? = nil
    for a in columns[0] {
        for b in columns[1] {
            let swapped = columns.map { $0.map { $0 == a ? b : $0 == b ? a : $0 } }
            guard doColumnsFit(swapped, sizes: sizes, room: room) else { continue }
            if a != keeping && b != keeping { return swapped }
            fitting = fitting ?? swapped
        }
    }
    return fitting
}

/// Where the windows that have left the tiles for a while were (minimised, or their app hidden): the screen, and the
/// slot in `slotOrder`, and a count that says in what order they left. `returningSlots` holds the slots of the ones
/// that came back since the last pass.
@MainActor private var savedSlots: [OpaqueWindowId: (workspace: String, slot: Int, leftAt: Int)] = [:]
@MainActor private var returningSlots: [OpaqueWindowId: (slot: Int, leftAt: Int)] = [:]
@MainActor private var leavingCount = 0

/// `returning` put back among the windows `present` on their screen, in the order they were in before any left. The
/// ones still away keep their places in that order: their slots are counted again with the returned ones there.
@MainActor
private func putBack(_ returning: [Window], among present: [Window], on workspace: Workspace) -> [Window] {
    var left: [OpaqueWindowId: LeftSlot] = [:]
    for (id, saved) in savedSlots where saved.workspace == workspace.name { left[id] = LeftSlot(slot: saved.slot, leftAt: saved.leftAt) }
    for window in returning {
        if let saved = returningSlots[window.windowId] { left[window.windowId] = LeftSlot(slot: saved.slot, leftAt: saved.leftAt) }
    }
    let result = orderAfterReturn(present: present.map(\.windowId), left: left, returning: Set(returning.map(\.windowId)))
    for (id, slot) in result.stillAway { savedSlots[id]?.slot = slot }
    let windows = Dictionary((present + returning).map { ($0.windowId, $0) }, uniquingKeysWith: { first, _ in first })
    return result.order.compactMap { windows[$0] }
}

/// The slot a window left, counted without the windows that had left before it, and a count that says when it left.
struct LeftSlot: Equatable {
    var slot: Int
    var leftAt: Int
}

/// The order of the windows on a screen once `returning` have come back, and new slots for the ones still away.
/// Each slot in `left` was counted without the windows that had left earlier (an app's two windows, hidden together,
/// both left slot 0), so the full order is rebuilt by undoing every departure, the last first. Undoing only those of
/// the windows that were back put them in each other's places, unless they came back in just that order.
func orderAfterReturn<Id: Hashable>(present: [Id], left: [Id: LeftSlot], returning: Set<Id>) -> (order: [Id], stillAway: [Id: Int]) {
    let away = left.filter { !present.contains($0.key) }.sorted { $0.value.leftAt < $1.value.leftAt }
    var order = present
    for (id, saved) in away.reversed() { order.insert(id, at: min(saved.slot, order.count)) }
    var stillAway: [Id: Int] = [:]
    for (id, _) in away where !returning.contains(id) {
        guard let slot = order.firstIndex(of: id) else { continue }
        stillAway[id] = slot
        order.remove(at: slot)
    }
    return (order, stillAway)
}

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
    // And what this screen's windows were taken to need: found out again if it's still so.
    for case let window as MacWindow in workspace.rootTilingContainer.allLeafWindowsRecursive {
        if let id = window.macApp.nativeWindowId(of: window.windowId) { WindowLeastSizes.shared.forget(pid: window.macApp.pid, id: id, andForApp: true) }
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
/// looking when he clicks the Dock. One that needs more than its share there fills it (isTooWideToShare).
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
            let countHere = tiledWindows(on: workspace, besides: window)
            guard let target = screenForOpeningWindow(window, on: workspace) else {
                if let dock, dock != workspace {
                    logAnimated("window=\(window.windowId) \(isNew ? "opened" : "restored") on \(workspace.name) (\(countHere) others); the Dock's screen \(dock.name) is full; stays")
                }
                continue
            }
            logAnimated("window=\(window.windowId) \(isNew ? "opened" : "restored") on \(workspace.name) (\(countHere) others); moving it to \(target.name) (\(tiledWindows(on: target, besides: window)))\(target == dock ? ", the Dock's screen" : "")")
            let wasFocused = window == globalFocus.windowOrNil
            window.bind(to: target.rootTilingContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
            tiledWindowsByWorkspace[target.name]?.remove(window.windowId) // a newcomer there, so the shape takes it in
            returningSlots[window.windowId] = nil // its slot was on the screen it left
            if wasFocused { _ = window.focusWindow() }
        }
    }
}

@MainActor
private func tiledWindows(on screen: Workspace, besides window: Window) -> Int {
    screen.rootTilingContainer.allInhabitedLeafWindowsRecursive.count { $0 != window }
}

/// The screen a window that opens (or is restored) on `workspace` goes to, by the rule above. Nil if it stays.
@MainActor
func screenForOpeningWindow(_ window: Window, on workspace: Workspace) -> Workspace? {
    let screens = Workspace.all.filter { $0.isVisible && tiledWindowsByWorkspace[$0.name] != nil }
    func others(_ screen: Workspace) -> Int { tiledWindows(on: screen, besides: window) }
    if let dock = dockScreen(among: screens), others(dock) < maxWindowsPerScreen { return dock == workspace ? nil : dock }
    let emptiest = screens.filter { $0 != workspace && others($0) < maxWindowsPerScreen }.min { others($0) < others($1) }
    return emptiest.flatMap { others($0) < others(workspace) ? $0 : nil }
}

/// The visible screen the Dock is on (MonitorInfo.hasDock). With none (the Dock out of sight for a macOS full screen
/// Space), the main screen, where the Dock is unless "Displays have separate Spaces" lets it move.
@MainActor
private func dockScreen(among screens: [Workspace]) -> Workspace? {
    screens.first { $0.workspaceMonitorInfo.hasDock } ?? screens.first { $0.workspaceMonitorInfo.isMain }
}

/// A window that just arrived on a full screen moves to the visible screen with the fewest windows, or floats if every
/// screen is full. One that couldn't have been fitted in with a slot free (another Unity editor) doesn't float over the
/// others, though: it's left alone on the screen, as it would have been then (arrangeToFit).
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
            } else if let window = window as? MacWindow, !wasJustMinimisedToMakeRoom(window),
                      case let tooBig = windowsToGiveWay(to: window, among: windows, room: roomForColumns(on: workspace)), !tooBig.isEmpty
            {
                // (At once: there's no slot for it to wait in.)
                _ = giveWay(tooBig, on: workspace, atOnce: true)
                break
            } else if let window = window as? MacWindow, !wasJustMinimisedToMakeRoom(window),
                      needsMoreThanAnEvenShare(window, on: workspace) || !canFitIn(window, on: workspace)
            {
                leaveAlone(window, on: workspace)
                break
            } else {
                logAnimated("window=\(window.windowId): no slot for it on any screen; it floats on \(workspace.name)")
                _ = window.bindAsFloatingWindow(to: workspace)
                floatingForWantOfASlot.insert(window.windowId)
            }
            if wasFocused { _ = window.focusWindow() }
        }
    }
}

/// Windows that float only because every screen was full when they arrived.
@MainActor private var floatingForWantOfASlot: Set<OpaqueWindowId> = []

/// Puts those in the tiles once their screen has a slot free. They used to float over the others for good, after being
/// minimised and restored too. Returns the ones it has put back.
@MainActor
private func tileFloatedWindowsWithRoom() -> Set<OpaqueWindowId> {
    guard !floatingForWantOfASlot.isEmpty, !isLeftMouseButtonDown else { return [] }
    floatingForWantOfASlot.formIntersection(MacWindow.allWindows.map(\.windowId))
    var tiled: Set<OpaqueWindowId> = []
    for workspace in Workspace.all where workspace.isVisible {
        let root = workspace.rootTilingContainer
        for window in workspace.floatingWindows where floatingForWantOfASlot.contains(window.windowId) {
            guard root.allInhabitedLeafWindowsRecursive.count < maxWindowsPerScreen else { break }
            logAnimated("window=\(window.windowId): a slot has come free on \(workspace.name); it's tiled")
            window.bind(to: root, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
            floatingForWantOfASlot.remove(window.windowId)
            tiled.insert(window.windowId)
        }
    }
    return tiled
}

/// Whether `window` is known not to go as small as half the screen's width, or height: a quarter of the screen, which
/// is all there'd be for it among four, is no use to it.
@MainActor
private func needsMoreThanAnEvenShare(_ window: MacWindow, on workspace: Workspace) -> Bool {
    var least = window.leastSize
    if window.macApp.rawAppBundleId == unityEditorBundleId { least.width = max(least.width, unityEditorLeastWidth) }
    return needsMoreThanAQuarter(least, room: roomForColumns(on: workspace))
}

/// (A few points over is let go, and a height that's more than the whole screen isn't counted, as in doColumnsFit.)
func needsMoreThanAQuarter(_ least: CGSize, room: ColumnRoom) -> Bool {
    isTooWideForAnEvenShare(least.width, room: room) || least.height > (room.height - room.gap) / 2 + 24 && least.height <= room.height
}

/// Whether `window` could share the screen with the others on it if there were slots enough: only the windows known to
/// need more than half its width or height matter, and Unity editors.
@MainActor
private func canFitIn(_ window: MacWindow, on workspace: Workspace) -> Bool {
    let room = roomForColumns(on: workspace)
    let windows = workspace.rootTilingContainer.allInhabitedLeafWindowsRecursive
    let demanding = windows.map(\.leastSize).filter { $0.width > room.width / 2 || $0.height > room.height / 2 }
    return !isEditorWithNoRoomBeside(window, in: windows, room: room) && canShareScreen(sizes: demanding, room: room)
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
