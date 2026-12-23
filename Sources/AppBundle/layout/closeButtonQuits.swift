import AppKit
import Common
import os

// ---------- Frame animation patch: the red button quits an app with its last window ----------
// Closing a window with its red button leaves its app running in plenty of cases: most Mac apps stay open with no
// windows, and some (Electron apps like Slack and Claude, Fork) only hide the window. A click on a window's red button
// that leaves its app with no window at all (none showing, minimised or in full screen), or that hides the whole app
// (as Unity Hub's does), now quits the app, as if Quit had been chosen: it can still ask about unsaved work. So does a
// click on the close button of a browser window's only tab (Brave, Chrome), which closes the window too, and ⌘W on
// any app's last window. When a browser's web app quits (YouTube), a browser left with no window goes too. A window that doesn't close (a "save changes?" sheet) quits nothing. Finder is left running, Unity Hub too
// while a Unity editor is open (quitting the Hub closes them), a browser while one of its installed web apps is
// (quitting Brave closes its YouTube Music), and with Window Tiler disabled the red button is macOS's alone.

struct PressedCloseButton: Sendable {
    let pid: pid_t
    let windowId: UInt32
    /// When the button was pressed (when it was looked for, straight after), and how many presses there had been.
    var pressedAt: ContinuousClock.Instant = .now
    var pressNumber = pressCount.withLock { $0 }
    /// Whether the press was seen to be on a close button. If not, it was along the top of a browser's window, where
    /// the tabs are, and only counts if the window goes.
    var isOnButton = true
}

/// Mouse presses counted, so a window or app coming back can be told to be the user's doing or not.
private let pressCount = OSAllocatedUnfairLock(initialState: 0)

func mousePressCount() -> Int { pressCount.withLock { $0 } }

/// When each app last hid itself (NSWorkspace's notice, by pid). The main thread can be held up for a second by a busy
/// app, and an app can hide and be shown again in that time: by the time it's looked at, it has never been hidden.
@MainActor private var hiddenAt: [pid_t: ContinuousClock.Instant] = [:]

/// When ⌘H was last pressed: the app that hides then was hidden by hand, and isn't done with. (⌘W closing one tab of
/// several, then ⌘H, quit the app.)
@MainActor private var commandHPressedAt: ContinuousClock.Instant? = nil

@MainActor
func noteCommandH() { commandHPressedAt = .now }

/// From GlobalObserver, as an app hides.
@MainActor
func noteAppHid(_ app: NSRunningApplication) {
    hiddenAt[app.processIdentifier] = .now
}

/// The red button pressed by the mouse button that's down, found while it's still there: by the time the button is
/// let go, the window may be gone. Set from the press tap's thread, taken on the main actor when the button is let go.
private let closeButtonUnderPress = OSAllocatedUnfairLock<(at: CGPoint, lookup: Task<PressedCloseButton?, Never>)?>(initialState: nil)

/// Whether presses reach the lookup from the tap below. If the tap couldn't be made, GlobalObserver's press monitor
/// starts it instead, which a busy main thread can hold up.
private let isCloseButtonTapOn = OSAllocatedUnfairLock(initialState: false)

/// Presses are watched by an event tap on a thread of its own, which looks for a red button under each one the moment
/// it arrives. GlobalObserver's monitors run on the main thread, which a refresh can hold for a few hundred
/// milliseconds: a press that brings another app forward (the usual way to close a second Brave's window) starts one.
/// By the time the monitor had the press, a quick click had closed the window, nothing was found under it, and the app
/// was left running.
@MainActor
func initCloseButtonTap() {
    guard isAutolayoutOn else { return }
    let thread = Thread {
        let mask = CGEventMask(1 << CGEventType.leftMouseDown.rawValue)
        guard let tap = unsafe CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                                 eventsOfInterest: mask, callback: closeButtonTapCallback, userInfo: nil)
        else {
            logAnimated("red button: no event tap, so presses are looked at from the main thread")
            return
        }
        unsafe closeButtonTap = tap
        CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        isCloseButtonTapOn.withLock { $0 = true }
        CFRunLoopRun()
    }
    thread.name = "Red button tap"
    thread.start()
}

