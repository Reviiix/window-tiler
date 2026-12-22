@testable import AppBundle
import Testing

/// Windows that left their screen (minimised) and come back, in any order (autolayoutShapes.swift).
@Suite
struct ReturningWindowsTest {
    /// Every order of leaving and of coming back, for up to four windows, with one or none staying.
    @Test func testEveryWindowGoesBackToItsPlace() {
        for count in 1 ... 4 {
            let all = Array(0 ..< count)
            for staying in [nil] + all.map(Optional.init) {
                let leaving = all.filter { $0 != staying }
                for departures in permutations(leaving) {
                    for returns in permutations(leaving) { check(all, departures: departures, returns: returns) }
                }
            }
        }
    }

    @Test func testTwoComingBackTogether() {
        // [0 1 2 3]: 0, 1 and 3 left in that order.
        let left = [0: LeftSlot(slot: 0, leftAt: 1), 1: LeftSlot(slot: 0, leftAt: 2), 3: LeftSlot(slot: 1, leftAt: 3)]
        let result = orderAfterReturn(present: [2], left: left, returning: [0, 3])
        #expect(result.order == [0, 2, 3])
        #expect(result.stillAway == [1: 1])
    }

    @Test func testANewWindowThereMeanwhileStays() {
        let result = orderAfterReturn(present: [2, 9], left: [0: LeftSlot(slot: 0, leftAt: 1)], returning: [0])
        #expect(result.order == [0, 2, 9])
    }

    private func check(_ all: [Int], departures: [Int], returns: [Int]) {
        var present = all
        var left: [Int: LeftSlot] = [:]
        for (i, id) in departures.enumerated() {
            let slot = present.firstIndex(of: id)!
            left[id] = LeftSlot(slot: slot, leftAt: i)
            present.remove(at: slot)
        }
        for id in returns {
            let result = orderAfterReturn(present: present, left: left, returning: [id])
            present = result.order
            left[id] = nil
            for (away, slot) in result.stillAway { left[away]?.slot = slot }
            #expect(present == all.filter(present.contains), "left \(departures), back \(returns)")
        }
        #expect(present == all)
    }

    private func permutations(_ items: [Int]) -> [[Int]] {
        if items.isEmpty { return [[]] }
        return items.flatMap { first in permutations(items.filter { $0 != first }).map { [first] + $0 } }
    }
}
