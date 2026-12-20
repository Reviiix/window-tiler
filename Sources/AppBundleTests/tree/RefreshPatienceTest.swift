@testable import AppBundle
import Foundation
import Testing

/// Frame animation patch: an app that has just let a complete refresh time out is asked briefly for a while after.
@Suite
struct RefreshPatienceTest {
    @Test func appThatHasAlwaysAnsweredGetsTheFullWait() {
        #expect(RefreshPatience.forApp(lastNoAnswer: nil, now: 1000) == .full)
    }

    @Test func appThatJustDidntAnswerIsAskedBriefly() {
        #expect(RefreshPatience.forApp(lastNoAnswer: 1000, now: 1000.5) == .brief)
        #expect(RefreshPatience.forApp(lastNoAnswer: 1000, now: 1000 + RefreshPatience.busyFor - 0.01) == .brief)
    }

    @Test func busyAppGetsTheFullWaitAgainAfterAWhile() {
        #expect(RefreshPatience.forApp(lastNoAnswer: 1000, now: 1000 + RefreshPatience.busyFor) == .full)
    }

    @Test func briefIsShorterThanAQuestionTimingOut() {
        #expect(RefreshPatience.full.listTimeout == nil)
        #expect(RefreshPatience.brief.listTimeout! < axMessagingTimeout)
        #expect(RefreshPatience.brief.startWithin < RefreshPatience.full.startWithin)
        #expect(RefreshPatience.full.startWithin >= TimeInterval(axMessagingTimeout))
    }
}
