import AppKit
import Common

// Potential alternative implementation
// https://github.com/swiftlang/swift-evolution/blob/main/proposals/0392-custom-actor-executors.md
// (only available since #macos14)
final class MacApp: AbstractApp {
    /*conforms*/ let pid: Int32
    /*conforms*/ let rawAppBundleId: String?
    let appId: KnownBundleId?
    let nsApp: NSRunningApplication
    private let axApp: ThreadGuardedValue<AXUIElement>
    private let appAxSubscriptions: ThreadGuardedValue<[AxSubscription]> // keep subscriptions in memory
    private let windows: ThreadGuardedValue<[UInt32: AxWindow]> = .init([:])
    private let frameAnimator: ThreadGuardedValue<FrameAnimator> = .init(FrameAnimator()) // frame animation patch
    @MainActor private var demotedTabs: [OpaqueWindowId: CFAbsoluteTime] = [:] // frame animation patch
    /// Frame animation patch: windows that were taken for a tab sent to the back, but were still listed by their app a
    /// second later, so are windows of their own (see applyWindowStatuses).
    @MainActor private var windowsNotTabs: Set<OpaqueWindowId> = []
    private var windowsCount = 0
    @MainActor private(set) var videoWindows: Set<UInt32> = [] // frame animation patch: see videoWindow.swift
    var lastFocusedNativeWindowOpaqueId: OpaqueWindowId? = nil
    private var thread: Thread?
    private var setFrameJobs: [OpaqueWindowId: RunLoopJob] = [:]
    private var windowIdMapping = BiDictionary<OpaqueWindowId, UInt32>()
    @MainActor private static var focusJob: RunLoopJob? = nil

    /*conforms*/ var name: String? { nsApp.localizedName }
    /*conforms*/ var execPath: String? { nsApp.executableURL?.path }
    /*conforms*/ var bundlePath: String? { nsApp.bundleURL?.path }

    // todo think if it's possible to integrate this global mutable state into the app object
    //      and make deinitialization automatic in deinit
    @MainActor static var allAppsMap: [pid_t: MacApp] = [:]
    @MainActor private static var wipPids: [pid_t: AwaitableOneTimeBroadcastLatch] = [:]

    private init(
        _ nsApp: NSRunningApplication,
        _ pid: pid_t, // frame animation patch: not always nsApp's own (see getOrRegister)
        _ axApp: AXUIElement,
        _ axSubscriptions: [AxSubscription],
        _ thread: Thread,
    ) {
        self.nsApp = nsApp
        self.axApp = .init(axApp)
        self.pid = pid
        self.rawAppBundleId = nsApp.bundleIdentifier
        // Frame animation patch: a browser's installed web apps (YouTube, YouTube Music) run under ids of their own, but
        // their windows are the browser's and need the same handling (picture-in-picture, the tab-drag exemptions). So do
        // those of a copy of the browser with an id of its own (Brave Business).
        self.appId = nsApp.bundleIdentifier.flatMap { id in
            KnownBundleId(rawValue: id) ?? KnownBundleId(chromiumId: id)
        }
        assert(!axSubscriptions.isEmpty)
        self.appAxSubscriptions = .init(axSubscriptions)
        self.thread = thread
    }

    @MainActor @discardableResult static func getOrRegister(_ nsApp: NSRunningApplication) async throws -> MacApp? {
        // Don't perceive any of the lock screen windows as real windows
        // Otherwise, false positive ax notifications might trigger that lead to gcWindows
        if nsApp.bundleIdentifier == lockScreenAppBundleId { return nil }
        // Frame animation patch: an app that restarts itself while starting up (LibreOffice on its first run) can stay
        // in the running-apps list with a process id of -1, which no accessibility call reaches, so none of its windows
        // would ever be managed. macOS hands back that same entry when asked for the real process id, so the id is
        // looked up from the process running the app's executable and used in place of the entry's own.
        guard let pid = nsApp.processIdentifier > 0 ? nsApp.processIdentifier : realPid(of: nsApp) else { return nil }
        // AX requests crash if you send them to yourself
        if pid == myPid { return nil }

        if let existing = allAppsMap[pid] { return existing }
        try checkCancellation(.cancellable)
        if let wip = wipPids[pid] {
            try await wip.await(.cancellable)
            return allAppsMap[pid]
        }
        let wip = AwaitableOneTimeBroadcastLatch()
        wipPids[pid] = wip

        let thread = Thread {
            $axTaskLocalAppThreadToken.withValue(AxAppThreadToken(pid: pid, idForDebug: nsApp.idForDebug)) {
                let axApp = AXUIElementCreateApplication(pid)
                let handlers: HandlerToNotifKeyMapping = unsafe [
                    (refreshObs, [kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification] + (experimentalNativeTabs ? [kAXMainWindowChangedNotification] : [])),
                ]
                let job = RunLoopJob(.cancellable)
                let subscriptions = (try? unsafe AxSubscription.bulkSubscribe(pid, axApp, job, handlers)) ?? []
                let isGood = !subscriptions.isEmpty
                let app = isGood ? MacApp(nsApp, pid, axApp, subscriptions, Thread.current) : nil

                let appAxSubscriptionsThreadGuarded = app?.appAxSubscriptions
                let windowsThreadGuarded = app?.windows
                let frameAnimatorThreadGuarded = app?.frameAnimator
                let axAppThreadGuarded = app?.axApp

                Task.startUnstructured { @MainActor in
                    allAppsMap[pid] = app
                    wipPids[pid] = nil
                    await wip.signalToAll()
                }
                if isGood {
                    CFRunLoopRun()

                    // Destroy AX objects in reverse order of their creation
                    frameAnimatorThreadGuarded?.threadGuarded.stopAll()
                    frameAnimatorThreadGuarded?.destroy()
                    appAxSubscriptionsThreadGuarded?.destroy()
                    windowsThreadGuarded?.destroy()
                    axAppThreadGuarded?.destroy()
                }
            }
        }
        thread.name = "AxAppThread \(nsApp.idForDebug)"
        thread.start()

        try await wip.await(.cancellable)
        return allAppsMap[pid]
    }

    func nativeWindowId(of windowId: OpaqueWindowId) -> UInt32? { experimentalNativeTabs ? windowIdMapping.forward[windowId] : UInt32.init(windowId.rawId) }

    func opaqueWindowId(of nativeWindowId: UInt32) -> OpaqueWindowId? { experimentalNativeTabs ? windowIdMapping.backward[nativeWindowId] : OpaqueWindowId(UInt64(nativeWindowId)) }

    @MainActor private func getOrRegisterOpaqueWindowId(_ nativeWindowId: UInt32) -> OpaqueWindowId {
        if !experimentalNativeTabs { return OpaqueWindowId(UInt64(nativeWindowId)) }
        if let existing = windowIdMapping.backward[nativeWindowId] { return existing }
        let windowId = OpaqueWindowId.nextUniqId()
        windowIdMapping.put(windowId, nativeWindowId)
        return windowId
    }

    func closeAndUnregisterAxWindow(_ windowId: OpaqueWindowId) {
        if serverArgs.isReadOnly { return }
        setFrameJobs.removeValue(forKey: windowId)?.cancel()
        dropResizeStandIn(windowId) // frame animation patch
        guard let nativeWindowId = nativeWindowId(of: windowId) else { return }
        _ = withWindowAsync(windowId, .cancellable) { [windows, frameAnimator] window, job in
            frameAnimator.threadGuarded.stop(nativeWindowId) // frame animation patch
            guard let closeButton = window.getIndividual(Ax.closeButtonAttr).valueOrNil else { return }
            if AXUIElementPerformAction(closeButton.cast, kAXPressAction as CFString) == .success {
                windows.threadGuarded.removeValue(forKey: nativeWindowId)
            }
        }
    }

    func getAxSize(_ windowId: OpaqueWindowId, _ cm: CancellationMode) async throws -> CGSize? {
        try await withWindow(windowId, cm) { window, job in
            window.getIndividual(Ax.sizeAttr).valueOrNil
        }
    }

    // todo merge together with detectNewWindows
    func getFocusedWindow(_ cm: CancellationMode) async throws -> Window? {
        guard let thread else { return nil }
        // Frame animation patch: every session asks the frontmost app for its focused window before anything else, so a
        // busy frontmost app (a Unity editor compiling) cost each session a second here too. It's asked briefly in the
        // same way as for its window list (see RefreshPatience).
        let patience = RefreshPatience.forApp(lastNoAnswer: lastNoAnswer, now: CFAbsoluteTimeGetCurrent())
        let listTimeout = patience.listTimeout
        let answer = try await thread.runInLoop(cm, ifStartedWithin: patience.startWithin) { @Sendable [pid, axApp, windows] job -> ResOrTimeout<UInt32?> in
            if let listTimeout { AXUIElementSetMessagingTimeout(axApp.threadGuarded, listTimeout) }
            let focused = axApp.threadGuarded.getIndividual(Ax.focusedWindowAttr)
            if listTimeout != nil { AXUIElementSetMessagingTimeout(axApp.threadGuarded, axMessagingTimeout) }
            return switch focused {
                case .succ(let it): .succ(try windows.threadGuarded.getOrRegisterAxWindow(windowId: it.windowId, it.ax.cast, pid, job)?.windowId)
                case .fail: .succ(nil)
                case .timeout: .timeout
            }
        } ?? .timeout
        noteAnswer(answer, patience)
        switch answer {
            case .succ(let nativeWindowId?):
                return try await MacWindow.getOrRegister(windowId: getOrRegisterOpaqueWindowId(nativeWindowId), macApp: self)
            case .succ(nil):
                return nil
            case .timeout:
                // A busy app can't move its own focus, so after a brief question its focused window is taken to be as it
                // was. (After the full wait it's nil, as it always was.)
                guard patience == .brief, let id = lastFocusedNativeWindowOpaqueId,
                      let window = MacWindow.allWindowsMap[id], window.macApp === self else { return nil }
                return window
        }
    }

