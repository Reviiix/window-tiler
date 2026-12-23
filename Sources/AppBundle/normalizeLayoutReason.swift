import Common

/// `notAnswering`: frame animation patch. The apps that have just let a question of this refresh time out (a Unity editor
/// compiling). They aren't asked again: their windows are taken to be as they were, which is what another timeout would
/// come to, a second each later, with every screen's layout waiting for it.
@MainActor func normalizeLayoutReason(notAnswering: Set<MacApp>) async throws {
    for workspace in Workspace.all {
        let windows: [Window] = workspace.allLeafWindowsRecursive
        try await _normalizeLayoutReason(windows.map { ($0, workspace) }, notAnswering: notAnswering)
    }
    try await _normalizeLayoutReason(minimizedWindowsWithHome(), notAnswering: notAnswering)
    try await validateStillPopups(notAnswering: notAnswering)
}

/// Frame animation patch: the same for the windows of one app, which only has to wait for that app to answer (see
/// refreshObs).
@MainActor func normalizeLayoutReason(of app: MacApp) async throws {
    func isOwn(_ window: Window) -> Bool { (window as? MacWindow)?.macApp === app }
    for workspace in Workspace.all {
        try await _normalizeLayoutReason(workspace.allLeafWindowsRecursive.filter(isOwn).map { ($0, workspace) })
    }
    try await _normalizeLayoutReason(minimizedWindowsWithHome().filter { isOwn($0.0) })
}

/// Frame animation patch: a minimised window comes back to the screen it left, if that's still showing, rather than to
/// whichever screen has focus when it's restored (a click on the Dock doesn't move focus). From there it goes on to the
/// Dock's screen if that has room for it, else to the screen with the fewest windows that has room for it, if that has
/// fewer or it has no room where it is (autolayoutShapes.swift).
@MainActor private func minimizedWindowsWithHome() -> [(Window, Workspace)] {
    macosMinimizedWindowsContainer.children.filterIsInstance(of: Window.self)
        .map { ($0, autolayoutHome(of: $0) ?? globalFocus.workspace) }
}

@MainActor private func validateStillPopups(notAnswering: Set<MacApp>) async throws {
    for node in macosPopupWindowsContainer.children {
        let popup = (node as! MacWindow)
        if notAnswering.contains(popup.macApp) { continue } // frame animation patch
        let windowLevel = try await popup.getWindowLevel(.cancellable)
        if try await popup.isWindowHeuristic(windowLevel, .cancellable) == .succ(true) {
            if case .succ = try await popup.relayoutWindow(on: globalFocus.workspace, .cancellable) {
                await runOnWindowDetected(ifConventional: popup)
            }
        }
    }
}

