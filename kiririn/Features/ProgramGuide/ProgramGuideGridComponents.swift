import SwiftUI

struct ProgramChannelColumnView: View, Equatable {
    #if os(macOS)
        @Environment(\.isTabActive) private var isTabActive
    #endif
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @ScaledMetric(relativeTo: .subheadline) private var titleSize = SourceHanSansFont.baseSize(
        style: .subheadline)
    @ScaledMetric(relativeTo: .caption2) private var descriptionSize = SourceHanSansFont.baseSize(
        style: .caption2)
    @ScaledMetric(relativeTo: .subheadline) private var minimumHeightForTimeRange: CGFloat = 68
    @ScaledMetric(relativeTo: .caption2) private var minimumHeightForDescription: CGFloat = 88
    @Environment(\.accessibilityEnabled) private var accessibilityEnabled

    let channel: GuideChannel
    let timelineStart: Date
    let timelineEnd: Date
    let minuteHeight: CGFloat
    let width: CGFloat
    let totalHeight: CGFloat
    let visibleRange: ProgramGuideVisibleRange
    let onProgramTapped: (Program, Date) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.timelineStart == rhs.timelineStart
            && lhs.timelineEnd == rhs.timelineEnd && lhs.minuteHeight == rhs.minuteHeight
            && lhs.width == rhs.width && lhs.totalHeight == rhs.totalHeight
            && lhs.visibleRange == rhs.visibleRange
            && lhs.channel == rhs.channel
    }

    private func yOffset(for date: Date) -> CGFloat {
        CGFloat(date.timeIntervalSince(timelineStart) / 60.0) * minuteHeight
    }

    var visibleProgramIndices: [Int] {
        channel.programs.indices.filter { index in
            let program = channel.programs[index]
            return visibleRange.intersects(
                programStart: program.startAt,
                programEnd: program.endAt,
                timelineEnd: timelineEnd
            )
        }
    }

    var body: some View {
        #if os(macOS)
            let renderedProgramIndices = isTabActive ? visibleProgramIndices : []
        #else
            let renderedProgramIndices = visibleProgramIndices
        #endif

        let column = columnContent(programIndices: renderedProgramIndices)
        Group {
            if accessibilityEnabled {
                column.accessibilityRepresentation {
                    accessibilityPrograms(indices: renderedProgramIndices)
                }
            } else {
                column
            }
        }
        .clipped()
        .contentShape(.rect)
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(Color.kiririnSeparator.opacity(0.6))
                .frame(width: 1)
                .allowsHitTesting(false)
        }
        .onTapGesture(coordinateSpace: .local) { location in
            if let selection = selection(atY: location.y, in: renderedProgramIndices) {
                onProgramTapped(selection.program, selection.time)
            }
        }
    }

    func selection(atY y: CGFloat, in indices: [Int]) -> (program: Program, time: Date)? {
        // 終了時刻未定の枠に後続の番組が重なった場合は、前面に描いた番組を開く。
        for index in indices.reversed() {
            let program = channel.programs[index]
            let span = program.guideSpan(from: timelineStart, to: timelineEnd)
            if y >= yOffset(for: span.lowerBound) && y < yOffset(for: span.upperBound) {
                // 長時間番組から左右に移動するときも、押した時刻の番組を選ぶ。
                return (program, timelineStart.addingTimeInterval(y / minuteHeight * 60))
            }
        }
        return nil
    }

    private func accessibilityPrograms(indices: [Int]) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(indices.map { channel.programs[$0] }) { program in
                let span = program.guideSpan(from: timelineStart, to: timelineEnd)
                let top = yOffset(for: span.lowerBound)
                Button {
                    onProgramTapped(program, span.lowerBound)
                } label: {
                    Color.clear.frame(width: width, height: yOffset(for: span.upperBound) - top)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(program.guideLabel(channelName: channel.service.name))
                .accessibilityHint("番組詳細を開きます")
                .offset(y: top)
            }
        }
        .frame(width: width, height: totalHeight, alignment: .topLeading)
    }

    private func cells(for programIndices: [Int], top: CGFloat) -> [ProgramGuideCell] {
        programIndices.compactMap { index -> ProgramGuideCell? in
            let program = channel.programs[index]
            let span = program.guideSpan(from: timelineStart, to: timelineEnd)
            let start = yOffset(for: span.lowerBound)
            let rect = CGRect(
                x: 4, y: start - top, width: width - 8,
                height: yOffset(for: span.upperBound) - start)
            guard rect.height > 0 else { return nil }
            let label = channel.labels[index]
            let colors = ProgramGuideCellColors(
                base: program.genres.first?.genreColor ?? .gray, colorScheme: colorScheme)
            return ProgramGuideCell(
                rect: rect, label: label, background: colors.background, border: colors.border)
        }
    }

    #if os(iOS)
        private func columnContent(programIndices: [Int]) -> some View {
            let top = max(0, yOffset(for: visibleRange.start))
            let bottom = min(totalHeight, yOffset(for: visibleRange.end))
            let height = max(0, bottom - top)
            let cells = cells(for: programIndices, top: top)
            let input = ProgramGuideColumnImage.Input(
                cells: cells, size: CGSize(width: width, height: height),
                top: top,
                minuteHeight: minuteHeight, scale: displayScale, colorScheme: colorScheme,
                titleSize: titleSize, descriptionSize: descriptionSize,
                minimumHeightForTimeRange: minimumHeightForTimeRange,
                minimumHeightForDescription: minimumHeightForDescription
            )
            return ProgramGuideColumnImage(input: input)
                .id(timelineStart)
                .frame(width: width, height: totalHeight, alignment: .topLeading)
        }
    #else
        private func columnContent(programIndices: [Int]) -> some View {
            let programs = cells(for: programIndices, top: 0)
            let tiles = programs.isEmpty ? [] : visibleRange.columnTiles
            return ZStack(alignment: .topLeading) {
                ForEach(tiles, id: \.start) { tile in
                    let bounds = tile.columnBounds(
                        from: timelineStart, minuteHeight: minuteHeight, displayScale: displayScale)
                    ProgramGuideColumnTile(
                        cells: programs.filter {
                            $0.rect.minY < bounds.upperBound && $0.rect.maxY > bounds.lowerBound
                        },
                        width: width, top: bounds.lowerBound,
                        height: bounds.upperBound - bounds.lowerBound,
                        titleSize: titleSize, descriptionSize: descriptionSize,
                        minimumHeightForTimeRange: minimumHeightForTimeRange,
                        minimumHeightForDescription: minimumHeightForDescription
                    )
                    .equatable()
                }
            }
            .frame(width: width, height: totalHeight, alignment: .topLeading)
        }
    #endif
}

