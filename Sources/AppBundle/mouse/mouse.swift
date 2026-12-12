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
    // Frame animation patch: a window in macOS full screen keeps its tile, and nothing of its frame is the user's doing.
    if window.isNativeFullscreenInTile { return false }
    let isCandidate = try await (!window.isHiddenInCorner && // Don't allow to resize/move windows of hidden workspaces
        isLeftMouseButtonDown &&
        (currentlyManipulatedWithMouseWindowId == nil || window.windowId == currentlyManipulatedWithMouseWindowId))
        .andAsync { @Sendable @MainActor in try await getNativeFocusedWindow(.cancellable) == window }
    // Frame animation patch: and the pointer has to be on the window, or on its edge. A window that moves or resizes by
    // itself while the button is down somewhere else isn't being dragged: one coming back from the Dock while its icon
    // is being clicked was taken for a drag to the screen the pointer was on and dropped there, and an app applying a
    // frame late was taken for the user moving a divider.
    guard isCandidate, window.windowId != currentlyManipulatedWithMouseWindowId else { return isCandidate }
    let grip: CGFloat = 16
    func isOn(_ rect: Rect, _ point: Point) -> Bool {
        point.x >= rect.minX - grip && point.x <= rect.maxX + grip && point.y >= rect.minY - grip && point.y <= rect.maxY + grip
    }
    // A press that started on an edge of the window's tile, or on its title bar, is the user's whatever the pointer
    // has done since: an app that redraws slowly (Unity, Brave) leaves the frame well behind a quick pull outwards,
    // and the pointer is then nowhere near the window it's resizing.
    if let down = lastLeftMouseDownLocation, let tile = window.lastAppliedLayoutPhysicalRect, isOn(tile, down) {
        let edge: CGFloat = 24, titleBar: CGFloat = 40
        let isInside = down.x > tile.minX + edge && down.x < tile.maxX - edge && down.y > tile.minY + titleBar && down.y < tile.maxY - edge
        if !isInside { return true }
    }
    guard let rect = try await window.getAxRect(.cancellable) else { return false }
    return isOn(rect, mouseLocation)
}

/// Same motivation as in monitorFrameNormalized
var mouseLocation: Point { NSEvent.mouseLocation.asMyPoint.withYAxisFlipped }
