import AppKit
import Common
import os

// ---------- Frame animation patch: a new window is kept out of sight until it has a tile ----------
//
// A new window is drawn where its app puts it (usually the middle of the laptop), and Window Tiler only takes it
// 60-200 ms later, once it has asked the app about it and worked out its tile. So it showed there full size, then
// vanished into the strip its tile grows in from: it jumped about before finding its place. Now it's moved out of
// sight as soon as its app says it has made it, on the app's own accessibility thread, before anything else is asked.
// The app still shows it where it put it for a frame or two (it draws it before it answers), not for a dozen.
//
// The first frame Window Tiler gives it brings it back: the strip it grows in from, or, for one that slides to its
// tile instead (an app just launched), where the app had put it, so the slide starts there and not from the corner
// (MacApp.setAxFrame). One that turns out not to be tiled is put back where it was.
//
// Only a plain window with a close button that isn't a new tab (a tab has its group's frame, and moving it would move
// the whole group), not while the mouse button is down (a tab being torn off), and not for an app that
// on-window-detected rules apply to (Finder and the like float, and stay where they open).

final class NewWindowParking: Sendable {
    static let shared = NewWindowParking()

    private struct State {
        var isOn = false
        /// Apps with an on-window-detected rule. nil: a rule that could apply to any app, so none is parked.
        var appsWithRules: Set<String>? = []
        /// Where each parked window's app had put it.
        var parked: [UInt32: CGPoint] = [:]
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    /// How often a window still out of sight is looked at: longer than a new window usually takes to be tiled (about
    /// 200 ms), short enough that one that isn't tiled doesn't seem lost.
    private static let lookAgainAfter: TimeInterval = 0.5
    /// One that Window Tiler hasn't taken on yet (its app is slow to answer) is waited for this long,
    private static let longestUnknown: CFTimeInterval = 1
    /// and one with a tile this long.
    private static let longestWait: CFTimeInterval = 3
    /// Apps usually answer about a new window within 100 ms of saying they've made it.
    private static let slowAnswer: CFTimeInterval = 0.15

    /// What the accessibility threads can't ask the main actor: whether Window Tiler is on, and which apps the config
    /// has rules for. Called at the start of every refresh, which follows every change of either.
    @MainActor
    func update() {
        var appIds: Set<String> = []
        var isAnyApp = false
        for callback in config.onWindowDetected {
            guard case .legacy(let matcher) = callback.matcher, let appId = matcher.appId else { isAnyApp = true; break }
            appIds.insert(appId)
        }
        let apps: Set<String>? = isAnyApp ? nil : appIds
        let isOn = TrayMenuModel.shared.isEnabled && isAutolayoutOn
        state.withLock {
            $0.isOn = isOn
            $0.appsWithRules = apps
        }
    }

    /// From refreshObs, on the app's accessibility thread, when it has made `window`.
    func parkIfNew(_ window: AXUIElement, pid: pid_t) {
        let (isOn, appsWithRules) = state.withLock { ($0.isOn, $0.appsWithRules) }
        guard isOn, let appsWithRules, !CGEventSource.buttonState(.combinedSessionState, button: .left) else { return }
        if let bundleId = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier, appsWithRules.contains(bundleId) { return }
        let asked = CFAbsoluteTimeGetCurrent()
        let subrole = axAttribute(window, kAXSubroleAttribute) as? String
        // An app that took this long to answer (busy) has had the window showing where it put it all along: moving it
        // away now would only add a flash before it's tiled.
        guard CFAbsoluteTimeGetCurrent() - asked < Self.slowAnswer else { return }
        guard subrole == kAXStandardWindowSubrole as String,
              axAttribute(window, kAXCloseButtonAttribute) != nil,
              let origin = axPoint(window, kAXPositionAttribute),
              let size = axSize(window, kAXSizeAttribute)
        else { return }
        guard case .succ(let id) = window.containingNativeWindowId() else { return }
        let frame = CGRect(origin: origin, size: size)
        if hasWindowWithFrame(frame, pid: pid, besides: id) { return } // a new tab
        let main = CGDisplayBounds(CGMainDisplayID())
        var hideAt = CGPoint(x: main.maxX - 1, y: main.maxY - 1)
        guard let value = AXValueCreate(.cgPoint, &hideAt) else { return }
        state.withLock { $0.parked[id] = origin }
        guard AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value) == .success else {
            _ = take(id)
            return
        }
        logAnimated("new window=\(id) pid=\(pid) out of sight until it has a tile (its app put it at \(origin))")
        nonisolated(unsafe) let window = window
        Task.startUnstructured { @MainActor [self] in
            let parkedAt = CFAbsoluteTimeGetCurrent()
            while true {
                try? await Task.sleep(for: .seconds(Self.lookAgainAfter))
                guard isParked(id) else { return }
                // A window that has a tile is only waiting for its frame: a refresh held up by a busy app (a Unity
                // editor) didn't get to it for a second, and putting it back first made it jump twice. So is one still
                // down as minimised: Unity makes its window known again as it's restored, and with three editors
                // restored at once they were put back over each other before they got their tiles. Not for ever.
                let waited = CFAbsoluteTimeGetCurrent() - parkedAt
                let window = MacWindow.allWindows.first { $0.macApp.pid == pid && $0.macApp.nativeWindowId(of: $0.windowId) == id }
                let isWaitingForFrame = window.map { $0.parent is TilingContainer || $0.parent === macosMinimizedWindowsContainer } ?? (waited < Self.longestUnknown)
                if !isWaitingForFrame || waited > Self.longestWait { break }
            }
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                guard var origin = take(id), let value = AXValueCreate(.cgPoint, &origin) else { return }
                AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
                logAnimated("new window=\(id) given no tile; put back at \(origin)")
            }
        }
    }

    /// Whether `id` is out of sight, waiting for its first frame.
    func isParked(_ id: UInt32) -> Bool { state.withLock { $0.parked[id] != nil } }

    /// Where the app had put `id`, if it's out of sight; from then on it's Window Tiler's to place.
    func take(_ id: UInt32) -> CGPoint? { state.withLock { $0.parked.removeValue(forKey: id) } }

    private func hasWindowWithFrame(_ frame: CGRect, pid: pid_t, besides id: CGWindowID) -> Bool {
        // Off screen too: by the time a new tab is made, the tab it joins has already gone to the back.
        let windows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { info in
            guard (info[kCGWindowOwnerPID as String] as? pid_t) == pid, (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value != id,
                  let bounds = info[kCGWindowBounds as String].flatMap({ CGRect(dictionaryRepresentation: $0 as! CFDictionary) })
            else { return false }
            return abs(bounds.minX - frame.minX) < 2 && abs(bounds.minY - frame.minY) < 2 &&
                abs(bounds.width - frame.width) < 2 && abs(bounds.height - frame.height) < 2
        }
    }
}

private func axAttribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

private func axPoint(_ element: AXUIElement, _ name: String) -> CGPoint? {
    guard let value = axAttribute(element, name), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    var point = CGPoint.zero
    return AXValueGetValue(value as! AXValue, .cgPoint, &point) ? point : nil
}

private func axSize(_ element: AXUIElement, _ name: String) -> CGSize? {
    guard let value = axAttribute(element, name), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    var size = CGSize.zero
    return AXValueGetValue(value as! AXValue, .cgSize, &size) ? size : nil
}
