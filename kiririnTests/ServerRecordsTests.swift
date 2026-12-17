import Foundation
import GRDB
import ImageIO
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

    @Test func onlyInitialLoadAndReloadShowGlobalProgress() async {
        let provider = RecordsProvider()
        let manager = manager(with: provider)
        let model = RecordsViewModel()
        var requests: [String?] = []
        provider.onFetch = { token in
            requests.append(token)
            #expect(model.isLoading)
            #expect(model.isLoadingNextPage == (token != nil))
            #expect(manager.isDataLoading == (token == nil))
        }
        defer { provider.onFetch = nil }

        provider.page = RecordsResult(records: [record("1")], nextPageToken: "next")
        await model.loadRecords(manager: manager, serverId: "server", reset: true)
        #expect(!manager.isDataLoading)
        provider.page = RecordsResult(records: [record("2")], nextPageToken: "more")
        await model.loadRecords(manager: manager, serverId: "server")
        #expect(!model.isLoadingNextPage)
        #expect(model.records.map(\.id) == ["1", "2"])
        await model.loadRecords(manager: manager, serverId: "server", reset: true)
        #expect(requests == [nil, "next", nil])
        #expect(!manager.isDataLoading)
    }

    @Test func cancelledPageKeepsOtherLoadingAndScrollPosition() async {
        let provider = RecordsProvider()
        let manager = manager(with: provider)
        let model = RecordsViewModel()
        provider.page = RecordsResult(records: [record("1")], nextPageToken: "next")
        await model.loadRecords(manager: manager, serverId: "server", reset: true)
        model.scrolledRecordId = "1"
        manager.loadingTaskCount = 1
        provider.onFetch = { token in
            #expect(token == "next")
            #expect(manager.loadingTaskCount == 1)
            throw CancellationError()
        }
        await model.loadRecords(manager: manager, serverId: "server")
        provider.onFetch = nil
        #expect(!model.isLoading)
        #expect(!model.isLoadingNextPage)
        #expect(model.hasMore)
        #expect(manager.loadingTaskCount == 1)
        #expect(model.scrolledRecordId == "1")

        provider.page = RecordsResult(records: [record("2")], nextPageToken: nil)
        await model.loadRecords(manager: manager, serverId: "server")
        #expect(model.records.map(\.id) == ["1", "2"])
        #expect(model.scrolledRecordId == "1")
        #expect(manager.loadingTaskCount == 1)
    }

    @Test func cancelledSearchCannotAppendToPreviousResults() async {
        let provider = RecordsProvider()
        let manager = manager(with: provider)
        let model = RecordsViewModel()
        model.searchText = "A"
        provider.page = RecordsResult(records: [record("A-1")], nextPageToken: "20")
        await model.loadRecords(manager: manager, serverId: "server", reset: true)
        model.scrolledRecordId = "A-1"

        model.searchText = "B"
        provider.onFetch = { _ in throw URLError(.cancelled) }
        await model.loadRecords(manager: manager, serverId: "server", reset: true, force: true)
        #expect(!Task.isCancelled)
        #expect(!model.hasLoadedRecords(for: "B"))
        #expect(model.scrolledRecordId == "A-1")

        provider.onFetch = nil
        provider.page = RecordsResult(records: [record("B-21")], nextPageToken: nil)
        await model.loadRecords(manager: manager, serverId: "server")
        #expect(model.records.map(\.id) == ["A-1"])

        provider.page = RecordsResult(records: [record("B-1")], nextPageToken: "20")
        await model.loadRecords(manager: manager, serverId: "server", reset: true, force: true)
        #expect(model.hasLoadedRecords(for: "B"))
        provider.page = RecordsResult(records: [record("B-21")], nextPageToken: nil)
        await model.loadRecords(manager: manager, serverId: "server")
        #expect(model.records.map(\.id) == ["B-1", "B-21"])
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

    @Test func formattedDateFollowsTimeZoneAndLocale() async throws {
        let cache = RecordRowCache()
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let calendar = Calendar(identifier: .gregorian)
        for (localeID, offset) in [("ja_JP", 0), ("ja_JP", 9), ("en_US", 9), ("ja_JP", 0)] {
            let key = RecordDateFormatKey(
                date: date, locale: Locale(identifier: localeID), calendar: calendar,
                timeZone: try #require(TimeZone(secondsFromGMT: offset * 3600)))
            var style = Date.FormatStyle.dateTime.year().month().day().weekday(.abbreviated)
                .hour().minute()
            style.locale = key.locale
            style.calendar = calendar
            style.timeZone = key.timeZone
            let expected = style.format(date)
            #expect(await cache.formattedDate(for: key) == expected)
            #expect(await cache.formattedDate(for: key) == expected)
        }
    }

    @Test func thumbnailIsDownsampledAndReusedOnlyForIdenticalData() async throws {
        func png(width: Int) throws -> Data {
            let context = try #require(
                CGContext(
                    data: nil, width: width, height: 360, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let data = NSMutableData()
            let destination = try #require(
                CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
            try #require(CGImageDestinationFinalize(destination))
            return data as Data
        }
        let cache = RecordRowCache()
        let first = try png(width: 640)
        let second = try png(width: 360)
        let image = try #require(await cache.thumbnail(from: first))
        #expect(image.width == 320)
        #expect(image.height == 180)
        let cached = await cache.thumbnail(from: first)
        #expect(cached === image)
        let changed = try #require(await cache.thumbnail(from: second))
        #expect(changed.height == 320)
        #expect(await cache.thumbnail(from: Data()) == nil)
    }
}

@MainActor
private final class RecordsProvider: @MainActor RecordingServerProvider {
    var page = RecordsResult(records: [], nextPageToken: nil)
    var onFetch: ((String?) throws -> Void)?

    func checkConnection() async throws -> String? { nil }
    func fetchHeaders() async throws -> [String: String] { [:] }
    func cancelInFlightRequests() {}
    func fetchRecords(pageToken: String?, limit: Int, keyword: String?) async throws
        -> RecordsResult
    {
        try onFetch?(pageToken)
        return page
    }
    func fetchRecord(id: String) async throws -> Recorded { throw CocoaError(.featureUnsupported) }
    func fetchRecordThumbnail(id: String) async throws -> Data? { nil }
    func buildRecordedPlayable(record: Recorded, variant: RecordedVariant) throws -> Playable {
        throw CocoaError(.featureUnsupported)
    }
}
