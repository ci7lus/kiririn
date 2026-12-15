import Foundation
import GRDB
import OrderedCollections
import Testing

@testable import kiririn

/// 各テストが他のテストや実アプリのUserDefaultsを汚さないよう、テストごとに
/// 使い捨てのsuiteを払い出す(d26e7b7で消失していたヘルパーの復元)。
private func makeIsolatedDefaults() -> (UserDefaults, String) {
    let suiteName = "kiririn.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return (defaults, suiteName)
}

@Suite(IsolatedAppStorage())
struct StoreBehaviorTests {

    @Test func dataBroadcastSettingsPersistsValidPostalCode() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        DataBroadcastSettings.setPostalCode("0123456", in: defaults)

        #expect(DataBroadcastSettings.postalCode(in: defaults) == "0123456")
    }

    @Test func dataBroadcastSettingsKeepInternetAccessIndependent() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(!DataBroadcastSettings.isEnabled(in: defaults))
        #expect(DataBroadcastSettings.receivingIndicatorEnabled(in: defaults))
        #expect(!DataBroadcastSettings.internetAccessEnabled(in: defaults))

        defaults.set(true, forKey: DataBroadcastSettings.enabledKey)
        defaults.set(false, forKey: DataBroadcastSettings.receivingIndicatorKey)
        #expect(DataBroadcastSettings.isEnabled(in: defaults))
        #expect(!DataBroadcastSettings.receivingIndicatorEnabled(in: defaults))
        #expect(!DataBroadcastSettings.internetAccessEnabled(in: defaults))
    }

    @Test func dataBroadcastSettingsRejectsInvalidPostalCodes() {
        #expect(DataBroadcastSettings.validatedPostalCode(nil) == nil)
        #expect(DataBroadcastSettings.validatedPostalCode("") == nil)
        #expect(DataBroadcastSettings.validatedPostalCode("123456") == nil)
        #expect(DataBroadcastSettings.validatedPostalCode("12345678") == nil)
        #expect(DataBroadcastSettings.validatedPostalCode("123-4567") == nil)
        #expect(DataBroadcastSettings.validatedPostalCode("１２３４５６７") == nil)
        #expect(DataBroadcastSettings.validatedPostalCode("1234567") == "1234567")
    }

    @Test func dataBroadcastWebStorageMirrorsSetAndRemove() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        DataBroadcastSettings.setWebStorageItem(
            key: "nvram_local_web=1.2.3", value: "QUJD", in: defaults)
        DataBroadcastSettings.setWebStorageItem(
            key: "broadcasters_7", value: #"{"a":1}"#, in: defaults)
        #expect(
            DataBroadcastSettings.webStorage(in: defaults) == [
                "nvram_local_web=1.2.3": "QUJD",
                "broadcasters_7": #"{"a":1}"#,
            ])

        DataBroadcastSettings.setWebStorageItem(
            key: "nvram_local_web=1.2.3", value: nil, in: defaults)
        #expect(
            DataBroadcastSettings.webStorage(in: defaults) == ["broadcasters_7": #"{"a":1}"#])
    }

    @Test func dataBroadcastWebStorageSyncsPostalCodeSetting() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let zipcodeKey = DataBroadcastSettings.postalCodeStorageKey

        // "1500002"のbase64
        DataBroadcastSettings.setWebStorageItem(
            key: zipcodeKey, value: "MTUwMDAwMg==", in: defaults)
        #expect(DataBroadcastSettings.postalCode(in: defaults) == "1500002")

        // 復号できない・7桁数字でない値は郵便番号なし扱い
        DataBroadcastSettings.setWebStorageItem(key: zipcodeKey, value: "!!!", in: defaults)
        #expect(DataBroadcastSettings.postalCode(in: defaults) == nil)

        DataBroadcastSettings.setWebStorageItem(
            key: zipcodeKey, value: "MTUwMDAwMg==", in: defaults)
        DataBroadcastSettings.setWebStorageItem(key: zipcodeKey, value: nil, in: defaults)
        #expect(DataBroadcastSettings.postalCode(in: defaults) == nil)
    }

    @Test @MainActor func dataBroadcastStorageSeedScriptEmbedsSnapshotAsJSON() {
        let script = DataBroadcastSession.storageSeedScript(snapshot: [
            #"key"with"quotes"#: "line1\nline2\\end"
        ])

        #expect(script.contains("localStorage.clear()"))
        #expect(script.contains(#""key\"with\"quotes""#))
        #expect(script.contains(#""line1\nline2\\end""#))
    }

    @Test func bmlTuneRequestRequiresCompleteValidIdentifiers() {
        let request = BMLTuneRequest(bridgeMessage: [
            "originalNetworkId": 0x7880,
            "transportStreamId": 0x7881,
            "serviceId": 0x0400,
        ])

        #expect(request?.originalNetworkId == 0x7880)
        #expect(request?.transportStreamId == 0x7881)
        #expect(request?.serviceId == 0x0400)
        #expect(BMLTuneRequest(bridgeMessage: ["originalNetworkId": 1]) == nil)
        #expect(
            BMLTuneRequest(bridgeMessage: [
                "originalNetworkId": 1,
                "transportStreamId": 2,
                "serviceId": 65_536,
            ]) == nil)
    }

    @Test func bmlAudioStreamRequestParsesNullableFields() throws {
        // JSON nullはWKScriptMessageのbodyではNSNullで届く
        let request = try #require(
            BMLAudioStreamRequest(bridgeMessage: [
                "componentId": 0x11, "channelId": NSNull(), "pid": 0x0112, "audioIndex": 1,
            ]))
        #expect(request.componentId == 0x11)
        #expect(request.channelId == nil)
        #expect(request.pid == 0x0112)
        #expect(request.audioIndex == 1)

        #expect(BMLAudioStreamRequest(bridgeMessage: ["channelId": 1]) == nil)
    }

    @Test func bmlTrackIndexPrefersPidOverOrdinalAndFallsBack() {
        // VLC 4のTS demuxはTrackIdが "audio/<PID>" 形式
        #expect(
            PlayerState.bmlTrackIndex(
                trackIds: ["audio/273", "audio/274"], pid: 274, ordinal: 0) == 1)
        // PIDそのものの形式にも一致する
        #expect(
            PlayerState.bmlTrackIndex(trackIds: ["273", "274"], pid: 274, ordinal: 0) == 1)
        // 末尾セグメントの完全一致のみ ("1274"に部分一致しない)
        #expect(
            PlayerState.bmlTrackIndex(
                trackIds: ["audio/1274", "audio/274"], pid: 274, ordinal: nil) == 1)
        // TrackIdがPIDと照合できない形式なら序数フォールバック
        #expect(
            PlayerState.bmlTrackIndex(
                trackIds: ["Track1", "Track2"], pid: 274, ordinal: 1) == 1)
        // 序数も範囲外なら不一致
        #expect(
            PlayerState.bmlTrackIndex(trackIds: ["Track1"], pid: 274, ordinal: 5) == nil)
        #expect(PlayerState.bmlTrackIndex(trackIds: [], pid: nil, ordinal: nil) == nil)
    }

    @Test func bmlTuneRequestMatchesAllThreeServiceIdentifiers() throws {
        let request = try #require(
            BMLTuneRequest(bridgeMessage: [
                "originalNetworkId": 1,
                "transportStreamId": 2,
                "serviceId": 3,
            ]))
        let exact = makeService(networkId: 1, transportStreamId: 2, serviceId: 3)
        let missingTransportStream = makeService(
            networkId: 1, transportStreamId: nil, serviceId: 3)
        let differentTransportStream = makeService(
            networkId: 1, transportStreamId: 4, serviceId: 3)

        #expect(request.matches(exact))
        #expect(!request.matches(missingTransportStream))
        #expect(!request.matches(differentTransportStream))
    }

    @Test func serverConfigStorePersistsConfigurationsAndEnabledStates() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ServerConfigStore(localDefaults: defaults)
        let config = ServerConfiguration(
            id: "server-1",
            name: "Main",
            type: .epgstation,
            baseURL: "https://example.com"
        )

        store.addConfiguration(config)
        store.setEnabled(false, for: config.id)

        let reloaded = ServerConfigStore(localDefaults: defaults)
        #expect(reloaded.configurations == [config])
        #expect(!reloaded.isEnabled(config.id))
    }

    @Test func serverConfigStoreCanMoveUpdateAndRemoveConfigurations() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ServerConfigStore(localDefaults: defaults)
        let first = ServerConfiguration(
            id: "a", name: "A", type: .mirakurun, baseURL: "https://a.example")
        let second = ServerConfiguration(
            id: "b", name: "B", type: .epgstation, baseURL: "https://b.example")
        let third = ServerConfiguration(id: "c", name: "C", type: .googledrive, baseURL: nil)

        store.addConfiguration(first)
        store.addConfiguration(second)
        store.addConfiguration(third)

        store.moveConfiguration(fromOffsets: IndexSet(integer: 0), toOffset: 3)
        #expect(store.configurations.map(\.id) == ["b", "c", "a"])

        let moved = store.moveConfiguration(id: "a", delta: -1)
        #expect(moved)
        #expect(store.configurations.map(\.id) == ["b", "a", "c"])

        var updatedSecond = second
        updatedSecond.name = "B Updated"
        store.updateConfiguration(updatedSecond)
        store.removeConfiguration(id: "c")

        let reloaded = ServerConfigStore(localDefaults: defaults)
        #expect(reloaded.configurations.map(\.id) == ["b", "a"])
        #expect(reloaded.configurations.first?.name == "B Updated")
        #expect(reloaded.isEnabled("c"))
    }

    @MainActor @Test func resetDiscardsPendingPositionButAllowsContinuedViewing() async throws {
        let store = CacheStore(databaseQueue: try DatabaseQueue())
        await store.setPlaybackPosition(0.2, for: "A").value
        let pending = store.setPlaybackPosition(0.4, for: "A")
        let other = store.setPlaybackPosition(0.5, for: "B")
        await store.setPlaybackPosition(nil, for: "A").value
        await other.value
        #expect(pending.isCancelled)
        #expect(await store.loadPlaybackPosition(playableID: "A") == nil)
        #expect(await store.loadPlaybackPosition(playableID: "B") == 0.5)
        await store.setPlaybackPosition(0.6, for: "A").value
        #expect(await store.loadPlaybackPosition(playableID: "A") == 0.6)
    }

    @MainActor @Test func cacheStorePersistsLastProgramFullFetchDates() async throws {
        let dbQueue = try DatabaseQueue()
        let store = CacheStore(databaseQueue: dbQueue)

        await store.saveLastProgramFullFetchDate(
            Date(timeIntervalSince1970: 1_234),
            serverId: "server-1"
        )
        await store.saveLastProgramFullFetchDate(
            Date(timeIntervalSince1970: 5_678),
            serverId: "server-2"
        )

        let reloaded = CacheStore(databaseQueue: dbQueue)
        let dates = await reloaded.loadLastProgramFullFetchDates()

        #expect(dates["server-1"] == Date(timeIntervalSince1970: 1_234))
        #expect(dates["server-2"] == Date(timeIntervalSince1970: 5_678))
    }

    @MainActor @Test func cacheStorePersistsFavoriteServiceDisplayOrder() async throws {
        let dbQueue = try DatabaseQueue()
        let store = CacheStore(databaseQueue: dbQueue)

        let first = TVService(
            id: "service-1",
            providerIdentifier: nil,
            serviceId: 101,
            networkId: 1,
            transportStreamId: nil,
            name: "NHK総合",
            type: .digitalTelevision,
            remoteControlKeyId: 1,
            hasLogoData: false,
            channel: .init(id: "gr011", type: "GR"),
            serverId: "server-1"
        )
        let second = TVService(
            id: "service-2",
            providerIdentifier: nil,
            serviceId: 102,
            networkId: 1,
            transportStreamId: nil,
            name: "Eテレ",
            type: .digitalTelevision,
            remoteControlKeyId: 2,
            hasLogoData: false,
            channel: .init(id: "gr021", type: "GR"),
            serverId: "server-1"
        )
        await store.saveFavoriteService(first)
        await store.saveFavoriteService(second)
        await store.saveFavoriteServices([
            FavoriteServiceRecord(
                networkId: 1,
                serviceId: 101,
                displayOrder: 1
            ),
            FavoriteServiceRecord(
                networkId: 1,
                serviceId: 102,
                displayOrder: 0
            ),
        ])

        let reloaded = CacheStore(databaseQueue: dbQueue)
        let favorites = await reloaded.loadFavoriteServices()
        let favoriteByKey = Dictionary(
            uniqueKeysWithValues: favorites.map { ($0.unifiedServiceKey, $0) }
        )

        #expect(favoriteByKey["1-101"]?.displayOrder == 1)
        #expect(favoriteByKey["1-102"]?.displayOrder == 0)
    }

    @MainActor
    @Test
    func programSearchMatchesBroadcastLabelsAndPreservesLiteralGlyphs() async throws {
        let store = CacheStore(databaseQueue: try DatabaseQueue())
        var service = makeService(networkId: 1, transportStreamId: nil, serviceId: 101)
        service.name = "放送局🆬"
        await store.cacheServices([service], serverId: service.serverId)

        let now = Date()
        let marked = Program(
            id: "marked", serverId: service.serverId, eventId: nil, serviceId: 101, networkId: 1,
            startAt: now, endAt: now.addingTimeInterval(60), duration: 60,
            name: "🈑🈚🈛放送🆞🆧", desc: "㊙️情報🈀", extended: ["詳細": "⚿🆠"],
            genres: [], updatedAt: nil)
        let plain = Program(
            id: "plain", serverId: service.serverId, eventId: nil, serviceId: 101, networkId: 1,
            startAt: now.addingTimeInterval(60), endAt: now.addingTimeInterval(120), duration: 60,
            name: "文字と4K", desc: "ＮeＴ 🈟Ｎｅｗｓ 8ｋ", extended: nil, genres: [], updatedAt: nil)
        await store.cachePrograms([marked, plain], serverId: service.serverId)

        let services = [service]
        for query in [
            "🈑", "🆞", " 無料放送4khdr ", "秘情報ほか", "鍵5.1", "放送4", "khdr", "DR", "ほか",
            "ＨＤＲ", "無料放送４ｋＨＤＲ", "鍵５．１", "Ｈ", "dR",
        ] {
            let results = await store.searchPrograms(query: query, services: services)
            #expect(results.map(\.name) == [marked.name], "query = \(query)")
        }
        for query in ["字", "4K", "４Ｋ", "放送局vod", "放送局ＶＯＤ", "OD", "局vo"] {
            let results = await store.searchPrograms(query: query, services: services)
            #expect(results.map(\.id) == [plain.id, marked.id], "query = \(query)")
        }
        for query in ["net", "ＮＥＴ", "新news", "新ＮＥＷＳ", "Ｎｅｔ", "8K", "８Ｋ", "８", "n", "Ｎ"] {
            let results = await store.searchPrograms(query: query, services: services)
            #expect(results.map(\.id) == [plain.id], "query = \(query)")
        }
        let limited = await store.searchPrograms(query: "字", services: services, limit: 1)
        #expect(limited.map(\.id) == [plain.id])
        for query in ["%", "_", "\\", " ", "％", "＿", "＼"] {
            let results = await store.searchPrograms(query: query, services: services)
            #expect(results.isEmpty)
        }
    }

    @MainActor
    @Test
    func programSearchFoldsPunctuationAndKanaAfterExpandingGlyphs() async throws {
        let store = CacheStore(databaseQueue: try DatabaseQueue())
        let service = makeService(networkId: 1, transportStreamId: nil, serviceId: 101)
        await store.cacheServices([service], serverId: service.serverId)
        let now = Date()
        let program = Program(
            id: "marked", serverId: service.serverId, eventId: nil, serviceId: 101, networkId: 1,
            startAt: now, endAt: now.addingTimeInterval(60), duration: 60,
            name: "🈑（🈞）🈑ﾆｭｰｽ", desc: "🈚🈛！🈑：放送", extended: ["詳細": "🈟ﾄﾞﾗﾏ"],
            genres: [], updatedAt: nil)
        await store.cachePrograms([program], serverId: service.serverId)

        for query in ["字（再）", "字(再)", "無料！", "無料!", "字：放送", "字ﾆｭｰｽ", "字ニュース", "新ドラマ", "新ﾄﾞﾗﾏ"] {
            let results = await store.searchPrograms(query: query, services: [service])
            #expect(results.map(\.id) == [program.id], "query = \(query)")
        }
    }

    @MainActor
    @Test
    func programSearchFoldsKanaWithoutBroadcastLabels() async throws {
        let store = CacheStore(databaseQueue: try DatabaseQueue())
        var service = makeService(networkId: 1, transportStreamId: nil, serviceId: 101)
        service.name = "スホ\u{309A}ーツ局"
        let now = Date()
        let titles = ["ﾄﾞﾗﾏ", "ドﾗマ", "ト\u{3099}ラマ", "ドラマ", "トラマ"]
        let programs = titles.enumerated().map { index, title in
            let start = now.addingTimeInterval(Double(index) * 60)
            return Program(
                id: "\(index)", serverId: service.serverId, eventId: nil,
                serviceId: service.serviceId, networkId: service.networkId,
                startAt: start, endAt: start.addingTimeInterval(60), duration: 60,
                name: title, desc: "ﾆｭｰｽ", extended: ["出演": "は\u{309A}ん"], genres: [],
                updatedAt: nil)
        }
        await store.cachePrograms(programs, serverId: service.serverId)

        for query in ["ドラマ", "ﾄﾞﾗﾏ", "ド", "ﾄﾞ", "ト\u{3099}"] {
            let results = await store.searchPrograms(query: query, services: [service])
            #expect(results.map(\.id) == ["3", "2", "1", "0"], "query = \(query)")
        }
        for query in ["ニュース", "ニュー", "ポ", "スポーツ", "ぱん"] {
            let results = await store.searchPrograms(query: query, services: [service])
            #expect(results.count == programs.count, "query = \(query)")
        }
    }

    @MainActor
    @Test
    func programSearchMigratesKanaVariantsInAllProgramFields() async throws {
        let queue = try DatabaseQueue()
        try CacheStore.migrator.migrate(
            queue, upTo: "program-display-snapshot-current-index-20260801")
        let service = makeService(networkId: 1, transportStreamId: nil, serviceId: 101)
        let now = Date()
        let programs = (0..<4).map { index in
            let start = now.addingTimeInterval(Double(index) * 60)
            return Program(
                id: "\(index)", serverId: service.serverId, eventId: nil,
                serviceId: service.serviceId, networkId: service.networkId,
                startAt: start, endAt: start.addingTimeInterval(60), duration: 60,
                name: index == 1 ? "ﾆｭｰｽ" : "番組🈑", desc: index == 2 ? "ト\u{3099}ラマ" : nil,
                extended: index == 3 ? ["詳細": "スホ\u{309A}ーツ"] : nil, genres: [], updatedAt: nil)
        }
        try await queue.write { db in
            for program in programs { try program.insert(db) }
        }

        try CacheStore.migrator.migrate(queue)
        let store = CacheStore(databaseQueue: queue)
        let flags = try await queue.read { db in
            try Int.fetchAll(db, sql: "SELECT needsKanaNormalization FROM program ORDER BY id")
        }
        #expect(flags == [0, 1, 1, 1])
        for (query, id) in [("ニュース", "1"), ("ド", "2"), ("スポーツ", "3")] {
            let results = await store.searchPrograms(query: query, services: [service])
            #expect(results.map(\.id) == [id], "query = \(query)")
        }
    }

    @MainActor
    @Test
    func programSearchRefreshesKanaFlagOnUpdateAndReplacement() async throws {
        let queue = try DatabaseQueue()
        let store = CacheStore(databaseQueue: queue)
        let service = makeService(networkId: 1, transportStreamId: nil, serviceId: 101)
        let now = Date()
        let program = Program(
            id: "one", serverId: service.serverId, eventId: nil, serviceId: 101, networkId: 1,
            startAt: now, endAt: now.addingTimeInterval(60), duration: 60,
            name: "番組", desc: nil, extended: nil, genres: [], updatedAt: nil)
        func flag() async throws -> Int? {
            try await queue.read { db in
                try Int.fetchOne(db, sql: "SELECT needsKanaNormalization FROM program")
            }
        }
        await store.cachePrograms([program], serverId: service.serverId)
        #expect(try await flag() == 0)
        try await queue.write { db in
            try db.execute(sql: "UPDATE program SET desc = 'ﾄﾞﾗﾏ'")
        }
        #expect(try await flag() == 1)
        let results = await store.searchPrograms(query: "ドラマ", services: [service])
        #expect(results.map(\.id) == [program.id])
        try await queue.write { db in
            try db.execute(sql: "UPDATE program SET desc = NULL")
        }
        #expect(try await flag() == 0)
        try await queue.write { db in
            var replacement = program
            replacement.extended = ["詳細": "ﾆｭｰｽ"]
            try replacement.insert(db, onConflict: .replace)
        }
        #expect(try await flag() == 1)
        try await queue.write { db in
            try program.insert(db, onConflict: .replace)
        }
        #expect(try await flag() == 0)
    }

    @MainActor
    @Test
    func programSearchMatchesAcrossLettersAndBroadcastGlyphs() async throws {
        let store = CacheStore(databaseQueue: try DatabaseQueue())
        let service = makeService(networkId: 1, transportStreamId: nil, serviceId: 101)
        let now = Date()
        let titles = ["🆞🆧", "４kＨ🆥Ｒ", "🆞ＨＤＲ", "4Ｋ🆧", "第4回 HD"]
        let programs = titles.enumerated().map { index, title in
            let start = now.addingTimeInterval(Double(index) * 60)
            return Program(
                id: "\(index)", serverId: service.serverId, eventId: nil,
                serviceId: service.serviceId, networkId: service.networkId,
                startAt: start, endAt: start.addingTimeInterval(60), duration: 60,
                name: title, desc: nil, extended: nil, genres: [], updatedAt: nil)
        }
        await store.cachePrograms(programs, serverId: service.serverId)

        for query in ["4k", "４Ｋ", "ＨＤＲ", "dr", "4Ｋhdr", "ｋＨＤ"] {
            let results = await store.searchPrograms(query: query, services: [service])
            #expect(results.map(\.id) == ["3", "2", "1", "0"], "query = \(query)")
        }
        let literal = await store.searchPrograms(query: "🆞", services: [service])
        #expect(literal.map(\.id) == ["2", "0"])
    }

    @MainActor
    @Test
    func programSearchCombinesChannelAndProgramMatchesBeforeApplyingLimit() async throws {
        let store = CacheStore(databaseQueue: try DatabaseQueue())
        var east = makeService(networkId: 1, transportStreamId: nil, serviceId: 101)
        east.name = "東都４ｋ🆧"
        var west = makeService(networkId: 2, transportStreamId: nil, serviceId: 101)
        west.name = "西都4"
        let now = Date()
        func program(_ id: String, _ service: TVService, _ offset: TimeInterval, _ title: String)
            -> Program
        {
            let start = now.addingTimeInterval(offset)
            return Program(
                id: id, serverId: service.serverId, eventId: nil,
                serviceId: service.serviceId, networkId: service.networkId,
                startAt: start, endAt: start.addingTimeInterval(60), duration: 60,
                name: title, desc: nil, extended: nil, genres: [], updatedAt: nil)
        }
        await store.cachePrograms(
            [
                program("channel", east, 0, "朝のニュース"),
                program("title", west, 60, "映画🆞🆧"),
                program("both", east, 120, "ドラマ4KHDR"),
                program("neither", west, 120, "スポーツ"),
            ], serverId: east.serverId)

        for query in ["4khdr", "４ＫＨＤＲ"] {
            let results = await store.searchPrograms(query: query, services: [east, west])
            #expect(results.map(\.id) == ["both", "title", "channel"])
            let limited = await store.searchPrograms(
                query: query, services: [east, west], limit: 2)
            #expect(limited.map(\.id) == ["both", "title"])
        }
        let literal = await store.searchPrograms(query: "🆞", services: [east, west])
        #expect(literal.map(\.id) == ["title"])
    }

    @MainActor
    @Test
    func programSearchLimitsResultsAfterFilteringVisibleServices() async throws {
        let store = CacheStore(databaseQueue: try DatabaseQueue())
        let visible = makeService(networkId: 1, transportStreamId: nil, serviceId: 101)
        var hidden = visible
        hidden.id = "other-server-101"
        hidden.serverId = "server-2"
        let other = makeService(networkId: 1, transportStreamId: nil, serviceId: 102)
        await store.cacheServices([visible, other], serverId: visible.serverId)
        await store.cacheServices([hidden], serverId: hidden.serverId)

        let now = Date()
        func program(_ service: TVService, offset: TimeInterval) -> Program {
            let start = now.addingTimeInterval(offset)
            return Program(
                id: service.id, serverId: service.serverId, eventId: nil,
                serviceId: service.serviceId, networkId: service.networkId,
                startAt: start, endAt: start.addingTimeInterval(60), duration: 60,
                name: "番組🈑", desc: nil, extended: nil, genres: [], updatedAt: nil)
        }
        await store.cachePrograms(
            [program(visible, offset: 0), program(other, offset: 60)], serverId: visible.serverId)
        await store.cachePrograms([program(hidden, offset: 120)], serverId: hidden.serverId)

        let limited = await store.searchPrograms(query: "字", services: [visible], limit: 1)
        #expect(limited.map(\.id) == [visible.id])
        let both = await store.searchPrograms(query: "字", services: [visible, other])
        #expect(both.map(\.id) == [other.id, visible.id])
        let empty = await store.searchPrograms(query: "字", services: [])
        #expect(empty.isEmpty)
    }

    @MainActor
    @Test
    func programSearchUsesGuideOrderWhenUpdateTimesTie() async throws {
        let store = CacheStore(databaseQueue: try DatabaseQueue())
        let service = makeService(networkId: 1, transportStreamId: nil, serviceId: 101)
        await store.cacheServices([service], serverId: service.serverId)
        let now = Date()
        let first = Program(
            id: "B", serverId: service.serverId, eventId: nil, serviceId: 101, networkId: 1,
            startAt: now, endAt: now.addingTimeInterval(60), duration: 60,
            name: "番組🈑", desc: nil, extended: nil, genres: [], updatedAt: nil)
        var second = first
        second.id = "A"
        second.name = "番組４Ｋ"
        await store.cachePrograms([first, second], serverId: service.serverId)

        let guide = await store.loadCachedPrograms(for: [service], until: first.endAt)
        #expect(guide.map(\.id) == ["A"])
        let snapshot = await store.fetchProgramDisplaySnapshot(
            for: [service], at: now.addingTimeInterval(1))
        #expect(snapshot.currentPrograms.values.map(\.id) == ["A"])
        for query in ["番組", "4k", "４Ｋ"] {
            let results = await store.searchPrograms(query: query, services: [service])
            #expect(results.map(\.id) == guide.map(\.id))
        }
        let hidden = await store.searchPrograms(query: "字", services: [service])
        #expect(hidden.isEmpty)
    }

    @MainActor
    @Test
    func programSearchIgnoresSupersededPrograms() async throws {
        let queue = try DatabaseQueue()
        let store = CacheStore(databaseQueue: queue)
        let service = makeService(networkId: 1, transportStreamId: nil, serviceId: 101)
        await store.cacheServices([service], serverId: service.serverId)
        let now = Date()
        let previous = Program(
            id: "old", serverId: service.serverId, eventId: nil, serviceId: 101, networkId: 1,
            startAt: now, endAt: now.addingTimeInterval(60), duration: 60,
            name: "旧番組🈑", desc: nil, extended: nil, genres: [], updatedAt: now)
        try await queue.write { db in
            try previous.insert(db)
            var latest = previous
            latest.id = "new"
            latest.updatedAt = now.addingTimeInterval(1)
            latest.name = "新番組🆞"
            try latest.insert(db)
        }

        let old = await store.searchPrograms(query: "字", services: [service])
        #expect(old.isEmpty)
        let current = await store.searchPrograms(query: "番組", services: [service])
        #expect(current.map(\.id) == ["new"])
    }

    @MainActor
    @Test
    func programSearchAndDisplaysShareServerPriorityAndFallbacks() async throws {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let config = ServerConfigStore(localDefaults: defaults)
        config.configurations = ["disabled", "primary", "backup"].map { id in
            ServerConfiguration(id: id, name: id, type: .mirakurun, baseURL: "https://\(id).test")
        }
        config.enabledStates = ["disabled": false, "primary": true, "backup": true]
        let queue = try DatabaseQueue()
        let store = CacheStore(databaseQueue: queue)
        for server in config.configurations {
            var service = makeService(networkId: 1, transportStreamId: nil, serviceId: 101)
            service.id = "\(server.id)-101"
            service.serverId = server.id
            service.name = "放送局\(server.id)"
            await store.cacheServices([service], serverId: server.id)
        }
        let manager = ServerManager(configStore: config)
        await manager.setCacheStore(store)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let key = ProgramServiceKey(serviceId: 101, networkId: 1)
        func program(_ server: String, _ offset: TimeInterval, _ title: String) -> Program {
            let start = now.addingTimeInterval(offset)
            return Program(
                id: "\(server)-\(offset)", serverId: server, eventId: nil, serviceId: 101,
                networkId: 1,
                startAt: start, endAt: start.addingTimeInterval(60), duration: 60,
                name: title, desc: nil, extended: nil, genres: [],
                updatedAt: server == "primary" ? now.addingTimeInterval(-1) : now)
        }
        let primary = program("primary", -30, "番組A")
        let conflict = program("backup", -30, "番組B🈑")
        let fallback = program("backup", 30, "番組C🈑")
        let disabled = program("disabled", 90, "番組D🈑")
        try await queue.write { db in
            for row in [primary, conflict, fallback, disabled] { try row.insert(db) }
        }

        func checkSelection(current: Program, next: Program?) async {
            let guide = await manager.fetchCachedPrograms(
                from: now, until: now.addingTimeInterval(180))
            let results = await manager.searchCachedPrograms(query: "番組")
            let snapshot = await manager.fetchProgramDisplaySnapshot(
                for: manager.serviceListServices, at: now)
            let ids = [next?.id, current.id].compactMap { $0 }
            #expect(guide.map(\.id).sorted() == ids.sorted())
            #expect(results.map(\.id) == ids)
            #expect(snapshot.currentPrograms[key]?.id == current.id)
            #expect(snapshot.nextPrograms[key]?.id == next?.id)
        }

        await checkSelection(current: primary, next: fallback)
        let hidden = await manager.searchCachedPrograms(query: "番組B")
        #expect(hidden.isEmpty)
        let limited = await manager.searchCachedPrograms(query: "字", limit: 1)
        #expect(limited.map(\.id) == [fallback.id])
        let displayed = ProgramSearchResult.results(for: limited, services: manager.services)
        #expect(displayed.map(\.program.serverId) == ["backup"])
        #expect(displayed.map(\.service.serverId) == ["primary"])
        let byName = await manager.searchCachedPrograms(query: "放送局primary")
        #expect(byName.map(\.id) == [fallback.id, primary.id])
        let byHiddenName = await manager.searchCachedPrograms(query: "放送局backup")
        #expect(byHiddenName.isEmpty)

        config.configurations.swapAt(1, 2)
        manager.setupProviders()
        await checkSelection(current: conflict, next: fallback)
        config.enabledStates["backup"] = false
        manager.serverAvailabilityDidChange()
        await checkSelection(current: primary, next: nil)
        config.enabledStates["primary"] = false
        manager.serverAvailabilityDidChange()
        #expect(await manager.searchCachedPrograms(query: "番組").isEmpty)
        #expect(await manager.fetchCachedPrograms(until: now.addingTimeInterval(180)).isEmpty)
        let snapshot = await manager.fetchProgramDisplaySnapshot(
            for: displayed.map(\.service), at: now)
        #expect(snapshot == .empty)
    }

    @MainActor
    @Test
    func cacheStoreBuildsProgramDisplaySnapshotForRequestedServices() async throws {
        let dbQueue = try DatabaseQueue()
        let store = CacheStore(databaseQueue: dbQueue)
        let currentDate = Date(timeIntervalSince1970: 1_000)
        let service = makeService(networkId: 1, transportStreamId: nil, serviceId: 101)
        let zeroDurationService = makeService(
            networkId: 1, transportStreamId: nil, serviceId: 102)
        let otherService = makeService(networkId: 1, transportStreamId: nil, serviceId: 103)

        let current = Program(
            id: "current",
            serverId: "server-1",
            eventId: 1,
            serviceId: 101,
            networkId: 1,
            startAt: Date(timeIntervalSince1970: 900),
            endAt: Date(timeIntervalSince1970: 1_100),
            duration: 200,
            name: "現在番組",
            desc: nil,
            extended: nil,
            genres: [],
            updatedAt: nil
        )
        let earlierCurrent = Program(
            id: "earlier-current",
            serverId: "server-1",
            eventId: 5,
            serviceId: 101,
            networkId: 1,
            startAt: Date(timeIntervalSince1970: 800),
            endAt: Date(timeIntervalSince1970: 1_050),
            duration: 250,
            name: "先に始まった現在番組",
            desc: nil,
            extended: nil,
            genres: [],
            updatedAt: Date(timeIntervalSince1970: 1_001)
        )
        let next = Program(
            id: "next",
            serverId: "server-1",
            eventId: 2,
            serviceId: 101,
            networkId: 1,
            startAt: Date(timeIntervalSince1970: 1_100),
            endAt: Date(timeIntervalSince1970: 1_200),
            duration: 100,
            name: "次番組",
            desc: nil,
            extended: nil,
            genres: [],
            updatedAt: nil
        )
        let later = Program(
            id: "later",
            serverId: "server-1",
            eventId: 3,
            serviceId: 101,
            networkId: 1,
            startAt: Date(timeIntervalSince1970: 1_200),
            endAt: Date(timeIntervalSince1970: 1_300),
            duration: 100,
            name: "さらに次の番組",
            desc: nil,
            extended: nil,
            genres: [],
            updatedAt: nil
        )
        let unrelated = Program(
            id: "unrelated",
            serverId: "server-1",
            eventId: 4,
            serviceId: 202,
            networkId: 2,
            startAt: Date(timeIntervalSince1970: 900),
            endAt: Date(timeIntervalSince1970: 1_100),
            duration: 200,
            name: "対象外",
            desc: nil,
            extended: nil,
            genres: [],
            updatedAt: nil
        )
        let zeroDuration = Program(
            id: "zero-duration",
            serverId: "server-1",
            eventId: 6,
            serviceId: 102,
            networkId: 1,
            startAt: Date(timeIntervalSince1970: 950),
            endAt: Date(timeIntervalSince1970: 950),
            duration: 0,
            name: "終了時刻不明",
            desc: nil,
            extended: nil,
            genres: [],
            updatedAt: nil
        )

        await store.cachePrograms(
            [current, earlierCurrent, next, later, unrelated, zeroDuration], serverId: "server-1")

        let snapshot = await store.fetchProgramDisplaySnapshot(
            for: [service, zeroDurationService, otherService], at: currentDate)
        let key = ProgramServiceKey(serviceId: 101, networkId: 1)
        let zeroDurationKey = ProgramServiceKey(serviceId: 102, networkId: 1)

        #expect(snapshot.currentPrograms[key]?.id == "earlier-current")
        #expect(snapshot.currentPrograms[zeroDurationKey]?.id == "zero-duration")
        #expect(snapshot.nextPrograms[key]?.id == "next")
        #expect(snapshot.currentPrograms.count == 2)
        #expect(snapshot.nextPrograms.count == 1)
    }

    @MainActor @Test func cacheStoreCleansUpProgramsOlderThanOneDay() async throws {
        let dbQueue = try DatabaseQueue()
        let store = CacheStore(databaseQueue: dbQueue)
        let referenceDate = Date(timeIntervalSince1970: 100_000)
        let cutoffDate = referenceDate.addingTimeInterval(-24 * 60 * 60)

        func makeProgram(
            id: String,
            startAt: Date,
            endAt: Date,
            duration: TimeInterval
        ) -> Program {
            Program(
                id: id,
                serverId: "server-1",
                eventId: nil,
                serviceId: 101,
                networkId: 1,
                startAt: startAt,
                endAt: endAt,
                duration: duration,
                name: id,
                desc: nil,
                extended: nil,
                genres: [],
                updatedAt: nil
            )
        }

        await store.cachePrograms(
            [
                makeProgram(
                    id: "expired-normal",
                    startAt: cutoffDate.addingTimeInterval(-60),
                    endAt: cutoffDate,
                    duration: 60
                ),
                makeProgram(
                    id: "recent-normal",
                    startAt: cutoffDate,
                    endAt: cutoffDate.addingTimeInterval(60),
                    duration: 60
                ),
                makeProgram(
                    id: "expired-zero-duration",
                    startAt: cutoffDate,
                    endAt: cutoffDate,
                    duration: 0
                ),
                makeProgram(
                    id: "recent-zero-duration",
                    startAt: cutoffDate.addingTimeInterval(1),
                    endAt: cutoffDate.addingTimeInterval(1),
                    duration: 0
                ),
            ],
            serverId: "server-1"
        )

        await store.cleanupOldPrograms(referenceDate: referenceDate)

        let remainingPrograms = await store.loadCachedPrograms(
            for: [makeService(networkId: 1, transportStreamId: nil, serviceId: 101)],
            until: referenceDate.addingTimeInterval(1)
        )
        #expect(Set(remainingPrograms.map(\.id)) == ["recent-normal", "recent-zero-duration"])
    }

}

private func makeService(networkId: Int, transportStreamId: Int?, serviceId: Int) -> TVService {
    TVService(
        id: "\(networkId)-\(transportStreamId ?? -1)-\(serviceId)",
        providerIdentifier: nil,
        serviceId: serviceId,
        networkId: networkId,
        transportStreamId: transportStreamId,
        name: "Test",
        type: .digitalTelevision,
        remoteControlKeyId: nil,
        hasLogoData: false,
        channel: nil,
        serverId: "server-1"
    )
}
