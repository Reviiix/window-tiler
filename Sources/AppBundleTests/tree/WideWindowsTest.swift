@testable import AppBundle
import AppKit
import Common
import Testing

/// Windows too wide to be side by side (autolayoutShapes.swift), on the laptop's 1480 points less a gap of 8.
@Suite
struct WideWindowsTest {
    private let room: CGFloat = 1472

    @Test func testColumnsThatFitAreLeftAlone() {
        #expect(columnsThatFit([[0, 1], [2, 3]], widths: [875, 875, 0, 0], room: room, keeping: nil) == nil)
        #expect(columnsThatFit([[0], [1, 2]], widths: [875, 600, 0], room: room, keeping: nil) == nil) // 3 over: near enough
    }

    @Test func testWideWindowsShareAColumn() {
        #expect(columnsThatFit([[0, 1], [2, 3]], widths: [875, 0, 875, 0], room: room, keeping: nil) == [[3, 1], [2, 0]])
        #expect(columnsThatFit([[0], [1, 2]], widths: [875, 0, 875], room: room, keeping: nil) == [[1], [0, 2]])
    }

    @Test func testTheWindowInUseStaysWhereItIs() {
        #expect(columnsThatFit([[0, 1], [2, 3]], widths: [875, 0, 875, 0], room: room, keeping: 0) == [[0, 2], [1, 3]])
    }

    @Test func testThreeWideWindowsKeepTheirShape() {
        #expect(columnsThatFit([[0, 1], [2, 3]], widths: [0, 875, 875, 875], room: room, keeping: nil) == nil)
    }

    @Test func testOnlyTwoWideWindowsCanShareAScreen() {
        #expect(canShareScreen(widths: [875, 875], room: room))
        #expect(canShareScreen(widths: [875, 0, 875], room: room))
        #expect(canShareScreen(widths: [875, 0, 875, 0], room: room))
        #expect(!canShareScreen(widths: [875, 875, 875], room: room))
        #expect(!canShareScreen(widths: [875, 0, 875, 875], room: room))
        #expect(canShareScreen(widths: [875, 875, 875], room: 1920))
    }

    @Test func testAWindowBiggerThanItsTileStaysOnScreen() {
        let screen = Rect(topLeftX: 8, topLeftY: 36, width: 1480, height: 856)
        let right = Rect(topLeftX: 752, topLeftY: 468, width: 736, height: 424).grown(to: CGSize(width: 875, height: 0), on: screen)
        #expect([right.topLeftX, right.topLeftY, right.width, right.height] == [613, 468, 875, 424])
        let left = Rect(topLeftX: 8, topLeftY: 36, width: 736, height: 424).grown(to: CGSize(width: 875, height: 2000), on: screen)
        #expect([left.topLeftX, left.topLeftY, left.width, left.height] == [8, 36, 875, 424])
    }
}
