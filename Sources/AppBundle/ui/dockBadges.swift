import AppKit
import Common

// ---------- Frame animation patch: screen numbers on the Dock icons ----------
// A small badge over each Dock icon says which screens that app's windows are on, named as the menu bar names them
// (screenLabels: "M" for the Dock's screen, the others numbered left to right): "2", or "1·M" for an app with windows
// on two. Only windows showing count: a
// minimised window comes back on the Dock's screen whichever it left, so it has no screen to show, and an app with
// only minimised windows, none open, or hidden, gets no badge until one shows again. macOS doesn't let one app badge
// another's Dock icon, so the badges are little windows of Window Tiler's own, laid over the Dock where its
// accessibility tree says each icon is.
// Two copies of one app (two Unity editors) each have an icon, and each gets its own copy's screens. The Dock doesn't
// say which copy an icon is, but it gives a later copy its icon after the earlier one's, so the app's icons are
// matched to its copies in the order they started.

/// Dock icons by app, as the Dock last reported them: the app's bundle, the icon's frame (from the top left), and
/// whether the app is running (an app kept in the Dock has an icon when it isn't).
private struct DockIcon: Sendable, Equatable { let appUrl: URL; let frame: CGRect; let isRunning: Bool }

/// Which badge: the app, and which of its icons (0 for the first, 1 for a second copy's).
private struct BadgeKey: Hashable { let appUrl: URL; let copy: Int }

@MainActor private var badgeWindows: [BadgeKey: BadgeWindow] = [:]

/// Everything the badges are made from, apart from which copies of an app are running.
private struct BadgeInputs: Equatable {
    let icons: [DockIcon]
    let screens: [pid_t: Set<Int>]
    let screenLabels: [String]
    let letterSettings: [String: String]
    let mainScreenHeight: CGFloat?
    let knownPids: Set<pid_t>
}

/// What the badges now showing were made from, so a look at the Dock that finds nothing new ends there. nil when they
/// have to be gone through again whatever it finds: an app has started or quit, or its icons and copies didn't match.
@MainActor private var shownBadgeInputs: BadgeInputs? = nil
@MainActor private var badgeTimer: Timer? = nil

// One look at the Dock at a time. A look asked for while one is waiting keeps the earlier time, so a stream of
// refreshes (a window being dragged) can't keep putting it off; one asked for during a look comes straight after it.
@MainActor private var dockLookWait: Task<(), any Error>? = nil
@MainActor private var nextDockLook: ContinuousClock.Instant? = nil
@MainActor private var isLookingAtDock = false
/// The Dock's icons at the last look, to see whether they're moving.
@MainActor private var lastDockIcons: [DockIcon]?? = nil
/// Until when the Dock is looked at every frame, so the badges move with its icons as they slide.
@MainActor private var followDockUntil: ContinuousClock.Instant = .now

@MainActor
func initDockBadges() {
    // The Dock rearranges itself without telling anyone (an icon dragged, an app launched or quit), so it's looked
    // at now and then as well as after every change to the windows.
    badgeTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
        Task.startUnstructured { @MainActor in scheduleDockBadgeUpdate(after: 0) }
    }
    badgeTimer?.tolerance = 0.5 // it can wait for something else to wake the Mac
    let nc = NSWorkspace.shared.notificationCenter
    for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                 NSWorkspace.activeSpaceDidChangeNotification]
    {
        // When an app quits, the Dock waits about half a second, then slides the icons after it along for another
        // half: the badges follow them all the way rather than jumping once they've stopped.
        nc.addObserver(forName: name, object: nil, queue: .main) { _ in
            Task.startUnstructured { @MainActor in
                shownBadgeInputs = nil
                followDock(for: .milliseconds(1500))
            }
        }
    }
    scheduleDockBadgeUpdate(after: 0)
}

/// Called after every refresh: windows moved, opened, closed or were minimised.
@MainActor
func scheduleDockBadgeUpdate(after delay: TimeInterval = 0.15) {
    lookAtDock(at: .now + .milliseconds(Int(delay * 1000)))
}

