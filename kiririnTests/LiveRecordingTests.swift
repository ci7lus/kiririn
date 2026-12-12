import Foundation
import GRDB
import Testing

@testable import kiririn

@MainActor
struct LiveRecordingTests {
    @Test func recordingFromHistoryUsesTheLiveProgramAndOmitsDelayedCaptions() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let previous = PlayableProgramOverride(
            startAt: now.addingTimeInterval(-1800), duration: 1800, name: "前の番組")
        let current = PlayableProgramOverride(startAt: now, duration: 1800, name: "放送中の番組")
        var playable = Playable(
            streamURL: try #require(URL(string: "https://example.com/live")),
            source: .liveService(serviceUniqueId: "service"))
        playable.overriddenProgram = previous
        func metadata(_ received: PlayableProgramOverride?) -> LiveRecordingMetadata {
            LiveRecordingMetadata(
                playable: playable, received: received, usesBufferedPlayback: true,
                caption: "前の番組の字幕", broadcastTime: now)
        }
        #expect(metadata(current).programName == "放送中の番組")
        #expect(metadata(current).caption == nil)
        #expect(metadata(previous).programName == nil)
        playable.program = current.toProgramOrNil()
        #expect(metadata(previous).programName == "放送中の番組")
    }

    @Test(arguments: [true, false])
    func recordingHistoryPreservesTransport(savedOriginalTLV: Bool) async throws {
        let service = CaptureService()
        service.setCacheStore(CacheStore(databaseQueue: try DatabaseQueue()))
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: source) }
        let data = Data([0x01, 0x02])
        try data.write(to: source)
        try await service.saveRecording(
            tempURL: source, savedOriginalTLV: savedOriginalTLV,
            programName: UUID().uuidString, serviceName: nil)
        let history = await service.loadHistory(searchText: "", limit: 1, offset: 0)
        let item = try #require(history.first)
        defer { try? FileManager.default.removeItem(at: item.fileURL) }
        #expect(item.type == .video)
        #expect(item.fileURL.pathExtension == (savedOriginalTLV ? "mmts" : "ts"))
        #expect(try Data(contentsOf: item.fileURL) == data)
    }

    @Test func terminationWaitsForAllPendingRecordingSaves() async {
        let saves = PendingRecordingSaves()
        let gate = AsyncStream<Void>.makeStream()
        var saved = false
        _ = saves.start {
            for await _ in gate.stream { break }
            saved = true
        }
        let second = saves.start {}
        await second.value
        #expect(!saves.isEmpty)
        #expect(!saved)
        gate.continuation.finish()
        await saves.waitForAll()
        #expect(saved)
        #expect(saves.isEmpty)
    }
}
