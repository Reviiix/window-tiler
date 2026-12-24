import AppKit
import Common

// ---------- Frame animation patch: an app that's closed quits, or flashes red ----------
// Leon's rule: however an app is closed, it quits and leaves the Dock. If it can't, its Dock icon flashes red:
// - a browser whose web app is open (YouTube runs inside its Brave, and would close with it): it quits once that does;
// - an app that asks something first ("save changes?"), or doesn't close its window;
// - an app that has no window left and takes no notice of being asked to quit: it's forced to after a while;
// - a pinned app whose icon couldn't be taken out of the Dock (dockUnpin.swift);
// - an app that has quit, but whose icon macOS keeps while something it started is still running.

/// How long an app that has been asked to quit gets before its icon flashes,
private let flashAfter: Duration = .seconds(3)
/// and before it's forced to, if it has no window (a window could be asking about unsaved work).
private let forceAfter: Duration = .seconds(20)

/// Apps being quit, so two things that notice the same window going don't both do it.
@MainActor private var quitting: Set<pid_t> = []

/// Quits `nsApp`, whose last window has been closed.
@MainActor
func quitClosedApp(_ nsApp: NSRunningApplication, pid: pid_t, lastWindow: UInt32, cause: String) {
    let name = nsApp.localizedName ?? "?"
    if quitting.contains(nsApp.processIdentifier) { return }
    let webApps = runningWebApps(of: nsApp, pid: pid)
    if !webApps.isEmpty {
        logAnimated("\(cause): window=\(lastWindow) was the last of \(name), but its web apps \(webApps.joined(separator: ", ")) are open, so it's left running")
        flashDockIcon(of: nsApp.bundleURL ?? nsApp.executableURL, pid: pid)
        return
    }
    logAnimated("\(cause): window=\(lastWindow) was the last of \(name); quitting it")
    quitAndMakeSure(nsApp)
}

/// Asks `nsApp` to quit, as its Quit menu item does, and sees that it goes.
@MainActor
func quitAndMakeSure(_ nsApp: NSRunningApplication) {
    let pid = nsApp.processIdentifier
    guard quitting.insert(pid).inserted else { return }
    let name = nsApp.localizedName ?? "?"
    nsApp.terminate()
    Task.startUnstructured { @MainActor in
        defer { quitting.remove(pid) }
        let start = ContinuousClock.now
        var hasFlashed = false
        while !nsApp.isTerminated {
            try await Task.sleep(for: .milliseconds(250))
            let waited = start.duration(to: .now)
            if waited > flashAfter, !hasFlashed, !nsApp.isTerminated {
                hasFlashed = true
                logAnimated("\(name) pid=\(pid) was asked to quit and is still running; flashing its Dock icon")
                flashDockIcon(of: nsApp.bundleURL ?? nsApp.executableURL, pid: pid)
            }
            guard waited > forceAfter, !nsApp.isTerminated else { continue }
            // With a window, it's asking something, or it has been opened again.
            let isWindowless = await Task.detached(operation: { !hasWindowOnScreen(pid) && hasNoWindow(pid, ifNoAnswer: true) }).value
            if isWindowless, !nsApp.isTerminated {
                logAnimated("\(name) pid=\(pid) has no window and didn't quit when asked; forcing it to")
                nsApp.forceTerminate()
            }
            return
        }
    }
}