    @MainActor func nativeFocus(_ windowId: OpaqueWindowId) {
        if serverArgs.isReadOnly { return }
        MacApp.focusJob?.cancel()
        // Performance optimization. If possible avoid doing AX requests
        // (important for apps which are slow at responding even such basic AX requests. E.g. Godot)
        // Beware of the macOS bug.
        if (!NSScreen.screensHaveSeparateSpaces || globalUnsortedMonitorInfos.count == 1) &&
            (lastFocusedNativeWindowOpaqueId == windowId || windowsCount == 1)
        {
            if #available(macOS 14, *) {
                nsApp.activate()
            } else {
                // Deprecated since #macos14
                nsApp.activate(options: .activateIgnoringOtherApps)
            }
        } else {
            MacApp.focusJob = withWindowAsync(windowId, .cancellable) { [nsApp] window, job in
                // Raise firstly to make sure that by the time we activate the app, the window would be already on top
                window.set(Ax.isMainAttr, true)
                AXUIElementPerformAction(window, kAXRaiseAction as CFString)
                if #available(macOS 14, *) {
                    nsApp.activate()
                } else {
                    // Deprecated since #macos14
                    nsApp.activate(options: .activateIgnoringOtherApps)
                }
            }
        }
    }

    func setAxFrame(_ windowId: OpaqueWindowId, _ topLeft: Point?, _ size: CGSize?, growFrom: Rect? = nil, slidesDuringDrag: Bool = false) {
        setFrameJobs.removeValue(forKey: windowId)?.cancel()
        // Frame animation patch: full layout frames (position and size) go to the per-app FrameAnimator, which decides
        // whether to slide or jump. Everything else first finishes any running slide, then applies as upstream does.
        let duration = frameAnimationDuration
        guard let nativeWindowId = nativeWindowId(of: windowId) else { return }
        // Frame animation patch: a slide that resizes the window is shown by a picture of it (resizeStandIn.swift).
        // Not a new window that's still out of sight and isn't growing in: it's brought back first (below), and slides
        // from there, not from where it was hidden.
        let isHiddenNewWindow = growFrom == nil && NewWindowParking.shared.isParked(nativeWindowId)
        if duration > 0, let topLeft, let size, !isHiddenNewWindow {
            let target = Rect(topLeftX: topLeft.x, topLeftY: topLeft.y, width: size.width, height: size.height)
            if slideWithResizeStandIn(self, windowId, nativeId: nativeWindowId, to: target, duration: duration,
                                      isPlainSlide: growFrom == nil && !slidesDuringDrag)
            {
                return
            }
        } else {
            forgetResizeStandInTarget(windowId)
        }
        finishResizeStandIn(windowId)
        setFrameJobs[windowId] = withWindowAsync(windowId, .cancellable) { [axApp, frameAnimator, pid] window, job in
            // Frame animation patch: a new window out of sight (newWindowParking.swift) is Window Tiler's to place from
            // its first frame on. Unless it grows into its tile from a strip, it's put back where its app put it first.
            if let appPut = NewWindowParking.shared.take(nativeWindowId),
               growFrom == nil || duration <= 0 || topLeft == nil || size == nil || isLeftMouseButtonPressed
            {
                try? disableAnimations(app: axApp.threadGuarded, job) {
                    window.set(Ax.topLeftCornerAttr, Point(x: appPut.x, y: appPut.y))
                }
            }
            if duration > 0, let topLeft, let size {
                frameAnimator.threadGuarded.animate(
                    window,
                    id: nativeWindowId,
                    to: Rect(topLeftX: topLeft.x, topLeftY: topLeft.y, width: size.width, height: size.height),
                    app: axApp.threadGuarded,
                    pid: pid,
                    duration: duration,
                    growFrom: growFrom,
                    slidesDuringDrag: slidesDuringDrag,
                )
                return
            }
            frameAnimator.threadGuarded.finish(nativeWindowId)
            try disableAnimations(app: axApp.threadGuarded, job) {
                try setFrame(window, topLeft, size, job)
            }
            // Position only = hidden in a corner. Recorded only once the move has really happened, so the first full
            // frame after it jumps instead of sliding in from the corner.
            if size == nil && topLeft != nil {
                frameAnimator.threadGuarded.markParked(nativeWindowId)
            } else if topLeft == nil {
                // A size alone is a window being floated: its tile is forgotten, or a late look puts it back there.
                frameAnimator.threadGuarded.stop(nativeWindowId)
            }
        }
    }

    func setAxFrameForTermination(_ windowId: OpaqueWindowId, _ topLeft: Point?, _ size: CGSize?) {
        setFrameJobs.removeValue(forKey: windowId)?.cancel()
        finishResizeStandIn(windowId) // frame animation patch
        let semaphore = DispatchSemaphore(value: 0)
        let nativeId = nativeWindowId(of: windowId)
        let job = withWindowAsync(windowId, .nonCancellable) { [axApp, frameAnimator] window, job in
            if let nativeId { frameAnimator.threadGuarded.stop(nativeId) }
            try? disableAnimations(app: axApp.threadGuarded, job) {
                try setFrame(window, topLeft, size, job)
            }
            semaphore.signal()
        }
        switch job.isCancelled {
            case true: return
            case false: semaphore.wait()
        }
    }

    func getAxWindowsCount(_ cm: CancellationMode) async throws -> Int? {
        try await thread?.runInLoop(cm) { [axApp] job in
            axApp.threadGuarded.getIndividual(Ax.windowsAttr).valueOrNil?.count
        }
    }

    func getAxRect(_ windowId: OpaqueWindowId, _ cm: CancellationMode) async throws -> Rect? {
        try await withWindow(windowId, cm) { window, _ in
            AppBundle::getAxRect(window: window)
        }
    }

    func getAxRectForTermination(_ windowId: OpaqueWindowId) -> Rect? {
        let future = CompletableFuture<Rect?>()
        let job = withWindowAsync(windowId, .nonCancellable) { window, _ in
            future.complete(AppBundle::getAxRect(window: window))
        }
        return switch job.isCancelled {
            case true: nil
            case false: future.blockingGet()
        }
    }

    func isWindowHeuristic(_ windowId: OpaqueWindowId, _ windowLevel: MacOsWindowLevel?, _ cm: CancellationMode) async throws -> ResOrTimeout<Bool> {
        return try await withWindow(windowId, cm) { [nsApp, axApp, appId] window, job in
            window.isWindowHeuristic(axApp: axApp.threadGuarded, appId, nsApp.activationPolicy, windowLevel)
        } ?? .succ(false)
    }

    func getAxUiElementWindowType(_ windowId: OpaqueWindowId, _ windowLevel: MacOsWindowLevel?, _ cm: CancellationMode) async throws -> ResOrTimeout<AxUiElementWindowType> {
        return try await withWindow(windowId, cm) { [nsApp, axApp, appId] window, job in
            window.getWindowType(axApp: axApp.threadGuarded, appId, nsApp.activationPolicy, windowLevel, isAppHidden: nsApp.isHidden)
        } ?? .timeout // frame animation patch: gone already, or not reachable yet. Not registered this time, rather
        // than tiled on a guess: a link-preview bubble that came and went was taken for a window and given half the
        // screen. A real window is registered on the next refresh.
    }

    func isDialogHeuristic(_ windowId: OpaqueWindowId, _ windowLevel: MacOsWindowLevel?, _ cm: CancellationMode) async throws -> ResOrTimeout<Bool> {
        try await withWindow(windowId, cm) { [appId] window, job in
            window.isDialogHeuristic(appId, windowLevel)
        } ?? .succ(false)
    }

    func setNativeFullscreen(_ windowId: OpaqueWindowId, _ value: Bool) {
        setFrameJobs.removeValue(forKey: windowId)?.cancel()
        finishResizeStandIn(windowId) // frame animation patch
        let nativeId = nativeWindowId(of: windowId)
        setFrameJobs[windowId] = withWindowAsync(windowId, .cancellable) { [frameAnimator] window, job in
            if let nativeId { frameAnimator.threadGuarded.stop(nativeId) } // frame animation patch
            window.set(Ax.isFullscreenAttr, value)
        }
    }

    func setNativeMinimized(_ windowId: OpaqueWindowId, _ value: Bool) {
        setFrameJobs.removeValue(forKey: windowId)?.cancel()
        finishResizeStandIn(windowId) // frame animation patch
        let nativeId = nativeWindowId(of: windowId)
        setFrameJobs[windowId] = withWindowAsync(windowId, .cancellable) { [frameAnimator] window, job in
            if let nativeId { frameAnimator.threadGuarded.stop(nativeId) } // frame animation patch
            window.set(Ax.minimizedAttr, value)
        }
    }

    /// Frame animation patch: ends the window's slide where it is and forgets the frame it was given, so nothing more
    /// is written to it (the user sent it into macOS full screen or minimised it).
    /// Frame animation patch: the window has closed. What was kept about its frame goes with it.
    func forgetClosedWindow(_ windowId: OpaqueWindowId) {
        dropResizeStandIn(windowId)
        guard let nativeId = nativeWindowId(of: windowId) else { return }
        // Not of one that's still there: some apps (Unity) stop listing a minimised window, so it's collected, and
        // registered again when it's restored. Its limit had to be found out afresh every time, a second or more in
        // which it lay over its neighbour.
        if windowServerRect(nativeId) == nil { WindowLeastSizes.shared.forget(pid: pid, id: nativeId) }
        _ = thread?.runInLoopAsync(job: RunLoopJob(.nonCancellable)) { [frameAnimator] _ in frameAnimator.threadGuarded.windowClosed(nativeId) }
    }

    func stopFrameAnimation(_ windowId: OpaqueWindowId) {
        finishResizeStandIn(windowId)
        guard let nativeId = nativeWindowId(of: windowId) else { return }
        _ = withWindowAsync(windowId, .cancellable) { [frameAnimator] _, _ in frameAnimator.threadGuarded.stop(nativeId) }
    }

    /// Frame animation patch: see FrameAnimator.hideUnderStandIn.
    func hideUnderResizeStandIn(_ windowId: OpaqueWindowId, at hideAt: CGPoint) {
        guard let nativeId = nativeWindowId(of: windowId) else { return }
        _ = withWindowAsync(windowId, .nonCancellable) { [frameAnimator] window, _ in
            frameAnimator.threadGuarded.hideUnderStandIn(window, id: nativeId, at: hideAt)
        }
    }

    /// Frame animation patch: see FrameAnimator.landFromStandIn.
    func landFromResizeStandIn(_ windowId: OpaqueWindowId, at target: Rect) {
        guard let nativeId = nativeWindowId(of: windowId) else { return }
        _ = withWindowAsync(windowId, .nonCancellable) { [frameAnimator] window, _ in
            frameAnimator.threadGuarded.landFromStandIn(window, id: nativeId, at: target)
        }
    }

    func dumpWindowAxInfo(windowId: OpaqueWindowId, _ cm: CancellationMode) async throws -> [String: Json] {
        try await withWindow(windowId, cm) { window, job in
            dumpAxRecursive(window, .window)
        } ?? [:]
    }

    func dumpAppAxInfo(_ cm: CancellationMode) async throws -> [String: Json] {
        try await thread?.runInLoop(cm) { [axApp] job in
            dumpAxRecursive(axApp.threadGuarded, .app)
        } ?? [:]
    }

    func getAxTitle(_ windowId: OpaqueWindowId, _ cm: CancellationMode) async throws -> String? {
        try await withWindow(windowId, cm) { window, job in
            window.getIndividual(Ax.titleAttr).valueOrNil
        }
    }

    func isMacosNativeFullscreen(_ windowId: OpaqueWindowId, _ cm: CancellationMode) async throws -> Bool? {
        try await withWindow(windowId, cm) { window, job in
            window.getIndividual(Ax.isFullscreenAttr).valueOrNil
        }
    }

    func isMacosNativeMinimized(_ windowId: OpaqueWindowId, _ cm: CancellationMode) async throws -> Bool? {
        try await withWindow(windowId, cm) { window, job in
            window.getIndividual(Ax.minimizedAttr).valueOrNil
        }
    }

    func getMacosWindowNativeState(_ windowId: OpaqueWindowId, _ cm: CancellationMode) async throws -> MacosWindowNativeState? {
        try await withWindow(windowId, cm) { window, job -> MacosWindowNativeState? in
            let (isFullscreen, isMinimized) = window.getMultiple(Ax.isFullscreenAttr, Ax.minimizedAttr)
            // Frame animation patch: no answer in time (a busy app) doesn't mean "an ordinary window". Read as that, a
            // busy app's minimised window was given a tile, and the others slid aside for a window that wasn't there.
            if case .timeout = isMinimized { return nil }
            if isFullscreen.valueOrNil == true { return .nativeFullscreen }
            if isMinimized.valueOrNil == true { return .nativeMinimized }
            return .normal
        }
    }

    /// Frame animation patch: where a minimised window will come back (minimisedWindowPlacing.swift).
    func setFrameWhileMinimised(_ windowId: OpaqueWindowId, _ rect: Rect) {
        _ = withWindowAsync(windowId, .nonCancellable) { [axApp] window, job in
            // Not one that's been restored since: that's laid out as usual.
            guard window.getIndividual(Ax.minimizedAttr).valueOrNil == true else { return }
            try disableAnimations(app: axApp.threadGuarded, job) { try setFrame(window, rect.topLeftCorner, rect.size, job) }
        }
    }

    /// Frame animation patch: false for one macOS won't minimise (a modal dialog). Nil if the app doesn't answer.
    func canBeMinimised(_ windowId: OpaqueWindowId, _ cm: CancellationMode) async throws -> Bool? {
        try await withWindow(windowId, cm) { window, job in
            var canBe: DarwinBoolean = false
            let answer = unsafe AXUIElementIsAttributeSettable(window, kAXMinimizedAttribute as CFString, &canBe)
            return answer == .success ? canBe.boolValue : nil
        }
    }

    @MainActor func getWindowLevel(_ windowId: OpaqueWindowId, _ cm: CancellationMode) async throws -> MacOsWindowLevel? {
        guard let nativeWindowId = nativeWindowId(of: windowId) else { return nil }
        return try await AppBundle::getWindowLevel(forNativeId: nativeWindowId, cm)
    }

    @MainActor static func refreshAllAndGetAliveWindowIds(
        frontmostAppBundleId: String?,
    ) async throws -> [MacApp: ResOrTimeout<[OpaqueWindowId: WindowLifeStatus]>] {
        for app in MacApp.allAppsMap.values { // gc dead apps
            try checkCancellation(.cancellable)
            // Frame animation patch: an app registered under a process id of its own (see getOrRegister) is gone once
            // that process is, whatever its running-apps entry says.
            if app.nsApp.isTerminated || app.pid != app.nsApp.processIdentifier && kill(app.pid, 0) != 0 && errno == ESRCH {
                await app.destroy()
            }
        }
        return try await withThrowingTaskGroup(
            of: (MainActorRef<MacApp>, ResOrTimeout<[OpaqueWindowId: WindowLifeStatus]>).self,
            returning: [MacApp: ResOrTimeout<[OpaqueWindowId: WindowLifeStatus]>].self,
        ) { group in
            @MainActor func refreshTheApp(_ app: MacApp) {
                group.addTask { @Sendable @MainActor in
                    let start = CFAbsoluteTimeGetCurrent()
                    let patience = RefreshPatience.forApp(lastNoAnswer: app.lastNoAnswer, now: start)
                    let result = try await app.refreshAndGetAliveWindowIds(frontmostAppBundleId: frontmostAppBundleId, patience: patience)
                    let took = CFAbsoluteTimeGetCurrent() - start
                    if took > 0.15 || result == .timeout {
                        let noAnswer = patience == .brief ? ": no answer (busy lately, asked briefly)" : ": no answer"
                        logAnimated("refresh of \(app.nsApp.localizedName ?? "?") pid=\(app.pid) took \(Int(took * 1000)) ms\(result == .timeout ? noAnswer : "")")
                    }
                    return (MainActorRef.init(app), result)
                }
            }
            // Register new apps
            for nsApp in NSWorkspace.shared.runningApplications {
                try checkCancellation(.cancellable)
                if nsApp.activationPolicy == .regular, let app = try await MacApp.getOrRegister(nsApp) {
                    refreshTheApp(app)
                }
            }
            for app in MacApp.allAppsMap.values {
                try checkCancellation(.cancellable)
                // "About this Mac" window, TouchID, and a lot of other utility windows
                // We don't monitor them actively as we do for regular apps, but if a window of one of those utility
                // apps got focused it will end up in allAppsMap
                if app.nsApp.activationPolicy != .regular {
                    refreshTheApp(app)
                }
            }
            var result: [MacApp: ResOrTimeout<[OpaqueWindowId: WindowLifeStatus]>] = [:]
            for try await (macAppRef, windowIds) in group {
                result[macAppRef.value] = windowIds
            }
            return result
        }
    }

    /// Frame animation patch: when this app last let a question about its windows or its focused window time out after
    /// the full wait (see RefreshPatience).
    @MainActor private(set) var lastNoAnswer: CFAbsoluteTime? = nil

    /// Frame animation patch: an answer puts the app back to normal; a full-length wait that timed out (patience nil or
    /// full) marks it as busy. See RefreshPatience.
    @MainActor private func noteAnswer<T>(_ answer: ResOrTimeout<T>, _ patience: RefreshPatience?) {
        switch answer {
            case .succ: lastNoAnswer = nil
            case .timeout: if patience != .brief { lastNoAnswer = CFAbsoluteTimeGetCurrent() }
        }
    }

    /// `patience`: frame animation patch. How long a complete refresh waits for this app (see RefreshPatience); nil to
    /// wait however long it takes, for a refresh of this app's own windows.
    @MainActor private func refreshAndGetAliveWindowIds(
        frontmostAppBundleId: String?,
        patience: RefreshPatience? = nil,
    ) async throws -> ResOrTimeout<[OpaqueWindowId: WindowLifeStatus]> {
        if nsApp.isTerminated {
            await destroy()
            return .succ([:])
        }
        guard let thread else { return .succ([:]) }
        let listTimeout = patience?.listTimeout
        let job = { @Sendable [nsApp, pid, appId, windows, axApp, bgTabsScheduledForPrune] (job: RunLoopJob) throws -> ResOrTimeout<([UInt32: WindowLifeStatus], [UInt32: AxNativeTabGroupFingerprint], videoWindows: Set<UInt32>)> in
            let axWindows: [WindowIdAndAxUiElement]
            var didListAxWindows = false // frame animation patch: ghost window check below needs a real list
            // Frame animation patch: an app that has just let a question time out is given less time to list its
            // windows (on its own thread, so no other question to it is affected).
            if let listTimeout { AXUIElementSetMessagingTimeout(axApp.threadGuarded, listTimeout) }
            let listed = axApp.threadGuarded.getIndividual(Ax.windowsAttr)
            if listTimeout != nil { AXUIElementSetMessagingTimeout(axApp.threadGuarded, axMessagingTimeout) }
            switch listed {
                case .succ(let it): axWindows = it; didListAxWindows = true
                case .fail: axWindows = []
                case .timeout: return .timeout
            }
            var aliveOrInvisible: [UInt32: AxWindow] = windows.threadGuarded.filter { !bgTabsScheduledForPrune.contains($0.key) }
            // Second line of defence against lock screen. See the first line of defence: closedWindowsCache
            // Second and third lines of defence are technically needed only to avoid potential flickering
            if frontmostAppBundleId != lockScreenAppBundleId {
                aliveOrInvisible = try aliveOrInvisible.filter {
                    try job.checkCancellation()
                    return switch $0.value.ax.containingNativeWindowId() {
                        case .succ, .timeout: true
                        case .fail: false
                    }
                }
            }

            var aliveWindowIds: Set<UInt32> = []
            for (id, window) in axWindows {
                try job.checkCancellation()
                try aliveOrInvisible.getOrRegisterAxWindow(windowId: id, window, pid, job)
                aliveWindowIds.insert(id)
            }

            // Frame animation patch: some apps (Fork, for example) hide a window when it's closed instead of
            // destroying it, so its AX element never dies and Window Tiler keeps an empty tile for it forever. Treat a
            // window as closed when its app no longer lists it, it isn't on screen although it's on the Space being
            // shown (so not a window left behind while an app is in macOS full screen on its own Space), and it
            // isn't minimised or in native fullscreen (windows Window Tiler hides in a corner are still listed and on
            // screen).
            if didListAxWindows && !experimentalNativeTabs && !nsApp.isHidden {
                let unlisted = aliveOrInvisible.keys.filter { !aliveWindowIds.contains($0) }
                if !unlisted.isEmpty {
                    // (Asked on Window Tiler's own window server connection: this is the app's thread, not the
                    // main one; see windowServer.swift.)
                    let shownSpaces = windowServerShownSpaces()
                    for id in unlisted where isWindowServerOrderedIn(id) == false {
                        if shownSpaces.isDisjoint(with: windowServerSpaces(id)) { continue }
                        guard let ax = aliveOrInvisible[id]?.ax else { continue }
                        // Only a window that says it's neither: one that doesn't answer in time is kept.
                        let (isMinimized, isFullscreen) = ax.getMultiple(Ax.minimizedAttr, Ax.isFullscreenAttr)
                        if case .timeout = isMinimized { continue }
                        if isMinimized.valueOrNil == true || isFullscreen.valueOrNil == true { continue }
                        aliveOrInvisible.removeValue(forKey: id)
                    }
                }
            }

            windows.threadGuarded = aliveOrInvisible
            var statuses: [UInt32: WindowLifeStatus] = aliveOrInvisible.keys
                .associate(with: { it in !experimentalNativeTabs || aliveWindowIds.contains(it) ? .alive : .invisible })
            // Frame animation patch: the background tabs of a macOS tab group (Fork, Terminal, Finder) aren't
            // listed by their app and are on no Space at all. They're invisible: no tile, but kept in the tree.
            if !experimentalNativeTabs && didListAxWindows && !nsApp.isHidden {
                for id in statuses.keys where !aliveWindowIds.contains(id) {
                    guard windowServerSpaces(id).isEmpty, let ax = aliveOrInvisible[id]?.ax else { continue }
                    if ax.getIndividual(Ax.minimizedAttr).valueOrNil == true { continue }
                    statuses[id] = .invisible
                }
            }
            // Frame animation patch: asked here, before the layout, so a video window is given its size once.
            if appId == .braveBrowser || appId == .chrome {
                for window in aliveOrInvisible.values where window.isVideoWindow == nil {
                    try job.checkCancellation()
                    window.isVideoWindow = window.ax.isBareWebWindow()
                    if window.isVideoWindow == true { logAnimated("window=\(window.windowId) is a video window: no gaps round it when it's alone") }
                }
            }
            let videoWindows = Set(aliveOrInvisible.values.filter { $0.isVideoWindow == true }.map(\.windowId))
            return .succ((statuses, aliveOrInvisible.mapValues(\.fingerprint), videoWindows))
        }
        let refreshed = if let patience {
            // Frame animation patch: not started in time means the app's thread is still stuck on earlier questions.
            try await thread.runInLoop(.cancellable, ifStartedWithin: patience.startWithin, job) ?? .timeout
        } else {
            try await thread.runInLoop(.cancellable, job)
        }
        noteAnswer(refreshed, patience)
        guard case .succ((var aliveOrInvisible, let fingerprints, let videoWindows)) = refreshed else { return .timeout }
        self.videoWindows = videoWindows // frame animation patch
        bgTabsScheduledForPrune = []
        windowsCount = aliveOrInvisible.count

        nonidempotentNativeTabSwapHeuristic(&aliveOrInvisible, fingerprints)

        var aliveOrInvisibleMap: [OpaqueWindowId: WindowLifeStatus] = [:]
        for (id, lifeStatus) in aliveOrInvisible {
            aliveOrInvisibleMap[getOrRegisterOpaqueWindowId(id)] = lifeStatus
        }
        for windowId in setFrameJobs.keys {
            if !aliveOrInvisibleMap.keys.contains(windowId) {
                setFrameJobs.removeValue(forKey: windowId)?.cancel()
            }
        }
        windowIdMapping.removeAll { windowId, _ in
            aliveOrInvisibleMap[windowId] == nil && MacWindow.allWindowsMap[windowId] == nil && !isInClosedWindowsCache(windowId)
        }
        return .succ(aliveOrInvisibleMap)
    }

    /// Frame animation patch: called when one of this app's windows is created or destroyed. Brings this app's windows
    /// up to date (and so tiles or re-tiles them) straight away, without waiting for a complete refresh, which has to
    /// hear back from every running app first (a busy app, like a Unity editor mid-import, can take a second or more).
    @MainActor func refreshWindowsNow() async throws {
        guard case .succ(let statuses) = try await refreshAndGetAliveWindowIds(
            frontmostAppBundleId: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
        ) else { return }
        try await applyWindowStatuses(statuses)
        for window in MacWindow.allWindows where window.macApp === self && statuses[window.windowId] == nil {
            if holdsClosedTab(window) { continue }
            setFrameJobs.removeValue(forKey: window.windowId)?.cancel()
            window.lifeStatus = .dead
            window.garbageCollect(skipClosedWindowsCache: false)
        }
    }

    /// Frame animation patch: whether one of `windowIds` (this app's), other than `exception`, is minimised.
    @MainActor private func hasMinimizedWindow(among windowIds: Set<OpaqueWindowId>, besides exception: OpaqueWindowId) async throws -> Bool {
        for id in windowIds where id != exception {
            if try await MacWindow.allWindowsMap[id]?.isMacosMinimized(.cancellable) == true { return true }
        }
        return false
    }

    /// Frame animation patch: registers this app's windows and sets their life status from a refresh.
    /// A window that comes to the front of a macOS tab group (a tab switched to, a new tab, or the next tab after the
    /// front one closed) takes the tile of the tab it replaces, instead of one of its own. It's recognised by either:
    /// - its frame, which is the group's (the tile, or the old tab's own frame when the app keeps a size of its own),
    ///   while the old tab is still shown or just closed. The old tab then stays invisible for up to a second while
    ///   macOS sends it to the back (if it's still listed after that, it wasn't a tab and gets a tile again).
    /// - a tiled window of the same app going to the back (only tabs do) in the same refresh, or within 1.5 s after it
    ///   arrived. A new tab arrives with the app's default window size, before macOS fits it to the group.
    /// Closed windows are left for the caller to collect, after this has had the chance to hand their tile on.
    @MainActor func applyWindowStatuses(_ newStatuses: [OpaqueWindowId: WindowLifeStatus]) async throws {
        var statuses = newStatuses
        let now = CFAbsoluteTimeGetCurrent()
        // A window still listed a second after it was taken for a tab sent to the back is a window of its own. It isn't
        // taken for a tab by its frame again: a JetBrains IDE opens a second project's window exactly on top of the
        // first, and the two otherwise handed one tile back and forth every second for good, focus going with it,
        // so nothing could be typed in either.
        for (windowId, since) in demotedTabs where now - since >= 1.0 && statuses[windowId] == .alive {
            if windowsNotTabs.insert(windowId).inserted {
                logAnimated("window=\(windowId) is still listed a second after going to the back: not a tab")
                autolayoutNotATab(windowId)
            }
        }
        // (One that really goes to the back of a tab group later can be a tab again.)
        windowsNotTabs = windowsNotTabs.filter { newStatuses[$0] == .alive }
        demotedTabs = demotedTabs.filter { now - $0.value < 1.0 && statuses[$0.key] == .alive }
        for windowId in demotedTabs.keys { statuses[windowId] = .invisible }
        if !demotedTabs.isEmpty { scheduleRefreshForDemotedTabs() }

        // Compared with the windows shown after the last call, not their life status now: the focused window, a new
        // tab included, is registered (alive) before the refresh gets here.
        let shownBefore = shownWindowIds
        let seenBefore = seenWindowIds
        // (Seen from here on, even if this call is cut short: a new window that was noted to grow in, and did, on a
        // call that was then cancelled would otherwise be new again on the next one and grow in a second time.)
        seenWindowIds.formUnion(statuses.keys)
        let tiled = shownBefore.compactMap { MacWindow.allWindowsMap[$0] }.filter { $0.parent is TilingContainer }
        var arrived: [MacWindow] = []
        for (windowId, listedStatus) in statuses {
            guard let window = try await MacWindow.getOrRegister(windowId: windowId, macApp: self) else { continue }
            var lifeStatus = listedStatus
            // While a tab group is minimised its app lists every tab, each as a minimised window, so a background tab
            // looks like a window of its own. It stays a background tab: as a window it would come back with the group
            // and get a tile, taking the group's slot (a tab remembers it on going to the back) or the screen's last
            // free one, so the front tab could end up on the next screen with room. A background tab not met before
            // (Window Tiler started after the group was made) turns up here: never shown, already minimised, as
            // another window of its app that was showing is minimised.
            let wasBackgroundTab = window.lifeStatus == .invisible
            if lifeStatus == .alive, !experimentalNativeTabs,
               wasBackgroundTab || !shownBefore.contains(windowId) && newStatuses.count > 1,
               try await window.isMacosMinimized(.cancellable)
            {
                let isBackgroundTab = if wasBackgroundTab { true } else { try await hasMinimizedWindow(among: shownBefore, besides: windowId) }
                if isBackgroundTab {
                    lifeStatus = .invisible
                    statuses[windowId] = .invisible
                }
            }
            // A tiled window going to the back is a tab making way for another: its slot is remembered, for a
            // successor that only turns up after the screen has been laid out without it (autolayoutWindowReplaced).
            if lifeStatus == .invisible, window.lifeStatus == .alive, window.parent is TilingContainer, let workspace = window.nodeWorkspace {
                autolayoutRememberSlot(of: window, on: workspace)
            }
            window.lifeStatus = lifeStatus
            if lifeStatus == .alive && !shownBefore.contains(windowId) && window.parent is TilingContainer { arrived.append(window) }
            if lifeStatus == .alive { windowsWithTileHandedOn.remove(windowId) } // shown again: its own close counts
        }
        // What was shown is only kept once this call has run to its end. A refresh cancelled while a
        // frame was being read below used to keep it anyway: the old tab was then no longer "shown before" and the
        // new one no longer an arrival, so the hand-over never happened and the group changed places with its
        // neighbour for good. Now the next refresh starts from the same state and does it.
        func keepShown() {
            shownWindowIds = Set(statuses.filter { $0.value == .alive && demotedTabs[$0.key] == nil }.keys)
        }
        if experimentalNativeTabs || !isTabTrackingStarted {
            isTabTrackingStarted = true
            return keepShown()
        }
        // A window never seen before (not a tab that was in the back) grows into its tile on its first layout. Not one
        // the mouse has just dragged out of another window (a torn-off tab): that one is already on screen under the
        // pointer, and slides to its tile from there.
        windowsToGrowIn.formIntersection(statuses.keys)
        // Nor the windows an app opens as it starts: it puts them on screen where it last had them well before it
        // will take a frame from anyone (0.1 to 0.6 s, while it's busy starting), so by then they've been seen at
        // full size. Cut down to a strip to grow from, they'd change shape twice; they slide and resize from where
        // they are instead.
        let isAppJustLaunched = nsApp.launchDate.map { Date().timeIntervalSince($0) < 4 } ?? false
        // A tab that came forward in place of one that closed before the app listed it (closedTabsHeld): it takes
        // the held tab's tile, as a tab sent to the back hands its tile on.
        if !Self.closedTabsHeld.isEmpty {
            var succeeded: Set<OpaqueWindowId> = []
            for window in arrived {
                guard let native = nativeWindowId(of: window.windowId),
                      let heldId = Self.closedTabsHeld.first(where: { $0.value.successor == native })?.key,
                      let held = MacWindow.allWindowsMap[heldId]
                else { continue }
                Self.closedTabsHeld[heldId] = nil
                logAnimated("tab hand-over after close: window=\(window.windowId) for closed \(heldId)")
                takeTile(of: held, for: window, now)
                succeeded.insert(window.windowId)
            }
            arrived.removeAll { succeeded.contains($0.windowId) }
        }
        if !isMouseDragJustOver, !isAppJustLaunched {
            for window in arrived where !seenBefore.contains(window.windowId) { windowsToGrowIn.insert(window.windowId) }
        }
        var wentToBack = tiled.filter { statuses[$0.windowId] == .invisible && demotedTabs[$0.windowId] == nil }
        recentlyArrivedWindows = recentlyArrivedWindows.filter {
            now - $0.value < 1.5 && MacWindow.allWindowsMap[$0.key]?.lifeStatus == .alive
        }

        if isAnimatedLogOn, !arrived.isEmpty || !wentToBack.isEmpty {
            logAnimated("statuses pid=\(pid): arrived \(arrived.map(\.windowId)) went to back \(wentToBack.map(\.windowId)) " +
                "recently arrived \(recentlyArrivedWindows.keys.map { $0 }) shown before \(shownBefore.sorted { "\($0)" < "\($1)" }) " +
                "statuses \(statuses.map { "\($0.key):\($0.value)" }.sorted())")
        }
        if !arrived.isEmpty {
            var tiledFrames: [(window: MacWindow, frames: [Rect])] = []
            for window in tiled {
                let frames = [window.lastAppliedLayoutPhysicalRect, try await window.getAxRect(.cancellable)].compactMap { $0 }
                tiledFrames.append((window, frames))
            }
            for window in arrived {
                let rect = try await window.getAxRect(.cancellable)
                if let rect, !windowsNotTabs.contains(window.windowId),
                   let index = tiledFrames.firstIndex(where: { $0.window != window && $0.frames.contains { $0.isSameTabGroupFrame(as: rect) } })
                {
                    let replaced = tiledFrames.remove(at: index).window
                    wentToBack.removeAll { $0 == replaced }
                    takeTile(of: replaced, for: window, now)
                } else if wentToBack.count == 1 && arrived.count == 1 {
                    takeTile(of: wentToBack.removeFirst(), for: window, now)
                } else {
                    recentlyArrivedWindows[window.windowId] = now
                }
            }
        }
        for replaced in wentToBack {
            guard let (windowId, _) = recentlyArrivedWindows.max(by: { $0.value < $1.value }),
                  let window = MacWindow.allWindowsMap[windowId], window.parent is TilingContainer
            else { break }
            recentlyArrivedWindows[windowId] = nil
            takeTile(of: replaced, for: window, now)
        }
        keepShown()
    }

    @MainActor private var recentlyArrivedWindows: [OpaqueWindowId: CFAbsoluteTime] = [:]
    /// Frame animation patch: tabs that closed while another tab of their group was already showing in their place,
    /// but before the app listed that one (Fork, when a tab is closed): each is kept in its tile, by window id, until
    /// its successor (native id) is listed and takes the tile over, for 1.5 s at most. Collected at once instead, it
    /// played the closing stand-in over the new tab (the window seemed to shrink) and the screen was re-tiled without
    /// the group, then again with the new tab as a newcomer.
    @MainActor static var closedTabsHeld: [OpaqueWindowId: (successor: UInt32, since: CFAbsoluteTime)] = [:]

    /// Frame animation patch: whether `window`, gone from this app's list, is kept for now (see closedTabsHeld).
    @MainActor func holdsClosedTab(_ window: MacWindow) -> Bool {
        let now = CFAbsoluteTimeGetCurrent()
        if let held = Self.closedTabsHeld[window.windowId] {
            if now - held.since < 1.5 { return true }
            Self.closedTabsHeld[window.windowId] = nil
            logAnimated("closed window=\(window.windowId): tab \(held.successor) wasn't listed in time; collected")
            return false
        }
        guard isAutolayoutOn, !windowsWithTileHandedOn.contains(window.windowId), window.parent is TilingContainer,
              let tile = window.lastAppliedLayoutPhysicalRect, let successor = tabShowing(at: tile, insteadOf: window.windowId)
        else { return false }
        Self.closedTabsHeld[window.windowId] = (successor, now)
        logAnimated("closed window=\(window.windowId): tab \(successor) is showing in its place; held")
        // Looked at again soon, and once more after the time is up.
        for delay in [0.25, 0.6, 1.6] {
            Task.startUnstructured { @MainActor in
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                scheduleCancellableCompleteRefreshSession(.ax("closedTabHeld"))
            }
        }
        return true
    }

    /// Frame animation patch: another window of this app on screen in `tile`, where `closed` was: a tab of its group
    /// that has come forward. Its native id.
    @MainActor func tabShowing(at tile: Rect, insteadOf closed: OpaqueWindowId) -> UInt32? {
        let closedNative = nativeWindowId(of: closed)
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for info in list {
            guard (info[kCGWindowOwnerPID as String] as? Int).map({ pid_t($0) }) == pid,
                  (info[kCGWindowLayer as String] as? Int) == 0,
                  let number = (info[kCGWindowNumber as String] as? Int).map({ UInt32($0) }), number != closedNative,
                  let bounds = (info[kCGWindowBounds as String] as? [String: Any]).flatMap({ CGRect(dictionaryRepresentation: $0 as CFDictionary) })
            else { continue }
            // (One that's already shown and tiled somewhere is a window of its own, not a successor.)
            if let id = opaqueWindowId(of: number), let known = MacWindow.allWindowsMap[id], known.lifeStatus == .alive,
               known.lastAppliedLayoutPhysicalRect != nil
            {
                continue
            }
            if Rect(topLeftX: bounds.minX, topLeftY: bounds.minY, width: bounds.width, height: bounds.height).isSameTabGroupFrame(as: tile) {
                return number
            }
        }
        return nil
    }
    @MainActor private var shownWindowIds: Set<OpaqueWindowId> = []
    @MainActor private var seenWindowIds: Set<OpaqueWindowId> = []
    @MainActor private var windowsToGrowIn: Set<OpaqueWindowId> = [] // frame animation patch: see applyWindowStatuses

    /// Frame animation patch: whether this is a new window's first layout frame, so it grows into its tile.
    @MainActor func takeGrowIn(_ windowId: OpaqueWindowId) -> Bool { windowsToGrowIn.remove(windowId) != nil }
    @MainActor private var isTabTrackingStarted = false

    @MainActor private func takeTile(of replaced: MacWindow, for window: MacWindow, _ now: CFAbsoluteTime) {
        guard replaced.parent is TilingContainer, window.parent != nil else { return }
        logAnimated("take tile: window=\(window.windowId) takes the tile of \(replaced.windowId)")
        windowsToGrowIn.remove(window.windowId) // a tab coming to the front is already the size of its group
        windowsWithTileHandedOn.insert(replaced.windowId) // if it closed, no closing stand-in
        // (Not if it's already beside the old tab: the refresh that found it can run twice over, and by the second
        // time the neighbours have been laid out with it in place.)
        let comesFromElsewhere = window.parent !== replaced.parent
        _ = window.unbindFromParent()
        let slot = replaced.unbindFromParent()
        // If the old tab went to the back a refresh before this one was known for its successor, the layout has
        // already shared its room out among its neighbours (each got an equal part). That's taken back, or the
        // column stays lopsided for good: 262 and 793 points instead of two halves.
        if comesFromElsewhere, let parent = slot.parent as? TilingContainer, parent.layout == .tiles,
           let lastPassWithIt = replaced.getUserData(key: fittedShareKey)?.pass, let lastPass = parent.getUserData(key: tilesPassKey),
           lastPassWithIt < lastPass
        {
            let neighbours = parent.inhabitedChildren
            if !neighbours.isEmpty, slot.adaptiveWeight > 0 {
                logAnimated("tab hand-over window=\(window.windowId) for=\(replaced.windowId): neighbours give back \(slot.adaptiveWeight); " +
                    "their weights \(neighbours.map { $0.getWeight(parent.orientation) }), laid out with it at pass \(lastPassWithIt), last pass \(lastPass)")
                for neighbour in neighbours {
                    neighbour.setWeight(parent.orientation, neighbour.getWeight(parent.orientation) - slot.adaptiveWeight / CGFloat(neighbours.count))
                }
            }
        }
        window.bind(to: slot.parent, adaptiveWeight: slot.adaptiveWeight, index: slot.index)
        // It stands where the old tab stood: as far as its neighbours go, it was there when they were last laid out.
        // (Left with the pass of whatever row it was last laid out in, a second hand-over before the next layout
        // compared that with this parent's count and could take room back that nobody had taken.)
        if let parent = slot.parent as? TilingContainer, let pass = parent.getUserData(key: tilesPassKey) {
            window.putUserData(key: fittedShareKey, data: (parent.orientation, slot.adaptiveWeight, pass))
        } else {
            _ = window.cleanUserData(key: fittedShareKey)
        }
        // A background tab stays next to its group (an invisible window takes no space); a closed one is collected.
        replaced.bind(to: slot.parent, adaptiveWeight: slot.adaptiveWeight, index: slot.index + 1)
        window.markAsMostRecentChild() // the tab that's shown, not the one behind it, is where focus falls back to
        if replaced.lifeStatus == .alive {
            replaced.lifeStatus = .invisible
            demotedTabs[replaced.windowId] = now
            scheduleRefreshForDemotedTabs()
        }
        autolayoutWindowReplaced(replaced.windowId, by: window.windowId)
        // The room the group was found to need goes with the tile, if the new front tab is that big too: learnt
        // afresh for each tab, the neighbour slid over the group and back on the first switch to every one.
        if let old = nativeWindowId(of: replaced.windowId), let new = nativeWindowId(of: window.windowId), let shown = windowServerRect(new) {
            WindowLeastSizes.shared.inherit(pid: pid, from: old, to: new, ifAtLeast: shown.size)
        }
    }

    private var bgTabsScheduledForPrune: Set<UInt32> = []
    private var lifeStatusesOfLastRefresh: [UInt32: WindowLifeStatus] = [:]
    private var fingerprintsOfLastRefresh: [UInt32: AxNativeTabGroupFingerprint] = [:]
    @MainActor private func nonidempotentNativeTabSwapHeuristic(
        _ aliveOrInvisible: inout [UInt32: WindowLifeStatus],
        _ fingerprints: [UInt32: AxNativeTabGroupFingerprint],
    ) {
        if !experimentalNativeTabs { return }
        let noLongerAlive = lifeStatusesOfLastRefresh.filter { (id, lifeStatus) in lifeStatus == .alive && aliveOrInvisible[id] != .alive }
        let becameAlive = aliveOrInvisible.filter { (id, lifeStatus) in lifeStatus == .alive && lifeStatusesOfLastRefresh[id] != .alive }
        if let backgroundTabId = noLongerAlive.singleOrNil()?.key,
           let frontmostTabId = becameAlive.singleOrNil()?.key,
           let backgroundTabFingerprint = fingerprintsOfLastRefresh[backgroundTabId],
           backgroundTabFingerprint == fingerprints[frontmostTabId]
        {
            let tabGroupWindowId = getOrRegisterOpaqueWindowId(backgroundTabId)
            windowIdMapping.put(tabGroupWindowId, frontmostTabId)
            aliveOrInvisible[backgroundTabId] = nil
            bgTabsScheduledForPrune.insert(backgroundTabId)
        }

        lifeStatusesOfLastRefresh = aliveOrInvisible
        fingerprintsOfLastRefresh = fingerprints
    }

    private func destroy() async {
        _ = await Task.startUnstructured { @MainActor [pid] in _ = MacApp.allAppsMap.removeValue(forKey: pid) }.result
        for (_, job) in setFrameJobs {
            job.cancel()
        }
        setFrameJobs = [:]
        thread?.runInLoopAsync(job: RunLoopJob(.nonCancellable)) { job in CFRunLoopStop(CFRunLoopGetCurrent()) }
        thread = nil // Disallow all future job submissions
    }

    private func withWindow<T>(
        _ windowId: OpaqueWindowId,
        _ cm: CancellationMode,
        _ body: @Sendable @escaping (AXUIElement, RunLoopJob) throws -> T?,
    ) async throws -> T? {
        guard let nativeWindowId = nativeWindowId(of: windowId) else { return nil }
        return try await thread?.runInLoop(cm) { [windows] job in
            guard let window = windows.threadGuarded[nativeWindowId] else { return nil }
            return try body(window.ax, job)
        }
    }

    private func withWindowAsync(_ windowId: OpaqueWindowId, _ cm: CancellationMode, _ body: @Sendable @escaping (AXUIElement, RunLoopJob) throws -> ()) -> RunLoopJob {
        guard let nativeWindowId = nativeWindowId(of: windowId) else { return .cancelled }
        return thread?.runInLoopAsync(job: RunLoopJob(cm)) { [windows] job in
            guard let window = windows.threadGuarded[nativeWindowId] else { return }
            try? body(window.ax, job)
        } ?? .cancelled
    }
}