@MainActor
private func followDock(for duration: Duration) {
    followDockUntil = max(followDockUntil, .now + duration)
    lookAtDock(at: .now)
}

@MainActor
private func lookAtDock(at time: ContinuousClock.Instant) {
    if let nextDockLook, nextDockLook <= time { return }
    nextDockLook = time
    if isLookingAtDock { return } // it looks again when it's done
    dockLookWait?.cancel()
    dockLookWait = Task.startUnstructured { @MainActor in
        try await Task.sleep(until: time, clock: .continuous)
        try Task.checkCancellation()
        nextDockLook = nil
        isLookingAtDock = true
        let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
        let icons: [DockIcon]? = if let dock, isDockShowing(dock) {
            await Task.detached(operation: { readDockIcons(dock.processIdentifier) }).value
        } else {
            nil
        }
        updateDockBadges(icons)
        isLookingAtDock = false
        let now = ContinuousClock.now
        // Icons that moved since the last look are probably still sliding: keep up with them until they stop.
        if lastDockIcons.map({ $0 != icons }) ?? true {
            lastDockIcons = .some(icons)
            followDockUntil = max(followDockUntil, now + .milliseconds(250))
        }
        if let next = nextDockLook {
            nextDockLook = nil
            lookAtDock(at: now < followDockUntil ? min(next, now + .milliseconds(16)) : next)
        } else if now < followDockUntil {
            lookAtDock(at: now + .milliseconds(16))
        }
    }
}

@MainActor
private func updateDockBadges(_ icons: [DockIcon]?) {
    guard TrayMenuModel.shared.isEnabled, let icons else {
        removeAllBadges()
        return
    }
    unpinClosedApps(Set(icons.filter { !$0.isRunning }.map(\.appUrl)))
    // The screens each running copy of an app has a window showing on, by position left to right (from 1).
    var numbers: [ObjectIdentifier: Int?] = [:]
    func screenNumber(_ workspace: Workspace) -> Int? {
        if let known = numbers[ObjectIdentifier(workspace)] { return known }
        let number = workspace.workspaceMonitorInfo.monitorId_oneBased
        numbers[ObjectIdentifier(workspace)] = .some(number)
        return number
    }
    var screens: [pid_t: Set<Int>] = [:]
    for window in MacWindow.allWindows where window.lifeStatus == .alive {
        switch window.windowParentCases {
            case .tilingContainer, .floatingWindowsContainer: break
            default: continue // minimised, hidden, in macOS full screen, or a popup
        }
        guard !window.isHiddenInCorner,
              let workspace = window.nodeWorkspace, workspace.isVisible,
              let number = screenNumber(workspace)
        else { continue }
        screens[window.macApp.pid, default: []].insert(number)
    }
    let letterSettings = dockLetterSettings()
    let labels = screenLabels(globalSortedMonitorInfos)
    let inputs = BadgeInputs(
        icons: icons, screens: screens, screenLabels: labels, letterSettings: letterSettings,
        mainScreenHeight: NSScreen.screens.first?.frame.height, knownPids: Set(MacApp.allAppsMap.keys),
    )
    if inputs == shownBadgeInputs, badgeWindows.values.allSatisfy(\.isPlaced), letterBadgeWindows.values.allSatisfy(\.isPlaced) { return }
    var isEveryCopyMatched = true
    var shown: Set<BadgeKey> = []
    var shownLetters: Set<BadgeKey> = []
    var livePids: Set<pid_t> = []
    for (url, appIcons) in Dictionary(grouping: icons.filter(\.isRunning), by: \.appUrl) {
        let copies = runningCopies(of: url)
        livePids.formUnion(copies)
        // (No copy at all is an icon kept for an app that has gone, as Unity Hub's is while an editor it started runs.)
        if !copies.isEmpty, copies.count != appIcons.count { isEveryCopyMatched = false }
        for (index, icon) in appIcons.enumerated() {
            // Matched in order when there's an icon for every copy; when not (the Dock catching up with an app that
            // has just started or quit), every icon shows all the copies' screens until the next look.
            let pids = copies.count == appIcons.count ? [copies[index]] : copies
            // A letter, for as long as the copy runs, windows or not. Unmatched, only one all the copies share.
            let letters = Set(pids.map { dockLetter(of: url, pid: $0, letterSettings) })
            if letters.count == 1, let letter = letters.first ?? nil {
                let key = BadgeKey(appUrl: url, copy: index)
                shownLetters.insert(key)
                showLetterBadge(letter, for: icon, key)
            }
            let showing = pids.reduce(into: Set<Int>()) { $0.formUnion(screens[$1] ?? []) }
            guard !showing.isEmpty else { continue }
            let key = BadgeKey(appUrl: url, copy: index)
            shown.insert(key)
            showBadge(showing.sorted().map { labels.indices.contains($0 - 1) ? labels[$0 - 1] : String($0) }, for: icon, key)
        }
    }
    for (key, badge) in badgeWindows where !shown.contains(key) {
        badge.orderOut(nil)
        badgeWindows[key] = nil
    }
    for (key, badge) in letterBadgeWindows where !shownLetters.contains(key) {
        badge.orderOut(nil)
        letterBadgeWindows[key] = nil
    }
    dataFolders = dataFolders.filter { livePids.contains($0.key) }
    shownBadgeInputs = isEveryCopyMatched ? inputs : nil
}

