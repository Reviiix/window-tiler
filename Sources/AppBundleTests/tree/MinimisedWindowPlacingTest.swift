@testable import AppBundle
import CoreGraphics
import Testing

struct MinimisedWindowPlacingTest {
    private func tile(_ count: Int, least: CGSize = .zero) -> CGRect {
        let screen = Rect(topLeftX: 8, topLeftY: 36, width: 1480, height: 856)
        let r = tileForNewcomer(besides: count, screen: screen, gap: CGSize(width: 8, height: 8), leastSize: least)
        return CGRect(x: r.topLeftX, y: r.topLeftY, width: r.width, height: r.height)
    }

    @Test func testTileByNumberOfOthers() {
        #expect(tile(0) == CGRect(x: 8, y: 36, width: 1480, height: 856))
        #expect(tile(1) == CGRect(x: 752, y: 36, width: 736, height: 856))
        #expect(tile(2) == CGRect(x: 752, y: 468, width: 736, height: 424))
        #expect(tile(3) == CGRect(x: 8, y: 468, width: 736, height: 424))
    }

    @Test func testOneThatNeedsMoreStaysOnTheScreen() {
        #expect(tile(1, least: CGSize(width: 875, height: 328)) == CGRect(x: 613, y: 36, width: 875, height: 856))
        #expect(tile(2, least: CGSize(width: 800, height: 600)) == CGRect(x: 688, y: 292, width: 800, height: 600))
        #expect(tile(1, least: CGSize(width: 3000, height: 3000)) == CGRect(x: 8, y: 36, width: 1480, height: 856))
    }
}
