import AppKit
import Common

extension Workspace {
    @MainActor
    func layoutWorkspace() async throws { // todo revisit API
        if isEffectivelyEmpty { return }
        if isWaitingForWindowsToGiveWay(self) { return } // frame animation patch
        let rect = tilingRect // frame animation patch: a video alone on its screen has no outer gaps (videoWindow.swift)
        // If monitors are aligned vertically and the monitor below has smaller width, then macOS may not allow the
        // window on the upper monitor to take full width. rect.height - 1 resolves this problem
        // But I also faced this problem in monitors horizontal configuration. ¯\_(ツ)_/¯
        // Frame animation patch: not for a video, where that point was a strip of wallpaper along the bottom.
        let spare: CGFloat = isVideoAlone ? 0 : 1
        try await layoutRecursive(rect.topLeftCorner, width: rect.width, height: rect.height - spare, virtual: rect, LayoutContext(self))
    }
}

extension TreeNode {
    @MainActor
    fileprivate func layoutRecursive(_ point: Point, width: CGFloat, height: CGFloat, virtual: Rect, _ context: LayoutContext) async throws {
        let physicalRect = Rect(topLeftX: point.x, topLeftY: point.y, width: width, height: height)
        switch nodeCases {
            case .monitor(let it):
                try await it.getWorkspacesContainerOrCreate().getVisibleWorkspaceOrCreate(parent: it)
                    .layoutRecursive(point, width: width, height: height, virtual: virtual, context)
            case .workspacesContainer: die()
            case .workspace(let workspace):
                lastAppliedLayoutPhysicalRect = physicalRect
                lastAppliedLayoutVirtualRect = virtual
                try await workspace.rootTilingContainer.layoutRecursive(point, width: width, height: height, virtual: virtual, context)
                try await workspace.floatingWindowsContainer.layoutRecursive(point, width: width, height: height, virtual: virtual, context)
            case .floatingWindowsContainer(let container):
                let windows = container.children.filterIsInstance(of: Window.self)
                // todo make it parallel among different workspaces. Get rid of 'try await'
                let cm = CancellationMode.cancellable
                let rects = try await windows.mapConcurrentlyOnMain(cm) { window in // Probably not idempotent
                    // Frame animation patch: not asked of its app, which can be busy for a second (a Unity editor's
                    // progress window) with the screens after this one waiting to be laid out.
                    if let window = window as? MacWindow { return try await window.getRectWithoutWaiting(cm) }
                    return try await window.getAxRect(cm)
                }
                for (window, windowRect) in zip(windows, rects) {
                    window.lastAppliedLayoutPhysicalRect = nil
                    window.lastAppliedLayoutVirtualRect = nil
                    window.layoutFloatingWindow(context, windowRect)
                }
            case .window(let window):
                // Frame animation patch: in macOS full screen it keeps its tile, and nothing is written to it.
                if window.isNativeFullscreenInTile {
                    lastAppliedLayoutVirtualRect = virtual
                    lastAppliedLayoutPhysicalRect = physicalRect
                    return
                }
                if window.windowId != currentlyManipulatedWithMouseWindowId {
                    lastAppliedLayoutVirtualRect = virtual
                    // Frame animation patch: a window that keeps its proportions is asked for what it will take.
                    // One that can't be as small as its tile is asked for the size it will be, moved to stay on screen.
                    let screen = context.workspace.tilingRect
                    let physicalRect = window.lockedProportions.map { physicalRect.fitted(to: $0) }
                        ?? (isAutolayoutOn ? physicalRect.grown(to: window.leastSize, on: screen) : physicalRect)
                    let point = physicalRect.topLeftCorner
                    let (width, height) = (physicalRect.width, physicalRect.height)
                    if window.isFullscreen && window == context.workspace.rootTilingContainer.mostRecentWindowRecursive {
                        lastAppliedLayoutPhysicalRect = nil
                        window.layoutFullscreen(context)
                    } else {
                        showBackingPlateIfGrowingFromAnchor(under: window, from: lastAppliedLayoutPhysicalRect, to: physicalRect) // frame animation patch
                        lastAppliedLayoutPhysicalRect = physicalRect
                        window.isFullscreen = false
                        // Frame animation patch: a new window's first layout frame grows it into its tile.
                        if let window = window as? MacWindow, window.macApp.takeGrowIn(window.windowId) {
                            window.macApp.setAxFrame(window.windowId, point, CGSize(width: width, height: height),
                                                     growFrom: physicalRect.growInStart(on: screen))
                        } else if isTilingWindowBeingMovedWithMouse, let window = window as? MacWindow {
                            // Frame animation patch: the window that swaps places with the one being dragged slides.
                            window.macApp.setAxFrame(window.windowId, point, CGSize(width: width, height: height), slidesDuringDrag: true)
                        } else {
                            window.setAxFrame(point, CGSize(width: width, height: height))
                        }
                    }
                }
            case .tilingContainer(let container):
                lastAppliedLayoutPhysicalRect = physicalRect
                lastAppliedLayoutVirtualRect = virtual
                switch container.layout {
                    case .tiles:
                        try await container.layoutTiles(point, width: width, height: height, virtual: virtual, context)
                    case .accordion:
                        try await container.layoutAccordion(point, width: width, height: height, virtual: virtual, context)
                }
            case .macosMinimizedWindowsContainer, .macosFullscreenWindowsContainer,
                 .macosPopupWindowsContainer, .macosHiddenAppsWindowsContainer:
                return // Nothing to do for weirdos
        }
    }
}

