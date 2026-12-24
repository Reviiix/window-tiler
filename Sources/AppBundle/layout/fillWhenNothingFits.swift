import AppKit
import Common

// ---------- Frame animation patch: a window that can't fit takes the screen ----------
// Three windows that won't go narrower than 875 lay over each other on the laptop whatever the shape: it has room for
// two, stacked. Leon's rule: a window that arrives (opened, restored from the Dock, dropped there) where it can't be
// fitted in fills the screen, the others there are minimised, and it gets a red outline for a moment to say why.
// Fitting means an even share: one that won't go that narrow (a Unity editor needs 875 of the laptop's 1480) doesn't
// squeeze other apps' windows into what it leaves. Unity editors aren't stacked either: side by side or one at a time.
// The other way round, a window that's there already and won't go as small as its share when another arrives has to
// give way: it gets the red outline where it is, then it's minimised, and the others share its room.
// Which windows this applies to is decided in autolayoutShapes.swift.

/// Windows minimised to make room: when, and how many mouse presses there had been. One that shows again straight away
/// with no press since (an app too busy to minimise it) wasn't asked for, so it doesn't take the screen in its turn.
@MainActor private var minimisedToMakeRoom: [OpaqueWindowId: MadeRoom] = [:]

private struct MadeRoom {
    let at = CFAbsoluteTimeGetCurrent()
    let pressNumber = mousePressCount()
    /// Seen to have gone. Until then it's still on its way, however long that takes.
    var isGone = false
}

/// A busy app can miss being asked to minimise a window. A Unity editor that was importing answered 17 seconds later,
/// with its window still there: it was taken for one that had been restored, and sent the window it had made room for
/// away in its turn, and so on. So a window that hasn't gone is asked again, and isn't put back in the tiles meanwhile
/// (normalizeLayoutReason), unless it's been clicked on since.
@MainActor
private func minimiseToMakeRoom(_ window: MacWindow) {
    let id = window.windowId
    let made = MadeRoom()
    minimisedToMakeRoom = minimisedToMakeRoom.filter { made.at - $0.value.at < 3 || !$0.value.isGone }
    minimisedToMakeRoom[id] = made
    window.minimiseAtOnce()
    Task.startUnstructured { @MainActor in
        for wait in [1, 1, 2, 2, 4, 4, 8, 8, 15, 15] {
            try await Task.sleep(for: .seconds(wait))
            guard minimisedToMakeRoom[id]?.at == made.at else { return } // asked afresh since
            guard let window = MacWindow.allWindows.first(where: { $0.windowId == id }), window.parent === macosMinimizedWindowsContainer,
                  let nativeId = window.macApp.nativeWindowId(of: id), isWindowServerOrderedIn(nativeId) == true
            else {
                minimisedToMakeRoom[id]?.isGone = true
                return
            }
            if mousePressCount() != made.pressNumber, window.macApp.nsApp.isActive { break }
            // A modal dialog (Unity's about its licence) never goes, so it's left floating. It hasn't been restored
            // either, and doesn't count as having arrived (wasJustMinimisedToMakeRoom).
            let canGo = try await window.macApp.canBeMinimised(id, .nonCancellable) ?? true
            guard minimisedToMakeRoom[id]?.at == made.at else { return }
            if !canGo {
                minimisedToMakeRoom[id]?.isGone = true
                scheduleCancellableCompleteRefreshSession(.ax("cannotBeMinimised"))
                return
            }
            logAnimated("window=\(id) was to be minimised to make room and is still there; asking again")
            window.setNativeMinimized(true)
        }
        minimisedToMakeRoom[id] = nil
        scheduleCancellableCompleteRefreshSession(.ax("stillThere"))
    }
}

/// Whether `window`, minimised as far as the tree is concerned, still has to be by its app.
@MainActor
func isStillToBeMinimised(_ window: Window) -> Bool { minimisedToMakeRoom[window.windowId]?.isGone == false }

@MainActor
func wasJustMinimisedToMakeRoom(_ window: Window) -> Bool {
    minimisedToMakeRoom[window.windowId].map { CFAbsoluteTimeGetCurrent() - $0.at < 3 && $0.pressNumber == mousePressCount() } ?? false
}

/// Leaves `window` alone on `workspace`. The others are taken out of the tiles here and now, rather than once macOS
/// says they've been minimised, so the layout pass this is part of already gives it the whole screen.
@MainActor
func fillScreenAsNothingFits(with window: MacWindow, in workspace: Workspace) {
    // Not its own app's floating windows (a dialog, a colour picker), which are part of what's being used.
    let others = otherWindows(sharingScreenWith: window, in: workspace)
        .filter { !($0.isFloating && $0.macApp === window.macApp) }
    logAnimated("window=\(window.windowId) can't fit on \(workspace.name): it fills the screen; minimising \(others.map(\.windowId))")
    for other in others { minimiseToMakeRoom(other) }
    showDidNotFitOutline(around: window, on: workspace)
}

/// Windows with a red outline that are about to be minimised, by screen, and when.
@MainActor private var givingWay: [String: (windows: Set<OpaqueWindowId>, at: CFAbsoluteTime)] = [:]
/// Long enough to see which window it is.
private let giveWayAfter: CFTimeInterval = 0.5

/// Nothing is laid out on a screen while a window there has its outline: the one that arrived waits out of sight (or
/// where it was restored) for the room, rather than being squeezed in beside it first.
@MainActor
func isWaitingForWindowsToGiveWay(_ workspace: Workspace) -> Bool {
    givingWay[workspace.name].map { CFAbsoluteTimeGetCurrent() < $0.at } ?? false
}