// Only touched on the tap's thread.
nonisolated(unsafe) private var closeButtonTap: CFMachPort? = nil

private func closeButtonTapCallback(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent, _ refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap = unsafe closeButtonTap { CGEvent.tapEnable(tap: tap, enable: true) }
        case .leftMouseDown:
            pressCount.withLock { $0 += 1 }
            let at = event.location
            let lookup = startCloseButtonLookup(at: at, pressedAt: ProcessInfo.processInfo.systemUptime)
            closeButtonUnderPress.withLock { $0 = (at, lookup) }
        default:
            break
    }
    return unsafe Unmanaged.passUnretained(event)
}

/// From GlobalObserver's press monitor: starts the lookup there only when the tap isn't running.
func noteMouseDownWithoutCloseButtonTap(at point: Point, pressedAt: TimeInterval) {
    guard !isCloseButtonTapOn.withLock({ $0 }) else { return }
    pressCount.withLock { $0 += 1 }
    let at = CGPoint(x: point.x, y: point.y)
    let lookup = startCloseButtonLookup(at: at, pressedAt: pressedAt)
    closeButtonUnderPress.withLock { $0 = (at, lookup) }
}

/// Starts looking for a red button under a press the moment it arrives.
private func startCloseButtonLookup(at point: CGPoint, pressedAt: TimeInterval) -> Task<PressedCloseButton?, Never> {
    Task.detached {
        let found = closeButton(at: point)
        let late = Int((ProcessInfo.processInfo.systemUptime - pressedAt) * 1000)
        let button = found.flatMap { $0.isOnButton ? $0 : nil }
        if button != nil || late > 150 {
            logAnimated("red button: lookup done \(late) ms after the press, found \(button.map { "window \($0.windowId)" } ?? "none")")
        }
        return found
    }
}

@MainActor
func quitAppIfCloseButtonClosedItsLastWindow(at point: Point) {
    guard let press = closeButtonUnderPress.withLock({ press in defer { press = nil }; return press }),
          isAutolayoutOn, TrayMenuModel.shared.isEnabled
    else { return }
    // A click, not a press that slid off the button (which macOS takes as cancelled).
    guard abs(press.at.x - point.x) + abs(press.at.y - point.y) < 6 else {
        let moved = Int(abs(press.at.x - point.x) + abs(press.at.y - point.y))
        if isAnimatedLogOn {
            Task.startUnstructured { if await press.lookup.value?.isOnButton == true { logAnimated("red button: the press moved \(moved) pt before it was let go") } }
        }
        return
    }
    Task.startUnstructured { @MainActor in
        guard let pressed = await press.lookup.value else { return }
        if pressed.isOnButton {
            try await quitAppOnceItsWindowHasGone(pressed, cause: "red button")
        } else if try await hasGoneSoon(pressed.windowId) {
            try await quitAppOnceItsWindowHasGone(pressed, cause: "tab close button")
        }
    }
}

/// Whether a window goes (not merely minimised) within a second and a half. Asked of the window server, not the app,
/// which costs next to nothing: every click on a browser's tabs comes here.
@MainActor
private func hasGoneSoon(_ windowId: UInt32) async throws -> Bool {
    let start = ContinuousClock.now
    while start.duration(to: .now) < .milliseconds(1500) {
        try await Task.sleep(for: .milliseconds(150))
        let window = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowId) as? [[String: Any]]
        if window?.isEmpty != false { return true }
    }
    return false
}

