import AppKit
import Common

/// First line of defence against lock screen
///
/// When you lock the screen, all accessibility API becomes unobservable (all attributes become empty, window id
/// becomes nil, etc.) which tricks Window Tiler into thinking that all windows were closed.
/// That's why every time a window dies Window Tiler caches the "entire world" (unless window is already presented in the cache)
/// so that once the screen is unlocked, Window Tiler could restore windows to where they were
@MainActor private var closedWindowsCache = FrozenWorld(monitors: [], windowIds: [])

struct FrozenMonitor: Sendable {
    let visibleWorkspace: String
    let topLeftCorner: Point
    let workspaces: [FrozenWorkspace]

    @MainActor init(_ monitor: Monitor) {
        self.topLeftCorner = monitor.info.rect.topLeftCorner
        self.workspaces = monitor.getWorkspacesContainerOrCreate().children.map { FrozenWorkspace($0 as! Workspace) }
        self.visibleWorkspace = monitor.getWorkspacesContainerOrCreate().getVisibleWorkspaceOrCreate(parent: monitor).name
    }
}

struct FrozenWorkspace: Sendable {
    let name: String
    let rootTilingNode: FrozenContainer
    let floatingWindows: [FrozenWindow]
    let macosUnconventionalWindows: [FrozenWindow]
    let mostRecentWindowId: OpaqueWindowId?

    @MainActor init(_ workspace: Workspace) {
        name = workspace.name
        mostRecentWindowId = workspace.mostRecentWindowRecursive?.windowId
        rootTilingNode = FrozenContainer(workspace.rootTilingContainer)
        floatingWindows = workspace.floatingWindows.map(FrozenWindow.init)
        macosUnconventionalWindows =
            workspace.macOsNativeHiddenAppsWindowsContainer.children.map { FrozenWindow($0 as! Window) } +
            workspace.macOsNativeFullscreenWindowsContainer.children.map { FrozenWindow($0 as! Window) }
    }
}

@MainActor func cacheClosedWindowIfNeeded() {
    let allWs = Workspace.all
    let allWindowIds = allWs.flatMap { collectAllWindowIdsRecursive($0) }.toSet()
    if allWindowIds.isSubset(of: closedWindowsCache.windowIds) {
        return // already cached
    }
    closedWindowsCache = FrozenWorld(
        monitors: Monitor.all.map(FrozenMonitor.init),
        windowIds: allWindowIds,
    )
}

@MainActor func isInClosedWindowsCache(_ windowId: OpaqueWindowId) -> Bool {
    closedWindowsCache.windowIds.contains(windowId)
}

@MainActor func restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: Window) async throws -> Bool {
    if !isInClosedWindowsCache(newlyDetectedWindow.windowId) {
        return false
    }
    logAnimated("window=\(newlyDetectedWindow.windowId) had gone and is back: putting back the layout saved when a window went")
    let monitors = globalUnsortedMonitorInfos
    let topLeftCornerToMonitorInfo = monitors.grouped { $0.rect.topLeftCorner }

    for monitor in closedWindowsCache.monitors {
        for frozenWorkspace in monitor.workspaces {
            let workspace = Workspace.get(byName: frozenWorkspace.name)
            _ = topLeftCornerToMonitorInfo[monitor.topLeftCorner]?
                .singleOrNil()?
                .bindWorkspace(workspace)
            // Frame animation patch: looked up before the tree they're in is taken apart.
            let windows = closedWindowsCache.windowIds.associate(with: { Window.get(byId: $0) }).compactMapValues { $0 }
            for frozenWindow in frozenWorkspace.floatingWindows + frozenWorkspace.macosUnconventionalWindows { // Will get fixed by normalizations
                guard let window = windows[frozenWindow.id], !window.isAwayFromLayout else { continue }
                window.bindAsFloatingWindow(to: workspace)
            }
            let prevRoot = workspace.rootTilingContainer // Save prevRoot into a variable to avoid it being garbage collected earlier than needed
            let potentialOrphans = prevRoot.allLeafWindowsRecursive
            prevRoot.unbindFromParent()
            restoreTreeRecursive(frozenContainer: frozenWorkspace.rootTilingNode, parent: workspace, index: INDEX_BIND_LAST, windows)
            for window in (potentialOrphans - workspace.rootTilingContainer.allLeafWindowsRecursive) {
                _ = try await window.relayoutWindow(on: workspace, .cancellable, forceTile: true)
            }
            if let mostRecentWindow = frozenWorkspace.mostRecentWindowId.flatMap({ MacWindow.get(byId: $0) }),
               mostRecentWindow.nodeWorkspace == workspace
            {
                mostRecentWindow.markAsMostRecentChild()
            }
        }

        _ = topLeftCornerToMonitorInfo[monitor.topLeftCorner]?
            .singleOrNil()?
            .setVisibleWorkspace(Workspace.get(byName: monitor.visibleWorkspace))
    }
    return true
}

@discardableResult
@MainActor
private func restoreTreeRecursive(
    frozenContainer: FrozenContainer,
    parent: NonLeafTreeNodeObject,
    index: Int,
    _ windows: [OpaqueWindowId: Window],
) -> Bool {
    let container = TilingContainer(
        parent: parent,
        adaptiveWeight: frozenContainer.weight,
        frozenContainer.orientation,
        frozenContainer.layout,
        index: index,
    )
    var restored: [Int: TreeNode] = [:] // frame animation patch: by saved index, as some may be left out
    defer {
        for index in frozenContainer.childIndicesInMruOrder.reversed() {
            restored[index]?.markAsMostRecentChild()
        }
    }

    for (index, child) in frozenContainer.children.enumerated() {
        switch child {
            case .window(let w):
                // Stop the loop if can't find the window, because otherwise all the subsequent windows will have incorrect index
                guard let window = windows[w.id] else { return false }
                if window.isAwayFromLayout { continue }
                window.bind(to: container, adaptiveWeight: w.weight, index: INDEX_BIND_LAST)
                restored[index] = window
            case .container(let c):
                // There is no reason to continue
                let isWhole = restoreTreeRecursive(frozenContainer: c, parent: container, index: INDEX_BIND_LAST, windows)
                restored[index] = container.children.last
                if !isWhole { return false }
        }
    }
    return true
}

extension Window {
    /// Frame animation patch: minimised, in macOS full screen or of a hidden app since the layout was saved. It's left
    /// where it is. Given its old tile back it kept it for good, with half the screen empty: it's already marked as
    /// away, so nothing takes it out again.
    fileprivate var isAwayFromLayout: Bool { layoutReason != .standard }
}

// Consider the following case:
// 1. Close window
// 2. The previous step lead to caching the whole world
// 3. Change something in the layout
// 4. Lock the screen
// 5. The cache won't be updated because all alive windows are already cached
// 6. Unlock the screen
// 7. The wrong cache is used
//
// That's why we have to reset the cache every time layout changes. The layout can only be changed by running commands
// and with mouse manipulations
@MainActor func resetClosedWindowsCache() {
    closedWindowsCache = FrozenWorld(monitors: [], windowIds: [])
}
