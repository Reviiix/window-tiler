import AppKit
import Common

// ---------- Frame animation patch: a window that can't fit takes the screen ----------
// Three windows that won't go narrower than 875 lay over each other on the laptop whatever the shape: it has room for
// two, stacked. Leon's rule: a window that arrives (opened, restored from the Dock, dropped there) where it can't be
// fitted in fills the screen, the others there are minimised, and it gets a red outline for a moment to say why. For
// Unity editors (875 wide at least), being stacked doesn't count as fitting: they're side by side or one at a time.
// Which windows this applies to is decided in autolayoutShapes.swift.

/// Windows minimised to make room: when, and how many mouse presses there had been. One that shows again straight away
/// with no press since (an app too busy to minimise it) wasn't asked for, so it doesn't take the screen in its turn.
@MainActor private var minimisedToMakeRoom: [OpaqueWindowId: (at: CFAbsoluteTime, pressNumber: Int)] = [:]

@MainActor
func wasJustMinimisedToMakeRoom(_ window: Window) -> Bool {
    minimisedToMakeRoom[window.windowId].map { CFAbsoluteTimeGetCurrent() - $0.at < 3 && $0.pressNumber == mousePressCount() } ?? false
}

/// Leaves `window` alone on `workspace`. The others are taken out of the tiles here and now, rather than once macOS
/// says they've been minimised, so the layout pass this is part of already gives it the whole screen.
@MainActor
func fillScreenAsNothingFits(with window: MacWindow, in workspace: Workspace) {
    // Not its own app's floating windows (a dialog, a colour picker), which are part of what's being used.
    let others = otherWindows(sharingScreenWith: window, in: workspace)
        .filter { !($0.isFloating && $0.macApp === window.macApp) }
    logAnimated("window=\(window.windowId) can't fit on \(workspace.name): it fills the screen; minimising \(others.map(\.windowId))")
    let now = CFAbsoluteTimeGetCurrent()
    minimisedToMakeRoom = minimisedToMakeRoom.filter { now - $0.value.at < 3 }
    for other in others {
        minimisedToMakeRoom[other.windowId] = (now, mousePressCount())
        other.minimiseAtOnce()
    }
    showDidNotFitOutline(around: window, on: workspace)
}

private let outlineWidth: CGFloat = 4
/// About the corners of a macOS window.
private let windowCornerRadius: CGFloat = 16
private let outlineHold: Duration = .milliseconds(1500)
private let outlineFade: CFTimeInterval = 0.4

@MainActor private var outline: NSWindow? = nil

/// A red outline round the whole screen's tile, which `window` is on its way to filling. It goes after a couple of
/// seconds, or as soon as the window stops filling the screen.
@MainActor
private func showDidNotFitOutline(around window: MacWindow, on workspace: Workspace) {
    guard let mainScreenHeight = NSScreen.screens.first?.frame.height else { return }
    let tile = workspace.workspaceMonitorInfo.visibleRectPaddedByOuterGaps
    let frame = NSRect(x: tile.topLeftX, y: mainScreenHeight - tile.topLeftY - tile.height, width: tile.width, height: tile.height)
        .insetBy(dx: -outlineWidth, dy: -outlineWidth)
    outline?.orderOut(nil)
    let new = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    new.isReleasedWhenClosed = false
    new.isOpaque = false
    new.backgroundColor = .clear
    new.hasShadow = false
    new.ignoresMouseEvents = true
    new.level = .floating
    new.collectionBehavior = [.transient, .ignoresCycle]
    let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
    view.wantsLayer = true
    view.layer?.borderWidth = outlineWidth
    view.layer?.borderColor = NSColor.systemRed.cgColor
    view.layer?.cornerRadius = windowCornerRadius + outlineWidth
    view.layer?.cornerCurve = .continuous
    new.contentView = view
    outline = new
    Task.startUnstructured { @MainActor in
        defer {
            new.orderOut(nil)
            if outline === new { outline = nil }
        }
        // Once the window has slid to its new size, so the outline is round it, not round where it's going.
        try await Task.sleep(for: .milliseconds(Int(frameAnimationDuration * 1000) + 50))
        guard outline === new, window.isAlone(on: workspace) else { return }
        new.orderFrontRegardless()
        let start = ContinuousClock.now
        while start.duration(to: .now) < outlineHold {
            try await Task.sleep(for: .milliseconds(50))
            guard outline === new, window.isAlone(on: workspace) else { return }
        }
        fadeOut(new)
        try await Task.sleep(for: .milliseconds(Int(outlineFade * 1000)))
    }
}

@MainActor
private func fadeOut(_ window: NSWindow) {
    NSAnimationContext.runAnimationGroup { context in
        context.duration = outlineFade
        window.animator().alphaValue = 0
    }
}

extension MacWindow {
    @MainActor
    fileprivate func isAlone(on workspace: Workspace) -> Bool {
        workspace.isVisible && workspace.rootTilingContainer.allInhabitedLeafWindowsRecursive == [self]
    }

    /// As MacosNativeMinimizeCommand does: where it was is remembered, so it comes back as it was.
    @MainActor
    fileprivate func minimiseAtOnce() {
        if let parent = windowParentCases, case .standard = layoutReason {
            if parent.kind == .tilingContainer, let nodeWorkspace { autolayoutRememberSlot(of: self, on: nodeWorkspace) }
            layoutReason = .macos(prevParentKind: parent.kind)
        }
        setNativeMinimized(true)
        bind(to: macosMinimizedWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
    }
}