/// Quits the app whose window `pressed` names once that window has closed and left the app with none, as if Quit had
/// been chosen. `cause` (what closed the window) starts each line it logs.
@MainActor
private func quitAppOnceItsWindowHasGone(_ pressed: PressedCloseButton, cause: String) async throws {
    guard let nsApp = NSRunningApplication(processIdentifier: pressed.pid), nsApp.activationPolicy == .regular,
          nsApp.bundleIdentifier != "com.apple.finder",
          let app = MacApp.allAppsMap[pressed.pid] ?? MacApp.allAppsMap.values.first(where: { $0.nsApp == nsApp })
    else {
        logAnimated("\(cause): window=\(pressed.windowId) pid=\(pressed.pid) isn't an app that gets quit, or isn't tracked")
        return
    }
    // Looked at every 150 ms: quit once the window has gone and nothing has taken its place (another window, a tab
    // coming forward) for 400 ms. A window still there after 1.5 s asked something first, or wouldn't close.
    let start = ContinuousClock.now
    var goneSince: ContinuousClock.Instant? = nil
    while true {
        try await Task.sleep(for: .milliseconds(150))
        guard TrayMenuModel.shared.isEnabled, !nsApp.isTerminated else { return }
        // An app that hides itself instead of closing its last window (Unity Hub) is done with it too, except
        // Unity Hub while an editor runs: quitting the Hub closes the editors it opened.
        let hidItself = nsApp.isHidden || hiddenAt[app.pid].map { $0 >= pressed.pressedAt } == true
        if hidItself {
            if commandHPressedAt.map({ $0 >= pressed.pressedAt }) == true { return }
            if nsApp.bundleIdentifier == "com.unity3d.unityhub",
               !NSRunningApplication.runningApplications(withBundleIdentifier: unityEditorBundleId).isEmpty
            {
                logAnimated("\(cause): Unity Hub hid itself, but an editor is open, so it's left running until the last editor quits")
                keepHidden(nsApp, after: pressed)
                return
            }
            break
        }
        try await app.refreshWindowsNow()
        let windows = MacWindow.allWindows.filter { $0.macApp === app && $0.lifeStatus != .dead }
        let closed = windows.first { app.nativeWindowId(of: $0.windowId) == pressed.windowId }
        if closed?.lifeStatus == .alive {
            if start.duration(to: .now) < .milliseconds(1500) { continue }
            logAnimated("\(cause): window=\(pressed.windowId) of \(nsApp.localizedName ?? "?") still there after 1.5 s")
            if nsApp.bundleIdentifier == unityEditorBundleId { quitHiddenUnityHubOnceEditorsAreGone(cause: cause) }
            return
        }
        let others = windows.filter { $0 !== closed && !($0.parent is MacosPopupWindowsContainer) }
        if !others.isEmpty {
            logAnimated("\(cause): \(nsApp.localizedName ?? "?") still has " + others.map { "\($0.windowId) (\(type(of: $0.parent)), \($0.lifeStatus))" }.joined(separator: ", "))
            return
        }
        let gone = goneSince ?? .now
        goneSince = gone
        if gone.duration(to: .now) >= .milliseconds(400) { break }
    }
    let webApps = runningWebApps(of: nsApp, pid: app.pid)
    if !webApps.isEmpty {
        logAnimated("\(cause): window=\(pressed.windowId) was the last of \(nsApp.localizedName ?? "?"), but its web apps \(webApps.joined(separator: ", ")) are open, so it's left running")
        return
    }
    logAnimated("\(cause): window=\(pressed.windowId) was the last of \(nsApp.localizedName ?? "?"); quitting it")
    nsApp.terminate()
}

let unityEditorBundleId = "com.unity3d.UnityEditor5.x"

/// Unity Hub, hidden by its own red button, could be shown again straight away: a press on the red button of a Hub
/// that isn't in front brings it forward too, and with a Unity editor busy, that can finish after the Hub has hidden,
/// showing it again. The red button seemed to do nothing until it was pressed a second time (with the Hub in front by
/// then). For two seconds after the press, a Hub that comes back with no other press in between is hidden again.
@MainActor
private func keepHidden(_ nsApp: NSRunningApplication, after pressed: PressedCloseButton) {
    Task.startUnstructured { @MainActor in
        while pressed.pressedAt.duration(to: .now) < .seconds(2) {
            try await Task.sleep(for: .milliseconds(100))
            if nsApp.isTerminated || pressCount.withLock({ $0 }) != pressed.pressNumber { return }
            if !nsApp.isHidden {
                logAnimated("red button: \(nsApp.localizedName ?? "?") was shown again with no press since; hiding it again")
                nsApp.hide()
            }
        }
    }
}

