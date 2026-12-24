@testable import AppBundle
import AppKit
import Common
import Testing

/// Windows too wide to be side by side, or too tall to be stacked (autolayoutShapes.swift), on the laptop's 1480 points
/// less a gap of 8, by 856.
@Suite
struct WideWindowsTest {
    private let room = ColumnRoom(width: 1472, height: 856, gap: 8)
    private let whatsApp = CGSize(width: 800, height: 600), claude = CGSize(width: 600, height: 400)
    private let unity = CGSize(width: 875, height: 328)

    private func wide(_ widths: CGFloat...) -> [CGSize] { widths.map { CGSize(width: $0, height: 0) } }

    @Test func testColumnsThatFitAreLeftAlone() {
        #expect(columnsThatFit([[0, 1], [2, 3]], sizes: wide(875, 875, 0, 0), room: room, keeping: nil) == nil)
        #expect(columnsThatFit([[0], [1, 2]], sizes: wide(875, 600, 0), room: room, keeping: nil) == nil) // 3 over: near enough
    }

    @Test func testWideWindowsShareAColumn() {
        #expect(columnsThatFit([[0, 1], [2, 3]], sizes: wide(875, 0, 875, 0), room: room, keeping: nil) == [[3, 1], [2, 0]])
        #expect(columnsThatFit([[0], [1, 2]], sizes: wide(875, 0, 875), room: room, keeping: nil) == [[1], [0, 2]])
    }

    @Test func testTheWindowInUseStaysWhereItIs() {
        #expect(columnsThatFit([[0, 1], [2, 3]], sizes: wide(875, 0, 875, 0), room: room, keeping: 0) == [[0, 2], [1, 3]])
    }

    @Test func testThreeWideWindowsKeepTheirShape() {
        #expect(columnsThatFit([[0, 1], [2, 3]], sizes: wide(0, 875, 875, 875), room: room, keeping: nil) == nil)
    }

    @Test func testOnlyTwoWideWindowsCanShareAScreen() {
        #expect(canShareScreen(sizes: wide(875, 875), room: room))
        #expect(canShareScreen(sizes: wide(875, 0, 875), room: room))
        #expect(canShareScreen(sizes: wide(875, 0, 875, 0), room: room))
        #expect(!canShareScreen(sizes: wide(875, 875, 875), room: room))
        #expect(!canShareScreen(sizes: wide(875, 0, 875, 875), room: room))
        #expect(canShareScreen(sizes: wide(875, 875, 875), room: ColumnRoom(width: 1920, height: 1000, gap: 8)))
    }

    @Test func testATallWindowGetsAColumnToItself() {
        #expect(columnsThatFit([[0], [1, 2]], sizes: [claude, claude, whatsApp], room: room, keeping: 2) == [[2], [1, 0]])
        #expect(columnsThatFit([[0], [1, 2]], sizes: [whatsApp, claude, claude], room: room, keeping: nil) == nil)
        // A window that will go lower can be under it.
        #expect(doColumnsFit([[0, 1], [2, 3]], sizes: [whatsApp, .zero, claude, claude], room: room))
    }

    @Test func testATallWindowIsNotStackedWithOneOfUnknownHeight() {
        // With a window that has just arrived, one that hasn't shown a limit is taken to need more than the 248 it
        // would get under WhatsApp.
        var arriving = room
        arriving.leastHeight = 330
        #expect(columnsThatFit([[0], [1, 2]], sizes: [.zero, claude, whatsApp], room: arriving, keeping: 2) == [[2], [1, 0]])
        #expect(columnsThatFit([[0], [1, 2]], sizes: [.zero, .zero, whatsApp], room: arriving, keeping: 2) == [[2], [1, 0]])
        #expect(!canShareScreen(sizes: [.zero, .zero, whatsApp, .zero], room: arriving))
        #expect(canShareScreen(sizes: [.zero, claude, unity, .zero], room: arriving))
        // Otherwise it's left where it is.
        #expect(doColumnsFit([[0], [1, 2]], sizes: [.zero, .zero, whatsApp], room: room))
    }

    @Test func testATallWindowThatCannotShare() {
        #expect(canShareScreen(sizes: [whatsApp, claude], room: room))
        #expect(canShareScreen(sizes: [whatsApp, claude, claude], room: room))
        #expect(!canShareScreen(sizes: [whatsApp, claude, claude, claude], room: room))
        #expect(!canShareScreen(sizes: [whatsApp, unity], room: room)) // 1675 side by side, 936 stacked
        #expect(!canShareScreen(sizes: [whatsApp, unity, claude], room: room))
        #expect(canShareScreen(sizes: [unity, unity], room: room)) // stacked: that it's not wanted is another rule
    }

