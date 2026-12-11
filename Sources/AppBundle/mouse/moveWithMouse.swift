import AppKit
import Common

@MainActor
private var moveWithMouseTask: Task<(), any Error>? = nil

func movedObs(_: AXObserver, ax: AXUIElement, notif: CFString, _: UnsafeMutableRawPointer?) {
    let nativeWindowId = ax.containingNativeWindowId().valueOrNil
    let notif = notif as String
    let pid = axTaskLocalAppThreadToken.orDie().pid
    // Frame animation patch: ignore the moves/resizes a slide causes. Otherwise each step schedules a full refresh, and
    // with the mouse button down it would be mistaken for the user dragging or resizing the window.
    if let nativeWindowId, AnimatingWindowRegistry.shared.isAnimating(pid: pid, id: nativeWindowId) { return }
    Task.startUnstructured { @MainActor in
        guard let token: RunSessionGuard = .isServerEnabled else { return }
        guard let nativeWindowId,
              let window = Window.get(byNativeId: nativeWindowId, pid: pid),
              try await isManipulatedWithMouse(window)
        else {
            scheduleCancellableCompleteRefreshSession(.ax(notif))
            return
        }
        moveWithMouseTask?.cancel()
        moveWithMouseTask = Task.startUnstructured {
            try checkCancellation(.cancellable)
            try await runLightSession(.ax(notif), token) {
                try await moveWithMouse(window)
            }
        }
    }
}

@MainActor
private func moveWithMouse(_ window: Window) async throws { // todo cover with tests
    resetClosedWindowsCache()
    switch window.windowParentCases {
        case .floatingWindowsContainer:
            try await moveFloatingWindow(window)
        case .macosFullscreenWindowsContainer, .macosMinimizedWindowsContainer, .macosPopupWindowsContainer, .macosHiddenAppsWindowsContainer:
            return // Unconventional windows can't be moved with mouse
        case .tilingContainer:
            moveTilingWindow(window)
        case nil: return
    }
}

@MainActor
private func moveFloatingWindow(_ window: Window) async throws {
    guard let targetWorkspace = try await window.getCenter(.cancellable)?.monitorApproximation.visibleWorkspace else { return }
    guard let parent = window.parent else { return }
    if targetWorkspace != parent {
        window.bindAsFloatingWindow(to: targetWorkspace)
    }
}

@MainActor
private func moveTilingWindow(_ window: Window) {
    noAwait {
        guard isLeftMouseButtonDown else { return } // The mouse was released while runLightSession was awaiting. The drag is already finished
        currentlyManipulatedWithMouseWindowId = window.windowId
        window.lastAppliedLayoutPhysicalRect = nil
        let mouseLocation = mouseLocation
        let targetWorkspace = mouseLocation.monitorApproximation.visibleWorkspace
        let swapTarget = mouseLocation
            .findWindowRecursively(in: targetWorkspace.rootTilingContainer, virtual: false, fullscreenCoversAll: false)?
            .takeIf { $0 != window }
        if targetWorkspace != window.nodeWorkspace { // Move window to a different monitor
            // Frame animation patch: with the autolayout program, wait for the mouse to be released
            // (dropTilingWindowOnOtherMonitorIfNeeded), so the other monitor doesn't re-tile into an extra column while
            // the window is dragged over it and then re-tile again when the program rebuilds its layout.
            if isAutolayoutInstalled { windowDraggedToOtherMonitorId = window.windowId; return }
            let parent: TilingContainer
            let index: Int
            if let swapTarget,
               let (_parent, _index) = swapTarget.nearestAliveTilingParent(),
               let targetRect = swapTarget.lastAppliedLayoutPhysicalRect
            {
                parent = _parent
                index = mouseLocation.getProjection(_parent.orientation) >= targetRect.center.getProjection(_parent.orientation)
                    ? _index + 1
                    : _index
            } else {
                parent = targetWorkspace.rootTilingContainer
                index = 0
            }
            window.bind(to: parent, adaptiveWeight: WEIGHT_AUTO, index: index)
        } else if let swapTarget {
            windowDraggedToOtherMonitorId = nil // frame animation patch
            swapWindows(mruDominant: window, swapTarget)
        }
    }
}