// periphery:ignore - Equatable
private struct AxNativeTabGroupFingerprint: Equatable, Sendable {
    var axSubrole: String
    var hasCloseButton: Bool
    var hasFullscreenButton: Bool
    var hasMinimizeButton: Bool
}

private final class AxWindow {
    let windowId: UInt32
    let ax: AXUIElement
    let fingerprint: AxNativeTabGroupFingerprint
    /// Frame animation patch: only of a Brave or Chrome window. nil until it can be told (videoWindow.swift).
    var isVideoWindow: Bool? = nil
    // periphery:ignore
    private let axSubscriptions: [AxSubscription] // keep subscriptions in memory

    private init(windowId: UInt32, _ ax: AXUIElement, _ fingerprint: AxNativeTabGroupFingerprint, _ axSubscriptions: [AxSubscription]) {
        self.windowId = windowId
        self.ax = ax
        self.fingerprint = fingerprint
        assert(!axSubscriptions.isEmpty)
        self.axSubscriptions = axSubscriptions
    }

    static func new(windowId: UInt32, _ ax: AXUIElement, _ pid: pid_t, _ job: RunLoopJob) throws -> AxWindow? {
        let (subrole, closeButton, fullscreenButton, minimizeButton) = ax.getMultiple(
            Ax.subroleAttr,
            Ax.closeButtonAttr,
            Ax.fullscreenButtonAttr,
            Ax.minimizeButtonAttr,
        )
        guard case .succ(let subrole) = subrole.asResOrTimeout,
              case .succ(let closeButton) = closeButton.asResOrTimeout,
              case .succ(let fullscreenButton) = fullscreenButton.asResOrTimeout,
              case .succ(let minimizeButton) = minimizeButton.asResOrTimeout
        else { return nil }
        let fingerprint = AxNativeTabGroupFingerprint(
            axSubrole: subrole ?? "",
            hasCloseButton: closeButton != nil,
            hasFullscreenButton: fullscreenButton != nil,
            hasMinimizeButton: minimizeButton != nil,
        )
        let handlers: HandlerToNotifKeyMapping = unsafe [
            (refreshObs, [kAXUIElementDestroyedNotification, kAXWindowDeminiaturizedNotification, kAXWindowMiniaturizedNotification]),
            (movedObs, [kAXMovedNotification]),
            (resizedObs, [kAXResizedNotification]),
        ]
        let subscriptions = try unsafe AxSubscription.bulkSubscribe(pid, ax, job, handlers)
        if subscriptions.isEmpty { return nil }
        return AxWindow(windowId: windowId, ax, fingerprint, subscriptions)
    }
}

