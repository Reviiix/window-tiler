import AppKit
import Common

// ---------- Frame animation patch: closing stand-in ----------
// Not part of upstream AeroSpace. An app removes a closed window at once, before AeroSpace hears of it, so the window
// itself can't be animated. Instead a dark rounded shape is drawn where the window was and shrinks to the screen edge
// its tile is on (the reverse of a new window growing in), fading out while the other windows slide into the space.

/// Windows whose tile went to a tab of their group (MacApp.applyWindowStatuses): nothing visibly closed.
@MainActor var windowsWithTileHandedOn: Set<OpaqueWindowId> = []

private let standInCornerRadius: CGFloat = 12

@MainActor
func showClosingStandIn(for window: MacWindow) {
    defer { windowsWithTileHandedOn.remove(window.windowId) }
    guard isAutolayoutOn, frameAnimationDuration > 0,
          !windowsWithTileHandedOn.contains(window.windowId),
          !window.isNativeFullscreenInTile, // closed while in macOS full screen: its tile wasn't showing
          NSWorkspace.shared.frontmostApplication?.bundleIdentifier != lockScreenAppBundleId,
          window.parent is TilingContainer,
          let workspace = window.nodeWorkspace, workspace.isVisible,
          let tile = window.lastAppliedLayoutPhysicalRect,
          let mainScreenHeight = NSScreen.screens.first?.frame.height
    else { return }
    let screen = workspace.workspaceMonitorInfo.visibleRectPaddedByOuterGaps
    let end = tile.closingStandInEnd(on: screen)

    func nsFrame(_ rect: Rect) -> NSRect {
        NSRect(x: rect.topLeftX, y: mainScreenHeight - rect.topLeftY - rect.height, width: rect.width, height: rect.height)
    }

    let standIn = NSWindow(contentRect: nsFrame(tile), styleMask: [.borderless], backing: .buffered, defer: false)
    standIn.isReleasedWhenClosed = false
    standIn.isOpaque = false
    standIn.backgroundColor = .clear
    standIn.hasShadow = true
    standIn.ignoresMouseEvents = true
    standIn.level = .normal
    standIn.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
    let view = NSView(frame: NSRect(origin: .zero, size: nsFrame(tile).size))
    view.autoresizingMask = [.width, .height]
    view.wantsLayer = true
    view.layer?.backgroundColor = NSColor(white: 0.13, alpha: 1).cgColor
    view.layer?.cornerRadius = standInCornerRadius
    view.layer?.cornerCurve = .continuous
    view.layer?.borderWidth = 1
    view.layer?.borderColor = NSColor(white: 1, alpha: 0.08).cgColor
    standIn.contentView = view
    standIn.orderFrontRegardless()

    NSAnimationContext.runAnimationGroup({ context in
        context.duration = frameAnimationDuration
        context.timingFunction = CAMediaTimingFunction(controlPoints: 0.33, 1, 0.68, 1) // ease-out cubic, like the slides
        standIn.animator().setFrame(nsFrame(end), display: true)
        standIn.animator().alphaValue = 0
    }, completionHandler: {
        standIn.orderOut(nil)
    })
}

// ---------- Backing plate ----------
// A window that grows to the left or upwards (into the space a neighbour left) has to be moved first and resized
// second, and its app shows the new size about a frame after the move. Until then the window stops short of the edge
// it's holding, and whatever is behind shows through in a strip there: on every step, so it flickers (FrameAnimator
// leapfrogs the steps to keep that down, but an app that's slow to resize, like Brave, still shows it). A plain plate
// in the window's place, behind it, for as long as the slide lasts, turns a strip of bright wallpaper into a strip of
// window-coloured background, which against a window of the same theme is next to nothing.

@MainActor private var backingPlates: [OpaqueWindowId: NSWindow] = [:]
/// The windows on screen from front to back, and when that was read: one layout pass can show several plates.
@MainActor private var windowStack: (ids: [UInt32], time: CFAbsoluteTime) = ([], 0)