/// Where a Chromium browser keeps its data when it isn't started with a --user-data-dir of its own: the folder its
/// Info.plist names (a copy of Brave for one profile has its own), or else its maker's usual one. nil for other apps.
@MainActor
private func chromiumDefaultDataDir(of browser: NSRunningApplication) -> String? {
    guard isChromiumBrowser(browser), let id = browser.bundleIdentifier else { return nil }
    let named = browser.bundleURL.flatMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "CrProductDirName") as? String }
    let folder = named ?? (KnownBundleId(chromiumId: id) == .chrome ? "Google/Chrome" : "BraveSoftware/Brave-Browser")
    return NSHomeDirectory() + "/Library/Application Support/" + folder
}

/// Whether `app` is Brave or Chrome, or a copy of one with an id of its own, and not a web app installed from it.
private func isChromiumBrowser(_ app: NSRunningApplication) -> Bool {
    app.bundleIdentifier.map { KnownBundleId(chromiumId: $0) != nil && !$0.contains(".app.") } ?? false
}

/// The names of the installed web apps (YouTube, YouTube Music) running from a Chromium browser's data folder. Each runs
/// as an app of its own (the browser's id, then `.app.<id>`), but the browser draws its windows, so quitting the browser
/// closes them too. A copy of the browser started with another --user-data-dir (a Brave profile app) has web apps of
/// its own, told apart by the data folder in each one's Info.plist; one whose folder can't be read is counted.
@MainActor
private func runningWebApps(of browser: NSRunningApplication, pid: pid_t) -> [String] {
    guard let browserId = browser.bundleIdentifier, let defaultDataDir = chromiumDefaultDataDir(of: browser) else { return [] }
    let dataDir = URL(fileURLWithPath: userDataDir(of: pid) ?? defaultDataDir).standardizedFileURL.path
    return NSWorkspace.shared.runningApplications.filter { webApp in
        guard !webApp.isTerminated, webApp.bundleIdentifier?.hasPrefix(browserId + ".app.") == true else { return false }
        // "<data folder>/<profile>/Web Applications/_crx_<id>"
        return webAppDataDir(webApp.bundleURL).map { $0.hasPrefix(dataDir + "/") } ?? true
    }.map { $0.localizedName ?? $0.bundleIdentifier ?? "?" }
}

private func webAppDataDir(_ webApp: URL?) -> String? {
    (webApp.flatMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "CrAppModeUserDataDir") as? String })
        .map { URL(fileURLWithPath: $0).standardizedFileURL.path }
}

/// From GlobalObserver, as an app quits. A web app (YouTube) opened on its own starts its browser in the background,
/// with no window and no icon, and that stays when the web app quits. macOS counts the browser as the web app's child,
/// and keeps the web app listed as running, with its Dock icon, for as long as the browser runs. So a browser left with
/// no window and no other web app open is quit as well, and so is one whose own last window was closed while the web
/// app was still open.
@MainActor
func quitBrowserLeftByWebApp(bundleId: String?, bundleUrl: URL?) {
    guard isAutolayoutOn, TrayMenuModel.shared.isEnabled,
          let bundleId, let browserId = browserId(ofWebApp: bundleId)
    else { return }
    let webAppDataDir = webAppDataDir(bundleUrl)
    Task.startUnstructured { @MainActor in
        // Looked at twice: it can be busy closing the web app's window. Not at once: a web app that restarts itself is back
        // by then.
        for wait in [1000, 3000] {
            try await Task.sleep(for: .milliseconds(wait))
            for browser in NSRunningApplication.runningApplications(withBundleIdentifier: browserId) where !browser.isTerminated {
                let pid = browser.processIdentifier
                guard let defaultDataDir = chromiumDefaultDataDir(of: browser) else { continue }
                let dataDir = URL(fileURLWithPath: userDataDir(of: pid) ?? defaultDataDir).standardizedFileURL.path
                guard webAppDataDir?.hasPrefix(dataDir + "/") != false, runningWebApps(of: browser, pid: pid).isEmpty else { continue }
                let isInBackground = browser.activationPolicy == .prohibited
                guard await Task.detached(operation: { hasNoWindow(pid, ifNoAnswer: isInBackground) }).value else { continue }
                logAnimated("\(bundleId) quit and left \(browser.localizedName ?? browserId) pid=\(pid) running with no window; quitting it")
                browser.terminate()
            }
        }
    }
}