extension [UInt32: AxWindow] {
    @discardableResult fileprivate mutating func getOrRegisterAxWindow(
        windowId id: UInt32,
        _ axWindow: AXUIElement,
        _ pid: pid_t,
        _ job: RunLoopJob,
    ) throws -> AxWindow? {
        if let existing = self[id] { return existing }
        // Delay new window detection if mouse is down
        // It helps with apps that allow dragging their tabs out to create new windows
        if isLeftMouseButtonDown { return nil }

        if let window = try AxWindow.new(windowId: id, axWindow, pid, job) {
            self[id] = window
            return window
        } else {
            return nil
        }
    }
}

// Frame animation patch: the last process found for each executable, so the full process scan below only runs again
// once that process has gone. The scan would otherwise run on every refresh for as long as the app stays open.
@MainActor private var realPidByExecutable: [String: pid_t] = [:]

/// The process id for a running-apps entry whose own id is -1 (see getOrRegister): that of the process running the
/// entry's executable. Nil if there is none, or more than one and so no telling which.
@MainActor private func realPid(of nsApp: NSRunningApplication) -> pid_t? {
    guard let executable = nsApp.executableURL?.resolvingSymlinksInPath().path else { return nil }
    if let pid = realPidByExecutable[executable], executablePath(of: pid) == executable { return pid }
    realPidByExecutable[executable] = nil
    let count = proc_listallpids(nil, 0)
    guard count > 0 else { return nil }
    var pids = [pid_t](repeating: 0, count: Int(count) + 64) // room for processes started in between
    let filled = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
    let matches = pids.prefix(max(0, Int(filled))).filter { $0 > 0 && executablePath(of: $0) == executable }
    guard matches.count == 1, let pid = matches.first else { return nil }
    realPidByExecutable[executable] = pid
    logAnimated("\(nsApp.localizedName ?? "?") is listed without a process id; using pid=\(pid)")
    return pid
}

private func executablePath(of pid: pid_t) -> String? {
    var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
    guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
    return URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath().path
}

private func getAxRect(window: AXUIElement) -> Rect? {
    let (topLeftCorner, size) = window.getMultiple(Ax.topLeftCornerAttr, Ax.sizeAttr)
    guard let topLeftCorner = topLeftCorner.valueOrNil, let size = size.valueOrNil else { return nil }
    return Rect(topLeftX: topLeftCorner.x, topLeftY: topLeftCorner.y, width: size.width, height: size.height)
}

private func setFrame(_ window: AXUIElement, _ topLeft: Point?, _ size: CGSize?, _ job: RunLoopJob) throws {
    // Set size and then the position. The order is important
    if let size { window.set(Ax.sizeAttr, size) }
    try job.checkCancellation()
    if let topLeft { window.set(Ax.topLeftCornerAttr, topLeft) } else { return }
    try job.checkCancellation()
    if let size { window.set(Ax.sizeAttr, size) }
}

// Some undocumented magic
// References: https://github.com/koekeishiya/yabai/commit/3fe4c77b001e1a4f613c26f01ea68c0f09327f3a
//             https://github.com/rxhanson/Rectangle/pull/285
private func disableAnimations<T>(app: AXUIElement, _ job: RunLoopJob, _ body: () throws -> T) throws -> T {
    let wasEnabled = app.getIndividual(Ax.enhancedUserInterfaceAttr).valueOrNil == true
    if wasEnabled {
        app.set(Ax.enhancedUserInterfaceAttr, false)
    }
    defer {
        if wasEnabled {
            app.set(Ax.enhancedUserInterfaceAttr, true)
        }
    }
    try job.checkCancellation()
    return try body()
}

// ---------- Frame animation patch ----------
// Instead of jumping, a window slides from its current frame to the new one with an
// ease-out curve, stepped by a timer on the app's own AX thread (so different apps animate in parallel).
// Duration: `defaults write local.window-tiler FrameAnimationDurationMs -int 200` (0 turns animation off). Default 200.
//
// A window that has just opened grows into its tile instead, from the tile's top or left edge (see growInStart).
// It jumps instead of sliding when: the window was just hidden in a corner or starts mostly off screen, the left mouse
// button is down (the user is dragging or resizing), the target is the one the window was last slid to (windows that
// snap their own size, like Terminal's text grid, would otherwise re-slide on every layout pass), or the app is too
// slow to keep up. Window Tiler ignores the move/resize notifications a slide causes (AnimatingWindowRegistry), so the
// steps aren't mistaken for mouse drags and don't each trigger a full refresh.

/// Frame animation patch: how late every slide from rest starts, so the picture a resize stand-in slides
/// (resizeStandIn.swift) has been taken by then (about 20 ms) and it sets off with the windows beside it.
let slideStartDelay: CFTimeInterval = 0.03

var frameAnimationDuration: CFTimeInterval {
    let milliseconds = UserDefaults.standard.object(forKey: "FrameAnimationDurationMs") as? Int ?? 200
    return CFTimeInterval(max(0, min(milliseconds, 2000))) / 1000
}

/// Windows that are sliding (or just finished), so movedObs/resizedObs can ignore the notifications the slide causes.
/// Written on app AX threads, read there too; guarded by a lock.
/// Frame animation patch: the smallest size each window has shown it will go to, learned when a window stays bigger
/// than its tile however often it's corrected (FrameAnimator.checkLater). The layout gives such a window the room it
/// needs and its neighbours the rest (TilingContainer.fittedSizes), instead of leaving it lying over them or poking
/// off the screen: a Unity editor won't go narrower than 875 points, and half the laptop's screen is 736.
/// Read on the main thread, written on the apps' accessibility threads. `flatten-workspace-tree` forgets it for the
/// windows on that screen.
final class WindowLeastSizes: @unchecked Sendable {
    static let shared = WindowLeastSizes()
    private let lock = NSLock()
    private var sizes: [UInt64: CGSize] = [:]
    /// Width over height, for the windows that keep theirs whatever size they're given (a QuickTime video).
    private var proportions: [UInt64: CGFloat] = [:]

    private static func key(_ pid: pid_t, _ id: UInt32) -> UInt64 { UInt64(UInt32(bitPattern: pid)) << 32 | UInt64(id) }

    func lockedProportions(pid: pid_t, id: UInt32) -> CGFloat? { lock.withLock { proportions[Self.key(pid, id)] } }

    func noteLockedProportions(pid: pid_t, id: UInt32, _ value: CGFloat?) {
        lock.withLock { proportions[Self.key(pid, id)] = value }
        logAnimated("locked proportions window=\(id) pid=\(pid): \(value.map { "\($0)" } ?? "none")")
    }

    /// What each app's main window has shown it needs, by bundle id, kept across restarts: opened again, it's given that
    /// from the start. Finding it out took a second or two every time, in which it lay over its neighbours. One that
    /// turns out not to be so is dropped when it's checked (recheckLeastSize), for the app too.
    private static let appSizesKey = "MainWindowLeastSizes"
    private var appSizes: [String: CGSize] = ((UserDefaults.standard.dictionary(forKey: appSizesKey) as? [String: [Double]]) ?? [:])
        .compactMapValues { $0.count == 2 ? CGSize(width: $0[0], height: $0[1]) : nil }
    /// The bundle ids of the windows that are their app's main one.
    private var mainWindows: [UInt64: String] = [:]
    /// Which ways a window's limit is only what its app's window had last time: it hasn't refused anything itself yet.
    private var unproven: [UInt64: (width: Bool, height: Bool)] = [:]

    /// The limits the window has shown itself (zero: none that way).
    func getProven(pid: pid_t, id: UInt32) -> CGSize {
        lock.withLock {
            let size = sizes[Self.key(pid, id)] ?? .zero, open = unproven[Self.key(pid, id)] ?? (false, false)
            return CGSize(width: open.width ? 0 : size.width, height: open.height ? 0 : size.height)
        }
    }

    func isUnproven(pid: pid_t, id: UInt32) -> Bool { lock.withLock { unproven[Self.key(pid, id)] != nil } }

    /// It has refused to go smaller that way. True if that's news.
    func prove(pid: pid_t, id: UInt32, width: Bool, height: Bool) -> Bool {
        lock.withLock { proveLocked(Self.key(pid, id), width: width, height: height) }
    }

