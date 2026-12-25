@testable import AppBundle
import Common
import CoreGraphics
import Testing

@MainActor
@Suite(.serializedGlobally)
struct VideoWindowTest {
    init() {
        setUpWorkspacesForTests()
        config.gaps = Gaps(inner: .zero, outer: Gaps.Outer(left: 8, bottom: 8, top: 8, right: 8))
    }

    private func room() -> [CGFloat] {
        let it = globalFocus.workspace.tilingRect
        return [it.topLeftX, it.topLeftY, it.width, it.height]
    }

    private func screen(insetBy gap: CGFloat) -> [CGFloat] {
        let it = globalFocus.workspace.workspaceMonitorInfo.visibleRect
        return [it.topLeftX + gap, it.topLeftY + gap, it.width - 2 * gap, it.height - 2 * gap]
    }

    @Test func testAVideoAloneHasNoGaps() {
        let window = TestWindow.new(id: 1, parent: globalFocus.workspace.rootTilingContainer)
        #expect(room() == screen(insetBy: 8))
        window.isVideoWindowForTest = true
        #expect(room() == screen(insetBy: 0))
    }

    @Test func testAVideoBesideAnotherWindowHasGaps() {
        let root = globalFocus.workspace.rootTilingContainer
        TestWindow.new(id: 1, parent: root).isVideoWindowForTest = true
        let other = TestWindow.new(id: 2, parent: root)
        #expect(room() == screen(insetBy: 8))
        other.unbindFromParent()
        #expect(room() == screen(insetBy: 0))
    }

    @Test func testWhichBrowserWindowsAreVideos() {
        let page = "https://www.youtube.com/watch?v=1"
        #expect(isBareWebWindow(hasTitleElement: true, address: page, hasToolbar: false))
        #expect(!isBareWebWindow(hasTitleElement: false, address: page, hasToolbar: true)) // with tabs
        #expect(!isBareWebWindow(hasTitleElement: false, address: page, hasToolbar: false)) // an installed web app
        #expect(!isBareWebWindow(hasTitleElement: true, address: page, hasToolbar: true)) // opened by a page, to sign in
        #expect(!isBareWebWindow(hasTitleElement: true, address: "chrome-extension://abc/popup.html", hasToolbar: false))
    }
}
