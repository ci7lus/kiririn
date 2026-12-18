import SwiftUI

struct ProgramGuideChannelGridView: View {
    let channels: [GuideChannel]
    let timelineStart: Date
    let timelineEnd: Date
    let minuteHeight: CGFloat
    let channelColumnWidth: CGFloat
    let timelineHeight: CGFloat
    let nowLineYOffset: CGFloat
    let nowLineOpacity: Double
    let nowLineWidth: CGFloat
    let viewportModel: ProgramGuideViewportModel
    let viewport: () -> CGRect
    let scrollTo: (CGPoint) -> Void
    @Binding var selectedProgram: ProgramSelection?
    @State private var cursor: ProgramGuideCursor?

    var body: some View {
        let markerOffsets = timeMarkerOffsets

        ZStack(alignment: .topLeading) {
            Color.kiririnSystemBackground
                .frame(width: gridWidth, height: timelineHeight)

            ForEach(markerOffsets, id: \.self) { y in
                Rectangle()
                    .fill(Color.kiririnSeparator.opacity(0.25))
                    .frame(width: gridWidth, height: 1)
                    .offset(y: y)
                    .allowsHitTesting(false)
            }

            ProgramGuideChannelStack(
                channels: channels,
                columnWidth: channelColumnWidth,
                viewportWidth: viewport().width,
                viewportModel: viewportModel
            ) { channel in
                ProgramChannelColumnView(
                    channel: channel,
                    timelineStart: timelineStart,
                    timelineEnd: timelineEnd,
                    minuteHeight: minuteHeight,
                    width: channelColumnWidth,
                    totalHeight: timelineHeight,
                    visibleRange: viewportModel.visibleRange,
                    onProgramTapped: { program, time in
                        cursor = ProgramGuideCursor(channel: channel, program: program, time: time)
                        selectedProgram = ProgramSelection(
                            program: program,
                            service: channel.service
                        )
                    }
                )
                .equatable()
            }

            if nowLineYOffset >= 0 && nowLineYOffset < timelineHeight {
                Rectangle()
                    .fill(Color.accentText)
                    .opacity(nowLineOpacity)
                    .frame(width: nowLineWidth, height: 3)
                    .offset(y: nowLineYOffset - 1.5)
                    .allowsHitTesting(false)
                    .zIndex(1800)
            }
        }
        .modifier(ProgramGuideKeyboardNavigation(grid: self, cursor: $cursor))
    }

    private var gridWidth: CGFloat {
        CGFloat(channels.count) * channelColumnWidth
    }

    private var timeMarkerOffsets: [CGFloat] {
        let count = Int((timelineEnd.timeIntervalSince(timelineStart) / 60) / 30)
        return (0...count).map { CGFloat($0 * 30) * minuteHeight }
    }
}

struct ProgramGuideChannelStack<Content: View>: View {
    let channels: [GuideChannel]
    let columnWidth: CGFloat
    let viewportWidth: CGFloat
    let viewportModel: ProgramGuideViewportModel
    @ViewBuilder var content: (GuideChannel) -> Content

    var body: some View {
        #if os(iOS)
            let range = viewportModel.renderedColumns(
                channelCount: channels.count, viewportWidth: viewportWidth, columnWidth: columnWidth
            )
            HStack(alignment: .top, spacing: 0) {
                ForEach(channels[range], content: content)
            }
            .offset(x: CGFloat(range.lowerBound) * columnWidth)
            .frame(width: CGFloat(channels.count) * columnWidth, alignment: .leading)
        #else
            LazyHStack(alignment: .top, spacing: 0) {
                ForEach(channels, content: content)
            }
        #endif
    }
}
