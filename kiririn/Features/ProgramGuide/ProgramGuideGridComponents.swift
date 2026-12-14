import SwiftUI

final class HorizontalOffsetTracker {
    var horizontalOffset: CGFloat = 0
}

struct ProgramChannelColumnView: View, Equatable {
    #if os(macOS)
        @Environment(\.displayScale) private var displayScale
    #endif

    @Environment(\.accessibilityEnabled) private var accessibilityEnabled

    let channelId: String
    let channelName: String
    let programs: [Program]
    let timelineStart: Date
    let timelineEnd: Date
    let minuteHeight: CGFloat
    let width: CGFloat
    let totalHeight: CGFloat
    let visibleRange: ProgramGuideVisibleRange
    let onProgramTapped: (Program) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.channelId == rhs.channelId && lhs.channelName == rhs.channelName
            && lhs.timelineStart == rhs.timelineStart
            && lhs.timelineEnd == rhs.timelineEnd && lhs.minuteHeight == rhs.minuteHeight
            && lhs.width == rhs.width && lhs.totalHeight == rhs.totalHeight
            && lhs.visibleRange == rhs.visibleRange
            && lhs.programs == rhs.programs
    }

    private func yOffset(for date: Date) -> CGFloat {
        CGFloat(date.timeIntervalSince(timelineStart) / 60.0) * minuteHeight
    }

    private var visibleProgramIndices: [Int] {
        programs.indices.filter { index in
            let program = programs[index]
            return visibleRange.intersects(
                programStart: program.startAt,
                programEnd: program.endAt,
                timelineEnd: timelineEnd
            )
        }
    }

    var body: some View {
        let renderedProgramIndices = visibleProgramIndices

        ZStack(alignment: .topLeading) {
            // 絶対Y座標で配置する番組セルの原点を列の左上に固定する。
            Color.clear
                .frame(width: width, height: totalHeight)
                .allowsHitTesting(false)

            let column = columnContent(programIndices: renderedProgramIndices)
            if accessibilityEnabled {
                column.accessibilityRepresentation {
                    accessibilityPrograms(indices: renderedProgramIndices)
                }
            } else {
                column
            }
        }
        .frame(width: width, height: totalHeight, alignment: .topLeading)
        .clipped()
        .contentShape(.rect)
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(Color.kiririnSeparator.opacity(0.6))
                .frame(width: 1)
                .allowsHitTesting(false)
        }
        .onTapGesture(coordinateSpace: .local) { location in
            let tappedY = location.y
            if let index = renderedProgramIndices.first(where: { index in
                let program = programs[index]
                let span = program.guideSpan(from: timelineStart, to: timelineEnd)
                return tappedY >= yOffset(for: span.lowerBound)
                    && tappedY < yOffset(for: span.upperBound)
            }) {
                onProgramTapped(programs[index])
            }
        }
    }

    private func accessibilityPrograms(indices: [Int]) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(indices.map { programs[$0] }) { program in
                let span = program.guideSpan(from: timelineStart, to: timelineEnd)
                let top = yOffset(for: span.lowerBound)
                Button {
                    onProgramTapped(program)
                } label: {
                    Color.clear.frame(width: width, height: yOffset(for: span.upperBound) - top)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(program.guideLabel(channelName: channelName))
                .accessibilityHint("番組詳細を開きます")
                .offset(y: top)
            }
        }
        .frame(width: width, height: totalHeight, alignment: .topLeading)
    }

    @ViewBuilder
    private func columnContent(programIndices: [Int]) -> some View {
        #if os(macOS)
            if let span = rasterizedSpan {
                programCells(programIndices: programIndices)
                    .offset(y: -span.minY)
                    .frame(width: span.width, height: span.height, alignment: .topLeading)
                    .clipped()
                    .drawingGroup()
                    .offset(y: span.minY)
            } else {
                programCells(programIndices: programIndices)
            }
        #else
            programCells(programIndices: programIndices)
        #endif
    }

    private func programCells(programIndices: [Int]) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(programIndices, id: \.self) { index in
                ProgramCellWrapper(
                    program: programs[index],
                    timelineStart: timelineStart,
                    timelineEnd: timelineEnd,
                    width: width,
                    minuteHeight: minuteHeight
                )
                .equatable()
            }
        }
        .frame(width: width, height: totalHeight, alignment: .topLeading)
    }

    #if os(macOS)
        private var rasterizedSpan: CGRect? {
            let top = min(max(yOffset(for: visibleRange.start), 0), totalHeight)
            let bottom = min(max(yOffset(for: visibleRange.end), 0), totalHeight)
            let height = bottom - top
            guard width > 0, height > 0, displayScale > 0,
                ceil(width * displayScale) <= 8192,
                ceil(height * displayScale) <= 8192
            else { return nil }
            return CGRect(x: 0, y: top, width: width, height: height)
        }
    #endif
}

