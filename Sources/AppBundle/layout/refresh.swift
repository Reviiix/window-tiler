import AppKit
import Common

@MainActor
private var activeRefreshTask: Task<(), any Error>? = nil

@MainActor
func scheduleCancellableCompleteRefreshSession(
    _ event: RefreshSessionEvent,
    optimisticallyPreLayoutWorkspaces: Bool = false,
) {
    activeRefreshTask?.cancel()
    let prev = activeRefreshTask
    activeRefreshTask = Task.startUnstructured { @MainActor in
        _ = await prev?.result
        try checkCancellation(.cancellable)
        await runHeavyCompleteRefreshSession(
            event,
            assumeCancellable: true,
            optimisticallyPreLayoutWorkspaces: optimisticallyPreLayoutWorkspaces,
        )
    }
}

@MainActor
func runHeavyCompleteRefreshSession(
    _ event: RefreshSessionEvent,
    assumeCancellable: Bool,
    layoutWorkspaces shouldLayoutWorkspaces: Bool = true,
    optimisticallyPreLayoutWorkspaces: Bool = false,
) async {
    let state = signposter.beginInterval(#function, "event: \(event) axTaskLocalAppThreadToken: \(axTaskLocalAppThreadToken?.idForDebug)")
    defer { signposter.endInterval(#function, state) }
    NewWindowParking.shared.update() // frame animation patch
    if !TrayMenuModel.shared.isEnabled { return }
    let sessionStart = CFAbsoluteTimeGetCurrent() // frame animation patch
    let res = await Result {
        try await $refreshSessionEvent.withValue(event) {
            let nativeFocused = try await getNativeFocusedWindow(.cancellable)
            if let nativeFocused { try await debugWindowsIfRecording(nativeFocused, .cancellable) }
            updateFocusCache(nativeFocused)

            if shouldLayoutWorkspaces && optimisticallyPreLayoutWorkspaces { try await layoutWorkspaces() }

            await refreshModel_nonCancellable()
            let appsNotAnswering = try await refresh()
            gcMonitors()

            updateTrayText()
            scheduleDockBadgeUpdate() // frame animation patch
            SecureInputPanel.shared.refresh()
            try await normalizeLayoutReason(notAnswering: appsNotAnswering)
            updateFocusCache(nativeFocused) // frame animation patch: a window that just left the minimised ones can be focused now
            if shouldLayoutWorkspaces { try await layoutWorkspaces() }
        }
    }
    let sessionTook = CFAbsoluteTimeGetCurrent() - sessionStart
    if isAnimatedLogOn {
        if case .failure = res {
            logAnimated("refresh (\(event)) cancelled after \(Int(sessionTook * 1000)) ms")
        } else if sessionTook > 0.3 {
            logAnimated("refresh (\(event)) took \(Int(sessionTook * 1000)) ms")
        }
    }
    switch res {
        case .success(()): break
        case .failure(let err as CancellationError): check(assumeCancellable, "Non cancellable refresh session was canceled: \(err) (\(type(of: err)))")
        case .failure(let err): die("Illegal error: \(err)")
    }
}

@MainActor
func runLightSession<T>(
    _ event: RefreshSessionEvent,
    _: RunSessionGuard,
    syncsFocus: Bool = true, // frame animation patch
    body: @MainActor () async throws -> T,
) async throws -> T {
    let state = signposter.beginInterval(#function, "event: \(event) axTaskLocalAppThreadToken: \(axTaskLocalAppThreadToken?.idForDebug)")
    defer { signposter.endInterval(#function, state) }
    activeRefreshTask?.cancel() // Give priority to runSession
    return try await $refreshSessionEvent.withValue(event) {
        let nativeFocused = try await getNativeFocusedWindow(.cancellable)
        if let nativeFocused { try await debugWindowsIfRecording(nativeFocused, .cancellable) }
        updateFocusCache(nativeFocused)
        let focusBefore = globalFocus.windowOrNil

        await refreshModel_nonCancellable()
        let result = try await body()
        await refreshModel_nonCancellable()

        let focusAfter = globalFocus.windowOrNil

        updateTrayText()
        scheduleDockBadgeUpdate() // frame animation patch
        SecureInputPanel.shared.refresh()
        if !event.isFocusFollowsMouse { try await layoutWorkspaces() }
        if syncsFocus && focusBefore != focusAfter {
            focusAfter?.nativeFocus() // syncFocusToMacOs
        }
        if !event.isFocusFollowsMouse { scheduleCancellableCompleteRefreshSession(event) }
        return result
    }
}

enum RunSessionGuard: Sendable {
    case forceRun

    @MainActor
    static var isServerEnabled: Self? { TrayMenuModel.shared.isEnabled ? forceRun : nil }
    @MainActor
    static func isServerEnabled(orIsEnableCommand command: (any Command)?) -> Self? {
        command is EnableCommand ? .forceRun : .isServerEnabled
    }
    @MainActor
    static func checkServerIsEnabledOrDie(fileId: MyFileId = #myFileId) -> Self {
        .isServerEnabled ?? dieT("server is disabled", fileId: fileId)
    }
}

@MainActor
func refreshModel_nonCancellable() async {
    if refreshSessionEvent?.isFocusFollowsMouse == true {
        await checkOnFocusChangedCallbacks_nonCancellable()
    } else {
        Workspace.garbageCollectUnusedWorkspaces()
        Workspace.forceAssignWorkspaces()
        await checkOnFocusChangedCallbacks_nonCancellable()
        normalizeContainers()
    }
}

/// Returns the apps that didn't answer in time (frame animation patch).
@MainActor
private func refresh() async throws -> Set<MacApp> {
    // Garbage collect terminated apps and windows before working with all windows
    let mapping: [MacApp: ResOrTimeout<[OpaqueWindowId: WindowLifeStatus]>] = try await MacApp
        .refreshAllAndGetAliveWindowIds(frontmostAppBundleId: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    let aliveWindowIds = mapping.values.compactMap(\.valueOrNilIfTimeout).flatMap(\.keys).toSet()
    let timedOutApps = mapping.filter { $0.value == .timeout }.keys.toSet()

    // Frame animation patch: windows are registered before closed ones are collected, so a tab coming to the front
    // of a macOS tab group can take the tile of the one that closed (MacApp.applyWindowStatuses).
    for (app, windows) in mapping {
        // An app that didn't answer in time is left as it was, not treated as having no windows (which would wipe
        // its tab and grow-in state).
        if let statuses = windows.valueOrNilIfTimeout { try await app.applyWindowStatuses(statuses) }
    }
    for window in MacWindow.allWindows {
        if !aliveWindowIds.contains(window.windowId) && !timedOutApps.contains(window.macApp) {
            if window.macApp.holdsClosedTab(window) { continue } // frame animation patch
            window.lifeStatus = .dead
            window.garbageCollect(skipClosedWindowsCache: false)
        }
    }

    // Garbage collect workspaces after apps, because workspaces contain apps.
    Workspace.garbageCollectUnusedWorkspaces()
    return timedOutApps
}

func refreshObs(_: AXObserver, _ element: AXUIElement, notif: CFString, _: UnsafeMutableRawPointer?) {
    let notif = notif as String
    let pid = axTaskLocalAppThreadToken?.pid
    // Frame animation patch: out of sight until it has a tile (newWindowParking.swift). Here, on the app's own thread,
    // before anything else is asked of it.
    if notif == kAXWindowCreatedNotification as String, let pid { NewWindowParking.shared.parkIfNew(element, pid: pid) }
    Task.startUnstructured { @MainActor in
        if notif == kAXWindowMiniaturizedNotification as String, let pid { noteWindowMinimised(pid: pid) } // frame animation patch
        if !TrayMenuModel.shared.isEnabled { return }
        // Frame animation patch: a closed window re-tiles straight away instead of after a complete refresh.
        // runLightSession lays out and then schedules the complete refresh itself.
        if notif == kAXUIElementDestroyedNotification as String, let pid, let app = MacApp.allAppsMap[pid],
           let token: RunSessionGuard = .isServerEnabled
        {
            if (try? await runLightSession(.ax(notif), token) { try await app.refreshWindowsNow() }) != nil { return }
        }
        // Frame animation patch: likewise, a new window tiles once its own app has answered, not every app (a busy
        // app, like a Unity editor mid-import, held new windows back for seconds).
        if notif == kAXWindowCreatedNotification as String, let pid, let app = MacApp.allAppsMap[pid],
           let token: RunSessionGuard = .isServerEnabled
        {
            if (try? await runLightSession(.ax(notif), token) { try await app.refreshWindowsNow() }) != nil { return }
        }
        // Frame animation patch: and a window that's minimised or brought back. Focus is left to macOS here: when a
        // window is minimised it picks the app's next window itself, and Window Tiler raising another would fight it.
        if notif == kAXWindowMiniaturizedNotification as String || notif == kAXWindowDeminiaturizedNotification as String,
           let pid, let app = MacApp.allAppsMap[pid], let token: RunSessionGuard = .isServerEnabled
        {
            if (try? await runLightSession(.ax(notif), token, syncsFocus: false) { try await normalizeLayoutReason(of: app) }) != nil { return }
        }
        scheduleCancellableCompleteRefreshSession(.ax(notif))
    }
}

enum OptimalHideCorner {
    case bottomLeftCorner, bottomRightCorner
}

/// The corner of `monitor` that a window can be hidden in without reaching onto another monitor.
func optimalHideCorner(of monitor: MonitorInfo, among monitors: [MonitorInfo]) -> OptimalHideCorner {
    let xOff = monitor.width * 0.1
    let yOff = monitor.height * 0.1
    // brc = bottomRightCorner
    let brc1 = monitor.rect.bottomRightCorner + Point(x: 2, y: -yOff)
    let brc2 = monitor.rect.bottomRightCorner + Point(x: -xOff, y: 2)
    let brc3 = monitor.rect.bottomRightCorner + Point(x: 2, y: 2)

    // blc = bottomLeftCorner
    let blc1 = monitor.rect.bottomLeftCorner + Point(x: -2, y: -yOff)
    let blc2 = monitor.rect.bottomLeftCorner + Point(x: xOff, y: 2)
    let blc3 = monitor.rect.bottomLeftCorner + Point(x: -2, y: 2)

    func contains(_ monitor: MonitorInfo, _ point: Point) -> Int { monitor.rect.contains(point) ? 1 : 0 }
    let important = 10

    return monitors.sumOfInt { contains($0, blc1) + contains($0, blc2) + important * contains($0, blc3) } <
        monitors.sumOfInt { contains($0, brc1) + contains($0, brc2) + important * contains($0, brc3) }
        ? .bottomLeftCorner
        : .bottomRightCorner
}

@MainActor
private func layoutWorkspaces() async throws {
    if !TrayMenuModel.shared.isEnabled {
        for workspace in Workspace.all {
            workspace.allLeafWindowsRecursive.forEach { ($0 as! MacWindow).unhideFromCorner() } // todo as!
            try await workspace.layoutWorkspace() // Unhide tiling windows from corner
        }
        return
    }
    applyAutolayoutShapes() // frame animation patch
    let monitors = globalUnsortedMonitorInfos
    var monitorToOptimalHideCorner: [Point: OptimalHideCorner] = [:]
    for monitor in monitors {
        monitorToOptimalHideCorner[monitor.rect.topLeftCorner] = optimalHideCorner(of: monitor, among: monitors)
    }

    // to reduce flicker, first unhide visible workspaces, then hide invisible ones
    for monitor in monitors {
        let workspace = monitor.visibleWorkspace
        workspace.allLeafWindowsRecursive.forEach { ($0 as! MacWindow).unhideFromCorner() } // todo as!
        try await workspace.layoutWorkspace()
    }
    for workspace in Workspace.all where !workspace.isVisible {

        // hotfix: A concurrent refresh session may garbage collect the workspace while this loop is suspended
        // todo: drop this hotfix after we linearize all sessions
        guard let monitorInfo = workspace.nodeMonitorInfo else { continue }

        let corner = monitorToOptimalHideCorner[monitorInfo.rect.topLeftCorner] ?? .bottomRightCorner
        for window in workspace.allLeafWindowsRecursive {
            try await (window as! MacWindow).hideInCorner(corner) // todo as!
        }
    }
    placeMinimisedWindows() // frame animation patch
}

@MainActor
private func normalizeContainers() {
    // Can't do it only for visible workspace because most of the commands support --window-id and --workspace flags
    for workspace in Workspace.all {
        workspace.normalizeContainers()
    }
}
