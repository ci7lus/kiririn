import Foundation
import KirinoPlayer

nonisolated enum KirinoCaptureTime {
    static func broadcastDate(
        for frame: PresentationIdentity, position: PlaybackPositionSnapshot, fallbackStart: Date?
    ) -> Date? {
        guard position.sourceID == frame.scope.sourceID,
            position.generation == frame.scope.generation, position.epoch == frame.scope.epoch,
            position.recordingTime?.mediaTimelineDiscontinuous != true,
            let start = position.recordingStart.estimatedDate ?? fallbackStart
        else { return nil }
        let time = position.recordingTime
        let origin =
            position.recordingStart.mediaOrigin
            ?? (time?.originObserved == true ? time?.observedStart : nil)
        return broadcastDate(start: start, origin: origin, pts: frame.pts)
    }

    static func broadcastDate(start: Date, origin: PlaybackTime?, pts: PlaybackTime) -> Date? {
        guard let origin, origin.valid, pts.valid else { return nil }
        let elapsed =
            Double(pts.value) / Double(pts.timescale)
            - Double(origin.value) / Double(origin.timescale)
        guard elapsed.isFinite, elapsed >= 0 else { return nil }
        return start.addingTimeInterval(elapsed)
    }
}
