import Foundation
import KirinoPlayer

nonisolated struct PlayerDVRTimeline: Sendable {
    struct Segment: Sendable {
        let rangeIndex: Int
        let begin: PlaybackTime
        let end: PlaybackTime
        var duration: Double { seconds(end) - seconds(begin) }
    }
    struct Target: Equatable, Sendable {
        let rangeIndex: Int
        let time: PlaybackTime
    }
    let segments: [Segment]
    var duration: Double { segments.reduce(0) { $0 + $1.duration } }

    init(segments: [Segment]) {
        self.segments = segments.filter {
            $0.begin.valid && $0.end.valid && $0.begin.epoch == $0.end.epoch
                && $0.duration.isFinite && $0.duration > 0
        }
    }

    init(snapshot: DVRSnapshot) {
        self.init(
            segments: snapshot.ranges.enumerated().map {
                Segment(
                    rangeIndex: $0.offset, begin: $0.element.begin.time, end: $0.element.end.time)
            })
    }

    func target(at fraction: Double) -> Target? {
        guard fraction.isFinite, !segments.isEmpty else { return nil }
        var remaining = min(max(fraction, 0), 1) * duration
        for (index, segment) in segments.enumerated() {
            if remaining < segment.duration || index == segments.count - 1 {
                return target(seconds: seconds(segment.begin) + remaining, in: segment)
            }
            remaining -= segment.duration
        }
        return nil
    }

    func target(secondsBefore time: PlaybackTime, in rangeIndex: Int, seconds amount: Double)
        -> Target?
    {
        guard time.valid, amount.isFinite,
            let segment = segments.first(where: {
                $0.rangeIndex == rangeIndex && $0.begin.epoch == time.epoch
            })
        else { return nil }
        return target(seconds: Self.seconds(time) - amount, in: segment)
    }

    func progress(at time: PlaybackTime, in rangeIndex: Int) -> Double? {
        guard time.valid, duration > 0 else { return nil }
        var elapsed: Double = 0
        for segment in segments {
            if segment.rangeIndex == rangeIndex, segment.begin.epoch == time.epoch {
                let local = seconds(time) - seconds(segment.begin)
                guard local >= 0, local <= segment.duration else { return nil }
                return (elapsed + local) / duration
            }
            elapsed += segment.duration
        }
        return nil
    }

    private func target(seconds value: Double, in segment: Segment) -> Target? {
        let scale = segment.end.timescale
        let lastTick = segment.end.value.subtractingReportingOverflow(1)
        guard !lastTick.overflow else { return nil }
        let upper = Double(lastTick.partialValue) / Double(scale)
        if value <= seconds(segment.begin) {
            return Target(rangeIndex: segment.rangeIndex, time: segment.begin)
        }
        if value >= upper {
            return Target(
                rangeIndex: segment.rangeIndex,
                time: PlaybackTime(
                    value: lastTick.partialValue, timescale: scale, epoch: segment.begin.epoch))
        }
        let clamped = min(max(value, seconds(segment.begin)), upper)
        let ticks = (clamped * Double(scale)).rounded(.down)
        guard ticks.isFinite, ticks >= Double(Int64.min), ticks < Double(Int64.max) else {
            return nil
        }
        return Target(
            rangeIndex: segment.rangeIndex,
            time: PlaybackTime(value: Int64(ticks), timescale: scale, epoch: segment.begin.epoch))
    }

    static func seconds(_ time: PlaybackTime) -> Double {
        time.valid ? Double(time.value) / Double(time.timescale) : .nan
    }

    private func seconds(_ time: PlaybackTime) -> Double { Self.seconds(time) }
}