/// The window of `workspace` (tiled or floating) that's furthest back on screen.
@MainActor
private func backmostManagedWindow(on workspace: Workspace?) -> UInt32? {
    guard let workspace else { return nil }
    let managed = Set((workspace.rootTilingContainer.allLeafWindowsRecursive + workspace.floatingWindows)
        .compactMap { ($0 as? MacWindow).flatMap { $0.macApp.nativeWindowId(of: $0.windowId) } })
    if CFAbsoluteTimeGetCurrent() - windowStack.time > 0.05 {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        windowStack = ((list ?? []).compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value }, CFAbsoluteTimeGetCurrent())
    }
    return windowStack.ids.last(where: managed.contains)
}
private let backingPlateCornerRadius: CGFloat = 16

@MainActor
func showBackingPlateIfGrowingFromAnchor(under window: Window, from old: Rect?, to new: Rect) {
    guard isAutolayoutOn, frameAnimationDuration > 0, let old, let window = window as? MacWindow,
          let nativeId = window.macApp.nativeWindowId(of: window.windowId),
          let mainScreenHeight = NSScreen.screens.first?.frame.height,
          NSWorkspace.shared.frontmostApplication?.bundleIdentifier != lockScreenAppBundleId
    else { return }
    // The same test FrameAnimator makes (Animation.growsFromAnchor), on the tiles rather than the frames.
    let holdsRight = abs(new.maxX - old.maxX) + 0.5 < abs(new.minX - old.minX) && new.width > old.width + 0.5
    let holdsBottom = abs(new.maxY - old.maxY) + 0.5 < abs(new.minY - old.minY) && new.height > old.height + 0.5
    guard holdsRight || holdsBottom, !isLeftMouseButtonDown else { return } // not while a divider is being dragged
    guard max(new.width - old.width, new.height - old.height) > 40 else { return }
    // Only where the window is staying put on its screen: the plate is for the edge that doesn't move.
    guard old.center.monitorApproximation.rect.topLeftCorner == new.center.monitorApproximation.rect.topLeftCorner else { return }
    // The plate covers what the old and new tiles have in common. A window that grows where it stands only ever
    // comes away from the held edge inside its old tile (it's moved first, at its old size), and that is all of it;
    // over the whole of the new tile the plate blanked the space a closed window had left from the first frame, and
    // the closing stand-in played against a flat slab. One that changes column or row as well has little or nothing
    // in common, and gets a small plate or none: anything bigger would lie on its neighbours' tiles.
    let minX = max(old.minX, new.minX), minY = max(old.minY, new.minY)
    let area = Rect(topLeftX: minX + 1, topLeftY: minY + 1,
                    width: min(old.maxX, new.maxX) - minX - 2, height: min(old.maxY, new.maxY) - minY - 2)
    guard area.width > 40, area.height > 40 else { return }
    let frame = NSRect(x: area.topLeftX, y: mainScreenHeight - area.topLeftY - area.height, width: area.width, height: area.height)
    backingPlates.removeValue(forKey: window.windowId)?.orderOut(nil)
    let plate = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    plate.isReleasedWhenClosed = false
    plate.isOpaque = false
    plate.backgroundColor = .clear
    plate.hasShadow = false
    plate.ignoresMouseEvents = true
    plate.level = .normal
    plate.collectionBehavior = [.transient, .ignoresCycle]
    let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
    view.wantsLayer = true
    let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    view.layer?.backgroundColor = NSColor(white: isDark ? 0.12 : 0.93, alpha: 1).cgColor
    view.layer?.cornerRadius = backingPlateCornerRadius
    view.layer?.cornerCurve = .continuous
    plate.contentView = view
    // Behind every window on that screen, not just its own: straight under its own window it was in front of any
    // neighbour used less recently, which vanished behind it for the length of the slide.
    plate.order(.below, relativeTo: Int(backmostManagedWindow(on: window.nodeWorkspace) ?? nativeId))
    backingPlates[window.windowId] = plate
    let windowId = window.windowId
    // The slide, the wait for its last size, and a little over.
    Task.startUnstructured { @MainActor in
        try? await Task.sleep(for: .milliseconds(Int(frameAnimationDuration * 1000) + 220))
        guard backingPlates[windowId] === plate else { return }
        backingPlates[windowId] = nil
        plate.orderOut(nil)
    }
}

