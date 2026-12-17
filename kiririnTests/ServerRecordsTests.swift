import Foundation
import GRDB
import Testing

@testable import kiririn

@MainActor
struct ServerRecordsTests {
    private func record(_ id: String, variant: String = "a") -> Recorded {
        Recorded(
            id: id, name: id, startAt: nil, duration: 1800, genres: [],
            variants: [.init(id: variant, name: "TS")], isRecording: false, hasThumbnail: true,
            serverId: "server")
    }

    private func manager(with provider: RecordsProvider) -> ServerManager {
        let store = ServerConfigStore(localDefaults: UserDefaults(suiteName: UUID().uuidString)!)
        store.configurations = [
            ServerConfiguration(
                id: "server", name: "録画", type: .epgstation, baseURL: "https://example.com",
                liveEnabled: false)
        ]
        let manager = ServerManager(configStore: store)
        manager.providers["server"] = provider
        return manager
    }

    @Test func scrollPositionFollowsPageOrderAndIgnoresRemovedRows() async {
        let provider = RecordsProvider()
        let manager = manager(with: provider)
        let model = RecordsViewModel()
        let first = record("3")
        var other = record("other")
        other.serverId = "another"
        provider.page = RecordsResult(records: [other, first, record("2")], nextPageToken: "2")
        await model.loadRecords(manager: manager, serverId: "server", reset: true)
        #expect(model.records.map(\.id) == ["3", "2"])
        let state = model.rowState(for: first)
        let revision = model.recordsRevision
        model.scrolledRecordId = "2"
        model.updateScrollPosition(visibleIDs: ["3"], serverId: "server")
        #expect(model.scrolledRecordId == "2")
        model.hasRestoredScroll = true
        provider.page = RecordsResult(records: [record("1")], nextPageToken: nil)
        await model.loadRecords(manager: manager, serverId: "server")
        #expect(model.recordsRevision != revision)
        #expect(model.rowState(for: first) === state)
        model.updateScrollPosition(visibleIDs: ["2", "1"], serverId: "server")
        #expect(model.scrolledRecordId == "2")
        model.updateScrollPosition(visibleIDs: [], serverId: "server")
        #expect(model.scrolledRecordId == "2")

        provider.page = RecordsResult(records: [record("1"), record("2")], nextPageToken: nil)
        await model.loadRecords(manager: manager, serverId: "server", reset: true)
        _ = model.rowState(for: first)
        model.updateScrollPosition(visibleIDs: ["3", "2"], serverId: "server")
        #expect(model.scrolledRecordId == "2")
        model.updateScrollPosition(visibleIDs: ["2", "1"], serverId: "server")
        #expect(model.scrolledRecordId == "1")
    }

    @Test func replacementWithSameIDReloadsPlaybackPosition() async throws {
        let provider = RecordsProvider()
        let manager = manager(with: provider)
        let model = RecordsViewModel()
        let cache = CacheStore(databaseQueue: try DatabaseQueue())
        let first = record("1")
        let second = record("1", variant: "b")
        #expect(first != second)
        let id = try #require(first.playableID)
        await cache.setPlaybackPosition(0.25, for: id).value
        provider.page = RecordsResult(records: [first], nextPageToken: nil)
        await model.loadRecords(manager: manager, serverId: "server", reset: true)
        await model.loadPlaybackPositionsIfNeeded(cacheStore: cache)
        let state = model.rowState(for: first)
        #expect(state.playbackPosition == 0.25)
        provider.page = RecordsResult(records: [second], nextPageToken: nil)
        await model.loadRecords(manager: manager, serverId: "server", reset: true)
        await model.loadPlaybackPositionsIfNeeded(cacheStore: cache)
        #expect(model.rowState(for: second).playbackPosition == nil)
        let nextID = try #require(second.playableID)
        await cache.setPlaybackPosition(0.75, for: nextID).value
        await model.loadPlaybackPositionsIfNeeded(cacheStore: cache)
        #expect(model.rowState(for: second).playbackPosition == 0.75)
        let newCache = CacheStore(databaseQueue: try DatabaseQueue())
        await model.loadPlaybackPositionsIfNeeded(cacheStore: newCache)
        #expect(model.rowState(for: second).playbackPosition == nil)
    }
}

@MainActor
private final class RecordsProvider: @MainActor RecordingServerProvider {
    var page = RecordsResult(records: [], nextPageToken: nil)

    func checkConnection() async throws -> String? { nil }
    func fetchHeaders() async throws -> [String: String] { [:] }
    func cancelInFlightRequests() {}
    func fetchRecords(pageToken: String?, limit: Int, keyword: String?) async throws
        -> RecordsResult
    {
        page
    }
    func fetchRecord(id: String) async throws -> Recorded { throw CocoaError(.featureUnsupported) }
    func fetchRecordThumbnail(id: String) async throws -> Data? { nil }
    func buildRecordedPlayable(record: Recorded, variant: RecordedVariant) throws -> Playable {
        throw CocoaError(.featureUnsupported)
    }
}