@MainActor
func swapWindows(mruDominant window1: Window, _ window2: Window) {
    if window1 == window2 { return }

    let binding2 = window2.unbindFromParent()
    let binding1 = window1.unbindFromParent()

    window2.bind(to: binding1.parent, adaptiveWeight: binding1.adaptiveWeight, index: binding1.index)
    window1.bind(to: binding2.parent, adaptiveWeight: binding2.adaptiveWeight, index: binding2.index)
}

extension Point {
    @MainActor
    func findWindowRecursively(
        in tree: TilingContainer,
        virtual: Bool,
        fullscreenCoversAll: Bool,
    ) -> Window? {
        if fullscreenCoversAll {
            if let window = tree.mostRecentWindowRecursive, window.isFullscreen {
                return window
            }
        }
        return _findWindowRecursively(in: tree, virtual: virtual)
    }

    @MainActor
    private func _findWindowRecursively(in tree: TilingContainer, virtual: Bool) -> Window? {
        let point = self
        let target: TreeNode? = switch tree.layout {
            case .tiles:
                tree.inhabitedChildren.first(where: {
                    (virtual ? $0.lastAppliedLayoutVirtualRect : $0.lastAppliedLayoutPhysicalRect)?.contains(point) == true
                })
            case .accordion:
                tree.mostRecentInhabitedChild
        }
        guard let target else { return nil }
        return switch target.tilingTreeNodeCasesOrDie() {
            case .window(let window): window
            case .tilingContainer(let container): _findWindowRecursively(in: container, virtual: virtual)
        }
    }
}

// ---------- Frame animation patch: drag a window to another monitor ----------
// Leon's autolayout program (~/.config/aerospace/autolayout.swift) keeps every screen in one of four shapes:
// 1 full screen, 2 side by side, 3 one big on the left and two stacked on the right, 4 one in each corner.
// When a window is dropped on another monitor, put it straight into that shape here, built exactly as the program
// builds it (flatten, then join columns by depth-first index), so the program's own run afterwards changes nothing.

@MainActor private var windowDraggedToOtherMonitorId: OpaqueWindowId? = nil

let isAutolayoutInstalled = FileManager.default.fileExists(atPath: NSHomeDirectory() + "/.config/aerospace/bin/autolayout")

/// Called on mouse up, before currentlyManipulatedWithMouseWindowId is cleared.
@MainActor
func dropTilingWindowOnOtherMonitorIfNeeded() {
    defer { windowDraggedToOtherMonitorId = nil }
    guard isAutolayoutInstalled, let windowId = currentlyManipulatedWithMouseWindowId, windowId == windowDraggedToOtherMonitorId,
          let window = Window.get(byId: windowId), case .tilingContainer = window.windowParentCases
    else { return }
    let mouseLocation = mouseLocation
    let targetWorkspace = mouseLocation.monitorApproximation.visibleWorkspace
    guard targetWorkspace != window.nodeWorkspace else { return }
    resetClosedWindowsCache()
    let swapTarget = mouseLocation
        .findWindowRecursively(in: targetWorkspace.rootTilingContainer, virtual: false, fullscreenCoversAll: false)
    if let swapTarget, let (parent, index) = swapTarget.nearestAliveTilingParent(), let targetRect = swapTarget.lastAppliedLayoutPhysicalRect {
        let isAfter = mouseLocation.getProjection(parent.orientation) >= targetRect.center.getProjection(parent.orientation)
        window.bind(to: parent, adaptiveWeight: WEIGHT_AUTO, index: isAfter ? index + 1 : index)
    } else {
        window.bind(to: targetWorkspace.rootTilingContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
    }
    arrangeInAutolayoutShape(targetWorkspace)
    _ = window.focusWindow()
}

@MainActor
private func arrangeInAutolayoutShape(_ workspace: Workspace) {
    let root = workspace.rootTilingContainer
    let windows = root.allLeafWindowsRecursive
    guard (2...4).contains(windows.count) else { return }
    for window in windows { window.bind(to: root, adaptiveWeight: 1, index: INDEX_BIND_LAST) } // flatten-workspace-tree
    root.layout = .tiles
    root.changeOrientation(.h)
    func joinIntoColumn(_ top: Window, _ bottom: Window) { // join-with left, run on `bottom`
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
