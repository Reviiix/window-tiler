import AppKit
import Common

// ---------- Frame animation patch: a floating window dropped on another screen stays there ----------
// A floating window dragged to another screen joins that screen's workspace while it's dragged (moveFloatingWindow),
// but only if its app answers in time: that's set off by the app saying the window has moved, and asks it where the
// window is and which window has focus. A busy app (a Unity editor importing) answers after the button is let go, if at
// all, and the window was still in the workspace it came from when it was laid out next, which put it back on that
// workspace's screen. Where the floating windows on show are is noted from the window server as the button goes down,
// and the one carried, pressed on and moved by the time it comes up, joins the workspace of the screen it has
// been dropped on, and keeps focus, as a tiled window dropped on another screen does.

@MainActor private var floatingFramesAtMouseDown: [(window: MacWindow, nativeId: UInt32, rect: Rect)] = []

@MainActor
func noteFloatingWindowsAtMouseDown() {
    floatingFramesAtMouseDown = Workspace.all.filter(\.isVisible).flatMap { workspace in
        workspace.floatingWindowsContainer.children.compactMap { node in
            guard let window = node as? MacWindow, !window.isHiddenInCorner,
                  let nativeId = window.macApp.nativeWindowId(of: window.windowId), let rect = windowServerRect(nativeId)
            else { return nil }
            return (window, nativeId, rect)
        }
    }
}

@MainActor
func keepFloatingWindowsWhereTheyWereDropped() {
    let noted = floatingFramesAtMouseDown
    floatingFramesAtMouseDown = []
    let down = lastLeftMouseDownLocation
    // The one carried: pressed on and moved since (the focused one if there are two, a window and a palette its app moves
    // with it). One its app moved by itself somewhere else is left to the layout.
    let dropped = noted.compactMap { (window, nativeId, before) -> (window: MacWindow, from: Workspace, to: Workspace)? in
        guard window.isBound, window.parent is FloatingWindowsContainer, !window.isHiddenInCorner,
              let workspace = window.nodeWorkspace, workspace.isVisible,
              let after = windowServerRect(nativeId),
              abs(after.topLeftX - before.topLeftX) + abs(after.topLeftY - before.topLeftY) +
                  abs(after.width - before.width) + abs(after.height - before.height) > 1, // moved, or resized over an edge
              let down, down.x >= before.minX - 16, down.x <= before.maxX + 16, down.y >= before.minY - 16, down.y <= before.maxY + 16
        else { return nil }
        let target = after.center.monitorApproximation.visibleWorkspace
        return target == workspace ? nil : (window, workspace, target)
    }
    guard let drop = dropped.first(where: { $0.window == globalFocus.windowOrNil }) ?? dropped.first else { return }
    logAnimated("floating window=\(drop.window.windowId) dropped on \(drop.to.name); was in \(drop.from.name)")
    resetClosedWindowsCache()
    drop.window.bindAsFloatingWindow(to: drop.to)
    _ = drop.window.focusWindow()
}
