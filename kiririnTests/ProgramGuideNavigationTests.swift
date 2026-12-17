import Foundation
import SwiftUI
import Testing

@testable import kiririn

@MainActor
struct ProgramGuideNavigationTests {
    private func date(_ minutes: Int) -> Date {
        Date(timeIntervalSince1970: Double(minutes * 60))
    }

    private func channel(_ id: String, starts: [Int]) -> GuideChannel {
        let service = TVService(
            id: id, serviceId: 1, networkId: 1, transportStreamId: nil, name: id,
            type: .digitalTelevision, remoteControlKeyId: nil, hasLogoData: false,
            channel: nil, serverId: "server")
        let programs = starts.enumerated().map { index, start in
            let end = starts.dropFirst(index + 1).first ?? start
            return Program(
                id: "\(id)-\(start)", serverId: "server", eventId: nil, serviceId: 1, networkId: 1,
                startAt: date(start), endAt: date(end), duration: Double(end - start) * 60,
                name: "🈑番組", desc: nil, extended: nil, genres: [], updatedAt: nil)
        }
        return GuideChannel(id: id, service: service, programs: programs)
    }

    @Test func horizontalMovesPreserveTheTimeAcrossDifferentProgramLengths() throws {
        let a = channel("A", starts: [0, 30, 60])
        let b = channel("B", starts: [0, 90])
        let cursor = try #require(ProgramGuideCursor(channel: a, time: date(30)))
        #expect(cursor.programID == "A-30")
        let next = try #require(cursor.moving(.rightArrow, in: [a, b]))
        #expect(next.programID == "B-0")
        #expect(next.moving(.leftArrow, in: [a, b])?.programID == "A-30")
        #expect(next.moving(.rightArrow, in: [a, b]) == nil)
    }

    @Test func verticalMovesFollowProgramIDsAfterReload() throws {
        let a = channel("A", starts: [30, 60])
        let cursor = try #require(ProgramGuideCursor(channel: a, time: date(30)))
        #expect(cursor.moving(.upArrow, in: [a]) == nil)
        let reloaded = channel("A", starts: [0, 30, 60])
        #expect(cursor.moving(.upArrow, in: [reloaded])?.programID == "A-0")
        let next = try #require(cursor.moving(.downArrow, in: [reloaded]))
        #expect(next.programID == "A-60")
        #expect(next.moving(.downArrow, in: [reloaded]) == nil)
        #expect(cursor.indices(in: [channel("A", starts: [60])]) == nil)
    }

    @Test func arrowKeysStartFromTheTappedProgramAndTime() throws {
        let a = channel("A", starts: [0, 30, 60, 90])
        let b = channel("B", starts: [-30, 120, 150])
        let column = ProgramChannelColumnView(
            channel: b, timelineStart: date(0), timelineEnd: date(180), minuteHeight: 2.5,
            width: 220, totalHeight: 450,
            visibleRange: ProgramGuideVisibleRange(start: date(0), end: date(180)),
            onProgramTapped: { _, _ in })
        let tap = try #require(column.selection(atY: 75 * 2.5, in: column.visibleProgramIndices))
        let cursor = ProgramGuideCursor(channel: b, program: tap.program, time: tap.time)
        #expect(cursor.programID == b.programs[0].id)
        #expect(cursor.time == date(75))
        #expect(cursor.moving(.leftArrow, in: [a, b])?.programID == "A-60")
        #expect(cursor.moving(.downArrow, in: [a, b])?.programID == "B-120")
    }

    @Test func gapsDoNotSelectAnEndedOrFutureProgram() throws {
        let a = channel("A", starts: [0, 90])
        let b = channel("B", starts: [10, 30, 60])
        let sparse = GuideChannel(
            id: b.id, service: b.service, programs: [b.programs[0], b.programs[2]])
        #expect(ProgramGuideCursor(channel: sparse, time: date(9)) == nil)
        #expect(ProgramGuideCursor(channel: sparse, time: date(30)) == nil)
        let cursor = try #require(ProgramGuideCursor(channel: a, time: date(45)))
        #expect(cursor.moving(.rightArrow, in: [a, sparse]) == nil)
        #expect(ProgramGuideCursor(channel: sparse, time: date(60))?.programID == "B-60")
    }

