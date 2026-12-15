import Foundation
import KirinoPlayer
import Testing

@testable import kiririn

@Suite struct PlayerDVRModelTests {
    @Test func settingsZeroDisablesDVR() throws {
        let settings = try PlayerDVRSettings(pastMiB: 0, futureMiB: 64)
        #expect(!settings.isEnabled)
        #expect(settings.configuration.buffers.pastBufferBytes == 0)
        #expect(settings.configuration.buffers.futureBufferBytes == 0)
    }

    @Test func settingsRejectInvalidCapacity() {
        #expect(throws: (any Error).self) { try PlayerDVRSettings(pastMiB: -1, futureMiB: 0) }
        #expect(throws: (any Error).self) { try PlayerDVRSettings(pastMiB: Int.max, futureMiB: 0) }
        #expect(throws: (any Error).self) {
            try PlayerDVRSettings(pastMiB: Int.max / 1_048_576, futureMiB: Int.max / 1_048_576)
        }
    }

    @Test func recordingCacheUsesOnlyThePastBufferBudget() throws {
        let settings = try PlayerDVRSettings(pastMiB: 256, futureMiB: 128)
        let recording = try settings.recordingConfiguration
        #expect(recording.buffers.pastBufferBytes == 256 * 1_048_576)
        #expect(recording.buffers.futureBufferBytes == 0)
        #expect(
            recording.resourceLimits.maxTotalBytes
                < settings.configuration.resourceLimits.maxTotalBytes)
    }

    @Test func settingsBudgetIncludesOverhead() throws {
        let settings = try PlayerDVRSettings(pastMiB: 256, futureMiB: 128)
        #expect(settings.isEnabled)
        #expect(settings.configuration.resourceLimits.maxTotalBytes > 384 * 1_048_576)
        #expect(
            settings.liveInputConfiguration.maxTotalBytes
                > settings.configuration.resourceLimits.maxTotalBytes)
    }

    @Test func settingsUseTheSDKRecommendationForUnknownTransport() throws {
        let settings = try PlayerDVRSettings(pastMiB: 256, futureMiB: 128)
        let expected = try DVRResourceLimits().recommended(for: settings.configuration.buffers)
        #expect(settings.configuration.resourceLimits.maxTotalBytes == expected.maxTotalBytes)
        #expect(settings.configuration.resourceLimits.maxTotalBytes > (384 + 48) * 1_048_576)
    }

    @Test func inputBudgetIncludesDVRAndAllSharedQueues() throws {
        let settings = try PlayerDVRSettings(pastMiB: 256, futureMiB: 0)
        let input = settings.liveInputConfiguration
        #expect(input.liveReaderBytes == 4 * 1_048_576)
        #expect(input.dvrIngressBytes == 4 * 1_048_576)
        #expect(
            input.maxTotalBytes == settings.configuration.resourceLimits.maxTotalBytes
                + input.inputBufferBytes + input.liveReaderBytes + input.dvrIngressBytes)
    }

    @Test func disabledFutureDoesNotIncreaseTheBudget() throws {
        let ignored = try PlayerDVRSettings(pastMiB: 0, futureMiB: 512)
        let zero = try PlayerDVRSettings(pastMiB: 0, futureMiB: 0)
        #expect(
            ignored.configuration.resourceLimits.maxTotalBytes
                == zero.configuration.resourceLimits.maxTotalBytes)
        #expect(
            ignored.liveInputConfiguration.maxTotalBytes
                == zero.liveInputConfiguration.maxTotalBytes)
    }

    @Test func captionBookmarkRejectsSeekedPresentation() throws {
        let sourceID = try JSONDecoder().decode(
            PlaybackSourceID.self, from: Data(#"{"value":1}"#.utf8))
        let old = PlayerDVRPresentationScope(sourceID: sourceID, generation: 2, epoch: 3)
        let new = PlayerDVRPresentationScope(sourceID: sourceID, generation: 3, epoch: 4)
        #expect(
            !PlayerDVRPolicy.acceptsCaption(
                expected: new, before: old, after: new, operationUnchanged: true))
        #expect(
            !PlayerDVRPolicy.acceptsCaption(
                expected: old, before: old, after: new, operationUnchanged: true))
        #expect(
            !PlayerDVRPolicy.acceptsCaption(
                expected: new, before: new, after: new, operationUnchanged: false))
        #expect(
            PlayerDVRPolicy.acceptsCaption(
                expected: new, before: new, after: new, operationUnchanged: true))
    }

    @Test func liveRewindDoesNotAdvertiseOrdinarySeek() {
        #expect(PlayerDVRPolicy.canSkip(seconds: -10, seekable: false, canRewind: true))
        #expect(!PlayerDVRPolicy.canSkip(seconds: 10, seekable: false, canRewind: true))
        #expect(!PlayerDVRPolicy.canSkip(seconds: -10, seekable: false, canRewind: false))
        #expect(PlayerDVRPolicy.canSkip(seconds: 10, seekable: true, canRewind: true))
        #expect(!PlayerDVRPolicy.canSkip(seconds: .nan, seekable: true, canRewind: true))
    }

    @Test func dvrOperationAvailability() {
        #expect(!PlayerDVRPolicy.canEnter(enabled: false, ready: true, mode: .live))
        #expect(!PlayerDVRPolicy.canEnter(enabled: true, ready: false, mode: .live))
        #expect(PlayerDVRPolicy.canEnter(enabled: true, ready: true, mode: .live))
        #expect(!PlayerDVRPolicy.canEnter(enabled: true, ready: true, mode: .entering))
        #expect(PlayerDVRPolicy.canCatchUp(window: .active, lifecycle: .receiving, mode: .history))
        #expect(!PlayerDVRPolicy.canCatchUp(window: .sealed, lifecycle: .receiving, mode: .history))
        #expect(!PlayerDVRPolicy.canCatchUp(window: .active, lifecycle: .failed, mode: .history))
        #expect(
            !PlayerDVRPolicy.canCatchUp(window: .active, lifecycle: .receiving, mode: .catchingUp))
    }

    @Test func delayedPlaybackKeepsBufferedRestrictionsWithoutHistoryTimeline() {
        for mode: PlayerDVRMode in [.delayedLive, .resumingDelayedLive, .returningDelayedLive] {
            #expect(!mode.isDVRMode)
            #expect(mode.usesBufferedPlayback)
            #expect(mode.showsReturnToLive)
            #expect(!PlayerDVRPolicy.canCatchUp(window: .active, lifecycle: .receiving, mode: mode))
        }
        #expect(!PlayerDVRMode.delayedLive.isTransitioning)
        #expect(PlayerDVRMode.resumingDelayedLive.isTransitioning)
        #expect(PlayerDVRMode.returningDelayedLive.isTransitioning)
    }

    @Test func delayedPlaybackCanReenterOnlyWhenEnabledAndReady() {
        for enabled in [false, true] {
            for ready in [false, true] {
                for mode: PlayerDVRMode in [
                    .live, .delayedLive, .history, .entering,
                    .catchingUp, .returning, .restartingReception, .resumingDelayedLive,
                    .returningDelayedLive,
                ] {
                    #expect(
                        PlayerDVRPolicy.canEnter(enabled: enabled, ready: ready, mode: mode)
                            == (enabled && ready && (mode == .live || mode == .delayedLive)))
                }
            }
        }
    }

    @Test func catchUpRequiresActiveReceivingHistory() {
        for window: DVRWindowState in [.rolling, .active, .sealed] {
            for lifecycle: DVRLifecycle in [.idle, .receiving, .finished, .failed] {
                for mode: PlayerDVRMode in [
                    .live, .history, .delayedLive, .catchingUp,
                    .entering, .returning, .resumingDelayedLive, .returningDelayedLive,
                ] {
                    #expect(
                        PlayerDVRPolicy.canCatchUp(window: window, lifecycle: lifecycle, mode: mode)
                            == (window == .active && lifecycle == .receiving && mode == .history))
                }
            }
        }
    }

    private func time(_ seconds: Int64, epoch: UInt64 = 1) -> PlaybackTime {
        PlaybackTime(value: seconds * 90_000, timescale: 90_000, epoch: epoch)
    }

    @Test func timelineSkipsGapsAndEpochBoundaries() {
        let timeline = PlayerDVRTimeline(segments: [
            .init(rangeIndex: 0, begin: time(0), end: time(10)),
            .init(rangeIndex: 1, begin: time(100, epoch: 2), end: time(120, epoch: 2)),
        ])
        #expect(timeline.duration == 30)
        let target = timeline.target(at: 0.5)
        #expect(target?.rangeIndex == 1)
        #expect(target?.time.epoch == 2)
        #expect(target?.time.seconds == 105)
        #expect(timeline.target(at: 1)?.time.seconds ?? 121 < 120)
        #expect(timeline.progress(at: time(105, epoch: 2), in: 1) == 0.5)
    }

    @Test func timelineClampsShortRewind() {
        let timeline = PlayerDVRTimeline(segments: [
            .init(rangeIndex: 3, begin: time(20), end: time(40))
        ])
        let target = timeline.target(secondsBefore: time(25), in: 3, seconds: 10)
        #expect(target?.time.seconds == 20)
        #expect(target?.rangeIndex == 3)
    }

    @Test func timelineEndpointsStayWithinRetainedTicks() {
        let begin = PlaybackTime(value: 7_351_350_001, timescale: 90_000, epoch: 9)
        let end = PlaybackTime(value: 7_352_250_001, timescale: 90_000, epoch: 9)
        let timeline = PlayerDVRTimeline(segments: [
            .init(rangeIndex: 0, begin: begin, end: end)
        ])
        #expect(timeline.target(at: 0)?.time == begin)
        #expect(timeline.target(secondsBefore: begin, in: 0, seconds: 10)?.time == begin)
        #expect(timeline.target(at: 1)?.time.value == end.value - 1)
    }

    @Test func timelinePreservesExpandedPTS() {
        let ticks: Int64 = 1 << 33
        let timeline = PlayerDVRTimeline(segments: [
            .init(
                rangeIndex: 0,
                begin: PlaybackTime(value: ticks - 450_000, timescale: 90_000, epoch: 7),
                end: PlaybackTime(value: ticks + 450_000, timescale: 90_000, epoch: 7))
        ])
        #expect(abs(timeline.duration - 10) < 0.00001)
        #expect(timeline.target(at: 0.5)?.time.epoch == 7)
    }

    @Test func timelineRejectsInvalidInput() {
        let timeline = PlayerDVRTimeline(segments: [
            .init(rangeIndex: 0, begin: time(0), end: time(10))
        ])
        #expect(timeline.target(at: .nan) == nil)
        #expect(timeline.target(secondsBefore: .invalid, in: 0, seconds: 10) == nil)
        #expect(PlayerDVRTimeline(segments: []).target(at: 0) == nil)
    }
}

extension PlaybackTime {
    fileprivate var seconds: Double { Double(value) / Double(timescale) }
}
