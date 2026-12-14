import ARIBStandardKit
import SwiftUI

extension Program {
    func guideSpan(from start: Date, to end: Date) -> Range<Date> {
        let lower = max(startAt, start)
        let upper = endAt > startAt ? min(endAt, end) : end
        return lower..<max(lower, upper)
    }

    @MainActor func guideLabel(channelName: String) -> String {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let station = channelName.replacingARIBEnclosedGlyphsForDisplay()
        let start = startAt.formatted(.displayDateTime)
        let end = hasKnownEndTime ? endAt.formatted(.displayTime) + "まで" : "終了時刻未定"
        let name = title.isEmpty ? "番組名なし" : title.replacingARIBEnclosedGlyphsForDisplay()
        return "\(station)、\(start)から\(end)、\(name)"
    }
}

struct ProgramGuideCursor {
    let channelID: String
    let programID: String
    let time: Date

    init?(channel: GuideChannel, time: Date) {
        guard let program = channel.programs.last(where: { $0.startAt <= time }),
            !program.hasKnownEndTime || time < program.endAt
        else { return nil }
        self.init(channel: channel, program: program, time: time)
    }

    private init(channel: GuideChannel, program: Program, time: Date) {
        channelID = channel.id
        programID = program.id
        self.time = time
    }

    func indices(in channels: [GuideChannel]) -> (column: Int, row: Int)? {
        guard let column = channels.firstIndex(where: { $0.id == channelID }),
            let row = channels[column].programs.firstIndex(where: { $0.id == programID })
        else { return nil }
        return (column, row)
    }

    func moving(_ key: KeyEquivalent, in channels: [GuideChannel]) -> Self? {
        guard let (column, row) = indices(in: channels) else { return nil }
        switch key {
        case .upArrow, .downArrow:
            let channel = channels[column]
            let next = row + (key == .upArrow ? -1 : 1)
            guard channel.programs.indices.contains(next) else { return nil }
            let program = channel.programs[next]
            return Self(channel: channel, program: program, time: program.startAt)
        case .leftArrow, .rightArrow:
            let next = column + (key == .leftArrow ? -1 : 1)
            guard channels.indices.contains(next) else { return nil }
            return Self(channel: channels[next], time: time)
        default:
            return nil
        }
    }
}

struct ProgramGuideKeyboardNavigation: ViewModifier {
    let grid: ProgramGuideChannelGridView
    @FocusState private var focused: Bool
    @State private var cursor: ProgramGuideCursor?

    func body(content: Content) -> some View {
        content
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .overlay(alignment: .topLeading) {
                if focused, let cursor, let rect = frame(for: cursor) {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color.accentText, lineWidth: 3)
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .onChange(of: focused) { _, active in
                guard active else { return }
                cursor = visibleCursor()
                if let cursor, let rect = frame(for: cursor), !rect.intersects(grid.viewport()) {
                    reveal(cursor)
                }
            }
            .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .return, .space]) {
                press in
                guard press.modifiers.intersection([.command, .control, .option, .shift]).isEmpty,
                    let current = visibleCursor()
                else { return .ignored }
                if press.key == .return || press.key == .space {
                    guard current.channelID == cursor?.channelID,
                        current.programID == cursor?.programID
                    else {
                        cursor = current
                        reveal(current)
                        return .handled
                    }
                    guard let (column, row) = current.indices(in: grid.channels) else {
                        return .ignored
                    }
                    let channel = grid.channels[column]
                    grid.selectedProgram = ProgramSelection(
                        program: channel.programs[row], service: channel.service)
                } else {
                    guard let next = current.moving(press.key, in: grid.channels) else {
                        return .handled
                    }
                    cursor = next
                    reveal(next)
                }
                return .handled
            }
    }

    private func visibleCursor() -> ProgramGuideCursor? {
        let viewport = grid.viewport()
        if let cursor, let rect = frame(for: cursor), rect.intersects(viewport) { return cursor }
        let column = min(
            Int((viewport.minX / grid.channelColumnWidth).rounded()), grid.channels.count - 1)
        guard grid.channels.indices.contains(column) else { return nil }
        let top = grid.timelineStart.addingTimeInterval(viewport.minY / grid.minuteHeight * 60)
        let now = Date.now
        let time =
            now >= top && now.timeIntervalSince(top) * grid.minuteHeight / 60 < viewport.height
            ? now : top
        return ProgramGuideCursor(channel: grid.channels[column], time: time)
    }

    private func frame(for cursor: ProgramGuideCursor) -> CGRect? {
        guard let (column, row) = cursor.indices(in: grid.channels) else { return nil }
        let program = grid.channels[column].programs[row]
        let span = program.guideSpan(from: grid.timelineStart, to: grid.timelineEnd)
        guard !span.isEmpty else { return nil }
        return CGRect(
            x: CGFloat(column) * grid.channelColumnWidth + 4,
            y: span.lowerBound.timeIntervalSince(grid.timelineStart) / 60 * grid.minuteHeight,
            width: grid.channelColumnWidth - 8,
            height: span.upperBound.timeIntervalSince(span.lowerBound) / 60 * grid.minuteHeight)
    }

    private func reveal(_ cursor: ProgramGuideCursor) {
        guard let rect = frame(for: cursor) else { return }
        let viewport = grid.viewport()
        guard !viewport.contains(rect) else { return }
        let x = min(rect.minX, max(viewport.minX, rect.maxX - viewport.width))
        let y = min(rect.minY, max(viewport.minY, rect.maxY - viewport.height))
        grid.scrollTo(CGPoint(x: x, y: y))
    }
}