    @Test func tapSelectsTheProgramDrawnOverAnOpenEndedSlot() {
        let station = channel("A", starts: [0, 30, 60])
        var programs = station.programs
        programs[0].duration = 0
        programs[0].endAt = programs[0].startAt
        let column = ProgramChannelColumnView(
            channel: GuideChannel(id: station.id, service: station.service, programs: programs),
            timelineStart: date(0), timelineEnd: date(60), minuteHeight: 2.5,
            width: 220, totalHeight: 150,
            visibleRange: ProgramGuideVisibleRange(start: date(0), end: date(60)),
            onProgramTapped: { _, _ in }
        )
        #expect(column.selection(atY: 74, in: [0, 1])?.program.id == programs[0].id)
        #expect(column.selection(atY: 75, in: [0, 1])?.program.id == programs[1].id)
        #expect(column.selection(atY: 150, in: [0, 1]) == nil)
    }

    @Test func clippedProgramsAndUnknownEndTimesMatchTheGrid() {
        let programs = channel("放送局", starts: [-30, 30]).programs
        #expect(programs[0].guideSpan(from: date(0), to: date(60)) == date(0)..<date(30))
        #expect(programs[1].guideSpan(from: date(0), to: date(60)) == date(30)..<date(60))
        let label = programs[1].guideLabel(channelName: "放送局")
        #expect(label.contains("放送局"))
        #expect(label.contains("終了時刻未定"))
        #expect(label.contains("[字]番組"))
    }

    #if os(macOS)
        @Test func scrollingKeepsSharedTilesAtTheSameTimes() {
            let start = date(10)
            let end = date(430)
            let shared = [
                ProgramGuideVisibleRange(start: date(130), end: date(250)),
                ProgramGuideVisibleRange(start: date(250), end: date(370)),
            ]
            func tiles(offset: CGFloat) -> [ProgramGuideVisibleRange] {
                ProgramGuideVisibleRange.make(
                    timelineStart: start, timelineEnd: end, minuteHeight: 1,
                    verticalScrollOffset: offset, viewportHeight: 252, sectionHeaderHeight: 52
                ).columnTiles
            }
            #expect(
                tiles(offset: 110) == [ProgramGuideVisibleRange(start: start, end: date(130))]
                    + shared)
            #expect(
                tiles(offset: 240) == shared + [
                    ProgramGuideVisibleRange(start: date(370), end: end)
                ])
        }

        @Test func zoomedTilesSharePixelAlignedEdges() {
            let range = ProgramGuideVisibleRange(start: date(0), end: date(1440))
            let tiles = range.columnTiles
            for scale: CGFloat in [1, 2] {
                for height: CGFloat in [2.5, 3.137, 9] {
                    var end: CGFloat = 0
                    for tile in tiles {
                        let bounds = tile.columnBounds(
                            from: range.start, minuteHeight: height, displayScale: scale)
                        #expect(bounds.lowerBound == end)
                        end = bounds.upperBound
                        #expect(end * scale == (end * scale).rounded())
                    }
                    #expect(end == (1440 * height * scale).rounded() / scale)
                }
            }
        }

        @Test func aLongProgramHasOneSelectionAcrossTileBoundaries() {
            let station = channel("A", starts: [0, 118, 505, 600])
            let range = ProgramGuideVisibleRange(start: date(120), end: date(600))
            for height: CGFloat in [2.5, 3.137, 9] {
                let column = ProgramChannelColumnView(
                    channel: station, timelineStart: date(0), timelineEnd: date(720),
                    minuteHeight: height, width: 220, totalHeight: 720 * height,
                    visibleRange: range, onProgramTapped: { _, _ in })
                let indices = column.visibleProgramIndices
                #expect(indices == [1, 2])
                for minute: CGFloat in [120, 240, 360, 480] {
                    #expect(
                        column.selection(atY: minute * height, in: indices)?.program.id == "A-118")
                }
                #expect(column.selection(atY: 505 * height, in: indices)?.program.id == "A-505")
            }
        }
    #endif

    @Test func timeRangeShowsTheEndTimeOnlyWhenKnown() throws {
        var program = channel("放送局", starts: [0, 30]).programs[0]
        let calendar = Calendar(identifier: .gregorian)
        program.startAt = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 1, day: 15, hour: 9, minute: 5)))
        program.endAt = program.startAt.addingTimeInterval(program.duration)
        #expect(ProgramGuideLabel(program: program).timeRange == "09:05 - 09:35")

        for duration in [604_065.0, 0] {
            program.duration = duration
            #expect(program.guideLabel(channelName: "放送局").contains("終了時刻未定"))
            #expect(ProgramGuideLabel(program: program).timeRange == "09:05 - (終了時刻未定)")
        }
    }
}