private struct LayoutContext {
    let workspace: Workspace
    let resolvedGaps: ResolvedGaps

    @MainActor
    init(_ workspace: Workspace) {
        self.workspace = workspace
        self.resolvedGaps = ResolvedGaps(gaps: config.gaps, monitor: workspace.workspaceMonitorInfo)
    }
}

extension Window {
    @MainActor
    fileprivate func layoutFloatingWindow(_ context: LayoutContext, _ windowRect: Rect?) {
        let workspace = context.workspace
        let currentMonitor = windowRect?.center.monitorApproximation
        // Frame animation patch: not while the mouse button is down, when it can be being carried to another screen (and
        // with a quick drag trail the pointer). It joins that screen's workspace while it's carried (moveFloatingWindow)
        // or when it's dropped (keepFloatingWindowsWhereTheyWereDropped); one that wasn't is put back after.
        if let currentMonitor, let windowRect, workspace != currentMonitor.visibleWorkspace, !isLeftMouseButtonDown {
            let windowTopLeftCorner = windowRect.topLeftCorner
            let xProportion = (windowTopLeftCorner.x - currentMonitor.visibleRect.topLeftX) / currentMonitor.visibleRect.width
            let yProportion = (windowTopLeftCorner.y - currentMonitor.visibleRect.topLeftY) / currentMonitor.visibleRect.height

            let workspaceRect = workspace.workspaceMonitorInfo.visibleRect
            var newX = workspaceRect.topLeftX + xProportion * workspaceRect.width
            var newY = workspaceRect.topLeftY + yProportion * workspaceRect.height

            let windowWidth = windowRect.width
            let windowHeight = windowRect.height
            newX = newX.coerce(in: workspaceRect.minX ... max(workspaceRect.minX, workspaceRect.maxX - windowWidth))
            newY = newY.coerce(in: workspaceRect.minY ... max(workspaceRect.minY, workspaceRect.maxY - windowHeight))

            setAxFrame(Point(x: newX, y: newY), nil)
        }
        if isFullscreen {
            layoutFullscreen(context)
            isFullscreen = false
        }
    }

    @MainActor
    fileprivate func layoutFullscreen(_ context: LayoutContext) {
        let monitorRect = noOuterGapsInFullscreen
            ? context.workspace.workspaceMonitorInfo.visibleRect
            : context.workspace.workspaceMonitorInfo.visibleRectPaddedByOuterGaps
        setAxFrame(monitorRect.topLeftCorner, CGSize(width: monitorRect.width, height: monitorRect.height))
    }
}

