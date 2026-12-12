import Foundation
import KirinoPlayer
import Testing

@testable import kiririn

struct KirinoCaptureTimeTests {
    @Test func usesElapsedTimeFromRecordingOriginAcrossTimescales() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let date = KirinoCaptureTime.broadcastDate(
            start: start, origin: PlaybackTime(value: 450_000, timescale: 90_000),
            pts: PlaybackTime(value: 10_500, timescale: 1_000))
        #expect(date == start.addingTimeInterval(5.5))
    }

    @Test func rejectsUnknownOriginsAndFramesOutsideTheTimeline() {
        let start = Date()
        let origin = PlaybackTime(value: 5, timescale: 1)
        let before = PlaybackTime(value: 4, timescale: 1)
        #expect(KirinoCaptureTime.broadcastDate(start: start, origin: nil, pts: origin) == nil)
        #expect(KirinoCaptureTime.broadcastDate(start: start, origin: origin, pts: .invalid) == nil)
        #expect(KirinoCaptureTime.broadcastDate(start: start, origin: origin, pts: before) == nil)
    }
}