struct ProgramCellWrapper: View, Equatable {
    let program: Program
    let timelineStart: Date
    let timelineEnd: Date
    let width: CGFloat
    let minuteHeight: CGFloat

    static func == (lhs: ProgramCellWrapper, rhs: ProgramCellWrapper) -> Bool {
        lhs.program == rhs.program && lhs.timelineStart == rhs.timelineStart
            && lhs.timelineEnd == rhs.timelineEnd && lhs.width == rhs.width
            && lhs.minuteHeight == rhs.minuteHeight
    }

    private func yOffset(for date: Date) -> CGFloat {
        CGFloat(date.timeIntervalSince(timelineStart) / 60.0) * minuteHeight
    }

    var body: some View {
        let span = program.guideSpan(from: timelineStart, to: timelineEnd)
        let duration = span.upperBound.timeIntervalSince(span.lowerBound) / 60.0

        let y = yOffset(for: span.lowerBound)
        let height = CGFloat(duration) * minuteHeight

        if height > 0 {
            ProgramCellView(program: program, availableHeight: height)
                .frame(width: width - 8, height: height, alignment: .topLeading)
                .offset(x: 4, y: y)
                .contentShape(.rect)
        }
    }
}

struct ProgramCellView: View, Equatable {
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .subheadline) private var minimumHeightForTimeRange: CGFloat = 68
    @ScaledMetric(relativeTo: .caption2) private var minimumHeightForDescription: CGFloat = 88
    let program: Program
    let availableHeight: CGFloat

    static func == (lhs: ProgramCellView, rhs: ProgramCellView) -> Bool {
        lhs.program == rhs.program && lhs.availableHeight == rhs.availableHeight
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let programTitle {
                Text(programTitle)
                    .broadcastFont(.subheadline, weight: .semibold)
                    .lineLimit(2)
            } else {
                Text("番組名なし")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .lineLimit(2)
            }

            if availableHeight >= minimumHeightForTimeRange {
                Text(timeRange)
                    .font(.caption2)
                    .monospacedDigit()
            }

            if availableHeight >= minimumHeightForDescription,
                let desc = compactDescription
            {
                Text(desc)
                    .broadcastFont(.caption2)
                    .lineLimit(3)
            }

            Spacer(minLength: 0)
        }
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(8)
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(programBorderColor, lineWidth: 1)
        )
        .background(programColor)
    }

    private var programTitle: String? {
        let trimmed = program.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var timeRange: String {
        let start = Self.timeFormatter.string(from: program.startAt)
        if program.duration <= 0 || program.endAt <= program.startAt {
            return "\(start) - (終了時刻未定)"
        }
        let end = Self.timeFormatter.string(from: program.endAt)
        return "\(start) - \(end)"
    }

    private var compactDescription: String? {
        guard let desc = program.desc?.trimmingCharacters(in: .whitespacesAndNewlines),
            !desc.isEmpty
        else { return nil }
        return desc.compactedLines
    }

    private var programColor: Color {
        let base = program.genres.first?.genreColor ?? .gray
        if colorScheme == .light {
            return base.mix(with: .white, by: 0.85)
        } else {
            return base.mix(with: .white, by: 0.1).mix(with: .black, by: 0.5)
        }
    }

    private var programBorderColor: Color {
        let base = program.genres.first?.genreColor ?? .gray
        if colorScheme == .light {
            return base.mix(with: .white, by: 0.6)
        } else {
            return base.mix(with: .white, by: 0.2).mix(with: .black, by: 0.3)
        }
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
}