/// The id of the Brave or Chrome (or copy of one) that a web app was installed from, by the web app's own id. nil for
/// any other app.
func browserId(ofWebApp bundleId: String) -> String? {
    guard let dot = bundleId.range(of: ".app."), case let browserId = String(bundleId[..<dot.lowerBound]),
          KnownBundleId(chromiumId: browserId) != nil
    else { return nil }
    return browserId
}

/// Whether the app `pid` has no window at all, minimised ones included.
private func hasNoWindow(_ pid: pid_t, ifNoAnswer: Bool) -> Bool {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.5)
    var value: CFTypeRef?
    guard unsafe AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success else { return ifNoAnswer }
    return (value as? [AXUIElement])?.isEmpty ?? ifNoAnswer
}

/// From GlobalObserver, as an app quits. However the last Unity editor goes (its red button, ⌘Q, a crash), a Unity Hub
/// with no window showing is quit after it: it hid itself when it opened the editor, or its red button was pressed
/// while an editor was open, and otherwise stayed running in the background (in the Dock, with its licensing client).
@MainActor
func quitUnityHubIfLastEditorQuit(bundleId: String?) {
    guard TrayMenuModel.shared.isEnabled, bundleId == unityEditorBundleId else { return }
    quitHiddenUnityHubOnceEditorsAreGone(cause: "a Unity editor quit")
}

/// A Unity editor's red button on its main window quits the editor by itself (after asking about unsaved scenes), but
/// Unity Hub, which hid itself when it opened the editor, stays running in the Dock. Once the last editor has gone,
/// a Hub with no window showing is quit too.
@MainActor
private func quitHiddenUnityHubOnceEditorsAreGone(cause: String) {
    Task.startUnstructured { @MainActor in
        for _ in 0 ..< 120 { // up to a minute, for a save dialog
            if NSRunningApplication.runningApplications(withBundleIdentifier: unityEditorBundleId).isEmpty { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        guard NSRunningApplication.runningApplications(withBundleIdentifier: unityEditorBundleId).isEmpty,
              let hub = NSRunningApplication.runningApplications(withBundleIdentifier: "com.unity3d.unityhub").first
        else { return }
        let onScreen = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        let isHubShowing = !hub.isHidden && onScreen.contains { info in
            (info[kCGWindowOwnerPID as String] as? Int).map { pid_t($0) } == hub.processIdentifier &&
                (info[kCGWindowLayer as String] as? Int) == 0 &&
                ((info[kCGWindowBounds as String] as? [String: Any]).flatMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) }?.height ?? 0) > 100
        }
        if isHubShowing { return }
        logAnimated("\(cause): the last Unity editor has gone and Unity Hub shows no window; quitting it")
        hub.terminate()
    }
}

/// How far from its window's top corner a red button can be, and how far down a browser's tabs run. Anywhere else a
/// press isn't on either, and the window's app, which is busy with the press itself, isn't asked what's there.
private let closeButtonReach = CGSize(width: 120, height: 60)