    @Test func testAHeightThatNoScreenShapeAllowsIsLeftOut() {
        let terminal = CGSize(width: 0, height: 988)
        #expect(canShareScreen(sizes: [terminal, claude, claude, claude], room: room))
    }

    private func going(_ sizes: CGSize..., arrival: Int, staying: Set<Int> = []) -> [Int] {
        tooBigForAnEvenShare(sizes: sizes, arrival: arrival, canGo: sizes.indices.map { !staying.contains($0) }, room: room)
    }

    @Test func testAWindowTooBigForAnEvenShareGivesWay() {
        #expect(going(unity, claude, arrival: 1) == [0])
        #expect(going(whatsApp, claude, arrival: 1) == [0])
        #expect(going(unity, unity, claude, arrival: 2) == [0, 1])
        #expect(going(claude, unity, .zero, .zero, arrival: 3) == [1])
        // The one arriving is the one that's too big, or it's of the same app.
        #expect(going(claude, unity, arrival: 1) == [])
        #expect(going(unity, .zero, arrival: 1, staying: [0]) == [])
        // Only a few points over.
        #expect(going(CGSize(width: 752, height: 375), claude, arrival: 1) == [])
        #expect(tooBigForAnEvenShare(sizes: [unity, claude], arrival: 1, canGo: [true, true], room: ColumnRoom(width: 1904, height: 1000, gap: 8)) == [])
    }

    @Test func testAWindowTooWideForAnEvenShare() {
        #expect(isTooWideForAnEvenShare(unity.width, room: room))
        #expect(isTooWideForAnEvenShare(whatsApp.width, room: room))
        #expect(!isTooWideForAnEvenShare(claude.width, room: room))
        #expect(!isTooWideForAnEvenShare(0, room: room))
        #expect(!isTooWideForAnEvenShare(752, room: room)) // only a few points over
        #expect(!isTooWideForAnEvenShare(unity.width, room: ColumnRoom(width: 1904, height: 1000, gap: 8)))
    }

    @Test func testAWindowTooTallForAnEvenShareGivesWay() {
        let tall = CGSize(width: 600, height: 600)
        #expect(going(tall, claude, arrival: 1) == [])
        #expect(going(tall, claude, claude, arrival: 2) == []) // the column on its own
        #expect(going(tall, tall, claude, arrival: 2) == [1])
        #expect(going(claude, tall, claude, claude, arrival: 3) == [1])
        #expect(going(claude, claude, claude, tall, arrival: 3) == []) // it's the one arriving
        #expect(going(CGSize(width: 0, height: 988), claude, claude, claude, arrival: 3) == [])
    }

    @Test func testAFifthWindowTooBigForAQuarterOfTheScreen() {
        #expect(needsMoreThanAQuarter(unity, room: room))
        #expect(needsMoreThanAQuarter(whatsApp, room: room))
        #expect(!needsMoreThanAQuarter(claude, room: room))
        #expect(!needsMoreThanAQuarter(.zero, room: room))
        #expect(!needsMoreThanAQuarter(CGSize(width: 752, height: 375), room: room)) // only a few points over
        #expect(!needsMoreThanAQuarter(CGSize(width: 0, height: 988), room: room)) // from a taller screen
        #expect(!needsMoreThanAQuarter(unity, room: ColumnRoom(width: 1904, height: 1000, gap: 8)))
    }

    @Test func testAWindowBiggerThanItsTileStaysOnScreen() {
        let screen = Rect(topLeftX: 8, topLeftY: 36, width: 1480, height: 856)
        let right = Rect(topLeftX: 752, topLeftY: 468, width: 736, height: 424).grown(to: CGSize(width: 875, height: 0), on: screen)
        #expect([right.topLeftX, right.topLeftY, right.width, right.height] == [613, 468, 875, 424])
        let left = Rect(topLeftX: 8, topLeftY: 36, width: 736, height: 424).grown(to: CGSize(width: 875, height: 2000), on: screen)
        #expect([left.topLeftX, left.topLeftY, left.width, left.height] == [8, 36, 875, 424])
    }
}
