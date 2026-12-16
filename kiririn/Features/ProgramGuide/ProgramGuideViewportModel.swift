import SwiftUI

@MainActor
@Observable
final class ProgramGuideViewportModel {
    private(set) var visibleRange: ProgramGuideVisibleRange
    @ObservationIgnored
    private(set) var verticalOffset: CGFloat = 0

    @ObservationIgnored
    private(set) var horizontalOffset: CGFloat = 0
    private var anchorColumn = 0

    init(visibleRange: ProgramGuideVisibleRange) {
        self.visibleRange = visibleRange
    }

    func updateHorizontalOffset(_ offset: CGFloat, columnWidth: CGFloat) {
        horizontalOffset = offset
        let anchor = Int((max(0, offset) / columnWidth).rounded())
        if anchor != anchorColumn {
            anchorColumn = anchor
        }
    }

    func renderedColumns(channelCount: Int, viewportWidth: CGFloat, columnWidth: CGFloat)
        -> Range<Int>
    {
        // 半列移動した時点で次の列を用意し、左右に少なくとも半列分の余裕を持たせる。
        let visibleCount = Int(ceil(viewportWidth / columnWidth))
        let anchor = min(anchorColumn, max(0, channelCount - visibleCount))
        return max(0, anchor - 1)..<min(channelCount, anchor + visibleCount + 1)
    }

    func updateVerticalOffset(
        _ offset: CGFloat,
        timelineStart: Date,
        timelineEnd: Date,
        minuteHeight: CGFloat,
        viewportHeight: CGFloat,
        sectionHeaderHeight: CGFloat
    ) {
        verticalOffset = offset
        guard
            visibleRange.needsRefresh(
                timelineStart: timelineStart,
                timelineEnd: timelineEnd,
                minuteHeight: minuteHeight,
                verticalScrollOffset: verticalOffset,
                viewportHeight: viewportHeight,
                sectionHeaderHeight: sectionHeaderHeight
            )
        else { return }
        updateVisibleRange(
            timelineStart: timelineStart,
            timelineEnd: timelineEnd,
            minuteHeight: minuteHeight,
            viewportHeight: viewportHeight,
            sectionHeaderHeight: sectionHeaderHeight
        )
    }

    func updateVisibleRange(
        timelineStart: Date,
        timelineEnd: Date,
        minuteHeight: CGFloat,
        viewportHeight: CGFloat,
        sectionHeaderHeight: CGFloat
    ) {
        guard viewportHeight > sectionHeaderHeight else { return }
        let updatedRange = ProgramGuideVisibleRange.make(
            timelineStart: timelineStart,
            timelineEnd: timelineEnd,
            minuteHeight: minuteHeight,
            verticalScrollOffset: verticalOffset,
            viewportHeight: viewportHeight,
            sectionHeaderHeight: sectionHeaderHeight
        )
        guard updatedRange != visibleRange else { return }
        visibleRange = updatedRange
    }
}