    private func proveLocked(_ key: UInt64, width: Bool, height: Bool) -> Bool {
        guard let old = unproven[key] else { return false }
        let new = (width: old.width && !width, height: old.height && !height)
        unproven[key] = new.width || new.height ? new : nil
        return new != old
    }

    /// From MacWindow.getOrRegister: the first of an app's windows to be tiled is taken for its main one. Later ones (a
    /// call, a second document) can be smaller, and find out for themselves.
    func noteMainWindow(pid: pid_t, id: UInt32, appId: String) {
        lock.withLock {
            let key = Self.key(pid, id)
            mainWindows[key] = appId
            if let own = sizes[key] {
                rememberForApp(key, own)
            } else if let known = appSizes[appId] {
                sizes[key] = known
                unproven[key] = (known.width > 0, known.height > 0)
                logAnimated("least-size known for window=\(id) of \(appId): \(known)")
            }
        }
    }

    /// (With the lock held.)
    private func rememberForApp(_ key: UInt64, _ size: CGSize?) {
        guard let appId = mainWindows[key], appSizes[appId] != size else { return }
        appSizes[appId] = size
        UserDefaults.standard.set(appSizes.mapValues { [Double($0.width), Double($0.height)] }, forKey: Self.appSizesKey)
    }

    /// A zero width or height: no limit known that way.
    func get(pid: pid_t, id: UInt32) -> CGSize { lock.withLock { sizes[Self.key(pid, id)] ?? .zero } }

    /// True if that's news.
    func note(pid: pid_t, id: UInt32, width: CGFloat, height: CGFloat) -> Bool {
        lock.withLock {
            let old = sizes[Self.key(pid, id)] ?? .zero
            let new = CGSize(width: width > 0 ? width : old.width, height: height > 0 ? height : old.height)
            sizes[Self.key(pid, id)] = new
            let isProofNew = proveLocked(Self.key(pid, id), width: width > 0, height: height > 0)
            rememberForApp(Self.key(pid, id), new)
            logAnimated("least-size note window=\(id) pid=\(pid) \(old) -> \(new)")
            return isProofNew || abs(new.width - old.width) > 1 || abs(new.height - old.height) > 1
        }
    }

    /// The window has been seen smaller than this after all, that way.
    func drop(pid: pid_t, id: UInt32, width: Bool, height: Bool) {
        lock.withLock {
            guard let old = sizes[Self.key(pid, id)] else { return }
            let new = CGSize(width: width ? 0 : old.width, height: height ? 0 : old.height)
            sizes[Self.key(pid, id)] = new == .zero ? nil : new
            _ = proveLocked(Self.key(pid, id), width: width, height: height) // nothing left to prove that way
            rememberForApp(Self.key(pid, id), new == .zero ? nil : new)
            logAnimated("least-size drop window=\(id) pid=\(pid) \(old) -> \(new)")
        }
    }

    /// `andForApp`: for its app too, not only because the window has closed.
    func forget(pid: pid_t, id: UInt32, andForApp: Bool = false) {
        lock.withLock {
            if andForApp { rememberForApp(Self.key(pid, id), nil) }
            mainWindows[Self.key(pid, id)] = nil
            sizes[Self.key(pid, id)] = nil
            unproven[Self.key(pid, id)] = nil
            proportions[Self.key(pid, id)] = nil
        }
    }

    /// `new` takes over what's known of `old`, unless it has a limit of its own or is smaller than that right now.
    func inherit(pid: pid_t, from old: UInt32, to new: UInt32, ifAtLeast shown: CGSize) {
        lock.withLock {
            guard let size = sizes[Self.key(pid, old)], sizes[Self.key(pid, new)] == nil,
                  shown.width >= size.width - 1, shown.height >= size.height - 1
            else { return }
            sizes[Self.key(pid, new)] = size
            unproven[Self.key(pid, new)] = unproven[Self.key(pid, old)]
            mainWindows[Self.key(pid, new)] = mainWindows[Self.key(pid, old)]
            logAnimated("least-size inherit window=\(new) from=\(old) \(size)")
        }
    }
}

final class AnimatingWindowRegistry: @unchecked Sendable {
    static let shared = AnimatingWindowRegistry()
    private let lock = NSLock()
    private var ignoreUntil: [UInt64: CFAbsoluteTime] = [:]
    // Notifications are delivered asynchronously, so keep ignoring them briefly after the last step.
    private static let gracePeriod: CFTimeInterval = 0.25

    private static func key(_ pid: pid_t, _ id: UInt32) -> UInt64 { UInt64(UInt32(bitPattern: pid)) << 32 | UInt64(id) }

    func markAnimating(pid: pid_t, id: UInt32) {
        lock.withLock { ignoreUntil[Self.key(pid, id)] = .infinity }
    }

    func markFinished(pid: pid_t, id: UInt32) {
        lock.withLock { ignoreUntil[Self.key(pid, id)] = CFAbsoluteTimeGetCurrent() + Self.gracePeriod }
    }

    func isAnimating(pid: pid_t, id: UInt32) -> Bool {
        lock.withLock {
            let key = Self.key(pid, id)
            guard let until = ignoreUntil[key] else { return false }
            if CFAbsoluteTimeGetCurrent() < until { return true }
            ignoreUntil[key] = nil
            return false
        }
    }
}

/// Lives on one app's AX thread; every method must be called on that thread (it's wrapped in ThreadGuardedValue).
final class FrameAnimator {
    private struct Animation {
        let window: AXUIElement
        let from: Rect
        let to: Rect
        let start: CFAbsoluteTime
        let duration: CFTimeInterval
        var current: Rect
        /// Long trips (to another screen) speed up and slow down gently; short ones ease out.
        var isLongTrip: Bool = false
        /// Speeds up gently as well as slowing down gently (a long trip that starts from rest).
        var easesIn: Bool = false
        var display: CGDirectDisplayID = 0
        /// Set for a slide that began while the user was dragging another window (the one it swapped places with):
        /// which press of the mouse button that was. It carries on through that press, and no other.
        var startedDuringPress: UInt32? = nil
        var writtenSize: CGSize? = nil
        var writtenTopLeft: CGPoint? = nil
        /// The position of this step has been written a second time (see the landing timer).
        var didRewritePosition = false

        var resizes: Bool { abs(to.width - from.width) >= 0.5 || abs(to.height - from.height) >= 0.5 }
        /// The right (bottom) edge travels less than the left (top) one, so it's the edge to hold steady: see step().
        var anchorsRight: Bool { resizes && abs(to.maxX - from.maxX) + 0.5 < abs(to.minX - from.minX) }
        var anchorsBottom: Bool { resizes && abs(to.maxY - from.maxY) + 0.5 < abs(to.minY - from.minY) }
        /// Set when the app won't take the sizes it's asked for where the window is (see step()).
        var isSizeStuck = false
        /// Grows away from an edge it holds steady (to the left with its right edge fixed, or upwards).
        var growsFromAnchor: Bool { anchorsRight && to.width > from.width + 0.5 || anchorsBottom && to.height > from.height + 0.5 }
        var followsShownSize: Bool { (anchorsRight || anchorsBottom) && !growsFromAnchor && !isSizeStuck && !isLongTrip }
        var leapfrogs: Bool { growsFromAnchor && !isSizeStuck && !isLongTrip }
        /// The size the window server had when the position was last written, and when a size it hasn't shown yet was
        /// first asked for.
        var shownSize: CGSize? = nil
        var sizeAskedAt: CFAbsoluteTime? = nil
        /// How many sizes in a row a leapfrogging slide has waited for in vain.
        var sizeMisses = 0
        /// The slide is over, bar waiting for the last size to show (until `landingDeadline`): `landingSize`, which
        /// is the tile's unless the app stops short of it.
        var landingDeadline: CFAbsoluteTime? = nil
        var landingSize: CGSize? = nil
    }

    private var animations: [UInt32: Animation] = [:]
    private var lastTargets: [UInt32: Rect] = [:]
    private var parked: Set<UInt32> = []
    /// Where a window was last seen when it wasn't where its tile says, and how often that's been corrected.
    private var refusals: [UInt32: (shown: Rect, time: CFAbsoluteTime, tries: Int)] = [:]
    /// The tile a window was last asked into again because its size was a little out (see checkLater).
    private var smallSizeFixes: [UInt32: Rect] = [:]
    /// Windows that were asked smaller first for a size a little too big, and came back the same size (see look).
    private var windowsShrinkingFirstDidNothingFor: Set<UInt32> = []
    /// The late looks at a window that are still to come (checkLater): for which tile, which run of them it is, how
    /// often that run and the ones it took over from have corrected the window, and the size it had at the last look.
    /// See recheckLeastSize: the latest run of rechecks for each window, and when its last few limits were dropped.
    private var leastSizeRechecks: [UInt32: Int] = [:]
    private var leastSizeDrops: [UInt32: [CFAbsoluteTime]] = [:]
    /// Windows that have just been asked for less than their least size, to see whether they take it.
    private var leastSizesBeingTried: Set<UInt32> = []
    private var checkChains: [UInt32: (target: Rect, run: Int, corrections: Int, lastSize: CGSize?)] = [:]
    private var checkRuns = 0
    private var timer: CFRunLoopTimer? = nil
    private var landingTimer: CFRunLoopTimer? = nil
    private var ticker: DisplayTicker? = nil
    private var lastTick: CFAbsoluteTime = 0
    private var app: AXUIElement? = nil
    private var pid: pid_t = 0
    private var didTurnOffEnhancedUserInterface = false
    private static let frameInterval: CFTimeInterval = 1.0 / 120
    private static let slowStepLimit: CFTimeInterval = 0.05
    private static let tickerSilence: CFTimeInterval = 0.04
    private static let landingTime: CFTimeInterval = 0.06
    private static let sizeStuckTime: CFTimeInterval = 0.05
    private static let slowStepsBeforeGivingUp = 3
    private static let longTripDistance: CGFloat = 600
    private var slowSteps = 0

    func animate(
        _ window: AXUIElement, id: UInt32, to target: Rect, app: AXUIElement, pid: pid_t, duration: CFTimeInterval,
        growFrom: Rect? = nil, slidesDuringDrag: Bool = false,
    ) {
        self.app = app
        self.pid = pid
        // A new window grows into its tile from `growFrom` (apps with a minimum size start at that size instead).
        if let start = growFrom, !isLeftMouseButtonPressed {
            if animations.removeValue(forKey: id) != nil { AnimatingWindowRegistry.shared.markFinished(pid: pid, id: id) }
            parked.remove(id)
            lastTargets[id] = target
            jump(window, start)
            animations[id] = Animation(window: window, from: start, to: target, start: CFAbsoluteTimeGetCurrent() + slideStartDelay, duration: duration,
                                       current: start, display: target.center.display ?? CGMainDisplayID())
            AnimatingWindowRegistry.shared.markAnimating(pid: pid, id: id)
            startTimerIfNeeded()
            return
        }
        // Window Tiler re-applies the layout often; the same target keeps the running slide going.
        if let running = animations[id], running.to.isClose(to: target) { return }
        let wasParked = parked.remove(id) != nil
        let repeatsLastTarget = animations[id] == nil && lastTargets[id]?.isClose(to: target) == true
        lastTargets[id] = target
        // A window at rest that's asked for the frame it already has (every window but the one that changed, on every
        // layout pass) costs one look at the window server instead of four writes to its app.
        var wasMovedAway = false
        if repeatsLastTarget, !wasParked, let shown = windowServerRect(id) {
            if shown.isClose(to: target) {
                refusals[id] = nil
                return
            }
            // Not where it was put. If it's exactly where the last try left it, the app won't take the frame (a
            // minimum size, Terminal's text grid): trying again changes nothing. A window that's a long way out is
            // tried again, in case the app was only busy or dropped the frame (Brave), but less and less often: after
            // 1 s, 2 s, 4 s and so on up to every 30 s, so an app that really won't take it isn't pestered.
            let now = CFAbsoluteTimeGetCurrent()
            if let last = refusals[id], last.shown.isClose(to: shown) {
                let mayRetry = shown.isClearlyOff(from: target) && now - last.time > min(30, pow(2, Double(last.tries - 1)))
                if !mayRetry { return }
                refusals[id] = (shown, now, last.tries + 1)
                logAnimated("retry window=\(id) try \(last.tries + 1): at \(shown), tile \(target)")
            } else {
                refusals[id] = (shown, now, 1)
                // Something else moved it (dropped back on its own tile after a drag): it slides home.
                wasMovedAway = abs(shown.topLeftX - target.topLeftX) > 8 || abs(shown.topLeftY - target.topLeftY) > 8
                // With the button down that something is the user, dragging or resizing a window whose app hasn't
                // told Window Tiler yet: it's left alone. Every release is followed by a pass that looks again.
                if isLeftMouseButtonPressed {
                    refusals[id] = nil
                    return
                }
            }
        } else if !repeatsLastTarget {
            refusals[id] = nil
        }
        let wasRunning = animations[id] != nil
        guard let from = animations[id]?.current ?? getAxRect(window: window) else {
            // No answer (a busy app). Nothing was applied, so the next pass starts afresh rather than counting this
            // as a frame the window was given.
            lastTargets[id] = nil
            refusals[id] = nil
            return stopTimerIfIdle()
        }
        // Already there (a window that was tiled before Window Tiler started, or one whose tile came back).
        if !wasRunning, from.isClose(to: target), !wasParked { return }
        // A window that has just gone into macOS full screen or been minimised is still in the tiles until the next
        // complete refresh notices. Writing its tile's frame to it now would fight the system's own animation.
        if isOutOfTiles(window) {
            forget(id)
            return stopTimerIfIdle()
        }
        guard !from.isClose(to: target), !wasParked, !repeatsLastTarget || wasMovedAway, from.isMostlyOnScreen,
              !isLeftMouseButtonPressed || slidesDuringDrag
        else {
            animations[id] = nil
            // Asking smaller first is for a window that has already refused this tile, not for one being given a
            // new one: on every pass of a quick divider drag it made the neighbour flinch 60 points narrower.
            if wasRunning { jump(window, target, id: id) } else { correct(window, id: id, from: from, to: target, shrinksFirst: repeatsLastTarget) }
            // A window that still isn't in its tile after two tries is tried again now and then (above), but not
            // looked at three more times after each one: for a window that can never fit, that was four corrections
            // every 30 s for good.
            if !repeatsLastTarget || (refusals[id]?.tries ?? 1) <= 2 { checkLater(window, id: id, target) }
            stopTimerIfIdle()
            return
        }
        // A long trip (to another screen) takes longer, so it reads as a move rather than a jump: up to twice as long.
        // Windows re-tiled on one screen all keep the same timing, however far each goes, so shared edges stay together.
        let distance = hypot(target.center.x - from.center.x, target.center.y - from.center.y)
        let fromDisplay = from.center.display, toDisplay = target.center.display
        let isLongTrip = distance > Self.longTripDistance && fromDisplay != toDisplay
        let tripDuration = isLongTrip ? duration * (1 + min(1, (distance - Self.longTripDistance) / 1600)) : duration
        // A slide that's sent somewhere else on the way is already moving: it carries on at speed rather than
        // stopping to speed up again.
        let isAlreadyMoving = animations[id] != nil
        // Stepped in time with the faster of the screens it's on.
        let display = [fromDisplay, toDisplay].compactMap { $0 }.max { $0.refreshRate < $1.refreshRate } ?? CGMainDisplayID()
        // A slide from rest starts a moment late, with every other one, so a resize stand-in's picture is ready for it.
        animations[id] = Animation(window: window, from: from, to: target, start: CFAbsoluteTimeGetCurrent() + (isAlreadyMoving ? 0 : slideStartDelay), duration: tripDuration,
                                   current: from, isLongTrip: isLongTrip, easesIn: isLongTrip && !isAlreadyMoving, display: display,
                                   startedDuringPress: slidesDuringDrag && isLeftMouseButtonPressed ? leftMouseDownCount : nil)
        AnimatingWindowRegistry.shared.markAnimating(pid: pid, id: id)
        startTimerIfNeeded()
    }

    func markParked(_ id: UInt32) {
        parked.insert(id)
        lastTargets[id] = nil
        refusals[id] = nil
    }