@MainActor private func _normalizeLayoutReason(_ windows: [(Window, Workspace)], notAnswering: Set<MacApp> = []) async throws {
    if windows.isEmpty { return }
    let cm = CancellationMode.cancellable
    let states = try await windows.map(\.0).mapConcurrentlyOnMain(cm) { window in
        if let window = window as? MacWindow, notAnswering.contains(window.macApp) { return window.lastKnownNativeState }
        return try await window.getMacosWindowNativeState(cm)
    }
    for ((window, workspace), state) in zip(windows, states) {
        let isMacosFullscreen = state == .nativeFullscreen
        let isMacosMinimized = state == .nativeMinimized
        let isMacosWindowOfHiddenApp = !isMacosFullscreen && !isMacosMinimized &&
            !config.automaticallyUnhideMacosHiddenApps && window.macAppUnsafe.nsApp.isHidden
        switch window.layoutReason {
            case .standard:
                guard let parent = window.windowParentCases else { continue }
                // Frame animation patch: a tiled window that goes into macOS full screen (a video) keeps its tile.
                // Upstream takes it out of the tiles, so the windows behind it re-tiled to fill the gap, and when it
                // came back it was a new window: the others moved again and it changed sides. Now nothing behind it
                // moves and it comes back to where it was. It just isn't written to while it's away (layoutRecursive).
                let isTiled = parent.kind == .tilingContainer
                let staysInTile = isAutolayoutOn && isMacosFullscreen && isTiled
                if window.isNativeFullscreenInTile != staysInTile {
                    window.isNativeFullscreenInTile = staysInTile
                    if staysInTile {
                        (window as? MacWindow).map { $0.macApp.stopFrameAnimation($0.windowId) }
                    } else {
                        // Back from full screen. The pass that follows comes while macOS is still putting the window
                        // back, and leaves it alone; nothing else happens afterwards to bring another. An app that
                        // snaps its size (Terminal) comes back a few points off the frame it left with, so it's
                        // looked at again once it has landed.
                        Task.startUnstructured { @MainActor in
                            try await Task.sleep(nanoseconds: 1_000_000_000)
                            scheduleCancellableCompleteRefreshSession(.ax("backFromNativeFullscreen"))
                        }
                    }
                }
                if staysInTile { continue }
                switch true {
                    case isMacosFullscreen:
                        window.layoutReason = .macos(prevParentKind: parent.kind)
                        window.bind(to: workspace.macOsNativeFullscreenWindowsContainer, adaptiveWeight: WEIGHT_DOESNT_MATTER, index: INDEX_BIND_LAST)
                    case isMacosMinimized:
                        // Frame animation patch: where it was is remembered, and it's left alone on its way out.
                        if isTiled { autolayoutRememberSlot(of: window, on: workspace) }
                        (window as? MacWindow).map { $0.macApp.stopFrameAnimation($0.windowId) }
                        window.layoutReason = .macos(prevParentKind: parent.kind)
                        window.bind(to: macosMinimizedWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
                    case isMacosWindowOfHiddenApp:
                        if isTiled { autolayoutRememberSlot(of: window, on: workspace) } // frame animation patch
                        window.layoutReason = .macos(prevParentKind: parent.kind)
                        window.bind(to: workspace.macOsNativeHiddenAppsWindowsContainer, adaptiveWeight: WEIGHT_DOESNT_MATTER, index: INDEX_BIND_LAST)
                    default: break
                }
            case .macos(let prevParentKind):
                if !isMacosFullscreen && !isMacosMinimized && !isMacosWindowOfHiddenApp {
                    // Frame animation patch: not restored, only slow to go (fillWhenNothingFits.swift).
                    if window.parent === macosMinimizedWindowsContainer, isStillToBeMinimised(window) { continue }
                    // Frame animation patch: restored from the Dock, it goes to the Dock's screen, or to the screen
                    // with the fewest windows that has room for it (autolayoutShapes.swift).
                    if window.parent === macosMinimizedWindowsContainer { autolayoutWindowOpened(window, isNew: false) }
                    try await exitMacOsNativeUnconventionalState(window: window, prevParentKind: prevParentKind, workspace: workspace, .cancellable)
                }
        }
    }
}

@MainActor func exitMacOsNativeUnconventionalState(
    window: Window,
    prevParentKind: WindowParentCases.Kind,
    workspace: Workspace,
    _ cm: CancellationMode,
) async throws {
    window.layoutReason = .standard
    var relayoutResult: ResOrTimeout<Void> = .succ(())
    switch prevParentKind {
        case .floatingWindowsContainer:
            window.bindAsFloatingWindow(to: workspace)
        case .tilingContainer:
            relayoutResult = try await window.relayoutWindow(on: workspace, cm, forceTile: true)
            if case .succ = relayoutResult { autolayoutWindowReturned(window, to: workspace) } // frame animation patch
        case .macosPopupWindowsContainer: // Since the window was minimized/fullscreened it was mistakenly detected as popup. Relayout the window
            relayoutResult = try await window.relayoutWindow(on: workspace, cm)
        case .macosMinimizedWindowsContainer, .macosFullscreenWindowsContainer, .macosHiddenAppsWindowsContainer: // wtf case, should never be possible. But If encounter it, let's just re-layout window
            relayoutResult = try await window.relayoutWindow(on: workspace, cm)
    }
    if case .timeout = relayoutResult {
        window.layoutReason = .macos(prevParentKind: prevParentKind)
    }
}