/// The window whose red button is at `point`, if that's what is there. Asked of that window's app only, quickly. In
/// Brave or Chrome, a press anywhere along the top gives its window too (`isOnButton` false), as it may be on the
/// close button of the only tab. The browser isn't asked: its first answer can come after a quick click has closed the
/// window, and Brave 159 names an empty group over its tabs instead of the button.
private func closeButton(at point: CGPoint) -> PressedCloseButton? {
    // The frontmost ordinary window under the point.
    let windows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
    var frame = CGRect.zero
    guard let window = windows.first(where: { info in
        guard (info[kCGWindowLayer as String] as? Int) == 0,
              let bounds = (info[kCGWindowBounds as String] as? [String: Any]).flatMap({ CGRect(dictionaryRepresentation: $0 as CFDictionary) })
        else { return false }
        frame = bounds
        return bounds.contains(point)
    }),
        let pid = (window[kCGWindowOwnerPID as String] as? Int).map({ pid_t($0) }), pid != myPid,
        let windowId = (window[kCGWindowNumber as String] as? Int).map({ UInt32($0) })
    else { return nil }
    guard point.y - frame.minY <= closeButtonReach.height else { return nil }
    // (At the right in an app laid out from right to left.)
    if min(point.x - frame.minX, frame.maxX - point.x) <= closeButtonReach.width {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        var element: AXUIElement?
        if AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &element) == .success, let element,
           axString(element, kAXSubroleAttribute) == "AXCloseButton"
        {
            return PressedCloseButton(pid: pid, windowId: windowId)
        }
    }
    guard let nsApp = NSRunningApplication(processIdentifier: pid), isChromiumBrowser(nsApp) else { return nil }
    return PressedCloseButton(pid: pid, windowId: windowId, isOnButton: false)
}

private func tabCount(in tabStrip: AXUIElement) -> Int {
    axChildren(tabStrip).count { axString($0, kAXSubroleAttribute) == "AXTabButton" }
}

// ---------- ⌘W on an app's last window ----------

/// Starts looking, the moment ⌘W arrives, for the front window of `app` while it's still there. nil if it's a browser
/// window with more than one tab: ⌘W closes only one of them. (In another app with tabs, the window is seen to stay.)
func startCommandWLookup(in app: NSRunningApplication) -> Task<PressedCloseButton?, Never> {
    let frontPid = app.processIdentifier, bundleId = app.bundleIdentifier, isBrowser = isChromiumBrowser(app)
    return Task.detached {
        let windows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        guard let window = windows.first(where: { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0, let pid = (info[kCGWindowOwnerPID as String] as? Int).map({ pid_t($0) }) else { return false }
            return pid == frontPid || bundleId != nil && NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == bundleId
        }),
            let pid = (window[kCGWindowOwnerPID as String] as? Int).map({ pid_t($0) }),
            let windowId = (window[kCGWindowNumber as String] as? Int).map({ UInt32($0) })
        else { return nil }
        if isBrowser, let tabs = tabCountOfFocusedWindow(of: pid), tabs > 1 { return nil }
        return PressedCloseButton(pid: pid, windowId: windowId)
    }
}

@MainActor
func quitAppIfCommandWClosedItsLastWindow(_ lookup: Task<PressedCloseButton?, Never>) {
    guard isAutolayoutOn, TrayMenuModel.shared.isEnabled else { return }
    Task.startUnstructured { @MainActor in
        guard let pressed = await lookup.value else { return }
        try await quitAppOnceItsWindowHasGone(pressed, cause: "⌘W")
    }
}

/// How many tabs the focused window of `pid` has, from its tab strip, or nil if no tab strip was found. The page
/// itself isn't looked through: tabs in it are the page's.
private func tabCountOfFocusedWindow(of pid: pid_t) -> Int? {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.3)
    guard let window = axElement(app, kAXFocusedWindowAttribute) else { return nil }
    var queue = [window]
    var looked = 0
    while !queue.isEmpty, looked < 300 {
        let element = queue.removeFirst()
        looked += 1
        switch axString(element, kAXRoleAttribute) {
            case "AXTabGroup": return tabCount(in: element)
            case "AXWebArea": continue
            default: queue += axChildren(element)
        }
    }
    return nil
}

private func axString(_ element: AXUIElement, _ attribute: String) -> String? {
    var value: CFTypeRef?
    guard unsafe AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
    return value as? String
}

private func axElement(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
    var value: CFTypeRef?
    guard unsafe AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success, let value,
          CFGetTypeID(value) == AXUIElementGetTypeID()
    else { return nil }
    return (value as! AXUIElement)
}

private func axChildren(_ element: AXUIElement) -> [AXUIElement] {
    var value: CFTypeRef?
    guard unsafe AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success else { return [] }
    return (value as? [AXUIElement]) ?? []
}
