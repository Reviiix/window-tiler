@testable import AppBundle
import Common
import Testing

@Suite
struct LockedProportionsTest {
    @Test func testVideoGetsItsShapeFromItsNeighbour() {
        #expect(sharesForLockedProportions([428, 428], least: [0, 0], wanted: [nil, 480]) == [376, 480])
    }

    @Test func testRoomAVideoDoesNotNeedGoesToItsNeighbours() {
        #expect(sharesForLockedProportions([400, 400, 400], least: [0, 0, 0], wanted: [nil, 200, nil]) == [500, 200, 500])
    }

    @Test func testNeighbourKeepsHalfItsShareAndWhatItNeeds() {
        #expect(sharesForLockedProportions([740, 740], least: [0, 0], wanted: [nil, 1324]) == [740, 740])
        #expect(sharesForLockedProportions([428, 428], least: [400, 0], wanted: [nil, 480]) == [428, 428])
    }

    @Test func testOnlyVideosOrNone() {
        #expect(sharesForLockedProportions([428, 428], least: [0, 0], wanted: [480, 480]) == [428, 428])
        #expect(sharesForLockedProportions([428, 428], least: [0, 0], wanted: [nil, nil]) == [428, 428])
    }

    @Test func testFittedRectKeepsTheTopLeftCorner() {
        let fitted = Rect(topLeftX: 752, topLeftY: 468, width: 736, height: 424).fitted(to: 1.5)
        #expect([fitted.topLeftX, fitted.topLeftY, fitted.width, fitted.height] == [752, 468, 636, 424])
        #expect(fitted.hasProportions(1.5))
    }
}
