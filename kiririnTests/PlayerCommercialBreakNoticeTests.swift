import Testing

@testable import kiririn

struct PlayerCommercialBreakNoticeTests {
    @Test func extendedUndoKeepsTheRecommendationOnItsOriginalTimer() {
        let start = ContinuousClock.now
        var notice = PlayerCommercialBreakNotice()
        let recommendation = notice.recommendSkip(at: start)
        let undo = notice.offerUndo(.transportAndNotice, at: start, extended: true)

        #expect(!notice.canSkip(at: start.advanced(by: .seconds(8))))
        #expect(notice.canUndo(at: recommendation.deadline))
        #expect(undo.remainingFraction(at: start.advanced(by: .seconds(15))) == 0.5)
        #expect(!notice.canUndo(at: start.advanced(by: .seconds(30))))
        notice.dismissUndo()
        #expect(!notice.canUndo(at: start))
    }

    @Test func aLaterRecommendationDoesNotExtendUndo() {
        let start = ContinuousClock.now
        var notice = PlayerCommercialBreakNotice()
        let undo = notice.offerUndo(.transportAndNotice, at: start)
        let recommendation = notice.recommendSkip(at: start.advanced(by: .seconds(3)))

        #expect(notice.undoInNotice?.deadline == start.advanced(by: .seconds(8)))
        #expect(notice.recommendation?.deadline == start.advanced(by: .seconds(11)))
        #expect(!notice.canUndo(at: undo.deadline))
        #expect(notice.canSkip(at: undo.deadline))
        #expect(undo.remainingFraction(at: undo.deadline) == 0)
        #expect(recommendation.remainingFraction(at: undo.deadline) == 3.0 / 8.0)

        notice.dismissUndo()
        #expect(notice.undoInNotice == nil)
        #expect(notice.canSkip(at: undo.deadline))
    }

    @Test func aLaterUndoDoesNotExtendTheRecommendation() {
        let start = ContinuousClock.now
        var notice = PlayerCommercialBreakNotice()
        let recommendation = notice.recommendSkip(at: start)
        let undo = notice.offerUndo(.transportAndNotice, at: start.advanced(by: .seconds(3)))

        #expect(!notice.canSkip(at: recommendation.deadline))
        #expect(notice.canUndo(at: recommendation.deadline))
        #expect(undo.remainingFraction(at: recommendation.deadline) == 3.0 / 8.0)

        notice.dismissRecommendation()
        #expect(notice.recommendation == nil)
        #expect(notice.undoInNotice?.deadline == undo.deadline)
    }

    @Test func refreshingTheRecommendationKeepsTheOriginalUndoDeadline() {
        let start = ContinuousClock.now
        var notice = PlayerCommercialBreakNotice()
        let undo = notice.offerUndo(.transportAndNotice, at: start)
        let initial = notice.recommendSkip(at: start.advanced(by: .seconds(1)))
        let latest = notice.recommendSkip(at: start.advanced(by: .seconds(4)))

        #expect(notice.canSkip(at: initial.deadline))
        #expect(notice.recommendation?.deadline == latest.deadline)
        #expect(notice.undoInNotice?.deadline == undo.deadline)
    }

    @Test func manualSkipOffersTimedUndoOnlyInTransportControls() {
        let start = ContinuousClock.now
        var notice = PlayerCommercialBreakNotice()
        let undo = notice.offerUndo(.transport, at: start)

        #expect(notice.recommendation == nil)
        #expect(notice.undoInNotice == nil)
        #expect(notice.canUndo(at: start))
        #expect(!notice.canUndo(at: undo.deadline))
    }

    @Test func aManualSkipReplacesThePriorRecommendationUndo() {
        let start = ContinuousClock.now
        var notice = PlayerCommercialBreakNotice()
        let previous = notice.offerUndo(.transportAndNotice, at: start)
        let latest = notice.offerUndo(.transport, at: start.advanced(by: .seconds(2)))

        #expect(notice.undoInNotice == nil)
        #expect(notice.canUndo(at: previous.deadline))
        #expect(!notice.canUndo(at: latest.deadline))
    }
}