    /// Frame animation patch: a picture of the window slides and resizes in its place (resizeStandIn.swift), so the
    /// window itself is put out of sight at `hideAt`: only moved, so its app doesn't lay it out again. Window Tiler
    /// ignores what that move sets off until the window lands.
    func hideUnderStandIn(_ window: AXUIElement, id: UInt32, at hideAt: CGPoint) {
        forget(id)
        parked.insert(id)
        AnimatingWindowRegistry.shared.markAnimating(pid: pid, id: id)
        if let app {
            _ = try? disableAnimations(app: app, RunLoopJob(.nonCancellable)) {
                window.set(Ax.topLeftCornerAttr, Point(x: hideAt.x, y: hideAt.y))
            }
        }
        stopTimerIfIdle()
    }

    /// Frame animation patch: the stand-in has reached the window's tile. The window is given its new frame in one go,
    /// the one time its app lays it out for this slide, and looked at later as after any slide.
    func landFromStandIn(_ window: AXUIElement, id: UInt32, at target: Rect) {
        parked.remove(id)
        refusals[id] = nil
        lastTargets[id] = target
        jump(window, target, id: id)
        checkLater(window, id: id, target, delays: [0.08, 0.3, 0.6, 1.0, 2.0])
    }

    /// Ends a running slide where it is (the window is going fullscreen, minimised or closed).
    func stop(_ id: UInt32) {
        forget(id)
        stopTimerIfIdle()
    }

    /// Drops everything known about a window's frame: its slide, and the tile it was last given, so the late checks
    /// leave it alone and the next frame it's given is applied afresh.
    private func forget(_ id: UInt32) {
        if animations.removeValue(forKey: id) != nil { AnimatingWindowRegistry.shared.markFinished(pid: pid, id: id) }
        lastTargets[id] = nil
        refusals[id] = nil
        checkChains[id] = nil
        smallSizeFixes[id] = nil
    }

    /// The window has closed: nothing about it is kept.
    func windowClosed(_ id: UInt32) {
        forget(id)
        parked.remove(id)
        windowsShrinkingFirstDidNothingFor.remove(id)
        leastSizeRechecks[id] = nil
        leastSizeDrops[id] = nil
        stopTimerIfIdle()
    }

    /// In macOS full screen, or minimised (or on its way there): not a window to write a tile's frame to.
    private func isOutOfTiles(_ window: AXUIElement) -> Bool {
        let (isFullscreen, isMinimized) = window.getMultiple(Ax.isFullscreenAttr, Ax.minimizedAttr)
        return isFullscreen.valueOrNil == true || isMinimized.valueOrNil == true
    }

    /// Ends a running slide at its target (another frame change is about to be applied on top of it, or the user
    /// pressed the mouse button).
    func finish(_ id: UInt32) {
        if let animation = animations.removeValue(forKey: id) {
            jump(animation.window, animation.to, id: id)
            checkLater(animation.window, id: id, animation.to) // a window that's then parked is left alone: lastTargets is cleared
        }
        stopTimerIfIdle()
    }

    func stopAll() {
        for id in animations.keys { AnimatingWindowRegistry.shared.markFinished(pid: pid, id: id) }
        animations = [:]
        stopTimerIfIdle()
    }

    private func finishAll() {
        for id in Array(animations.keys) { finish(id) }
    }

    private func startTimerIfNeeded() {
        // One step for each frame the screen draws: a step the screen never shows is a wasted redraw for the app (two
        // of them per frame on a 60 Hz screen at the old fixed 120 Hz), and steps out of time with the screen show as
        // uneven movement. Each step starts just after a frame, so its writes have the whole frame to land together.
        let display = animations.values.map(\.display).max { $0.refreshRate < $1.refreshRate } ?? CGMainDisplayID()
        if ticker == nil {
            ticker = DisplayTicker(runLoop: CFRunLoopGetCurrent()) { [weak self] in
                guard let self, self.timer != nil else { return }
                self.lastTick = CFAbsoluteTimeGetCurrent()
                self.step()
            }
        }
        ticker?.start(on: display)
        if timer != nil { return }
        // Turned off once for the whole slide rather than on every step (upstream does it per frame change).
        if let app, app.getIndividual(Ax.enhancedUserInterfaceAttr).valueOrNil == true {
            app.set(Ax.enhancedUserInterfaceAttr, false)
            didTurnOffEnhancedUserInterface = true
        }
        // The timer only steps while the screen isn't telling us about its frames (before the first one, or never).
        let timer = CFRunLoopTimerCreateWithHandler(kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + Self.frameInterval, Self.frameInterval, 0, 0) { [weak self] _ in
            guard let self, CFAbsoluteTimeGetCurrent() - self.lastTick > Self.tickerSilence else { return }
            self.step()
        }
        CFRunLoopAddTimer(CFRunLoopGetCurrent(), timer, .commonModes)
        self.timer = timer
        // Looks every millisecond for a size that has just shown up, to put the window where that size belongs (see
        // step()). A look is a few microseconds.
        let landingTimer = CFRunLoopTimerCreateWithHandler(kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + 0.001, 0.001, 0, 0) { [weak self] _ in
            guard let self else { return }
            var landed: Set<UInt32> = []
            for (id, animation) in self.animations where animation.followsShownSize || animation.leapfrogs && animation.sizeAskedAt != nil {
                guard let shown = windowServerRect(id)?.size, let last = animation.shownSize,
                      abs(shown.width - last.width) >= 1 || abs(shown.height - last.height) >= 1
                else { continue }
                if animation.leapfrogs {
                    self.animations[id]?.sizeAskedAt = nil
                    self.animations[id]?.shownSize = shown
                    self.animations[id]?.sizeMisses = 0
                    landed.insert(id)
                } else {
                    _ = self.placeForShownSize(id)
                }
            }
            // Its next step starts the moment the last one shows. Only its own: the app's other slides keep to the
            // screen's frames, and an extra step would be a redraw nobody sees.
            if !landed.isEmpty { self.step(only: landed) }
            // AppKit keeps a window's title bar clear of the menu bar of the screen it takes the window to be on, and
            // on the way up to another screen it sometimes applies that to a position it was given: the window drops
            // back under the menu bar for a frame, a flash of the whole window a hand's width lower. Seen within a
            // millisecond here and put right, before the screen has drawn it. Once per step: a window that's really
            // being held there (its title bar would be half under the menu bar) isn't argued with.
            for (id, animation) in self.animations where animation.isLongTrip && !animation.didRewritePosition {
                guard let asked = animation.writtenTopLeft, let shown = windowServerRect(id),
                      abs(shown.topLeftX - asked.x) > 2 || abs(shown.topLeftY - asked.y) > 2
                else { continue }
                animation.window.set(Ax.topLeftCornerAttr, Point(x: asked.x, y: asked.y))
                self.animations[id]?.didRewritePosition = true
            }
        }
        CFRunLoopAddTimer(CFRunLoopGetCurrent(), landingTimer, .commonModes)
        self.landingTimer = landingTimer
    }

    /// Writes the position that holds the steadier edges of a slide where they should be, given the size the window
    /// server is showing right now. False if the write failed.
    private func placeForShownSize(_ id: UInt32) -> Bool {
        guard var animation = animations[id], let shown = windowServerRect(id)?.size else { return true }
        let frame = animation.current
        let topLeft = CGPoint(
            x: (animation.anchorsRight ? frame.maxX - shown.width : frame.topLeftX).rounded(),
            y: (animation.anchorsBottom ? frame.maxY - shown.height : frame.topLeftY).rounded(),
        )
        if let last = animation.shownSize, abs(shown.width - last.width) >= 1 || abs(shown.height - last.height) >= 1 {
            animation.sizeAskedAt = nil // the app is taking sizes
        }
        animation.shownSize = shown
        var isAlive = true
        if animation.writtenTopLeft.map({ abs($0.x - topLeft.x) >= 0.5 || abs($0.y - topLeft.y) >= 0.5 }) ?? true {
            isAlive = animation.window.set(Ax.topLeftCornerAttr, Point(x: topLeft.x, y: topLeft.y))
            animation.writtenTopLeft = topLeft
        }
        animations[id] = animation
        return isAlive
    }

    private func stopTimerIfIdle() {
        guard animations.isEmpty, let timer else { return }
        CFRunLoopTimerInvalidate(timer)
        self.timer = nil
        if let landingTimer { CFRunLoopTimerInvalidate(landingTimer) }
        landingTimer = nil
        ticker?.stop()
        if didTurnOffEnhancedUserInterface, let app {
            app.set(Ax.enhancedUserInterfaceAttr, true)
            didTurnOffEnhancedUserInterface = false
        }
    }

    /// `only`: just these windows' slides (one whose size has just shown), not a step in time with the screen.
    private func step(only: Set<UInt32>? = nil) {
        // The user grabbed something: hand over immediately so a drag or resize is never fought or misread. Slides that
        // the drag itself set off (a window making room for the dragged one) carry on.
        if isLeftMouseButtonPressed {
            let press = leftMouseDownCount
            for (id, animation) in animations where animation.startedDuringPress != press { finish(id) }
            if animations.isEmpty { return }
        }
        let stepStart = CFAbsoluteTimeGetCurrent()
        for (id, animation) in animations where only?.contains(id) ?? true {
            if stepStart < animation.start { continue } // not started yet (slideStartDelay)
            let progress = min(1, (stepStart - animation.start) / animation.duration)
            // At the end of a slide that follows the size being shown, the last size is asked for and given a moment to
            // show, so the window's last move lands with it.
            if progress >= 1, animation.followsShownSize, animation.landingDeadline == nil {
                var landing = animation
                landing.landingDeadline = stepStart + Self.landingTime
                landing.current = animation.to
                if animation.writtenSize.map({ abs($0.width - animation.to.width) >= 0.5 || abs($0.height - animation.to.height) >= 0.5 }) ?? true {
                    _ = animation.window.set(Ax.sizeAttr, animation.to.size)
                    landing.writtenSize = animation.to.size
                }
                // What the app says it has now is all it's going to show: a window that stops short of its tile
                // (Terminal, at its text grid) was waited on for the whole of the landing time, and then hopped.
                landing.landingSize = animation.window.getIndividual(Ax.sizeAttr).valueOrNil ?? animation.to.size
                animations[id] = landing
                _ = placeForShownSize(id)
                continue
            }
            if let deadline = animation.landingDeadline, stepStart < deadline, let shown = windowServerRect(id)?.size,
               let last = animation.landingSize, abs(shown.width - last.width) > 1 || abs(shown.height - last.height) > 1
            {
                continue // still waiting for the last size
            }
            if progress >= 1, animation.leapfrogs, let askedAt = animation.sizeAskedAt, stepStart - askedAt <= Self.sizeStuckTime {
                continue // the last step but one hasn't shown yet
            }
            // A slide that waits for each size to show takes steps as long as the app takes to redraw. With a slow
            // app they'd be few and huge, the steady edge a third of the screen out; so a step only goes so far, and
            // such a slide runs a little over time instead.
            let leapLimit = max(120, 0.22 * max(abs(animation.to.topLeftX - animation.from.topLeftX), abs(animation.to.topLeftY - animation.from.topLeftY)))
            let leapLeft = max(abs(animation.to.topLeftX - animation.current.topLeftX), abs(animation.to.topLeftY - animation.current.topLeftY))
            if progress >= 1, !(animation.leapfrogs && leapLeft > leapLimit) {
                animations[id] = nil
                _ = try? setFrame(animation.window, animation.to.topLeftCorner, animation.to.size, RunLoopJob(.nonCancellable))
                // Apps keep a window inside the screen it's on (Terminal): a size that only fits at the destination is
                // cut down until the window gets there. Ask for it again once it's there.
                if animation.isLongTrip { animation.window.set(Ax.sizeAttr, animation.to.size) }
                AnimatingWindowRegistry.shared.markFinished(pid: pid, id: id)
                checkLater(animation.window, id: id, animation.to, delays: [0.08, 0.3, 0.6, 1.0, 2.0])
                continue
            }
            let eased = animation.easesIn
                ? CGFloat(progress < 0.5 ? 4 * pow(progress, 3) : 1 - pow(-2 * progress + 2, 3) / 2) // ease-in-out cubic
                : CGFloat(1 - pow(1 - progress, 3)) // ease-out cubic
            var frame = animation.from.interpolated(to: animation.to, eased)
            if animation.isLongTrip {
                // On the way to another screen a window pokes past the edge of the one it's leaving, and an app won't
                // take most sizes for a window in that state (AppKit refuses them outright, or holds the window
                // under the menu bar while it resizes, and the window arrives still the size of its old tile). So the
                // trip is in up to three parts: what has to shrink shrinks where the window is, then the window only
                // moves (the cheapest thing for its app to keep up with), then what has to grow grows once it's there.
                let from = animation.from, to = animation.to
                let shrinks = to.width < from.width - 0.5 || to.height < from.height - 0.5
                let grows = to.width > from.width + 0.5 || to.height > from.height + 0.5
                let moveStart = shrinks ? 0.15 : 0, moveEnd = grows ? 0.85 : 1
                let t = min(1, max(0, (progress - moveStart) / (moveEnd - moveStart)))
                func eased(_ t: Double) -> CGFloat {
                    CGFloat(animation.easesIn ? (t < 0.5 ? 4 * pow(t, 3) : 1 - pow(-2 * t + 2, 3) / 2) : 1 - pow(1 - t, 3))
                }
                // Off the main display to one above or below it, the window goes up (or down) first and across
                // after, in an arc: straight up is the shortest way to get clear of the main display, which keeps the
                // skip described at clearOfMainDisplayOnceMostlyOff short.
                let main = CGDisplayBounds(CGMainDisplayID())
                let leavesMainVertically = main.contains(from.center.asCGPoint) && (to.maxY <= main.minY + 1 || to.minY >= main.maxY - 1)
                let movedX = eased(leavesMainVertically ? max(0, (t - 0.3) / 0.7) : t)
                let movedY = eased(leavesMainVertically ? min(1, t / 0.6) : t)
                let shrunk = shrinks ? CGFloat(min(1, progress / moveStart)) : 1
                let grown = grows ? CGFloat(max(0, (progress - moveEnd) / (1 - moveEnd))) : 0
                frame = Rect(
                    topLeftX: from.topLeftX + (to.topLeftX - from.topLeftX) * movedX,
                    topLeftY: from.topLeftY + (to.topLeftY - from.topLeftY) * movedY,
                    width: from.width + (to.width - from.width) * (to.width < from.width ? shrunk : grown),
                    height: from.height + (to.height - from.height) * (to.height < from.height ? shrunk : grown),
                )
                frame = frame.clearOfMainDisplayOnceMostlyOff(towards: to)
                // Having skipped ahead, it waits there for the rest of the way to catch up rather than coming back.
                let last = animation.current
                frame.topLeftX = to.topLeftX < from.topLeftX ? min(frame.topLeftX, last.topLeftX) : max(frame.topLeftX, last.topLeftX)
                frame.topLeftY = to.topLeftY < from.topLeftY ? min(frame.topLeftY, last.topLeftY) : max(frame.topLeftY, last.topLeftY)
            }
            if animation.leapfrogs {
                let leap = max(abs(frame.topLeftX - animation.current.topLeftX), abs(frame.topLeftY - animation.current.topLeftY))
                if leap > leapLimit { frame = animation.current.interpolated(to: frame, leapLimit / leap) }
            }
            var updated = animation
            // A size and a position can't be written together, and they don't show up together either: a position
            // shows at once, a size about a frame later (the app redraws first). A slide that only moves or only
            // resizes is exact. One that does both, with its right or bottom edge the steadier one (a window growing
            // to the left into the space its neighbour left), would show that edge a whole step out on every frame,
            // 250 px at the start of a slide. So there the size is asked for first, and the position is written for
            // whatever size the window server is showing, again each time a new size shows up (landingTimer): the
            // steady edge stays put and the other one moves as the sizes land.
            if animation.followsShownSize {
                var isAlive = true
                let isNewSize = animation.writtenSize.map({ abs($0.width - frame.width) >= 0.5 || abs($0.height - frame.height) >= 0.5 }) ?? true
                // An app that won't take a size that doesn't fit its screen from where the window is (Terminal), or
                // that is at its smallest or largest, never shows the sizes asked for: the window would wait for ever.
                // After a few frames of that, the slide goes on as an ordinary one.
                if let askedAt = animation.sizeAskedAt, stepStart - askedAt > Self.sizeStuckTime {
                    updated.isSizeStuck = true
                    animations[id] = updated
                    continue
                }
                if isNewSize {
                    isAlive = animation.window.set(Ax.sizeAttr, frame.size)
                    updated.writtenSize = frame.size
                    if updated.sizeAskedAt == nil { updated.sizeAskedAt = stepStart }
                }
                updated.current = frame
                animations[id] = updated
                if isAlive { isAlive = placeForShownSize(id) }
                if !isAlive {
                    animations[id] = nil
                    AnimatingWindowRegistry.shared.markFinished(pid: pid, id: id)
                    if windowServerRect(id) != nil { checkLater(animation.window, id: id, animation.to, delays: [0.3, 1.0, 2.0]) }
                }
                continue
            }
            // A window growing away from its steady edge can't do that: apps won't take a size that reaches past the
            // edge of the screen from where the window is, so the position has to go first, and the steady edge is a
            // step short until the size shows. Stepping on in between would show that edge short on one frame and
            // right on the next, a flicker; so its next step waits for the size to show and starts at once when it
            // does. The edge then comes away once and closes up smoothly instead of flickering.
            if animation.leapfrogs, let askedAt = animation.sizeAskedAt {
                if stepStart - askedAt <= Self.sizeStuckTime { continue }
                // That size never showed. One such is let go and the slide steps on; after two in a row the app
                // isn't taking sizes, and it carries on as an ordinary slide.
                updated.sizeAskedAt = nil
                updated.sizeMisses += 1
                if updated.sizeMisses >= 2 { updated.isSizeStuck = true }
            }
            // Otherwise the position goes first: a growing window then has room for its size.
            var topLeft = CGPoint(x: frame.topLeftX.rounded(), y: frame.topLeftY.rounded())
            // But not further down (or right) than the size that's showing leaves room for, when the window is getting
            // shorter (or narrower) on the way: a window sent from one half of a screen to its bottom row moves down,
            // gets shorter and grows wider at once, and moved down while still its old height it pokes out of the
            // bottom of its screen. Onto the main screen, if that's the one below: an Electron or Chromium window is
            // then pulled under the menu bar there, cut to that screen's height, and refuses every size after.
            let goesDownShrinking = animation.to.topLeftY > animation.from.topLeftY + 0.5 && animation.to.height < animation.from.height - 0.5
            let goesRightShrinking = animation.to.topLeftX > animation.from.topLeftX + 0.5 && animation.to.width < animation.from.width - 0.5
            if !animation.isLongTrip, goesDownShrinking || goesRightShrinking, let shown = windowServerRect(id)?.size {
                if goesDownShrinking { topLeft.y = min(topLeft.y, (max(animation.from.maxY, animation.to.maxY) - shown.height).rounded()) }
                if goesRightShrinking { topLeft.x = min(topLeft.x, (max(animation.from.maxX, animation.to.maxX) - shown.width).rounded()) }
            }
            // A failed write means the window is gone (closed, or its app quit).
            var isAlive = true
            if animation.writtenTopLeft.map({ abs($0.x - topLeft.x) >= 0.5 || abs($0.y - topLeft.y) >= 0.5 }) ?? true {
                isAlive = animation.window.set(Ax.topLeftCornerAttr, Point(x: topLeft.x, y: topLeft.y))
                updated.writtenTopLeft = topLeft
                updated.didRewritePosition = false
            }
            // Resizing is what's slow for most apps (they redraw), so the size is only written when it changes.
            if isAlive, animation.resizes,
               animation.writtenSize.map({ abs($0.width - frame.width) >= 0.5 || abs($0.height - frame.height) >= 0.5 }) ?? true
            {
                let waitsForSize = animation.leapfrogs && !updated.isSizeStuck
                let before = waitsForSize ? windowServerRect(id)?.size : nil
                isAlive = animation.window.set(Ax.sizeAttr, frame.size)
                updated.writtenSize = frame.size
                if waitsForSize {
                    // The next step waits for this size to show, unless the app says straight away that it has kept
                    // the one it had (a step smaller than Terminal's text grid, a window at its largest): there's
                    // nothing to wait for then, and waiting froze the slide for 50 ms and cost it the rest of its
                    // leapfrogging. Apps answer with the new size at once, well before they show it.
                    var isKept = false
                    if let before, let now = animation.window.getIndividual(Ax.sizeAttr).valueOrNil {
                        isKept = abs(now.width - before.width) < 1 && abs(now.height - before.height) < 1
                    }
                    if !isKept {
                        updated.sizeAskedAt = CFAbsoluteTimeGetCurrent()
                        updated.shownSize = before ?? windowServerRect(id)?.size
                    }
                }
            }
            guard isAlive else {
                animations[id] = nil
                AnimatingWindowRegistry.shared.markFinished(pid: pid, id: id)
                // Still there, so its app was only too busy to answer: it's put in its tile once it does.
                if windowServerRect(id) != nil { checkLater(animation.window, id: id, animation.to, delays: [0.3, 1.0, 2.0]) }
                continue
            }
            updated.current = frame
            animations[id] = updated
        }
        // Too slow to look smooth (a busy or heavy app): finish now rather than stutter and hold up its AX thread. A
        // single slow step is let go: a window crossing to a screen with another scale redraws once on the way.
        if only != nil {
            // not a whole step: nothing to judge the app's speed by
        } else if CFAbsoluteTimeGetCurrent() - stepStart > Self.slowStepLimit {
            slowSteps += 1
            if slowSteps >= Self.slowStepsBeforeGivingUp { finishAll() }
        } else {
            slowSteps = 0
        }
        if animations.isEmpty { slowSteps = 0 }
        stopTimerIfIdle()
    }