/// The running copies of the app at `url` that have a Dock icon, the earliest started first. (A Unity editor's import
/// workers are copies of Unity too, but in the background, with no icon.)
@MainActor
private func runningCopies(of url: URL) -> [pid_t] {
    NSWorkspace.shared.runningApplications
        .filter { $0.activationPolicy == .regular && ($0.bundleURL ?? $0.executableURL)?.standardizedFileURL == url }
        .map { copy in (pid: MacApp.allAppsMap.values.first { $0.nsApp == copy }?.pid ?? copy.processIdentifier, start: startTime(of: copy)) }
        .sorted { $0.start < $1.start }
        .map(\.pid)
}

/// When a process started. NSRunningApplication's launch date is missing for an app started by another (Unity
/// Hub starts the editors), so it's asked of the kernel.
private func startTime(of app: NSRunningApplication) -> TimeInterval {
    if let date = app.launchDate { return date.timeIntervalSince1970 }
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(app.processIdentifier, PROC_PIDTBSDINFO, 0, &info, size) == size else { return .infinity }
    return TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000
}

@MainActor
private func removeAllBadges() {
    shownBadgeInputs = nil
    for badge in badgeWindows.values { badge.orderOut(nil) }
    badgeWindows = [:]
    for badge in letterBadgeWindows.values { badge.orderOut(nil) }
    letterBadgeWindows = [:]
}

private let badgeHeight: CGFloat = 17
@MainActor private let badgeFont = NSFont.systemFont(ofSize: 11, weight: .bold)

@MainActor
private func showBadge(_ numbers: [String], for icon: DockIcon, _ key: BadgeKey) {
    guard let mainScreenHeight = NSScreen.screens.first?.frame.height else { return }
    let text = badgeText(numbers)
    let textWidth = text.size().width
    let width = max(badgeHeight, ceil(textWidth) + 10)
    // Over the icon's top left corner (an app's own badge, like unread mail, is at the top right).
    let topLeft = CGPoint(x: icon.frame.minX - 1, y: icon.frame.minY + 3)
    let frame = NSRect(x: topLeft.x, y: mainScreenHeight - topLeft.y - badgeHeight, width: width, height: badgeHeight)
    let badge = badgeWindows[key] ?? makeBadgeWindow(BadgeView(frame: .zero))
    badgeWindows[key] = badge
    if let view = badge.contentView as? BadgeView, view.numbers != numbers {
        view.numbers = numbers
        view.needsDisplay = true
    }
    badge.place(at: frame)
    if !badge.isVisible { badge.orderFrontRegardless() }
}

