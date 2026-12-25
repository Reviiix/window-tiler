@testable import AppBundle
import Common
import Testing

/// The layout put back when a window that had gone turns up again (closedWindowsCache.swift).
@MainActor @Suite(.serializedGlobally)
struct ClosedWindowsCacheTest {
    init() {
        setUpWorkspacesForTests()
        resetClosedWindowsCache()
    }

    /// YouTube was minimised after the layout was saved. It was given its tile back when another window turned up again,
    /// and kept it for good: half the screen stayed empty.
    @Test func testMinimisedWindowGetsNoTile() async throws {
        let workspace = Workspace.get(byName: name)
        let fork = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let youTube = TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        let unity = TestWindow.new(id: 3, parent: workspace.rootTilingContainer)
        cacheClosedWindowIfNeeded()
        defer { youTube.unbindFromParent() }
        youTube.layoutReason = .macos(prevParentKind: .tilingContainer)
        youTube.bind(to: macosMinimizedWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        unity.markAsMostRecentChild()

        #expect(try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: fork))
        #expect(youTube.parent === macosMinimizedWindowsContainer)
        #expect(workspace.rootTilingContainer.children == [fork, unity])
    }

    /// The same for a window of a hidden app, which came back floating.
    @Test func testWindowOfHiddenAppStaysHidden() async throws {
        let workspace = Workspace.get(byName: name)
        let fork = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let hub = TestWindow.new(id: 2, parent: workspace.floatingWindowsContainer)
        hub.layoutReason = .macos(prevParentKind: .floatingWindowsContainer)
        hub.bind(to: workspace.macOsNativeHiddenAppsWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        cacheClosedWindowIfNeeded()

        #expect(try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: fork))
        #expect(hub.parent === workspace.macOsNativeHiddenAppsWindowsContainer)
    }

    @Test func testOrderIsPutBack() async throws {
        let workspace = Workspace.get(byName: name)
        let windows = [1, 2, 3].map { TestWindow.new(id: OpaqueWindowId($0), parent: workspace.rootTilingContainer) }
        windows[1].markAsMostRecentChild()
        cacheClosedWindowIfNeeded()
        windows[0].bind(to: workspace.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        windows[2].markAsMostRecentChild()

        #expect(try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: windows[0]))
        #expect(workspace.rootTilingContainer.children == windows)
        #expect(workspace.rootTilingContainer.mostRecentChild === windows[1])
    }
}