/// Called on every pass with the windows that have to go. The first time they get their outline; once that's been seen
/// they're minimised, and taken out of the tiles here and now. False if there's nothing to do.
@MainActor
func giveWay(_ windows: [MacWindow], on workspace: Workspace, atOnce: Bool = false) -> Bool {
    guard !windows.isEmpty else {
        givingWay[workspace.name] = nil
        return false
    }
    let ids = Set(windows.map(\.windowId))
    let now = CFAbsoluteTimeGetCurrent()
    // (One left from a while ago, when the window that had arrived went again, doesn't count.)
    let isNew = givingWay[workspace.name].map { $0.windows != ids || now - $0.at > 1 } ?? true
    if isNew {
        logAnimated("windows \(windows.map(\.windowId)) won't go as small as their share on \(workspace.name): giving way")
        for window in windows { showGivingWayOutline(around: window) }
        if !atOnce {
            givingWay[workspace.name] = (ids, now + giveWayAfter)
            Task.startUnstructured { @MainActor in
                try await Task.sleep(for: .milliseconds(Int(giveWayAfter * 1000) + 20))
                scheduleCancellableCompleteRefreshSession(.ax("giveWay"))
            }
        }
    }
    if isWaitingForWindowsToGiveWay(workspace) { return true }
    givingWay[workspace.name] = nil
    for window in windows { minimiseToMakeRoom(window) }
    return true
}

/// A red outline round `window` where it is, until it's minimised.
@MainActor
private func showGivingWayOutline(around window: MacWindow) {
    guard let nativeId = window.macApp.nativeWindowId(of: window.windowId), let rect = windowServerRect(nativeId),
          let new = makeOutline(around: rect)
    else { return }
    new.orderFrontRegardless()
    Task.startUnstructured { @MainActor in
        defer { new.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(Int(giveWayAfter * 1000)))
        fadeOut(new, over: givingWayFade)
        try await Task.sleep(for: .milliseconds(Int(givingWayFade * 1000)))
    }
}

private let givingWayFade: CFTimeInterval = 0.2
private let outlineWidth: CGFloat = 4
/// About the corners of a macOS window.
private let windowCornerRadius: CGFloat = 16
private let outlineHold: Duration = .milliseconds(1500)
private let outlineFade: CFTimeInterval = 0.4

@MainActor private var outline: NSWindow? = nil

/// A red outline round the whole screen's tile, which `window` is on its way to filling. It goes after a couple of
/// seconds, or as soon as the window stops filling the screen.
@MainActor
private func showDidNotFitOutline(around window: MacWindow, on workspace: Workspace) {
    outline?.orderOut(nil)
    guard let new = makeOutline(around: workspace.workspaceMonitorInfo.visibleRectPaddedByOuterGaps) else { return }
    outline = new
    Task.startUnstructured { @MainActor in
        defer {
            new.orderOut(nil)
            if outline === new { outline = nil }
        }
        // Once the window has slid to its new size, so the outline is round it, not round where it's going.
        try await Task.sleep(for: .milliseconds(Int(frameAnimationDuration * 1000) + 50))
        guard outline === new, window.isAlone(on: workspace) else { return }
        new.orderFrontRegardless()
        let start = ContinuousClock.now
        while start.duration(to: .now) < outlineHold {
            try await Task.sleep(for: .milliseconds(50))
            guard outline === new, window.isAlone(on: workspace) else { return }
        }
        fadeOut(new, over: outlineFade)
        try await Task.sleep(for: .milliseconds(Int(outlineFade * 1000)))
    }
}

/// Not on screen yet.
@MainActor
private func makeOutline(around tile: Rect) -> NSWindow? {
    guard let mainScreenHeight = NSScreen.screens.first?.frame.height else { return nil }
    let frame = NSRect(x: tile.topLeftX, y: mainScreenHeight - tile.topLeftY - tile.height, width: tile.width, height: tile.height)
        .insetBy(dx: -outlineWidth, dy: -outlineWidth)
    let new = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    new.isReleasedWhenClosed = false
    new.isOpaque = false
    new.backgroundColor = .clear
    new.hasShadow = false
    new.ignoresMouseEvents = true
    new.level = .floating
    new.collectionBehavior = [.transient, .ignoresCycle]
    let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
    view.wantsLayer = true
    view.layer?.borderWidth = outlineWidth
    view.layer?.borderColor = NSColor.systemRed.cgColor
    view.layer?.cornerRadius = windowCornerRadius + outlineWidth
    view.layer?.cornerCurve = .continuous
    new.contentView = view
    return new
}

@MainActor
private func fadeOut(_ window: NSWindow, over duration: CFTimeInterval) {
    NSAnimationContext.runAnimationGroup { context in
        context.duration = duration
        window.animator().alphaValue = 0
    }
}

extension MacWindow {
    @MainActor
    fileprivate func isAlone(on workspace: Workspace) -> Bool {
        workspace.isVisible && workspace.rootTilingContainer.allInhabitedLeafWindowsRecursive == [self]
    }

    /// As MacosNativeMinimizeCommand does: where it was is remembered, so it comes back as it was.
    @MainActor
    fileprivate func minimiseAtOnce() {
        if let parent = windowParentCases, case .standard = layoutReason {
            if parent.kind == .tilingContainer, let nodeWorkspace { autolayoutRememberSlot(of: self, on: nodeWorkspace) }
            layoutReason = .macos(prevParentKind: parent.kind)
        }
        setNativeMinimized(true)
        bind(to: macosMinimizedWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
    }
}
