import AppKit
import Common

@MainActor
private var resizeWithMouseTask: Task<(), any Error>? = nil

func resizedObs(_: AXObserver, ax: AXUIElement, notif: CFString, _: UnsafeMutableRawPointer?) {
    let notif = notif as String
    let nativeWindowId = ax.containingNativeWindowId().valueOrNil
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
        resizeWithMouseTask?.cancel()
        resizeWithMouseTask = Task.startUnstructured {
            try checkCancellation(.cancellable)
            try await runLightSession(.ax(notif), token) {
                try await resizeWithMouse(window)
            }
        }
    }
}

@MainActor
func resetManipulatedWithMouseIfPossible() async throws {
    let wasDropped = dropTilingWindowOnOtherMonitorIfNeeded() // frame animation patch
    if currentlyManipulatedWithMouseWindowId != nil || wasDropped {
        currentlyManipulatedWithMouseWindowId = nil
        for workspace in Workspace.all {
            workspace.resetResizeWeightBeforeResizeRecursive()
        }
        // Frame animation patch: re-tile straight away, whether the window was dropped on another monitor, on its own
        // screen, or resized. A complete refresh first waits for every app to answer (over a second with a busy one),
        // and the one scheduled below is cancelled by the next one before it lays anything out.
        // runLightSession schedules the complete refresh itself.
        if let token: RunSessionGuard = .isServerEnabled,
           (try? await runLightSession(.resetManipulatedWithMouse, token) {}) != nil
        {
            return
        }
        scheduleCancellableCompleteRefreshSession(.resetManipulatedWithMouse, optimisticallyPreLayoutWorkspaces: true)
    }
}

private let adaptiveWeightBeforeResizeWithMouseKey = TreeNodeLocal<CGFloat>()

@MainActor
private func resizeWithMouse(_ window: Window) async throws { // todo cover with tests
    resetClosedWindowsCache()
    switch window.windowParentCases {
        case nil: return
        case .floatingWindowsContainer, .macosMinimizedWindowsContainer, .macosFullscreenWindowsContainer,
             .macosPopupWindowsContainer, .macosHiddenAppsWindowsContainer:
            return // Nothing to do for floating, or unconventional windows
        case .tilingContainer:
            guard let rect = try await window.getAxRect(.cancellable) else { return }
            noAwait {
                guard isLeftMouseButtonDown else { return } // The mouse was released while we were awaiting. The drag is already finished
                guard let lastAppliedLayoutRect = window.lastAppliedLayoutPhysicalRect else { return }
                let (lParent, lOwnIndex, _) = window.closestParent(hasInhabitedChildrenInDirection: .left, withLayout: .tiles) ?? (nil, nil, nil)
                let (dParent, dOwnIndex, _) = window.closestParent(hasInhabitedChildrenInDirection: .down, withLayout: .tiles) ?? (nil, nil, nil)
                let (uParent, uOwnIndex, _) = window.closestParent(hasInhabitedChildrenInDirection: .up, withLayout: .tiles) ?? (nil, nil, nil)
                let (rParent, rOwnIndex, _) = window.closestParent(hasInhabitedChildrenInDirection: .right, withLayout: .tiles) ?? (nil, nil, nil)
                let table: [(CGFloat, TilingContainer?, Int?, Int?)] = [
                    (lastAppliedLayoutRect.minX - rect.minX, lParent, 0,                        lOwnIndex),               // Horizontal, to the left of the window
                    (rect.maxY - lastAppliedLayoutRect.maxY, dParent, dOwnIndex.map { $0 + 1 }, dParent?.children.count), // Vertical, to the down of the window
                    (lastAppliedLayoutRect.minY - rect.minY, uParent, 0,                        uOwnIndex),               // Vertical, to the up of the window
                    (rect.maxX - lastAppliedLayoutRect.maxX, rParent, rOwnIndex.map { $0 + 1 }, rParent?.children.count), // Horizontal, to the right of the window
                ]
                // Frame animation patch: an edge only counts as dragged if the button went down on it. A window that
                // resizes itself while the button is held somewhere inside it (Brave applying a frame late while a
                // tab is being pressed) isn't the user moving a divider, and mustn't change how the screen is shared.
                // The left and top edges are where the tile's are, so only a few points inside them count: a press on
                // a tab or the title bar isn't one on the top edge. The right and bottom edges of a window that
                // doesn't quite fill its tile (Terminal's text grid) can be further in.
                let grabbed = lastLeftMouseDownLocation, grip: CGFloat = 24, inside: CGFloat = 6
                let isGrabbed: [Bool] = [
                    grabbed.map { (-grip ... inside).contains($0.x - lastAppliedLayoutRect.minX) } ?? true,
                    grabbed.map { abs($0.y - lastAppliedLayoutRect.maxY) <= grip } ?? true,
                    grabbed.map { (-grip ... inside).contains($0.y - lastAppliedLayoutRect.minY) } ?? true,
                    grabbed.map { abs($0.x - lastAppliedLayoutRect.maxX) <= grip } ?? true,
                ]
                for (edge, (diff, parent, startIndex, untilIndex)) in table.enumerated() where isGrabbed[edge] {
                    if let parent, let startIndex, let untilIndex, untilIndex - startIndex > 0 && abs(diff) > 5 { // 5 pixels should be enough to fight with accumulated floating precision error
                        let orientation = parent.orientation
                        logAnimated("divider window=\(window.windowId) edge=\(edge) moved \(diff) (window at \(rect), tile \(lastAppliedLayoutRect), press at \(String(describing: grabbed)))")

                        window.parentsWithSelf.lazy
                            .prefix(while: { $0 != parent })
                            .filter {
                                let parent = $0.parent as? TilingContainer
                                return parent?.orientation == orientation && parent?.layout == .tiles
                            }
                            .forEach { $0.setWeight(orientation, $0.getWeightBeforeResize(orientation) + diff) }
                        let inhabitedSiblings = (parent.children.slice(startIndex ..< untilIndex) ?? [])
                            .filter { $0.tilingTreeNodeCasesOrDie().isInhabited }
                        guard let siblingDiff = diff.div(inhabitedSiblings.count) else { return }
                        for sibling in inhabitedSiblings {
                            sibling.setWeight(orientation, sibling.getWeightBeforeResize(orientation) - siblingDiff)
                        }
                    }
                }
                currentlyManipulatedWithMouseWindowId = window.windowId
            }
    }
}

extension TreeNode {
    @MainActor
    fileprivate func getWeightBeforeResize(_ orientation: Orientation) -> CGFloat {
        let currentWeight = getWeight(orientation) // Check assertions
        return getUserData(key: adaptiveWeightBeforeResizeWithMouseKey)
            ?? (getUserData(key: fittedShareKey).flatMap { $0.orientation == orientation ? $0.size : nil } // frame animation patch
                ?? lastAppliedLayoutVirtualRect?.getDimension(orientation) ?? currentWeight)
            .also { putUserData(key: adaptiveWeightBeforeResizeWithMouseKey, data: $0) }
    }

    fileprivate func resetResizeWeightBeforeResizeRecursive() {
        cleanUserData(key: adaptiveWeightBeforeResizeWithMouseKey)
        for child in children {
            child.resetResizeWeightBeforeResizeRecursive()
        }
    }
}
