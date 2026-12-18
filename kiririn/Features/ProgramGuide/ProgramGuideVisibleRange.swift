import CoreGraphics
import Foundation

nonisolated struct ProgramGuideVisibleRange: Equatable, Sendable {
    let start: Date
    let end: Date

    #if os(macOS)
        private static let tileMinutes: CGFloat = 120

        // 描画済みのCanvasを別の時刻に移動しないよう、開始時刻を固定する。
        var columnTiles: [Self] {
            let duration = TimeInterval(Self.tileMinutes * 60)
            return stride(from: start, to: end, by: duration).map { time in
                Self(start: time, end: min(time.addingTimeInterval(duration), end))
            }
        }

        func columnBounds(from timelineStart: Date, minuteHeight: CGFloat, displayScale: CGFloat)
            -> Range<CGFloat>
        {
            // 拡大率が端数でも隣のCanvasとの境界を同じピクセルにそろえる。
            func position(_ date: Date) -> CGFloat {
                let y = CGFloat(date.timeIntervalSince(timelineStart) / 60) * minuteHeight
                return (y * displayScale).rounded() / displayScale
            }
            return position(start)..<position(end)
        }
    #endif

    static func make(
        timelineStart: Date,
        timelineEnd: Date,
        minuteHeight: CGFloat,
        verticalScrollOffset: CGFloat,
        viewportHeight: CGFloat,
        sectionHeaderHeight: CGFloat
    ) -> Self {
        guard timelineEnd > timelineStart, minuteHeight > 0 else {
            return Self(start: timelineStart, end: timelineEnd)
        }

        let timelineHeight =
            CGFloat(timelineEnd.timeIntervalSince(timelineStart) / 60) * minuteHeight
        // 時間軸の原点と表示領域の上端はともに固定ヘッダーの直下にある。
        let visibleHeight = max(viewportHeight - sectionHeaderHeight, 0)
        let visibleTop = min(max(verticalScrollOffset, 0), timelineHeight)
        #if os(macOS)
            // 2時間単位で外側に広がるため、拡大縮小時に画面外の描画を抑える。
            let stepMinutes = tileMinutes
            let buffer = visibleHeight * 0.25
        #else
            let stepMinutes: CGFloat = 30
            let buffer = visibleHeight * 0.5
        #endif
        let quantum = stepMinutes * minuteHeight
        let bufferedTop = max(visibleTop - buffer, 0)
        let bufferedBottom = min(visibleTop + visibleHeight + buffer, timelineHeight)
        let stepSeconds = TimeInterval(stepMinutes * 60)
        let first = floor(bufferedTop / quantum)
        let last = ceil(bufferedBottom / quantum)
        return Self(
            start: timelineStart.addingTimeInterval(first * stepSeconds),
            end: min(timelineStart.addingTimeInterval(last * stepSeconds), timelineEnd)
        )
    }

    func intersects(
        programStart: Date,
        programEnd: Date,
        timelineEnd: Date
    ) -> Bool {
        let effectiveEnd = programEnd > programStart ? programEnd : timelineEnd
        return programStart < end && effectiveEnd > start
    }

    func needsRefresh(
        timelineStart: Date,
        timelineEnd: Date,
        minuteHeight: CGFloat,
        verticalScrollOffset: CGFloat,
        viewportHeight: CGFloat,
        sectionHeaderHeight: CGFloat
    ) -> Bool {
        guard timelineEnd > timelineStart, minuteHeight > 0 else { return true }

        let visibleHeight = max(viewportHeight - sectionHeaderHeight, 0)
        guard visibleHeight > 0 else { return false }

        let timelineHeight =
            CGFloat(timelineEnd.timeIntervalSince(timelineStart) / 60) * minuteHeight
        let visibleTop = min(max(verticalScrollOffset, 0), timelineHeight)
        let visibleBottom = min(visibleTop + visibleHeight, timelineHeight)
        let rangeTop = min(
            max(CGFloat(start.timeIntervalSince(timelineStart) / 60) * minuteHeight, 0),
            timelineHeight
        )
        let rangeBottom = min(
            max(CGFloat(end.timeIntervalSince(timelineStart) / 60) * minuteHeight, 0),
            timelineHeight
        )
        let updateMargin = visibleHeight * 0.15
        let needsEarlierPrograms =
            rangeTop > 0 && visibleTop - rangeTop < updateMargin
        let needsLaterPrograms =
            rangeBottom < timelineHeight && rangeBottom - visibleBottom < updateMargin

        return needsEarlierPrograms || needsLaterPrograms
    }
}
