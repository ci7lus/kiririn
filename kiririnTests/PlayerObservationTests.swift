import Foundation
import Observation
import Testing
import os

@testable import kiririn

@MainActor
struct PlayerObservationTests {
    @Test func resettingAnEmptyCommercialBreakNoticeDoesNotNotify() {
        let player = PlayerState()

        let notified = notifies(
            reading: { player.commercialBreakNotice },
            when: { player.resetCommercialBreakNotice() })
        #expect(!notified)
    }

    @Test func undoStaysDismissibleAfterItsDeadline() {
        let start = ContinuousClock.now
        var notice = PlayerCommercialBreakNotice()
        #expect(!notice.hasUndo)

        let undo = notice.offerUndo(.transport, at: start)
        #expect(!notice.canUndo(at: undo.deadline))
        #expect(notice.hasUndo)

        notice.dismissUndo()
        #expect(!notice.hasUndo)
    }

    @Test func rewritingTheSamePlayableDetailsDoesNotNotify() throws {
        let player = try playerWithPlayable()

        let notified = notifies(
            reading: { player.currentPlayable },
            when: {
                player.updateCurrentPlayable {
                    $0.isSeekable = true
                    $0.length = 60
                }
            })
        #expect(!notified)
    }

    @Test func changedPlayableDetailsNotify() throws {
        let player = try playerWithPlayable()

        let notified = notifies(
            reading: { player.currentPlayable },
            when: { player.updateCurrentPlayable { $0.length = 90 } })
        #expect(notified)
        #expect(player.currentPlayable?.length == 90)
        #expect(player.currentPlayable?.isSeekable == true)
    }

    @Test func updatingWithoutAPlayableDoesNothing() {
        let player = PlayerState()
        player.updateCurrentPlayable { $0.length = 90 }
        #expect(player.currentPlayable == nil)
    }

    #if os(iOS)
        @Test func dataBroadcastIconIsRenderedOnce() throws {
            let icon = try #require(PlayerOverlayView_iOS.dataBroadcastIcon)
            #expect(PlayerOverlayView_iOS.dataBroadcastIcon === icon)
        }
    #endif

    private func playerWithPlayable() throws -> PlayerState {
        let url = try #require(URL(string: "https://example.invalid/stream"))
        var playable = Playable(streamURL: url, source: .directURL(url))
        playable.isSeekable = true
        playable.length = 60
        let player = PlayerState()
        player.currentPlayable = playable
        return player
    }

    private func notifies<Value>(reading read: () -> Value, when change: () -> Void) -> Bool {
        let notified = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = read()
        } onChange: {
            notified.withLock { $0 = true }
        }
        change()
        return notified.withLock { $0 }
    }
}
