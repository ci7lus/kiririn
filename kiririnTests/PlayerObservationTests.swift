import CoreMedia
import Foundation
import KirinoAppleBridge
import Observation
import SwiftUI
import Testing
import os

@testable import KirinoPlayer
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

    @Test func advancingPlaybackDoesNotNotifyTheControls() throws {
        let player = try playerWithPlayable()
        player.applyKirinoPosition(position(seconds: 1))

        let notified = notifies(
            reading: { controls(of: player) },
            when: { player.applyKirinoPosition(position(seconds: 2)) })
        #expect(!notified)
    }

    @Test func advancingPlaybackNotifiesTheTimeline() throws {
        let player = try playerWithPlayable()
        player.applyKirinoPosition(position(seconds: 1))

        let notified = notifies(
            reading: { player.playbackTimelineTime },
            when: { player.applyKirinoPosition(position(seconds: 2)) })
        #expect(notified)
        #expect(player.playbackTimelineTime == 2)
    }

    @Test func draggingShowsTheTargetTimeUntilReleased() throws {
        let player = try playerWithPlayable()
        player.applyKirinoPosition(position(seconds: 10))
        #expect(player.displayedTimelineTime == 10)

        player.beginScrubbing(at: 0)
        let notified = notifies(
            reading: { player.displayedTimelineTime },
            when: { player.updateScrubbing(to: 0.5) })
        #expect(notified)
        #expect(player.displayedTimelineTime == 40)

        player.applyKirinoPosition(position(seconds: 11))
        #expect(player.displayedTimelineTime == 40)

        _ = player.endScrubbing()
        #expect(player.displayedTimelineTime == 11)
    }

    @Test func displayedTimeStaysInsideTheTimelineWhileDragging() throws {
        let player = try playerWithPlayable()
        player.applyKirinoPosition(position(seconds: 50))
        player.beginScrubbing(at: 0)
        player.updateScrubbing(to: 1)
        #expect(player.displayedTimelineTime == 60)
    }

    @Test func leavingPreparationNotifiesTheControls() throws {
        let player = try playerWithPlayable()
        player.applyKirinoPosition(position(seconds: 0, state: .preparing))
        #expect(player.showsPlaybackTimeline)

        let notified = notifies(
            reading: { controls(of: player) },
            when: { player.applyKirinoPosition(position(seconds: 1)) })
        #expect(notified)
        #expect(!player.showsPlaybackTimeline)
    }

    @Test func receivingMoreDoesNotNotifyTheDVRControls() async throws {
        let dvr = try await dvrController()
        dvr.receive(status(captureActive: false))
        dvr.receive(snapshot(usedBytes: 1), position: nil, state: .playing)
        #expect(dvr.canRecord)

        let notified = notifies(
            reading: { controls(of: dvr) },
            when: {
                dvr.receive(status(captureActive: true))
                dvr.receive(snapshot(usedBytes: 2), position: nil, state: .playing)
            })
        #expect(!notified)
    }

    @Test func advancingInsideTheHistoryDoesNotNotifyTheDVRControls() async throws {
        let dvr = try await dvrController()
        dvr.receive(status(captureActive: true))
        dvr.receive(
            try snapshot(endingAt: 60), position: try dvrPosition(seconds: 15), state: .playing)
        #expect(dvr.canEnter)
        #expect(dvr.hasDuration)
        #expect(dvr.time == 15)

        let next = (try snapshot(endingAt: 64), try dvrPosition(seconds: 16))
        let notified = notifies(
            reading: { controls(of: dvr) },
            when: { dvr.receive(next.0, position: next.1, state: .playing) })
        #expect(!notified)
        #expect(dvr.time == 16)
        #expect(dvr.duration == 64)
    }

    @Test func losingReceptionNotifiesTheDVRControls() async throws {
        let dvr = try await dvrController()
        dvr.receive(status(captureActive: true))
        #expect(dvr.canRecord)

        let notified = notifies(
            reading: { controls(of: dvr) },
            when: { dvr.receive(status(captureActive: false, requiresRecovery: true)) })
        #expect(notified)
        #expect(!dvr.canRecord)
    }

    #if os(iOS)
        @Test func dataBroadcastIconIsRenderedOnce() throws {
            let icon = try #require(PlayerOverlayView_iOS.dataBroadcastIcon)
            #expect(PlayerOverlayView_iOS.dataBroadcastIcon === icon)
        }
    #endif

    #if os(macOS)
        @Test func advancingPlaybackDoesNotNotifyTheDetachedControls() throws {
            let player = try playerWithPlayable()
            player.applyKirinoPosition(position(seconds: 1, state: .preparing))
            try #require(player.showsPlaybackTimeline)
            let appModel = AppModel.shared
            let overlay = DetachedPlayerOverlayView_macOS(
                playerState: player, appModel: appModel, pluginStore: appModel.pluginStore,
                isAlwaysOnTop: .constant(false),
                controlsVisibility: PlayerControlsVisibility_macOS(),
                isPointerOverTitlebar: false, playerWindowReference: WindowReference_macOS(),
                onToggleFullscreen: {})

            let notified = notifies(
                reading: { overlay.controllerOverlay(scale: 1) },
                when: { player.applyKirinoPosition(position(seconds: 2, state: .preparing)) })
            #expect(!notified)
            #expect(player.playbackTimelineTime == 2)
        }
    #endif

    private func controls(of player: PlayerState) -> [Bool] {
        [
            player.isPlaying, player.canTogglePlayPause, player.isPlaybackSeekable,
            player.canSeekByTime, player.canRewindPlayback, player.canSkipCommercial,
            player.showsPlaybackTimeline, player.hasPlaybackTimelineDuration,
            player.canToggleRecording, player.showsPlaybackLoadingIndicator,
        ]
    }

    private func controls(of dvr: PlayerDVRController) -> [Bool] {
        [
            dvr.canRecord, dvr.canRestartReception, dvr.canEnter, dvr.canSeek, dvr.canCatchUp,
            dvr.hasDuration,
        ]
    }

    private func position(seconds: Int64, state: PlaybackState = .playing)
        -> PlaybackPositionSnapshot
    {
        let time = PlaybackTime(value: seconds, timescale: 1)
        return PlaybackPositionSnapshot(
            sourceID: nil, generation: 1, epoch: 0, revision: UInt64(seconds), state: state,
            mediaTime: time, elapsed: time, recordingTime: nil, timeFraction: nil,
            bytePosition: nil, recordingStart: .unobserved,
            seekCapabilities: .init(
                elapsed: .available, byteFraction: .available, exactElapsed: .available))
    }

    private func dvrController() async throws -> PlayerDVRController {
        let settings = try PlayerDVRSettings(pastMiB: 16, futureMiB: 0)
        return PlayerDVRController(
            engine: await PlaybackSession(),
            session: try DVRSession(configuration: settings.configuration), settings: settings)
    }

    private func status(captureActive: Bool, requiresRecovery: Bool = false) -> DVRStatus {
        DVRStatus(
            native: nil, lifecycle: .receiving, captureActive: captureActive, lastReceiveEnd: nil,
            requiresRecovery: requiresRecovery)
    }

    private func dvrPosition(seconds: Int64) throws -> DVRPosition {
        try #require(
            DVRPosition(KirinoDVRPosition()).at(CMTime(value: seconds, timescale: 1)))
    }

    private func snapshot(endingAt seconds: Int64) throws -> DVRSnapshot {
        let range = DVRRange(
            begin: try dvrPosition(seconds: 0), end: try dvrPosition(seconds: seconds))
        return snapshot(usedBytes: UInt64(seconds), ranges: [range])
    }

    private func snapshot(usedBytes: UInt64, ranges: [DVRRange] = []) -> DVRSnapshot {
        DVRSnapshot(
            owner: nil, availability: .enabled, lifecycle: .receiving, window: .rolling,
            reason: .disabled, ranges: ranges, rangesComplete: true, retainedBegin: 0,
            retainedEnd: usedBytes, usedBytes: usedBytes, reservedBytes: 0, peakBytes: usedBytes)
    }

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
