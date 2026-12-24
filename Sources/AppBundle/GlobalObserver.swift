import AppKit
import Common

enum GlobalObserver {
    private static func onNotif(_ notification: Notification) {
        // Third line of defence against lock screen window. See: closedWindowsCache
        // Second and third lines of defence are technically needed only to avoid potential flickering
        if (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == lockScreenAppBundleId {
            return
        }
        let notifName = notification.name.rawValue
        Task.startUnstructured { @MainActor in
            if !TrayMenuModel.shared.isEnabled { return }
            if notifName == NSWorkspace.didActivateApplicationNotification.rawValue {
                scheduleCancellableCompleteRefreshSession(.globalObserver(notifName), optimisticallyPreLayoutWorkspaces: true)
            } else {
                scheduleCancellableCompleteRefreshSession(.globalObserver(notifName))
            }
        }
    }

    private static func onHideApp(_ notification: Notification) {
        // Frame animation patch: noted as it comes (on the main queue), not when a refresh gets to it.
        if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
            MainActor.assumeIsolated { noteAppHid(app) }
        }
        let notifName = notification.name.rawValue
        Task.startUnstructured { @MainActor in
            guard let token: RunSessionGuard = .isServerEnabled else { return }
            try await runLightSession(.globalObserver(notifName), token) {
                if config.automaticallyUnhideMacosHiddenApps {
                    if let w = prevFocus?.windowOrNil,
                       w.macAppUnsafe.nsApp.isHidden,
                       // "Hide others" (cmd-alt-h) -> don't force focus
                       // "Hide app" (cmd-h) -> force focus
                       MacApp.allAppsMap.values.count(where: { $0.nsApp.isHidden }) == 1
                    {
                        // Force focus
                        _ = w.focusWindow()
                        w.nativeFocus()
                    }
                    for app in MacApp.allAppsMap.values {
                        app.nsApp.unhide()
                    }
                }
            }
        }
    }

    /// Frame animation patch: the screens' frames and usable areas, as last seen.
    @MainActor private static var screenFrames: [[CGRect]]? = nil

    /// Frame animation patch. Only a change to where the screens are or how much room is on them counts: the same
    /// notice comes as the built-in display's brightness changes (how bright HDR can go), many a second. With no screen
    /// at all (a closed laptop whose monitors have gone to sleep) there's nothing to lay out, and the layout can't do
    /// without one: the screens' coming back is the next change.
    @MainActor private static func onScreensChanged() {
        let frames = NSScreen.screens.map { [$0.frame, $0.visibleFrame] }
        if frames == screenFrames { return }
        screenFrames = frames
        if frames.isEmpty || !TrayMenuModel.shared.isEnabled { return }
        scheduleCancellableCompleteRefreshSession(.globalObserver(NSApplication.didChangeScreenParametersNotification.rawValue))
    }

    @MainActor
    static func initObserver() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main, using: onNotif)
        nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main, using: onNotif)
        nc.addObserver(forName: NSWorkspace.didHideApplicationNotification, object: nil, queue: .main, using: onHideApp)
        nc.addObserver(forName: NSWorkspace.didUnhideApplicationNotification, object: nil, queue: .main, using: onNotif)
        nc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main, using: onNotif)
        nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main, using: onNotif)
        nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { notification in // frame animation patch
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundleId = app?.bundleIdentifier, bundleUrl = app?.bundleURL
            Task.startUnstructured { @MainActor in
                quitUnityHubIfLastEditorQuit(bundleId: bundleId)
                quitBrowserLeftByWebApp(bundleId: bundleId, bundleUrl: bundleUrl)
                flashIfIconIsLeft(of: bundleUrl)
            }
        }
        // Frame animation patch: the Dock or the resolution has changed how much room there is (gcMonitors).
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            Task.startUnstructured { @MainActor in onScreensChanged() }
        }

        NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { event in // frame animation patch
            let timestamp = event.timestamp, location = mouseLocation
            noteMouseDownWithoutCloseButtonTap(at: location, pressedAt: timestamp)
            Task.startUnstructured { @MainActor in
                lastLeftMouseDownLocation = mouseLocation
                lastLeftMouseDownTimestamp = timestamp
                noteFloatingWindowsAtMouseDown()
            }
        }
        NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in // frame animation patch
            // ⌘W, looked at before the window (or a browser's tab, and maybe its window) closes. By the letter typed, not
            // the key.
            guard event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command, !event.isARepeat else { return }
            let key = event.charactersIgnoringModifiers?.lowercased()
            if key == "h" { Task.startUnstructured { @MainActor in noteCommandH() } }
            guard key == "w",
                  let app = NSWorkspace.shared.frontmostApplication
            else { return }
            let lookup = startCommandWLookup(in: app)
            Task.startUnstructured { @MainActor in quitAppIfCommandWClosedItsLastWindow(lookup) }
        }
        NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { event in
            let timestamp = event.timestamp, modifiers = event.modifierFlags, clickCount = event.clickCount // frame animation patch
            // Frame animation patch: where the button was let go, not where the mouse has got to since.
            let releasedAt = event.cgEvent.map { Point(x: $0.location.x, y: $0.location.y) } ?? mouseLocation
            guard let token: RunSessionGuard = .isServerEnabled else { return }
            // todo reduce number of refreshSession in the callback
            //  resetManipulatedWithMouseIfPossible might call its own refreshSession
            //  The end of the callback calls refreshSession
            Task.startUnstructured { @MainActor in
                lastLeftMouseUp = (CFAbsoluteTimeGetCurrent(), mouseLocation) // frame animation patch
                keepFloatingWindowsWhereTheyWereDropped() // frame animation patch
                restoreMinimizedWindowAfterDockClick(at: mouseLocation, heldFor: timestamp - lastLeftMouseDownTimestamp, modifiers: modifiers) // frame animation patch
                fillScreenAfterTitleBarDoubleClick(at: mouseLocation, clickCount: clickCount, modifiers: modifiers) // frame animation patch
                quitAppIfCloseButtonClosedItsLastWindow(at: releasedAt) // frame animation patch
                try await resetManipulatedWithMouseIfPossible()
                let mouseLocation = mouseLocation
                let clickedMonitor = mouseLocation.monitorApproximation
                switch true {
                    // Detect clicks on desktop of different monitors
                    case clickedMonitor.visibleRect.contains(mouseLocation) && clickedMonitor.visibleWorkspace != globalFocus.workspace:
                        _ = try await runLightSession(.globalObserverLeftMouseUp, token) {
                            clickedMonitor.visibleWorkspace.focusWorkspace()
                        }
                    // Detect close button clicks for unfocused windows. Yes, kAXUIElementDestroyedNotification is that unreliable
                    //  And trigger new window detection that could be delayed due to mouseDown event
                    default:
                        scheduleCancellableCompleteRefreshSession(.globalObserverLeftMouseUp)
                }
            }
        }
    }
}