extension TilingContainer {
    @MainActor
    fileprivate func layoutTiles(_ point: Point, width: CGFloat, height: CGFloat, virtual: Rect, _ context: LayoutContext) async throws {
        var point = point
        var virtualPoint = virtual.topLeftCorner

        let inhabitedChildren = inhabitedChildren

        guard let delta = ((orientation == .h ? width : height) - CGFloat(inhabitedChildren.sumOfDouble { $0.getWeight(orientation) }))
            .div(inhabitedChildren.count) else { return }

        let lastIndex = inhabitedChildren.indices.last
        if isAnimatedLogOn, abs(delta) > 1 {
            logAnimated("tiles \(orientation) of \(nodeWorkspace?.name ?? "?"): weights \(inhabitedChildren.map { $0.getWeight(orientation) }) each \(delta > 0 ? "+" : "")\(delta) " +
                "(windows \(inhabitedChildren.map { ($0 as? Window).map { "\($0.windowId)" } ?? "column" }))")
        }
        for child in inhabitedChildren { child.setWeight(orientation, child.getWeight(orientation) + delta) }
        let rawGap = context.resolvedGaps.inner.get(orientation).toDouble()
        // Frame animation patch: the room each child gets. Its weight, unless a window can't be that small.
        let sizes = fittedSizes(inhabitedChildren, rawGap: rawGap, across: orientation == .h ? height : width)
        let pass = (getUserData(key: tilesPassKey) ?? 0) + 1
        putUserData(key: tilesPassKey, data: pass)
        for (i, child) in inhabitedChildren.enumerated() {
            child.putUserData(key: fittedShareKey, data: (orientation, sizes[i], pass))
            // Gaps. Consider 4 cases:
            // 1. Multiple children. Layout first child
            // 2. Multiple children. Layout last child
            // 3. Multiple children. Layout child in the middle
            // 4. Single child   let rawGap = gaps.inner.get(orientation).toDouble()
            let gap = rawGap - (i == 0 ? rawGap / 2 : 0) - (i == lastIndex ? rawGap / 2 : 0)
            try await child.layoutRecursive(
                i == 0 ? point : point.addingOffset(orientation, rawGap / 2),
                width: orientation == .h ? sizes[i] - gap : width,
                height: orientation == .v ? sizes[i] - gap : height,
                virtual: Rect(
                    topLeftX: virtualPoint.x,
                    topLeftY: virtualPoint.y,
                    width: orientation == .h ? child.hWeight : width,
                    height: orientation == .v ? child.vWeight : height,
                ),
                context,
            )
            virtualPoint = orientation == .h ? virtualPoint.addingXOffset(child.hWeight) : virtualPoint.addingYOffset(child.vWeight)
            point = orientation == .h ? point.addingXOffset(sizes[i]) : point.addingYOffset(sizes[i])
        }
    }

    /// Frame animation patch: the children's shares of this container along its orientation, with a window that has
    /// shown it can't be as small as its share (WindowLeastSizes) given what it needs, taken from the others in
    /// proportion to what they can spare. The weights themselves are left alone, so the shape is as it was once that
    /// window has gone (until a divider is moved by hand: that starts from the shares as shown, see `fittedShareKey`).
    /// A window that keeps its proportions is then given the share that makes its tile that shape (`across`: the
    /// tiles' size the other way), see `sharesForLockedProportions`.
    @MainActor
    private func fittedSizes(_ children: [TreeNode], rawGap: CGFloat, across: CGFloat) -> [CGFloat] {
        let sizes = children.map { $0.getWeight(orientation) }
        guard isAutolayoutOn, children.count > 1 else { return sizes }
        func share(_ i: Int, _ own: CGFloat) -> CGFloat {
            own + rawGap - (i == 0 ? rawGap / 2 : 0) - (i == children.count - 1 ? rawGap / 2 : 0)
        }
        // Not a least size that's more than the whole row or column: no share makes it fit, and giving it all but
        // leastSizeOfAnyWindow only crushed its neighbour (Terminal 156 high under a game window taller than the
        // laptop). It stays as big as it is, lying over its neighbours.
        let length = sizes.reduce(0, +)
        let least: [CGFloat] = children.enumerated().map { i, child in
            let own = child.leastSize(orientation, rawGap: rawGap)
            return own > 0 && own <= length ? share(i, own) : 0
        }
        let wanted: [CGFloat?] = children.enumerated().map { i, child in
            (child as? Window)?.lockedProportions.map { share(i, orientation == .h ? across * $0 : across / $0) }
        }
        return sharesForLockedProportions(sharesForLeastSizes(sizes, least: least), least: least, wanted: wanted)
    }

