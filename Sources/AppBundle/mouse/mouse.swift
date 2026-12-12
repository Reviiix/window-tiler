import AppKit
import Common

@MainActor var currentlyManipulatedWithMouseWindowId: OpaqueWindowId? = nil
/// Frame animation patch: when and where the left mouse button last went up (see getOrRegister).
@MainActor var lastLeftMouseUp: (time: CFAbsoluteTime, location: Point)? = nil
/// Frame animation patch: where the left mouse button last went down.
@MainActor var lastLeftMouseDownLocation: Point? = nil
/// Frame animation patch: when it went down, on the clock mouse events carry (seconds since the Mac started).
@MainActor var lastLeftMouseDownTimestamp: TimeInterval = 0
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
    let isCandidate = try await (!window.isHiddenInCorner && // Don't allow to resize/move windows of hidden workspaces
        isLeftMouseButtonDown &&
        (currentlyManipulatedWithMouseWindowId == nil || window.windowId == currentlyManipulatedWithMouseWindowId))
        .andAsync { @Sendable @MainActor in try await getNativeFocusedWindow(.cancellable) == window }
    // Frame animation patch: and the pointer has to be on the window, or on its edge. A window that moves or resizes by
    // itself while the button is down somewhere else isn't being dragged: one coming back from the Dock while its icon
    // is being clicked was taken for a drag to the screen the pointer was on and dropped there, and an app applying a
    // frame late was taken for the user moving a divider.
    guard isCandidate, window.windowId != currentlyManipulatedWithMouseWindowId else { return isCandidate }
    guard let rect = try await window.getAxRect(.cancellable) else { return false }
    let mouse = mouseLocation, grip: CGFloat = 16
    return mouse.x >= rect.minX - grip && mouse.x <= rect.maxX + grip && mouse.y >= rect.minY - grip && mouse.y <= rect.maxY + grip
}

/// Same motivation as in monitorFrameNormalized
var mouseLocation: Point { NSEvent.mouseLocation.asMyPoint.withYAxisFlipped }