#if os(macOS)
    private struct ProgramGuideColumnTile: View, Equatable {
        let cells: [ProgramGuideCell]
        let width: CGFloat
        let top: CGFloat
        let height: CGFloat
        let titleSize: CGFloat
        let descriptionSize: CGFloat
        let minimumHeightForTimeRange: CGFloat
        let minimumHeightForDescription: CGFloat

        var body: some View {
            let titleFont = BroadcastFont(size: titleSize, weight: .semibold)
            let descriptionFont = BroadcastFont(size: descriptionSize, weight: .regular)
            return Canvas(rendersAsynchronously: true) { context, _ in
                for cell in cells {
                    // 番組全体の枠を平行移動し、境界をまたぐ番組の文字と枠線をつなげる。
                    let rect = cell.rect.offsetBy(dx: 0, dy: -top)
                    let label = cell.label
                    context.fill(Path(rect), with: .color(cell.background))
                    let outline = RoundedRectangle(cornerRadius: 6, style: .continuous).path(
                        in: rect)
                    context.stroke(outline, with: .color(cell.border), lineWidth: 1)
                    if rect.height < titleSize + 16 {
                        // 5分番組などの短い枠では、上下の余白を省いて番組名を1行に収める。
                        let font = rect.height < titleSize ? descriptionFont : titleFont
                        context.environment.lineLimit = 1
                        context.draw(font.text(label.title), in: rect.insetBy(dx: 8, dy: 0))
                        continue
                    }
                    var bounds = rect.insetBy(dx: 8, dy: 8)
                    draw(titleFont.text(label.title), lines: 2, in: &bounds, context: &context)
                    if rect.height >= minimumHeightForTimeRange, bounds.size.height > 0 {
                        draw(
                            Text(label.timeRange).font(.caption2.monospacedDigit()), lines: 1,
                            in: &bounds, context: &context)
                    }
                    if rect.height >= minimumHeightForDescription, bounds.size.height > 0,
                        let description = label.description
                    {
                        context.environment.lineLimit = 3
                        context.draw(descriptionFont.text(description), in: bounds)
                    }
                }
            }
            .frame(width: width, height: height)
            .offset(y: top)
        }

        private func draw(
            _ text: Text, lines: Int, in bounds: inout CGRect, context: inout GraphicsContext
        ) {
            context.environment.lineLimit = lines
            let label = context.resolve(text)
            context.draw(label, in: bounds)
            let height = label.measure(in: bounds.size).height + 4
            bounds.origin.y += height
            bounds.size.height -= height
        }
    }
#endif

nonisolated struct ProgramGuideCell: Equatable, Sendable {
    let rect: CGRect
    let label: ProgramGuideLabel
    let background: Color
    let border: Color
}

private struct ProgramGuideCellColors {
    let background: Color
    let border: Color

    init(base: Color, colorScheme: ColorScheme) {
        if colorScheme == .light {
            background = base.mix(with: .white, by: 0.85)
            border = base.mix(with: .white, by: 0.6)
        } else {
            background = base.mix(with: .white, by: 0.1).mix(with: .black, by: 0.5)
            border = base.mix(with: .white, by: 0.2).mix(with: .black, by: 0.3)
        }
    }
}