    /// Some apps apply a frame late or drop it (Brave, just after a window leaves full screen or a tab is torn off),
    /// and the resize they do instead arrives while Window Tiler is still ignoring the slide's notifications. Look again
    /// shortly after and re-apply the frame if the window is clearly somewhere else. Small differences are left alone:
    /// apps like Terminal snap their size to a text grid.
    private func checkLater(_ window: AXUIElement, id: UInt32, _ target: Rect, delays: [CFTimeInterval] = [0.3, 1.0, 2.0]) {
        // One run of looks per window: a new one takes over from the last (several used to run side by side, each
        // correcting the window), and for the same tile it carries on the count of what's been tried.
        checkRuns += 1
        let old = checkChains[id].flatMap { $0.target.isClose(to: target) ? $0 : nil }
        checkChains[id] = (target, checkRuns, old?.corrections ?? 0, old?.lastSize)
        look(window, id: id, target, delays: delays, run: checkRuns)
    }

    private func look(_ window: AXUIElement, id: UInt32, _ target: Rect, delays: [CFTimeInterval], run: Int) {
        guard let delay = delays.first else {
            if checkChains[id]?.run == run { checkChains[id] = nil }
            return
        }
        let timer = CFRunLoopTimerCreateWithHandler(kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + delay, 0, 0, 0) { [weak self] _ in
            guard let self, let chain = self.checkChains[id], chain.run == run else { return } // another run took over
            var goesOn = false, next = Array(delays.dropFirst())
            defer {
                if goesOn {
                    self.look(window, id: id, target, delays: next, run: run)
                } else if self.checkChains[id]?.run == run {
                    self.checkChains[id] = nil
                }
            }
            guard self.animations[id] == nil, self.lastTargets[id]?.isClose(to: target) == true, !isLeftMouseButtonPressed else { return }
            // Smaller than its tile only to see whether it can be (recheckLeastSize). Put back before that had been
            // seen, a window that went down to 740 was taken to need the 800 its app's window had needed another time.
            if self.leastSizesBeingTried.contains(id) {
                goesOn = true
                next.insert(0.3, at: 0)
                return
            }
            guard let actual = getAxRect(window: window) else {
                // No answer, but the window is still there (a busy app): look again later.
                goesOn = windowServerRect(id) != nil
                return
            }
            guard actual.isClearlyOff(from: target) else {
                // A window that's the right size but a few points out of place was put there by a frame its app
                // applied late: no app has a reason to refuse a position. (A size that's a little out is left alone:
                // that's an app snapping to a text grid.)
                // Seen at its tile's size, it has nothing outstanding: the next time it's a little out it's asked again.
                if actual.hasSize(of: target) { self.smallSizeFixes[id] = nil }
                if actual.hasSize(of: target), !actual.isClose(to: target), !self.isOutOfTiles(window) {
                    self.correct(window, id: id, from: actual, to: target)
                } else if !actual.hasSize(of: target), self.smallSizeFixes[id]?.isClose(to: target) != true, !self.isOutOfTiles(window) {
                    // A size that's a little out is usually an app's text grid, but it can be a frame that was
                    // applied late or cut short on the way. Asked for once more, late on, and then left.
                    // A window that's a little too big may be refusing the size that just fits, as a window poking
                    // past a screen edge does: it's asked sooner, and for a clearly smaller size first. One that
                    // reaches past the edge of its screen, always. Any other, until that's been seen to make no
                    // difference to it: a window whose size snaps to the nearest step of a grid is a few points too
                    // big in half its tiles, and would flinch 60 points smaller and back in each.
                    let isTooWide = actual.width > target.width + 4, isTooTall = actual.height > target.height + 4
                    let pokesOut = target.center.display.map { display in
                        let screen = CGDisplayBounds(display)
                        return actual.minX < screen.minX - 1 || actual.maxX > screen.maxX + 1 || actual.maxY > screen.maxY + 1
                    } ?? false
                    let shrinksFirst = (isTooWide || isTooTall) && (pokesOut || !self.windowsShrinkingFirstDidNothingFor.contains(id))
                    if delays.count <= (shrinksFirst ? 4 : 2) {
                        self.smallSizeFixes[id] = target
                        logAnimated("look window=\(id) size a little out: \(actual) asked again for \(target)\(shrinksFirst ? ", smaller first" : "")")
                        var didNothing = false
                        if shrinksFirst {
                            AnimatingWindowRegistry.shared.markFinished(pid: self.pid, id: id)
                            window.set(Ax.sizeAttr, CGSize(width: isTooWide ? max(100, target.width - 60) : actual.width,
                                                           height: isTooTall ? max(100, target.height - 60) : actual.height))
                            // (An app answers with the size it has taken straight after a write.) Read before the
                            // tile's frame is asked for again: a window snapping to a text grid rounds that back up to
                            // the size it had, and was taken for one that can't shrink (Terminal, 5 points too tall
                            // at full height, then counted as needing the whole screen's height).
                            if let after = getAxRect(window: window) {
                                didNothing = abs(after.width - actual.width) <= 1 && abs(after.height - actual.height) <= 1
                            }
                        }
                        self.jump(window, target, id: id)
                        // Smaller when asked, and back to what it was in its tile: its size snaps to a grid (Terminal),
                        // and it isn't made to flinch again in every other tile.
                        if shrinksFirst, !didNothing, let back = getAxRect(window: window), back.hasSize(of: actual) {
                            self.windowsShrinkingFirstDidNothingFor.insert(id)
                        }
                        if didNothing {
                            self.windowsShrinkingFirstDidNothingFor.insert(id)
                            // Asked for a clearly smaller size and didn't budge: that's as small as its app lets it go
                            // (Fork won't go below 752 wide, 16 more than half the laptop). The layout is told, as for
                            // a window that's further out, so it gets that much room and its neighbour the rest instead
                            // of the two overlapping. A window snapping to a text grid does shrink, so isn't caught.
                            let width = isTooWide ? actual.width : 0, height = isTooTall ? actual.height : 0
                            if WindowLeastSizes.shared.note(pid: self.pid, id: id, width: width, height: height) {
                                self.recheckLeastSize(window, id: id)
                                Task { @MainActor in scheduleCancellableCompleteRefreshSession(.ax("windowLeastSize")) }
                            }
                        }
                    }
                }
                if delays.count == 1 {
                    self.recheckLeastSize(window, id: id, delays: [1])
                } else if WindowLeastSizes.shared.isUnproven(pid: self.pid, id: id) {
                    // Whether it gives way to a window that has just arrived waits for this (autolayoutShapes.swift).
                    self.recheckLeastSize(window, id: id, delays: [0.2])
                }
                // Fine for now, but some apps misplace the frame late: the later checks still run (a read is cheap).
                goesOn = true
                return
            }
            // Gone into full screen or minimised since: not ours to move any more.
            if self.isOutOfTiles(window) { return self.forget(id) }
            // Corrected twice and still bigger than its tile, and the same size as at the last look (not a window
            // that's only late getting there): that's as small as its app lets it go. The layout is told, and gives
            // it that much room on the pass this asks for.
            let isSettled = chain.lastSize.map { abs($0.width - actual.width) <= 1 && abs($0.height - actual.height) <= 1 } ?? false
            self.checkChains[id]?.lastSize = actual.size
            if chain.corrections >= 2, isSettled {
                let width = actual.width > target.width + 24 ? actual.width : 0, height = actual.height > target.height + 24 ? actual.height : 0
                if width > 0 || height > 0, WindowLeastSizes.shared.note(pid: self.pid, id: id, width: width, height: height) {
                    self.recheckLeastSize(window, id: id)
                    Task { @MainActor in scheduleCancellableCompleteRefreshSession(.ax("windowLeastSize")) }
                    return
                }
                // Otherwise it's been asked twice and hasn't budged (a window at its largest, or one that can't
                // shrink with no room left to give it): asking again changes nothing. It's still tried now and
                // then (animate), in case its app was only busy.
                logAnimated("look window=\(id) won't take its tile: at \(actual), tile \(target); left")
                return
            }
            // An app that had a size cut down (Terminal, after crossing screens) ignores being asked for the size it
            // thinks it already has; asking for a different one first gets it to listen. Terminal rounds sizes to its
            // character grid, so the difference has to be a few characters. Only a window that's too small was cut
            // down, and only in the direction it's short in (the other way it would dip for nothing): one that's
            // too big has a minimum size, and shrinking it first would only make it flicker.
            let isTooNarrow = actual.width < target.width - 24, isTooShort = actual.height < target.height - 24
            let known = WindowLeastSizes.shared.lockedProportions(pid: self.pid, id: id)
            if let known, !actual.hasProportions(known) {
                // It has shown another shape since (another video in the same window).
                WindowLeastSizes.shared.noteLockedProportions(pid: self.pid, id: id, nil)
            }
            if chain.corrections == 0, known == nil, isTooNarrow != isTooShort,
               abs(isTooNarrow ? actual.height - target.height : actual.width - target.width) <= 4
            {
                // It fills its tile one way and stops short the other, as a window that keeps its proportions does (a
                // QuickTime video). Asked for a size that's smaller both ways, such a window keeps its shape; one that
                // was only cut down, or is at its largest, doesn't. The layout is told, and gives it a tile of that
                // shape where it can. (It's also the different size that gets an app to listen, see above.)
                window.set(Ax.sizeAttr, CGSize(width: max(100, (isTooNarrow ? target.width : actual.width) - 60),
                                               height: max(100, (isTooShort ? target.height : actual.height) - 60)))
                if let probed = getAxRect(window: window), abs(probed.width - actual.width) > 8, abs(probed.height - actual.height) > 8,
                   probed.hasProportions(actual.width / actual.height)
                {
                    WindowLeastSizes.shared.noteLockedProportions(pid: self.pid, id: id, actual.width / actual.height)
                    Task { @MainActor in scheduleCancellableCompleteRefreshSession(.ax("windowLockedProportions")) }
                }
            } else if isTooNarrow || isTooShort {
                window.set(Ax.sizeAttr, CGSize(width: isTooNarrow ? max(100, target.width - 60) : actual.width,
                                               height: isTooShort ? max(100, target.height - 60) : actual.height))
            }
            logAnimated("look window=\(id) correction \(chain.corrections + 1): at \(actual), tile \(target), looks left \(delays.count - 1)")
            self.correct(window, id: id, from: actual, to: target)
            self.checkChains[id]?.corrections += 1
            goesOn = true
        }
        CFRunLoopAddTimer(CFRunLoopGetCurrent(), timer, .commonModes)
    }

