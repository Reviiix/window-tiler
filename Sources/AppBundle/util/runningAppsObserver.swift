import AppKit

// ---------- Frame animation patch: keeps what AppKit knows about the running apps at hand ----------
// NSWorkspace.runningApplications and the activationPolicy, isHidden and isTerminated of its entries are read for every
// running process (80 or so, for about 7 apps) on every refresh, and for every Dock icon every 2 seconds. Unobserved, the
// list is made of new objects each time round the run loop, and each one's first read is a blocking call to another
// process: 5 ms for a refresh and 15 for the Dock's badges, on the main thread. While both the list and its entries are
// observed, AppKit keeps the same objects and is told of changes to them, and those reads cost next to nothing. (Either
// alone makes no difference.) Nothing here keeps a list of its own: the callers ask AppKit as they did.

@MainActor private var runningAppsObservation: NSKeyValueObservation? = nil
/// By object, not process id: an entry can be without one (-1).
@MainActor private var observedApps: [ObjectIdentifier: (app: NSRunningApplication, observations: [NSKeyValueObservation])] = [:]

@MainActor
func initRunningAppsObserver() {
    runningAppsObservation = NSWorkspace.shared.observe(\.runningApplications) { _, _ in
        // (AppKit changes the list on the main thread, but doesn't promise to.)
        if Thread.isMainThread { MainActor.assumeIsolated { observeRunningApps() } } else { DispatchQueue.main.async { observeRunningApps() } }
    }
    observeRunningApps()
}

@MainActor
private func observeRunningApps() {
    let apps = NSWorkspace.shared.runningApplications
    let running = Set(apps.map { ObjectIdentifier($0) })
    for (id, observed) in observedApps where !running.contains(id) {
        for observation in observed.observations { observation.invalidate() }
        observedApps[id] = nil
    }
    for app in apps where observedApps[ObjectIdentifier(app)] == nil {
        // There's nothing to do on a change: being observed is what keeps the values up to date.
        observedApps[ObjectIdentifier(app)] = (app, [
            app.observe(\.activationPolicy) { _, _ in },
            app.observe(\.isHidden) { _, _ in },
            app.observe(\.isTerminated) { _, _ in },
        ])
    }
}