/// Any window but a speck, at any level: a question can be asked in a panel.
private func hasWindowOnScreen(_ pid: pid_t) -> Bool {
    let windows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
    return windows.contains { info in
        guard (info[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == pid,
              let bounds = (info[kCGWindowBounds as String] as? [String: Any]).flatMap({ CGRect(dictionaryRepresentation: $0 as CFDictionary) })
        else { return false }
        return bounds.width > 100 && bounds.height > 50
    }
}

/// A window whose red button was pressed is still there: it's asking something, or its app is stuck. (A Unity editor
/// takes a few seconds to go.) Once it does close, the app is quit as after any other way of closing it.
@MainActor
func flashIfStillThere(_ pressed: PressedCloseButton, _ nsApp: NSRunningApplication) {
    Task.startUnstructured { @MainActor in
        try await Task.sleep(for: flashAfter)
        guard !nsApp.isTerminated, isWindowServerOrderedIn(pressed.windowId) == true else { return }
        logAnimated("window=\(pressed.windowId) of \(nsApp.localizedName ?? "?") was closed and is still there; flashing its Dock icon")
        flashDockIcon(of: nsApp.bundleURL ?? nsApp.executableURL, pid: nsApp.processIdentifier)
    }
}

/// From GlobalObserver, as an app quits. Looked at once a browser left behind by a web app has had time to be quit too.
@MainActor
func flashIfIconIsLeft(of bundleUrl: URL?) {
    guard isAutolayoutOn, TrayMenuModel.shared.isEnabled, let bundleUrl else { return }
    Task.startUnstructured { @MainActor in
        try await Task.sleep(for: .seconds(6))
        guard await hasLeftoverDockIcon(bundleUrl) else { return }
        // Twice: the icon of one opened again and closed again since is on its way out.
        try await Task.sleep(for: .seconds(2))
        guard await hasLeftoverDockIcon(bundleUrl) else { return }
        logAnimated("\(bundleUrl.lastPathComponent) has quit but its Dock icon is still there; flashing it")
        flashDockIcon(of: bundleUrl, pid: nil)
    }
}

/// How recent a key or mouse press has to be for a window's going to be the user's doing. (It can be noticed a while
/// later, when another app is busy.) One that goes by itself, as a splash screen does, quits nothing.
private let recentInput: CFTimeInterval = 4
/// How long an app has to put up another window (Rider shows its welcome window after a project's).
private let timeForAnotherWindow: Duration = .seconds(3)
/// An app that has only just started can still be on its way to its main window.
private let startUpTime: TimeInterval = 15

/// When each app last minimised a window.
@MainActor private var minimisedAt: [pid_t: ContinuousClock.Instant] = [:]

/// From refreshObs.
@MainActor
func noteWindowMinimised(pid: pid_t) { minimisedAt[pid] = .now }

/// `window` has gone, and its app may have none left: closed from a menu, with a shortcut or a middle click on its only
/// tab, or by typing `exit`. The red button, a tab's × and ⌘W are seen as they're pressed, and quit the app sooner.
/// Not a Unity editor: it closes and opens windows as it changes its layout, and quits by itself.
@MainActor
func quitAppIfItsLastWindowWent(_ window: MacWindow, from parent: NonLeafTreeNodeObject) {
    let app = window.macApp, nsApp = app.nsApp, pid = app.pid
    guard isAutolayoutOn, TrayMenuModel.shared.isEnabled, parent is TilingContainer || parent === macosMinimizedWindowsContainer, !nsApp.isTerminated,
          nsApp.activationPolicy == .regular, nsApp.bundleIdentifier != unityEditorBundleId, nsApp.bundleIdentifier != "com.apple.finder",
          nsApp.launchDate.map({ -$0.timeIntervalSinceNow > startUpTime }) ?? true,
          windowsLeft(of: app).isEmpty, wasInputRecent(), let nativeId = app.nativeWindowId(of: window.windowId)
    else { return }
    Task.startUnstructured { @MainActor in
        let start = ContinuousClock.now
        while start.duration(to: .now) < timeForAnotherWindow {
            try await Task.sleep(for: .milliseconds(300))
            if nsApp.isTerminated || nsApp.isHidden || !windowsLeft(of: app).isEmpty { return }
        }
        // Only gone from the app's list (another Space), not from the screen, or not known: left alone.
        // Nor if one was minimised just now: an app can stop listing it, which looks the same.
        guard isWindowServerOrderedIn(nativeId) != true, minimisedAt[pid].map({ $0.duration(to: .now) > .seconds(10) }) ?? true,
              await Task.detached(operation: { hasNoWindow(pid, ifNoAnswer: false) }).value,
              TrayMenuModel.shared.isEnabled, !nsApp.isTerminated, !nsApp.isHidden, windowsLeft(of: app).isEmpty
        else { return }
        quitClosedApp(nsApp, pid: pid, lastWindow: nativeId, cause: "closed")
    }
}

@MainActor
private func windowsLeft(of app: MacApp) -> [MacWindow] {
    MacWindow.allWindows.filter { $0.macApp === app && $0.lifeStatus != .dead && !($0.parent is MacosPopupWindowsContainer) }
}

private func wasInputRecent() -> Bool {
    [CGEventType.keyDown, .leftMouseDown, .leftMouseUp, .rightMouseDown, .otherMouseDown].contains {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) < recentInput
    }
}
