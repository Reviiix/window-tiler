@testable import AppBundle
import Common
import CoreGraphics
import Testing

@MainActor
@Suite(.serializedGlobally)
struct ScreensChangedTest {
    init() { setUpWorkspacesForTests() }

    /// A layout can be holding a screen from before the screens were rearranged. (This ran out of stack.)
    @Test func testAScreenThatHasMovedIsTheNearestOne() {
        #expect(MovedScreen().visibleWorkspace === mainMonitorInfo.visibleWorkspace)
    }
}

private struct MovedScreen: MonitorInfo {
    var monitorAppKitNsScreenScreensId: Int { 2 }
    var name: String { "Moved" }
    var rect: Rect { Rect(topLeftX: 2713, topLeftY: 0, width: 1920, height: 1080) }
    var visibleRect: Rect { rect }
    var width: CGFloat { rect.width }
    var height: CGFloat { rect.height }
    var isMain: Bool { false }
}
