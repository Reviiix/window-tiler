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
    guard isAutolayoutInstalled, frameAnimationDuration > 0,
          !windowsWithTileHandedOn.contains(window.windowId),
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
