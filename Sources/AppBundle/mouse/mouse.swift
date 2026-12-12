import AppKit
import Common

@MainActor var currentlyManipulatedWithMouseWindowId: OpaqueWindowId? = nil
/// Frame animation patch: when and where the left mouse button last went up (see getOrRegister).
@MainActor var lastLeftMouseUp: (time: CFAbsoluteTime, location: Point)? = nil
/// Frame animation patch: where the left mouse button last went down.
@MainActor var lastLeftMouseDownLocation: Point? = nil
/// Frame animation patch: the mouse is dragging something, or let go of it within the last second. A window that turns
/// up now was probably pulled out of another one (a tab torn off) and is already where the user put it.
@MainActor var isMouseDragJustOver: Bool {
    if isLeftMouseButtonDown { return true }
    guard let up = lastLeftMouseUp, let down = lastLeftMouseDownLocation, CFAbsoluteTimeGetCurrent() - up.time < 1 else { return false }
    return abs(up.location.x - down.x) + abs(up.location.y - down.y) > 20
}
var isLeftMouseButtonDown: Bool { NSEvent.pressedMouseButtons == 1 }

@MainActor
func isManipulatedWithMouse(_ window: Window) async throws -> Bool {
    try await (!window.isHiddenInCorner && // Don't allow to resize/move windows of hidden workspaces
        isLeftMouseButtonDown &&
        (currentlyManipulatedWithMouseWindowId == nil || window.windowId == currentlyManipulatedWithMouseWindowId))
        .andAsync { @Sendable @MainActor in try await getNativeFocusedWindow(.cancellable) == window }
}

/// Same motivation as in monitorFrameNormalized
var mouseLocation: Point { NSEvent.mouseLocation.asMyPoint.withYAxisFlipped }