    private func sharesForLeastSizes(_ shares: [CGFloat], least: [CGFloat]) -> [CGFloat] {
        var sizes = shares
        let deficit = zip(sizes, least).reduce(CGFloat(0)) { $0 + max(0, $1.1 - $1.0) }
        guard deficit > 0.5 else { return sizes }
        let spare = zip(sizes, least).map { size, least in least > size ? 0 : max(0, size - max(least, leastSizeOfAnyWindow)) }
        let totalSpare = spare.reduce(0, +)
        guard totalSpare > 0 else { return sizes } // nothing to take it from: they overlap, as before
        let taken = min(deficit, totalSpare)
        for i in sizes.indices {
            if least[i] > sizes[i] { sizes[i] += (least[i] - sizes[i]) * taken / deficit } else { sizes[i] -= spare[i] * taken / totalSpare }
        }
        return sizes
    }

    @MainActor
    fileprivate func layoutAccordion(_ point: Point, width: CGFloat, height: CGFloat, virtual: Rect, _ context: LayoutContext) async throws {
        let inhabitedChildren = inhabitedChildren

        guard let mruIndex: Int = mostRecentInhabitedChild?.ownIndex(in: .inhabitedOnly) else { return }
        for (index, child) in inhabitedChildren.enumerated() {
            let padding = CGFloat(config.accordionPadding)
            let (lPadding, rPadding): (CGFloat, CGFloat) = switch index {
                case 0 where inhabitedChildren.count == 1: (0, 0)
                case 0:                                    (0, padding)
                case inhabitedChildren.indices.last:       (padding, 0)
                case mruIndex - 1:                         (0, 2 * padding)
                case mruIndex + 1:                         (2 * padding, 0)
                default:                                   (padding, padding)
            }
            switch orientation {
                case .h:
                    try await child.layoutRecursive(
                        point + Point(x: lPadding, y: 0),
                        width: width - rPadding - lPadding,
                        height: height,
                        virtual: virtual,
                        context,
                    )
                case .v:
                    try await child.layoutRecursive(
                        point + Point(x: 0, y: lPadding),
                        width: width,
                        height: height - lPadding - rPadding,
                        virtual: virtual,
                        context,
                    )
            }
        }
    }
}

/// Frame animation patch: the share a node was last laid out with along its parent's orientation. It's what a divider
/// dragged with the mouse starts from: starting from the weight, a drag next to a window that had been given more
/// than its weight did nothing until it had made up the difference, and sprang back by as much on release.
/// `pass`: which of its parent's layouts that was (`tilesPassKey` counts them), so it can be told whether the parent
/// has been laid out since without this node (a tab that had gone to the back: MacApp.takeTile).
let fittedShareKey = TreeNodeLocal<(orientation: Orientation, size: CGFloat, pass: Int)>()
let tilesPassKey = TreeNodeLocal<Int>()

/// Frame animation patch: what a window with no known limit is left with, at least, when a neighbour needs room.
let leastSizeOfAnyWindow: CGFloat = 160

