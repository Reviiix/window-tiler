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
    // Frame animation patch: where the window is comes from where the layout after this looks (the window server), not
    // its app. The app answers with where the window was a moment ago, and a quick drag over the edge of a screen was
    // still on the screen it came from for this and on the next one for the layout, which threw it back there.
    let rect = if let window = window as? MacWindow { try await window.getRectWithoutWaiting(.cancellable) } else { try await window.getAxRect(.cancellable) }
    guard let targetWorkspace = rect?.center.monitorApproximation.visibleWorkspace else { return }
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
        windowMovedWithMouseId = window.windowId // frame animation patch
        window.lastAppliedLayoutPhysicalRect = nil
        let mouseLocation = mouseLocation
        let targetWorkspace = mouseLocation.monitorApproximation.visibleWorkspace
        // Frame animation patch: not the window it has just changed places with, until the pointer has left the tile
        // that window had. A window that needs more room than its share takes it along to its new slot, so its old
        // and new tiles overlap, and with the pointer in the overlap the two changed places on every mouse event.
        if let swap = lastSwapWithMouse, !swap.tileBefore.contains(mouseLocation) { lastSwapWithMouse = nil }
        let swapTarget = mouseLocation
            .findWindowRecursively(in: targetWorkspace.rootTilingContainer, virtual: false, fullscreenCoversAll: false)?
            .takeIf { $0 != window && $0.windowId != lastSwapWithMouse?.target }
        if targetWorkspace != window.nodeWorkspace { // Move window to a different monitor
            // Frame animation patch: with the autolayout program, wait for the mouse to be released
            // (dropTilingWindowOnOtherMonitorIfNeeded), so the other monitor doesn't re-tile into an extra column while
            // the window is dragged over it and then re-tile again when the program rebuilds its layout.
            if isAutolayoutOn { windowDraggedToOtherMonitorId = window.windowId; return }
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
            lastSwapWithMouse = swapTarget.lastAppliedLayoutPhysicalRect.map { (swapTarget.windowId, $0) }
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
// With autolayout shapes on, a tiling window dragged to another monitor is only moved there when the mouse is released,
// so that monitor doesn't re-tile while the window passes over it. applyAutolayoutShapes then gives it its slot.

@MainActor private var windowDraggedToOtherMonitorId: OpaqueWindowId? = nil
@MainActor private var windowMovedWithMouseId: OpaqueWindowId? = nil
/// Frame animation patch: the window the dragged one last changed places with, and the tile it had before that.
@MainActor private var lastSwapWithMouse: (target: OpaqueWindowId, tileBefore: Rect)? = nil
/// A tiled window is being moved (not resized) with the mouse right now.
@MainActor var isTilingWindowBeingMovedWithMouse: Bool {
    windowMovedWithMouseId != nil && windowMovedWithMouseId == currentlyManipulatedWithMouseWindowId
}

/// Called on mouse up, before currentlyManipulatedWithMouseWindowId is cleared. Returns whether a window was moved.
/// Moves the dragged window to the monitor under the mouse. The window counts as dragged if Window Tiler saw it being moved
/// with the mouse, or else (an app that reports its moves late, like Claude or Unity, or a quick drag) if it's the
/// focused window and the window server has it at its tile's size but shifted from it. The mouse decides the monitor,
/// not the window's frame, which lags behind the mouse on a quick drag.
@MainActor
func dropTilingWindowOnOtherMonitorIfNeeded() -> Bool {
    defer {
        windowDraggedToOtherMonitorId = nil
        windowMovedWithMouseId = nil
        lastSwapWithMouse = nil
    }
    guard isAutolayoutOn,
          let window = currentlyManipulatedWithMouseWindowId.flatMap({ Window.get(byId: $0) }) ?? globalFocus.windowOrNil,
          case .tilingContainer = window.windowParentCases,
          let sourceWorkspace = window.nodeWorkspace
    else { return false }
    let targetWorkspace = mouseLocation.monitorApproximation.visibleWorkspace
    guard targetWorkspace != sourceWorkspace else { return false }
    if window.windowId != windowMovedWithMouseId {
        guard currentlyManipulatedWithMouseWindowId == nil, // a resize, not a move
              let tile = window.lastAppliedLayoutPhysicalRect,
              let nativeId = (window as? MacWindow)?.macApp.nativeWindowId(of: window.windowId),
              let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, nativeId) as? [[String: Any]])?.first,
              let frame = (info[kCGWindowBounds as String] as? [String: Any]).flatMap({ CGRect(dictionaryRepresentation: $0 as CFDictionary) }),
              abs(frame.width - tile.width) < 20, abs(frame.height - tile.height) < 20, // apps like Terminal snap their size a little
              abs(frame.minX - tile.topLeftX) + abs(frame.minY - tile.topLeftY) > 20
        else { return false }
    }
    resetClosedWindowsCache()
    window.bind(to: targetWorkspace.rootTilingContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
    _ = window.focusWindow()
    return true
}