@MainActor
private func makeBadgeWindow(_ view: NSView) -> BadgeWindow {
    let window = BadgeWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = true
    window.ignoresMouseEvents = true
    window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
    window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .transient]
    window.contentView = view
    return window
}

private final class BadgeWindow: NSWindow {
    private var askedFrame: NSRect? = nil

    /// The window server puts a window on whole points, and the Dock's icons are at fractions of one, so the frame asked
    /// for is remembered: compared with where the window is, every look at the Dock would set it again.
    func place(at frame: NSRect) {
        if askedFrame == frame, isPlaced { return }
        askedFrame = frame
        setFrame(frame, display: true)
    }

    /// Showing, where it was last asked to be (macOS can have moved it, to another screen when one went away).
    var isPlaced: Bool {
        guard isVisible, let askedFrame else { return false }
        return abs(frame.minX - askedFrame.minX) <= 1 && abs(frame.minY - askedFrame.minY) <= 1 &&
            abs(frame.width - askedFrame.width) <= 1 && abs(frame.height - askedFrame.height) <= 1
    }
}

/// The numbers joined by dots.
@MainActor private func badgeText(_ numbers: [String]) -> NSAttributedString {
    NSAttributedString(string: numbers.joined(separator: "·"), attributes: [.font: badgeFont, .foregroundColor: NSColor.white])
}

@MainActor private final class BadgeView: NSView {
    var numbers: [String] = []
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        NSColor(calibratedWhite: 0.12, alpha: 0.92).setFill()
        path.fill()
        NSColor(calibratedWhite: 1, alpha: 0.25).setStroke()
        path.lineWidth = 1
        path.stroke()
        let text = badgeText(numbers)
        let size = text.size()
        text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }
}

/// Whether the Dock is showing (not while an app is in macOS full screen, or the Dock is hidden), as of at most a
/// quarter of a second ago: while the badges follow the icons, it isn't asked every frame.
@MainActor private var dockShowing: (isShowing: Bool, at: ContinuousClock.Instant)? = nil

