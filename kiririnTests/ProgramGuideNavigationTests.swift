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

    @Test func clippedProgramsAndUnknownEndTimesMatchTheGrid() {
        let programs = channel("放送局", starts: [-30, 30]).programs
        #expect(programs[0].guideSpan(from: date(0), to: date(60)) == date(0)..<date(30))
        #expect(programs[1].guideSpan(from: date(0), to: date(60)) == date(30)..<date(60))
        let label = programs[1].guideLabel(channelName: "放送局")
        #expect(label.contains("放送局"))
        #expect(label.contains("終了時刻未定"))
        #expect(label.contains("[字]番組"))
        var unknown = programs[0]
        unknown.duration = 604_065
        #expect(unknown.guideLabel(channelName: "放送局").contains("終了時刻未定"))
        unknown.duration = 0
        #expect(unknown.guideLabel(channelName: "放送局").contains("終了時刻未定"))
    }
}
