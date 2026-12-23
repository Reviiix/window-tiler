import AppKit
import Common

// ---------- Frame animation patch: a minimised window waits on the screen it will come back to ----------
// Leon's rule is that a restored window comes back on the Dock's screen, wherever it was minimised. macOS draws it
// coming out of the Dock to the frame it had, and Window Tiler could only move it once it was there: it showed on the
// screen it had left and then jumped to the other. macOS lets a minimised window's frame be changed, so it's moved
// while it's out of sight, to about the tile it will get. Then it comes out of the Dock to there.
// Looked at on every pass, as the screen it goes to changes with how full the Dock's screen is.

/// The frames given to windows while they're minimised.
@MainActor private var placedWhileMinimised: [OpaqueWindowId: Rect] = [:]

@MainActor
func placeMinimisedWindows() {
    guard isAutolayoutOn else { return }
    let minimised = macosMinimizedWindowsContainer.children.compactMap { $0 as? MacWindow }
    placedWhileMinimised = placedWhileMinimised.filter { id, _ in minimised.contains { $0.windowId == id } }
    for window in minimised {
        // Only one that was tiled: a dialog comes back beside the window it belongs to.
        guard case .macos(.tilingContainer) = window.layoutReason,
              let nativeId = window.macApp.nativeWindowId(of: window.windowId), let frame = windowServerRect(nativeId)
        else { continue }
        let id = window.windowId
        // (The screen it left can be unknown: it was unplugged, say. Then it's the one the window is on now.)
        let home = autolayoutHome(of: window) ?? frame.center.monitorApproximation.visibleWorkspace
        let target = screenForOpeningWindow(window, on: home) ?? home
        let monitor = target.workspaceMonitorInfo
        // One that's on the right screen already comes back as it was, unless it was put there.
        if placedWhileMinimised[id] == nil, monitor.rect.contains(frame.center) { continue }
        let gaps = ResolvedGaps(gaps: config.gaps, monitor: monitor).inner
        let tile = tileForNewcomer(
            besides: target.rootTilingContainer.allInhabitedLeafWindowsRecursive.count,
            screen: monitor.visibleRectPaddedByOuterGaps,
            gap: CGSize(width: CGFloat(gaps.get(.h)), height: CGFloat(gaps.get(.v))),
            leastSize: window.leastSize,
        )
        if placedWhileMinimised[id] == tile { continue }
        placedWhileMinimised[id] = tile
        Task.startUnstructured { @MainActor in
            // Not while it's still on its way into the Dock, or it would be seen to jump.
            for _ in 0 ..< 40 {
                guard placedWhileMinimised[id] == tile else { return } // restored, closed, or placed afresh since
                if isWindowServerOrderedIn(nativeId) == false {
                    logAnimated("window=\(id) is minimised; it will come back on \(target.name) at \(tile)")
                    window.macApp.setFrameWhileMinimised(id, tile)
                    return
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            if placedWhileMinimised[id] == tile { placedWhileMinimised[id] = nil }
        }
    }
}

/// About the tile a window gets when it arrives where there are `count` others: all of the screen, the right half, the
/// bottom right quarter, then the bottom left one (autolayoutShapes.swift). One that needs more has it, without going
/// off the screen.
func tileForNewcomer(besides count: Int, screen: Rect, gap: CGSize, leastSize: CGSize) -> Rect {
    let half = CGSize(width: (screen.width - gap.width) / 2, height: (screen.height - gap.height) / 2)
    let width = min(screen.width, max(leastSize.width, count == 0 ? screen.width : half.width))
    let height = min(screen.height, max(leastSize.height, count < 2 ? screen.height : half.height))
    return Rect(
        topLeftX: count == 3 ? screen.minX : screen.maxX - width,
        topLeftY: screen.maxY - height,
        width: width,
        height: height,
    )
}
