import Foundation
import GRDB
import Synchronization
import Testing

@testable import kiririn

struct IsolatedAppStorage: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? {
        testCase == nil ? nil : self
    }

    func provideScope(
        for test: Test, testCase: Test.Case?,
        performing function: @concurrent @Sendable () async throws -> Void
    ) async throws {
        try #require(AppEnvironment.isTesting)
        try await AppEnvironment.$testStorage.withValue(.init()) {
            try await function()
        }
    }
}

@Suite(IsolatedAppStorage())
struct TestEnvironmentTests {
    @MainActor @Test func testCaseUsesItsOwnPreferencesAndFiles() throws {
        let storage = try #require(AppEnvironment.testStorage)
        #expect(AppEnvironment.defaults !== UserDefaults.standard)
        #expect(LocalRecordPath.directoryURL.path.hasPrefix(storage.directory.path))
        DataBroadcastSettings.setPostalCode("0123456")
        let other = AppEnvironment.TestStorage()
        AppEnvironment.$testStorage.withValue(other) {
            #expect(DataBroadcastSettings.postalCode() == nil)
            #expect(LocalRecordPath.directoryURL.path.hasPrefix(other.directory.path))
        }
        #expect(DataBroadcastSettings.postalCode() == "0123456")
    }

    @MainActor @Test func captureAndHistoryUseTheSameDirectory() async throws {
        let storage = try #require(AppEnvironment.testStorage)
        let service = CaptureService()
        let cache = CacheStore(databaseQueue: try DatabaseQueue())
        service.setCacheStore(cache)
        let file = storage.directory.appendingPathComponent("sample.ts")
        let bytes = Data([1, 2, 3])
        try bytes.write(to: file)
        try await service.saveRecording(tempURL: file, programName: "番組", serviceName: "局")
        let history = await cache.fetchCaptureHistory(searchText: "", limit: 1, offset: 0)
        let item = try #require(history.first)
        #expect(item.fileURL.path.hasPrefix(storage.directory.path))
        #expect(try Data(contentsOf: item.fileURL) == bytes)
    }

    @Test func credentialsStayInMemory() throws {
        let storage = try #require(AppEnvironment.testStorage)
        func makeStore() -> KeychainDataStore {
            KeychainDataStore(
                service: "kiririn.tests", label: "test", accessibility: .afterFirstUnlock)
        }
        let store = makeStore()
        let value = Data("test".utf8)
        try store.save(value, account: "account")
        #expect(storage.credentials.withLock { $0[store.service]?["account"] } == value)
        #expect(try makeStore().load(account: "account") == value)
        let otherValue = try AppEnvironment.$testStorage.withValue(.init()) {
            try makeStore().load(account: "account")
        }
        #expect(otherValue == nil)
        try store.delete(account: "account")
        #expect(storage.credentials.withLock { $0[store.service]?["account"] } == nil)
        #expect(try store.load(account: "account") == nil)
    }

    @Test func defaultSessionBlocksNetwork() async throws {
        let configuration = URLSessionConfiguration.kiririnDefault
        try #require(configuration.protocolClasses?.first == TestNetworkBlocker.self)
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let url = try #require(URL(string: "kiririn-test://network-blocker"))
        do {
            _ = try await session.data(from: url)
            Issue.record("Unexpected network request succeeded")
        } catch let error as URLError {
            #expect(error.code == .notConnectedToInternet)
        }
    }

    @MainActor @Test func testHostDoesNotStartVLCPlayback() throws {
        let url = try #require(URL(string: "https://example.invalid/stream"))
        let player = PlayerState()
        player.play(playable: Playable(streamURL: url, source: .directURL(url)))
        #expect(player.currentPlayable == nil)
        #expect(player.player == nil)
    }
}
