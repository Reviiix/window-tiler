import AppKit
import Common
import os

// ---------- Frame animation patch: command-click a Dock icon to open its app filling the screen ----------
// A command-click on an app's Dock icon opens the app, or brings it forward, as a plain click would, and then minimises
// every other window on the screen its window comes up on, as a title-bar double-click does (titleBarDoubleClick.swift).
// macOS's own command-click shows the app in Finder. While Window Tiler is enabled that is replaced: the click is taken
// out of the event stream before the Dock sees it, which needs an event tap; the global monitors in GlobalObserver can
// only watch. Disabled, the tap lets every click through, so macOS's command-click is back.

/// Mirrors TrayMenuModel.isEnabled for the tap's thread, which can't wait on the main actor while input is held up.
private let isDockCommandClickOn = OSAllocatedUnfairLock(initialState: true)

@MainActor
func setDockCommandClickOn(_ value: Bool) {
    isDockCommandClickOn.withLock { $0 = value }
}

@MainActor
func initDockCommandClick() {
    guard isAutolayoutOn else { return }
    let thread = Thread {
        let mask = CGEventMask(1 << CGEventType.leftMouseDown.rawValue) | CGEventMask(1 << CGEventType.leftMouseUp.rawValue)
        guard let tap = unsafe CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                                 eventsOfInterest: mask, callback: dockTapCallback, userInfo: nil)
        else {
            logAnimated("command-click on the Dock: no event tap, so it's left to macOS")
            return
        }
        unsafe dockTap = tap
        CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        CFRunLoopRun()
    }
    // Its own thread: on the main one, every click everywhere would wait for whatever the main actor was doing.
    thread.name = "Dock command-click tap"
    thread.start()
}

// Only touched on the tap's thread.
nonisolated(unsafe) private var dockTap: CFMachPort? = nil
nonisolated(unsafe) private var isSwallowingMouseUp = false

private func dockTapCallback(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent, _ refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap = unsafe dockTap { CGEvent.tapEnable(tap: tap, enable: true) }
        case .leftMouseDown:
            isSwallowingMouseUp = false
            let modifiers = event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
            guard modifiers == .maskCommand, isDockCommandClickOn.withLock({ $0 }),
                  let item = dockApplicationItem(at: event.location)
            else { break }
            isSwallowingMouseUp = true
            Task.startUnstructured { @MainActor in await openFillingScreen(item) }
            return nil
        case .leftMouseUp where isSwallowingMouseUp:
            isSwallowingMouseUp = false
            return nil
        default:
            break
    }
    return unsafe Unmanaged.passUnretained(event)
}

private struct DockApplicationItem: @unchecked Sendable {
    let element: AXUIElement
    let url: URL
}

/// The app icon in the Dock at `point`, if that's what is there. Asked of the Dock alone, and quickly: input waits
/// on the answer (see dockApplicationUrl in dockClickRestore.swift).
private func dockApplicationItem(at point: CGPoint) -> DockApplicationItem? {
    guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return nil }
    let dockElement = AXUIElementCreateApplication(dock.processIdentifier)
    AXUIElementSetMessagingTimeout(dockElement, 0.25)
    var element: AXUIElement?
    guard AXUIElementCopyElementAtPosition(dockElement, Float(point.x), Float(point.y), &element) == .success, let element else { return nil }
    var subrole: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole) == .success,
          subrole as? String == "AXApplicationDockItem"
    else { return nil }
    var url: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXURLAttribute as CFString, &url) == .success, let url = (url as? NSURL) as URL? else { return nil }
    return DockApplicationItem(element: element, url: url.standardizedFileURL)
}

/// How long a window gets to come up: an app being started can take a while to show its first one.
private let windowWait: Duration = .seconds(10)

@MainActor
private func openFillingScreen(_ item: DockApplicationItem) async {
    // Pressed as the Dock's own click would: it starts the app, brings it forward, reopens a window if none is showing,
    // and picks the right copy when two of one app are running.
    let pressed = await Task.detached { AXUIElementPerformAction(item.element, kAXPressAction as CFString) == .success }.value
    guard pressed else { return }
    logAnimated("command-click on the Dock: \(item.url.lastPathComponent)")
    let start = ContinuousClock.now
    var hasBeenInFront = false
    var hasRestored = false
    while ContinuousClock.now - start < windowWait {
        try? await Task.sleep(for: .milliseconds(100))
        guard let app = frontmostApp(), app.isOpened(from: item.url) else {
            if hasBeenInFront { return } // another app was brought forward since: leave it
            continue
        }
        hasBeenInFront = true
        if let window = try? await app.getFocusedWindow(.cancellable) as? MacWindow, window.lifeStatus == .alive,
           window.lastAppliedLayoutPhysicalRect != nil, let workspace = window.nodeWorkspace
        {
            fillScreen(with: window, in: workspace, because: "command-click on the Dock")
            return
        }
        // Every window of the app minimised, with other apps' windows showing: macOS brings none back for a click
        // (see dockClickRestore.swift), so the one minimised last comes back here.
        if !hasRestored, ContinuousClock.now - start > .milliseconds(400),
           let minimized = macosMinimizedWindowsContainer.children.compactMap({ $0 as? MacWindow }).last(where: { $0.macApp == app })
        {
            hasRestored = true
            minimized.macApp.setNativeMinimized(minimized.windowId, false)
        }
    }
}

@MainActor
private func frontmostApp() -> MacApp? {
    guard let front = NSWorkspace.shared.frontmostApplication else { return nil }
    return MacApp.allAppsMap[front.processIdentifier]
        ?? MacApp.allAppsMap.values.first { $0.nsApp == front } // registered under another process id (see MacApp.getOrRegister)
}

extension MacApp {
    /// Whether this app is the one at `url`: a bundle, or a bare executable (which the Dock shows too).
    fileprivate func isOpened(from url: URL) -> Bool {
        nsApp.bundleURL?.standardizedFileURL == url || nsApp.executableURL?.standardizedFileURL == url
    }
}