    /// Puts a window that's at `actual` into `target`, writing only what's wrong. An app that applies frames late
    /// (some Chromium and Electron windows) can apply a size with the position the window had when the size was asked
    /// for, undoing a move made in between; so a window that's already the right size is only moved, and a correction
    /// that needed both settles on the next look at the latest.
    private func correct(_ window: AXUIElement, id: UInt32, from actual: Rect, to target: Rect, shrinksFirst: Bool = true) {
        if actual.hasSize(of: target) {
            AnimatingWindowRegistry.shared.markFinished(pid: pid, id: id)
            window.set(Ax.topLeftCornerAttr, target.topLeftCorner)
        } else {
            // A window that pokes past the edge of its screen (it came from a bigger one and was cut down on the way)
            // refuses the sizes that would just fit, but takes a clearly smaller one, and after that the right one.
            // Only what's too big is asked smaller: a window that's too big because it's at its minimum size refuses
            // that too, and doesn't flinch in the other direction.
            let isTooWide = actual.width > target.width + 24, isTooTall = actual.height > target.height + 24
            // One that has ended up on the main screen while its tile is on another (see step: pulled under the menu
            // bar there and cut to that screen's height) refuses every size where it is, and every position that
            // leaves it reaching back onto the main screen, which at its present height its tile's does. It's first
            // put clear of the main screen, at the top of its tile's own, where it takes its size.
            if let display = target.center.display, display != CGMainDisplayID() {
                let main = CGDisplayBounds(CGMainDisplayID())
                let parked = CGRect(x: target.topLeftX, y: CGDisplayBounds(display).minY, width: actual.width, height: actual.height)
                let isOnMain = CGRect(x: actual.topLeftX, y: actual.topLeftY, width: actual.width, height: actual.height).intersects(main)
                let isTileOnMain = CGRect(x: target.topLeftX, y: target.topLeftY, width: target.width, height: target.height).intersects(main)
                if isOnMain, !isTileOnMain, !parked.intersects(main) {
                    logAnimated("correct window=\(id): on the main screen at \(actual), put clear of it first")
                    AnimatingWindowRegistry.shared.markFinished(pid: pid, id: id)
                    window.set(Ax.topLeftCornerAttr, Point(x: parked.minX, y: parked.minY))
                }
            }
            if shrinksFirst, isTooWide || isTooTall {
                AnimatingWindowRegistry.shared.markFinished(pid: pid, id: id)
                window.set(Ax.sizeAttr, CGSize(width: isTooWide ? max(100, target.width - 60) : actual.width,
                                               height: isTooTall ? max(100, target.height - 60) : actual.height))
            }
            jump(window, target, id: id)
        }
    }

    /// A window can be stuck at a size for a second or two, just after crossing screens or while its app is busy, and
    /// be taken for one that can't go smaller (Claude, noted as needing 523 of the laptop's 856 points of height,
    /// having been 424 high earlier). It then kept more than its share for good: with a tile that size, it was never
    /// asked for less again. So a window at its least size is asked for a smaller one a while after that was noted, and
    /// whenever it settles in a new tile. One that really can't shrink ignores it, and nothing moves. One that does
    /// shrink has its limit dropped, and the layout gives it its share.
    private func recheckLeastSize(_ window: AXUIElement, id: UInt32, delays: [CFTimeInterval] = [3, 20]) {
        guard let delay = delays.first, WindowLeastSizes.shared.get(pid: pid, id: id) != .zero else { return }
        let run = (leastSizeRechecks[id] ?? 0) + 1
        leastSizeRechecks[id] = run
        after(delay) { [weak self] in
            guard let self, self.leastSizeRechecks[id] == run else { return }
            let least = WindowLeastSizes.shared.get(pid: self.pid, id: id)
            guard least != .zero, self.animations[id] == nil, self.lastTargets[id] != nil, !isLeftMouseButtonPressed,
                  let before = getAxRect(window: window), !self.isOutOfTiles(window)
            else { return self.recheckLeastSize(window, id: id, delays: Array(delays.dropFirst())) }
            // Only the way it's held at its limit: with room to spare, the limit makes no difference.
            let isHeldWide = least.width > 0 && before.width <= least.width + 1
            let isHeldTall = least.height > 0 && before.height <= least.height + 1
            guard isHeldWide || isHeldTall else { return }
            AnimatingWindowRegistry.shared.markFinished(pid: self.pid, id: id)
            self.leastSizesBeingTried.insert(id)
            window.set(Ax.sizeAttr, CGSize(width: isHeldWide ? max(100, before.width - 60) : before.width,
                                           height: isHeldTall ? max(100, before.height - 60) : before.height))
            // Read a moment later: some apps (Electron ones) answer with the old size first.
            self.after(0.2) { [weak self] in
                self?.leastSizesBeingTried.remove(id)
                guard let self, self.leastSizeRechecks[id] == run else { return }
                guard let after = getAxRect(window: window) else { return self.recheckLeastSize(window, id: id, delays: Array(delays.dropFirst())) }
                let isWidthWrong = isHeldWide && after.width < least.width - 1, isHeightWrong = isHeldTall && after.height < least.height - 1
                if WindowLeastSizes.shared.prove(pid: self.pid, id: id, width: isHeldWide && !isWidthWrong, height: isHeldTall && !isHeightWrong) {
                    logAnimated("least-size proven window=\(id) \(after)")
                    Task { @MainActor in scheduleCancellableCompleteRefreshSession(.ax("windowLeastSize")) }
                }
                guard isWidthWrong || isHeightWrong else { return self.recheckLeastSize(window, id: id, delays: Array(delays.dropFirst())) }
                // One that shrinks when asked for less, but not to its share, would be noted and dropped for ever.
                let now = CFAbsoluteTimeGetCurrent()
                let drops = (self.leastSizeDrops[id] ?? []).filter { now - $0 < 300 }
                if drops.count < 3 {
                    self.leastSizeDrops[id] = drops + [now]
                    WindowLeastSizes.shared.drop(pid: self.pid, id: id, width: isWidthWrong, height: isHeightWrong)
                }
                if !isLeftMouseButtonPressed, self.animations[id] == nil, let tile = self.lastTargets[id] { self.jump(window, tile, id: id) }
                Task { @MainActor in scheduleCancellableCompleteRefreshSession(.ax("windowLeastSize")) }
            }
        }
    }

    /// Runs `body` on this app's thread, `delay` seconds from now.
    private func after(_ delay: CFTimeInterval, _ body: @escaping () -> Void) {
        let timer = CFRunLoopTimerCreateWithHandler(kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + delay, 0, 0, 0) { _ in body() }
        CFRunLoopAddTimer(CFRunLoopGetCurrent(), timer, .commonModes)
    }

    /// `id`: the moves and resizes this causes are Window Tiler's own doing, and mustn't be read as the user dragging the
    /// window (when the mouse button happens to be down) or start another refresh.
    private func jump(_ window: AXUIElement, _ target: Rect, id: UInt32? = nil) {
        if let id { AnimatingWindowRegistry.shared.markFinished(pid: pid, id: id) }
        guard let app else { return }
        _ = try? disableAnimations(app: app, RunLoopJob(.nonCancellable)) {
            try setFrame(window, target.topLeftCorner, target.size, RunLoopJob(.nonCancellable))
            // The size again once the window is in place, in case its old screen cut it down (see step()).
            window.set(Ax.sizeAttr, target.size)
        }
    }
}

private var isLeftMouseButtonPressed: Bool { CGEventSource.buttonState(.combinedSessionState, button: .left) }
private var leftMouseDownCount: UInt32 { CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown) }

/// Frame animation patch: calls `onTick` on a run loop's thread once for each frame a display draws, just after the
/// frame. If the thread is still busy with the last one, the frame is skipped rather than queued.
private final class DisplayTicker: @unchecked Sendable {
    private let lock = NSLock()
    private var links: [CGDirectDisplayID: CVDisplayLink] = [:]
    private var running: CGDirectDisplayID? = nil
    private var isTickQueued = false
    private let runLoop: CFRunLoop
    private let onTick: () -> Void

    init(runLoop: CFRunLoop, onTick: @escaping () -> Void) {
        self.runLoop = runLoop
        self.onTick = onTick
    }

    func start(on display: CGDirectDisplayID) {
        if running == display { return }
        stop()
        var link = links[display]
        if link == nil {
            unsafe CVDisplayLinkCreateWithCGDisplay(display, &link)
            guard let link else { return }
            unsafe CVDisplayLinkSetOutputHandler(link) { [weak self] _, _, _, _, _ in
                self?.tick()
                return kCVReturnSuccess
            }
            links[display] = link
        }
        if let link, CVDisplayLinkStart(link) == kCVReturnSuccess { running = display }
    }

    func stop() {
        if let running, let link = links[running] { CVDisplayLinkStop(link) }
        running = nil
    }

    /// On the display link's own thread.
    private func tick() {
        let shouldQueue = lock.withLock {
            if isTickQueued { return false }
            isTickQueued = true
            return true
        }
        guard shouldQueue else { return }
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { [self] in
            lock.withLock { isTickQueued = false }
            onTick()
        }
        CFRunLoopWakeUp(runLoop)
    }

    deinit { stop() }
}

private extension CGDirectDisplayID {
    var refreshRate: Double { CGDisplayCopyDisplayMode(self)?.refreshRate ?? 0 }
}

private extension Point {
    /// The display a point is on. Thread-safe, like the rest of the CGDisplay calls here.
    var display: CGDirectDisplayID? {
        var id: CGDirectDisplayID = 0
        var count: UInt32 = 0
        return unsafe CGGetDisplaysWithPoint(asCGPoint, 1, &id, &count) == .success && count > 0 ? id : nil
    }
}

private extension Rect {
    /// For a window on its way off the main display (the one with the menu bar) to `target` on another. The moment
    /// more of a window is on another display than on the main one, macOS drops it back so its title bar is under the
    /// menu bar, for one frame: the whole window flashes most of its own height lower, in every app. It doesn't do
    /// that to a window that's no longer on the main display at all. So from that moment the window is put just clear
    /// of the main display: it skips a couple of frames' worth of the way, at the fastest part of the trip, instead.
    func clearOfMainDisplayOnceMostlyOff(towards target: Rect) -> Rect {
        let main = CGDisplayBounds(CGMainDisplayID())
        let cg = CGRect(x: topLeftX, y: topLeftY, width: width, height: height)
        func area(_ rect: CGRect) -> CGFloat { rect.isNull ? 0 : rect.width * rect.height }
        let onMain = area(cg.intersection(main))
        guard onMain > 0 else { return self }
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &displays, &count) == .success else { return self }
        let mostElsewhere = displays.prefix(Int(count)).filter { $0 != CGMainDisplayID() }
            .map { area(cg.intersection(CGDisplayBounds($0))) }.max() ?? 0
        // "More" is less than half of the whole window still on the main display (what's past the edge of every display
        // counts against it too). A little before that, so the frame that would set it off is never written.
        guard mostElsewhere > 0, onMain < 0.56 * area(cg) else { return self }
        var cleared = self
        if target.maxY <= main.minY + 1 {
            cleared.topLeftY = min(topLeftY, main.minY - height)
        } else if target.minY >= main.maxY - 1 {
            cleared.topLeftY = max(topLeftY, main.maxY)
        } else if target.maxX <= main.minX + 1 {
            cleared.topLeftX = min(topLeftX, main.minX - width)
        } else if target.minX >= main.maxX - 1 {
            cleared.topLeftX = max(topLeftX, main.maxX)
        }
        return cleared
    }

    func hasSize(of other: Rect) -> Bool { abs(width - other.width) <= 1 && abs(height - other.height) <= 1 }

    func isClose(to other: Rect) -> Bool {
        abs(topLeftX - other.topLeftX) < 1 && abs(topLeftY - other.topLeftY) < 1 &&
            abs(width - other.width) < 1 && abs(height - other.height) < 1
    }

    func isClearlyOff(from target: Rect) -> Bool {
        abs(topLeftX - target.topLeftX) > 8 || abs(topLeftY - target.topLeftY) > 8 ||
            abs(width - target.width) > 24 || abs(height - target.height) > 24
    }

    func interpolated(to other: Rect, _ t: CGFloat) -> Rect {
        Rect(
            topLeftX: topLeftX + (other.topLeftX - topLeftX) * t,
            topLeftY: topLeftY + (other.topLeftY - topLeftY) * t,
            width: width + (other.width - width) * t,
            height: height + (other.height - height) * t,
        )
    }

    /// At least half the window is on some display. Windows hidden in a corner (including ones left there by a crash)
    /// are almost entirely off screen, so they jump instead of flying in. CGDisplayBounds is thread-safe and uses the
    /// same top-left coordinates as Accessibility.
    var isMostlyOnScreen: Bool {
        var count: UInt32 = 0
        guard unsafe CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return true }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard unsafe CGGetActiveDisplayList(count, &displays, &count) == .success else { return true }
        let windowRect = CGRect(x: topLeftX, y: topLeftY, width: width, height: height)
        let area = windowRect.width * windowRect.height
        guard area > 0 else { return true }
        let visible = displays.prefix(Int(count)).reduce(CGFloat(0)) { sum, display in
            let overlap = CGDisplayBounds(display).intersection(windowRect)
            return overlap.isNull ? sum : sum + overlap.width * overlap.height
        }
        return visible >= area / 2
    }
}

extension Rect {
    /// Frame animation patch: the windows of a macOS tab group share a frame, apart from the height a tab bar adds.
    func isSameTabGroupFrame(as other: Rect) -> Bool {
        abs(topLeftX - other.topLeftX) <= 4 && abs(topLeftY - other.topLeftY) <= 4 && abs(width - other.width) <= 4 &&
            abs(height - other.height) <= 60
    }
}

/// Frame animation patch: a complete refresh once a replaced tab may count again (see MacApp.applyWindowStatuses).
@MainActor private var demotedTabsRefreshTask: Task<(), any Error>? = nil
@MainActor private func scheduleRefreshForDemotedTabs() {
    if demotedTabsRefreshTask != nil { return }
    demotedTabsRefreshTask = Task.startUnstructured { @MainActor in
        try? await Task.sleep(for: .milliseconds(1100))
        demotedTabsRefreshTask = nil
        scheduleCancellableCompleteRefreshSession(.ax("nativeTabDemoted"))
    }
}

extension Rect {
    /// Frame animation patch: where a new window starts growing into this tile from: a thin strip at the tile's top or
    /// left edge, the side its neighbour is shrinking away towards. It keeps its top left corner and only grows, which
    /// is the one kind of change every app shows exactly as asked (see FrameAnimator.step). Tiles in a column grow
    /// downwards, full-height tiles to the right; a window alone on the screen grows out from its top left corner.
    func growInStart(on screen: Rect) -> Rect {
        let tolerance: CGFloat = 4
        let isFullWidth = abs(minX - screen.minX) < tolerance && abs(maxX - screen.maxX) < tolerance
        let isFullHeight = abs(minY - screen.minY) < tolerance && abs(maxY - screen.maxY) < tolerance
        if !isFullHeight { return Rect(topLeftX: minX, topLeftY: minY, width: width, height: height * 0.1) }
        if !isFullWidth { return Rect(topLeftX: minX, topLeftY: minY, width: width * 0.1, height: height) }
        return Rect(topLeftX: minX, topLeftY: minY, width: width * 0.3, height: height * 0.3)
    }

    /// Frame animation patch: where the stand-in for a closed window shrinks to: a thin strip along the screen edge
    /// its tile is on, away from the neighbour growing into the space (the stand-in is Window Tiler's own window, so it
    /// can move and resize in one go). A window alone on the screen shrinks to its middle.
    func closingStandInEnd(on screen: Rect) -> Rect {
        let tolerance: CGFloat = 4
        let touchesLeft = abs(minX - screen.minX) < tolerance
        let touchesRight = abs(maxX - screen.maxX) < tolerance
        let touchesTop = abs(minY - screen.minY) < tolerance
        let touchesBottom = abs(maxY - screen.maxY) < tolerance
        let stripHeight = height * 0.1
        let stripWidth = width * 0.1
        if !(touchesTop && touchesBottom) && (touchesTop || touchesBottom) {
            return Rect(topLeftX: minX, topLeftY: touchesBottom ? maxY - stripHeight : minY, width: width, height: stripHeight)
        }
        if !(touchesLeft && touchesRight) && (touchesLeft || touchesRight) {
            return Rect(topLeftX: touchesRight ? maxX - stripWidth : minX, topLeftY: minY, width: stripWidth, height: height)
        }
        let scale: CGFloat = 0.3
        return Rect(
            topLeftX: minX + width * (1 - scale) / 2,
            topLeftY: minY + height * (1 - scale) / 2,
            width: width * scale,
            height: height * scale,
        )
    }
}