/// Frame animation patch: gives the windows that keep their proportions the share that makes their tile that shape
/// (`wanted`, nil for the others), so a video leaves no gap beside it. The other windows make up the difference in
/// proportion to their shares. If that would take more than half of one's share, or less than it needs, the shares stay
/// as they are and the video has a gap.
func sharesForLockedProportions(_ shares: [CGFloat], least: [CGFloat], wanted: [CGFloat?]) -> [CGFloat] {
    let others = shares.indices.filter { wanted[$0] == nil }
    let room = others.reduce(CGFloat(0)) { $0 + shares[$1] }
    let difference = zip(wanted, shares).reduce(CGFloat(0)) { $0 + ($1.0 ?? $1.1) - $1.1 }
    guard others.count < shares.count, room > 0 else { return shares }
    let scale = (room - difference) / room
    guard scale >= 0.5, others.allSatisfy({ scale >= 1 || shares[$0] * scale >= max(least[$0], leastSizeOfAnyWindow) }) else { return shares }
    return shares.indices.map { wanted[$0] ?? shares[$0] * scale }
}

/// Frame animation patch: for the windows that keep their proportions.
extension Rect {
    /// Within 1 % (a point either way on a small window).
    func hasProportions(_ proportions: CGFloat) -> Bool { height > 0 && abs(width / height / proportions - 1) <= 0.01 }

    /// The largest rect of these proportions (width over height) that fits in this one, in its top left corner.
    func fitted(to proportions: CGFloat) -> Rect {
        Rect(topLeftX: topLeftX, topLeftY: topLeftY, width: min(width, height * proportions), height: min(height, width / proportions))
    }
}

extension Rect {
    /// Frame animation patch: at least `least` in size, moved left and up as far as needed to stay on `screen`. (When
    /// the windows beside it leave too little room, it lies over them, but no part of it is off the screen.) A size
    /// that doesn't fit on the screen at all is left out.
    func grown(to least: CGSize, on screen: Rect) -> Rect {
        let isWider = least.width > width + 1 && least.width <= screen.width
        let isTaller = least.height > height + 1 && least.height <= screen.height
        return Rect(
            topLeftX: isWider ? max(screen.minX, min(topLeftX, screen.maxX - least.width)) : topLeftX,
            topLeftY: isTaller ? max(screen.minY, min(topLeftY, screen.maxY - least.height)) : topLeftY,
            width: isWider ? least.width : width,
            height: isTaller ? least.height : height,
        )
    }
}

extension Window {
    /// Frame animation patch: the smallest size it has shown it will go to (zero: no limit known that way).
    @MainActor
    var leastSize: CGSize {
        guard let window = self as? MacWindow, let nativeId = window.macApp.nativeWindowId(of: windowId) else { return .zero }
        return WindowLeastSizes.shared.get(pid: window.macApp.pid, id: nativeId)
    }

    /// Frame animation patch: the same, without what's only remembered of its app's window from last time.
    @MainActor
    var provenLeastSize: CGSize {
        guard let window = self as? MacWindow, let nativeId = window.macApp.nativeWindowId(of: windowId) else { return .zero }
        return WindowLeastSizes.shared.getProven(pid: window.macApp.pid, id: nativeId)
    }

    /// Frame animation patch: width over height, if the window has shown that it keeps them (WindowLeastSizes).
    @MainActor
    fileprivate var lockedProportions: CGFloat? {
        guard isAutolayoutOn, let window = self as? MacWindow, let nativeId = window.macApp.nativeWindowId(of: windowId) else { return nil }
        return WindowLeastSizes.shared.lockedProportions(pid: window.macApp.pid, id: nativeId)
    }
}

extension TreeNode {
    /// Frame animation patch: the least room this node's windows have shown they need along `orientation`, without
    /// the gaps around it. 0 if none of them has shown a limit.
    @MainActor
    func leastSize(_ orientation: Orientation, rawGap: CGFloat) -> CGFloat {
        switch nodeCases {
            case .window(let window):
                let least = window.leastSize
                return orientation == .h ? least.width : least.height
            case .tilingContainer(let container):
                guard container.layout == .tiles else { return 0 }
                let leasts = container.inhabitedChildren.map { $0.leastSize(orientation, rawGap: rawGap) }
                guard leasts.contains(where: { $0 > 0 }) else { return 0 }
                if container.orientation != orientation { return leasts.max() ?? 0 }
                return leasts.reduce(0) { $0 + ($1 > 0 ? $1 : leastSizeOfAnyWindow) } + rawGap * CGFloat(leasts.count - 1)
            default:
                return 0
        }
    }
}