/// Asked on the main thread: off it, the window list waits for Window Tiler's own drawing to reach the window server
/// while holding the connection that drawing needs, and the two held each other up for half a second (a stand-in
/// sliding as the Dock list was read), with every badge and animation stuck meanwhile.
@MainActor
private func isDockShowing(_ dock: NSRunningApplication) -> Bool {
    let now = ContinuousClock.now
    if let dockShowing, now - dockShowing.at < .milliseconds(250) { return dockShowing.isShowing }
    // Shown only when the Dock's own window is on screen.
    let dockWindowLevel = Int(CGWindowLevelForKey(.dockWindow))
    let onScreen = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
    let isShowing = onScreen.contains(where: { ($0[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == dock.processIdentifier &&
        ($0[kCGWindowLayer as String] as? Int) == dockWindowLevel })
    dockShowing = (isShowing, now)
    return isShowing
}

/// The Dock's app icons, as its accessibility tree has them.
private func readDockIcons(_ dock: pid_t) -> [DockIcon] {
    let app = AXUIElementCreateApplication(dock)
    AXUIElementSetMessagingTimeout(app, 0.5)
    func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
    var icons: [DockIcon] = []
    for list in (attribute(app, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
        for item in (attribute(list, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
            guard attribute(item, kAXSubroleAttribute) as? String == "AXApplicationDockItem",
                  let url = (attribute(item, kAXURLAttribute) as? NSURL) as URL?,
                  let positionValue = attribute(item, kAXPositionAttribute), let sizeValue = attribute(item, kAXSizeAttribute)
            else { continue }
            var position = CGPoint.zero, size = CGSize.zero
            AXValueGetValue(positionValue as! AXValue, .cgPoint, &position)
            AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
            let isRunning = attribute(item, "AXIsApplicationRunning") as? Bool ?? true
            icons.append(DockIcon(appUrl: url.standardizedFileURL, frame: CGRect(origin: position, size: size), isRunning: isRunning))
        }
    }
    return icons
}

// ---------- Frame animation patch: a red flash on a Dock icon ----------
// For an app that was closed and can't be quit (closedAppQuits.swift).

private let flashCount = 5
private let flashHalf: CFTimeInterval = 0.3

/// Flashes the Dock icon of the app at `appUrl` red: of its copy `pid`, or of all of them if there's no such copy (an
/// icon kept for an app that has gone). Does nothing while the Dock is out of sight.
@MainActor
func flashDockIcon(of appUrl: URL?, pid: pid_t?, isRunning: Bool = true) {
    guard let url = appUrl?.standardizedFileURL else { return }
    Task.startUnstructured { @MainActor in
        var flashes: [NSWindow] = []
        defer { for flash in flashes { flash.orderOut(nil) } }
        for _ in 0 ..< flashCount {
            // Looked for each time: the icons slide along as others come and go.
            let icons = await dockIcons(of: url, pid: pid, isRunning: isRunning)
            guard !icons.isEmpty, let mainScreenHeight = NSScreen.screens.first?.frame.height else { return }
            while flashes.count > icons.count { flashes.removeLast().orderOut(nil) }
            while flashes.count < icons.count {
                let window = makeBadgeWindow(FlashView(frame: .zero))
                window.hasShadow = false
                window.alphaValue = 0
                flashes.append(window)
            }
            for (flash, icon) in zip(flashes, icons) {
                flash.setFrame(NSRect(x: icon.minX, y: mainScreenHeight - icon.maxY, width: icon.width, height: icon.height), display: true)
                flash.orderFrontRegardless()
            }
            for alpha in [1.0, 0.0] {
                NSAnimationContext.runAnimationGroup({ context in
                    context.duration = flashHalf
                    for flash in flashes { flash.animator().alphaValue = alpha }
                }, completionHandler: nil)
                try await Task.sleep(for: .milliseconds(Int(flashHalf * 1000)))
            }
        }
    }
}

/// Whether the Dock still shows a running icon for the app at `appUrl` though no copy of it runs: macOS keeps one while
/// something the app started is running.
@MainActor
func hasLeftoverDockIcon(_ appUrl: URL) async -> Bool {
    let url = appUrl.standardizedFileURL
    let icons = await dockIcons(of: url, pid: nil)
    return !icons.isEmpty && runningCopies(of: url).isEmpty
}

@MainActor
private func dockIcons(of url: URL, pid: pid_t?, isRunning: Bool = true) async -> [CGRect] {
    guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first, isDockShowing(dock) else { return [] }
    let icons = await Task.detached(operation: { readDockIcons(dock.processIdentifier) }).value.filter { $0.appUrl == url && $0.isRunning == isRunning }
    let copies = runningCopies(of: url)
    if let pid, icons.count == copies.count, let index = copies.firstIndex(of: pid) { return [icons[index].frame] }
    return icons.map(\.frame)
}

/// Red over the icon, in its shape.
@MainActor private final class FlashView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        // An icon fills about four fifths of its square in the Dock.
        let square = min(bounds.width, bounds.height) * 0.82
        let icon = NSRect(x: bounds.midX - square / 2, y: bounds.midY - square / 2, width: square, height: square)
        NSColor.systemRed.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: icon, xRadius: square * 0.23, yRadius: square * 0.23).fill()
    }
}

// ---------- Frame animation patch: letters on the Dock icons ----------
// Copies of one app running for different accounts (Claude, once as it is and once with a --user-data-dir of its
// own) have identical Dock icons. A letter at an icon's bottom right, drawn like a Brave profile app's, says which is
// which. Letters are set per app by name, and by name and data folder for a copy started with --user-data-dir:
//   defaults write local.window-tiler DockIconLetters -dict Claude "R 7C3AED" "Claude:Claude-Indiespring" "I 16A34A"
// Each value is a letter, then optionally a colour (RRGGBB) after a space. An app with no entry gets no letter.

/// A letter for an icon, and the colour of the circle behind it.
private struct DockLetter: Hashable { let text: String; let colour: NSColor }

@MainActor private var letterBadgeWindows: [BadgeKey: BadgeWindow] = [:]
/// Each running copy's data folder ("" for none), read once from its arguments: they don't change while it runs.
@MainActor private var dataFolders: [pid_t: String] = [:]
private let defaultLetterColour: UInt32 = 0x3B82F6

private func dockLetterSettings() -> [String: String] {
    (UserDefaults.standard.dictionary(forKey: "DockIconLetters") ?? [:]).compactMapValues { $0 as? String }
}

@MainActor
private func dockLetter(of appUrl: URL, pid: pid_t, _ settings: [String: String]) -> DockLetter? {
    if settings.isEmpty { return nil }
    let name = appUrl.deletingPathExtension().lastPathComponent
    let folder = dataFolders[pid] ?? {
        let folder = dataFolder(of: pid)
        dataFolders[pid] = folder
        return folder
    }()
    guard let value = settings[folder.isEmpty ? name : "\(name):\(folder)"] else { return nil }
    let parts = value.split(separator: " ", omittingEmptySubsequences: true)
    guard let letter = parts.first else { return nil }
    let hex = parts.dropFirst().first.flatMap { UInt32($0.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) }
        ?? defaultLetterColour
    let colour = NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                         blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    return DockLetter(text: String(letter), colour: colour)
}

/// The last folder of the --user-data-dir a process was started with, or "" if none.
private func dataFolder(of pid: pid_t) -> String {
    userDataDir(of: pid).map { URL(fileURLWithPath: $0).lastPathComponent } ?? ""
}

@MainActor
private func showLetterBadge(_ letter: DockLetter, for icon: DockIcon, _ key: BadgeKey) {
    guard let mainScreenHeight = NSScreen.screens.first?.frame.height else { return }
    // Tucked into the icon's bottom-right corner, where a Brave profile app has its letter, clear of the screen
    // numbers at the top left and an app's own badge at the top right.
    // These are badge-icon.swift's numbers on the icon's 1024 grid (centre 227.7 right of and below the middle,
    // 356.6 across), scaled to the Dock item: measured off a screenshot, the item's square is about 2.8% wider than
    // the icon's grid (0.972 of it is icon), and the icon's middle sits about 0.6% of the square above the item's.
    let square = min(icon.frame.width, icon.frame.height)
    // To the half point, not the whole: a whole-point step is 3% of the badge, enough to show beside a Brave icon.
    func halfPoints(_ value: CGFloat) -> CGFloat { (value * 2).rounded() / 2 }
    let size = halfPoints(square * 0.338)
    let centre = CGPoint(x: icon.frame.midX + square * 0.216, y: icon.frame.midY + square * 0.209)
    let topLeft = CGPoint(x: halfPoints(centre.x - size / 2), y: halfPoints(centre.y - size / 2))
    let frame = NSRect(x: topLeft.x, y: mainScreenHeight - topLeft.y - size, width: size, height: size)
    let badge = letterBadgeWindows[key] ?? makeBadgeWindow(LetterBadgeView(frame: .zero))
    letterBadgeWindows[key] = badge
    if let view = badge.contentView as? LetterBadgeView, view.letter != letter {
        view.letter = letter
        view.needsDisplay = true
    }
    badge.place(at: frame)
    if !badge.isVisible { badge.orderFrontRegardless() }
}

/// A coloured circle in a white ring, with the letter in heavy white: badge-icon.swift's profile badge.
@MainActor private final class LetterBadgeView: NSView {
    var letter: DockLetter? = nil
    override func draw(_ dirtyRect: NSRect) {
        guard let letter else { return }
        let ring = bounds.width * 0.043
        NSColor.white.setFill()
        NSBezierPath(ovalIn: bounds).fill()
        letter.colour.setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: ring, dy: ring)).fill()
        let font = NSFont.systemFont(ofSize: (bounds.width - 2 * ring) * 0.58, weight: .heavy)
        let text = NSAttributedString(string: letter.text, attributes: [.font: font, .foregroundColor: NSColor.white])
        let size = text.size()
        text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
    }
}
