import ARIBStandardKit
import CoreGraphics
import Foundation
import GRDB
import ImageIO
import Logging
import Observation
import os.signpost

private let cacheStorePerformanceLog = OSLog(
    subsystem: "jp.pronama.kiririn",
    category: "PointsOfInterest"
)

struct CacheDatabaseFailureFeedback: Identifiable, Equatable {
    let id = UUID()
    let message: String
}

private enum CacheStoreError: Error {
    case persistentDatabaseInitializationFailed
}

extension String {
    fileprivate nonisolated var foldedForProgramSearch: String {
        // SQLiteのLIKEで「ド」と半角カナから変換された「ト＋濁点」を同じ文字として比較する。
        folding(options: .widthInsensitive, locale: Locale(identifier: "ja_JP"))
            .precomposedStringWithCanonicalMapping
    }

    fileprivate nonisolated var programSearchPattern: String {
        let escaped =
            replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
        return "%\(escaped)%"
    }

    /// SQLiteのLIKEでは半角英字だけ大文字と小文字が区別されない。
    fileprivate nonisolated var programSearchWidthVariants: [String] {
        guard let character = first(where: { $0.isASCII && ($0.isLetter || $0.isNumber) }),
            let wide = String(character).applyingTransform(.fullwidthToHalfwidth, reverse: true)
        else { return [] }
        if character.isNumber { return [String(character), wide] }
        return [String(character), wide.uppercased(), wide.lowercased()]
    }

    fileprivate nonisolated var programSearchGlyphPattern: String {
        count == 1 ? "*\(self)*" : "*[\(self)]*"
    }
}

@Observable
class CacheStore {
    private let logger = Logging.Logger(label: "CacheStore")
    private let dbQueue: DatabaseQueue
    private let databaseURL: URL?

    /// Monotonically increasing counter. Incremented on every playback-position save or delete.
    private(set) var playbackPositionSaveToken: Int = 0
    @ObservationIgnored private var positionWrites: [String: Task<Void, Never>] = [:]
    private(set) var lastSavedPlaybackPosition: (playableID: String, position: Float?)?
    private(set) var databaseFailureFeedback: CacheDatabaseFailureFeedback?
    private(set) var programCatalogRevision = 0

    @ObservationIgnored
    private var didReportDatabaseFailure = false

    init() {
        let persistentDatabaseURL = Self.persistentDatabaseURL()
        var persistentDatabaseError: Error?

        do {
            let persistentQueue = try Self.makeDatabaseQueue(at: persistentDatabaseURL)
            try Self.migrator.migrate(persistentQueue)
            self.dbQueue = persistentQueue
            self.databaseURL = persistentDatabaseURL
            return
        } catch {
            persistentDatabaseError = error
            logger.error(
                "CacheStore database initialization failed, falling back to in-memory DB: \(error)")
        }

        let inMemoryQueue = try! DatabaseQueue()
        try? Self.migrator.migrate(inMemoryQueue)
        self.dbQueue = inMemoryQueue
        self.databaseURL = nil
        reportDatabaseFailureIfNeeded(
            operation: "initialize persistent cache database",
            error: persistentDatabaseError ?? CacheStoreError.persistentDatabaseInitializationFailed
        )
    }

    init(databaseQueue: DatabaseQueue) {
        self.dbQueue = databaseQueue
        self.databaseURL = nil
        try? Self.migrator.migrate(databaseQueue)
    }

    func close() throws {
        try dbQueue.close()
    }

    @discardableResult
    static func deletePersistentDatabaseFiles() throws -> Bool {
        let fileManager = FileManager.default
        var didDeleteFile = false

        for url in persistentDatabaseFileURLs() {
            guard fileManager.fileExists(atPath: url.path) else { continue }
            try fileManager.removeItem(at: url)
            didDeleteFile = true
        }

        return didDeleteFile
    }

    #if DEBUG
        func triggerDatabaseFailureFeedbackForDebug() async {
            do {
                _ = try await dbQueue.read { db in
                    _ = try Row.fetchOne(db, sql: "SELECT * FROM cache_store_failure_probe")
                }
            } catch {
                reportDatabaseFailureIfNeeded(operation: "debug cache failure probe", error: error)
            }
        }
    #endif

    private func reportDatabaseFailureIfNeeded(operation: String, error: Error) {
        guard !(error is CancellationError) else { return }
        logger.error("CacheStore database query failed during \(operation): \(error)")
        if let databaseURL {
            logger.error("CacheStore persistent database path: \(databaseURL.path)")
        }
        guard !didReportDatabaseFailure else { return }
        didReportDatabaseFailure = true
        databaseFailureFeedback = CacheDatabaseFailureFeedback(
            message: "キャッシュが破損している可能性があります")
    }

    func cacheServices(_ services: [TVService], serverId: String) async {
        do {
            try await self.dbQueue.write { db in
                try TVService
                    .filter(TVService.Columns.serverId == serverId)
                    .deleteAll(db)
                for service in services {
                    try service.insert(db, onConflict: .replace)
                }
            }
        } catch {
            self.logger.error("Failed to cache services: \(error)")
            reportDatabaseFailureIfNeeded(operation: "cache services", error: error)
        }
    }

    func loadCachedServices(serverId: String) async -> [TVService] {
        do {
            return try await dbQueue.read { db in
                try TVService
                    .filter(TVService.Columns.serverId == serverId)
                    .fetchAll(db)
            }
        } catch {
            reportDatabaseFailureIfNeeded(operation: "load cached services", error: error)
            return []
        }
    }

    func loadFavoriteServices() async -> [FavoriteServiceRecord] {
        do {
            return try await dbQueue.read { db in
                let rows = try Row.fetchAll(
                    db,
                    sql: "SELECT networkId, serviceId, displayOrder FROM favorite_service"
                )
                return rows.map { row in
                    FavoriteServiceRecord(
                        networkId: row["networkId"],
                        serviceId: row["serviceId"],
                        displayOrder: row["displayOrder"]
                    )
                }
            }
        } catch {
            reportDatabaseFailureIfNeeded(operation: "load favorite services", error: error)
            return []
        }
    }

    func saveFavoriteService(_ service: TVService, displayOrder: Int? = nil) async {
        do {
            try await dbQueue.write { db in
                try db.execute(
                    sql: """
                        INSERT INTO favorite_service (networkId, serviceId, displayOrder)
                        VALUES (?, ?, ?)
                        ON CONFLICT(networkId, serviceId)
                        DO UPDATE SET
                            displayOrder = COALESCE(excluded.displayOrder, favorite_service.displayOrder)
                        """,
                    arguments: [service.networkId, service.serviceId, displayOrder]
                )
            }
        } catch {
            logger.error("Failed to save favorite service: \(error)")
            reportDatabaseFailureIfNeeded(operation: "save favorite service", error: error)
        }
    }

    func saveFavoriteServices(_ favorites: [FavoriteServiceRecord]) async {
        guard !favorites.isEmpty else { return }

        do {
            try await dbQueue.write { db in
                for favorite in favorites {
                    try db.execute(
                        sql: """
                            UPDATE favorite_service
                            SET displayOrder = ?
                            WHERE networkId = ? AND serviceId = ?
                            """,
                        arguments: [
                            favorite.displayOrder,
                            favorite.networkId,
                            favorite.serviceId,
                        ]
                    )
                }
            }
        } catch {
            logger.error("Failed to save favorite service orders: \(error)")
            reportDatabaseFailureIfNeeded(operation: "save favorite service orders", error: error)
        }
    }

    func deleteFavoriteService(_ service: TVService) async {
        do {
            try await dbQueue.write { db in
                try db.execute(
                    sql: "DELETE FROM favorite_service WHERE networkId = ? AND serviceId = ?",
                    arguments: [service.networkId, service.serviceId]
                )
            }
        } catch {
            logger.error("Failed to delete favorite service: \(error)")
            reportDatabaseFailureIfNeeded(operation: "delete favorite service", error: error)
        }
    }

    func cachePrograms(_ programs: [Program], serverId: String) async {
        let now = Date()
        let twoDaysAgo = now.addingTimeInterval(-2 * 24 * 60 * 60)
        do {
            let didChange = try await self.dbQueue.write { db in
                let previousCatalog = try Self.programCatalogSnapshot(serverId: serverId, in: db)
                try db.execute(
                    sql:
                        "DELETE FROM program WHERE serverId = :serverId AND (endAt > :now OR startAt < :twoDaysAgo)",
                    arguments: ["serverId": serverId, "now": now, "twoDaysAgo": twoDaysAgo]
                )

                for var program in programs {
                    program.updatedAt = now
                    try program.insert(db, onConflict: .replace)
                }

                try Self.upsertLastProgramFullFetchDate(now, serverId: serverId, in: db)
                return try Self.programCatalogSnapshot(serverId: serverId, in: db)
                    != previousCatalog
            }
            if didChange {
                programCatalogRevision &+= 1
            }
        } catch {
            self.logger.error("Failed to cache programs for server \(serverId): \(error)")
            reportDatabaseFailureIfNeeded(operation: "cache programs", error: error)
        }
    }

    private nonisolated static func programCatalogSnapshot(serverId: String, in db: Database) throws
        -> [Program]
    {
        try Program.fetchAll(
            db,
            sql: """
                SELECT * FROM program
                WHERE serverId = ?
                ORDER BY id ASC
                """,
            arguments: [serverId]
        ).map { program in
            var program = program
            program.updatedAt = nil
            return program
        }
    }

    func loadLastProgramFullFetchDates() async -> [String: Date] {
        do {
            return try await dbQueue.read { db in
                let rows = try Row.fetchAll(
                    db,
                    sql:
                        "SELECT serverId, lastSuccessfulProgramFullFetchAt FROM program_fetch_status"
                )
                return Dictionary(
                    uniqueKeysWithValues: rows.map { row in
                        let serverId: String = row["serverId"]
                        let fetchedAt: Date = row["lastSuccessfulProgramFullFetchAt"]
                        return (serverId, fetchedAt)
                    })
            }
        } catch {
            reportDatabaseFailureIfNeeded(
                operation: "load last program full fetch dates", error: error)
            return [:]
        }
    }

    func saveLastProgramFullFetchDate(_ date: Date, serverId: String) async {
        do {
            try await dbQueue.write { db in
                try Self.upsertLastProgramFullFetchDate(date, serverId: serverId, in: db)
            }
        } catch {
            logger.error(
                "Failed to save last program full fetch date for server \(serverId): \(error)")
            reportDatabaseFailureIfNeeded(
                operation: "save last program full fetch date", error: error)
        }
    }

    func loadPlayerSchedulePrograms(
        for service: TVService, at now: Date, until date: Date
    ) async -> [Program] {
        do {
            return try await dbQueue.read { db in
                try Program.fetchAll(
                    db,
                    sql: """
                        SELECT * FROM (
                            SELECT *, ROW_NUMBER() OVER (
                                PARTITION BY serviceId, networkId, startAt
                                ORDER BY updatedAt DESC, id ASC
                            ) AS rn
                            FROM program
                            WHERE serviceId = :serviceId AND networkId = :networkId
                              AND startAt >= COALESCE((
                                  SELECT MIN(startAt) FROM (
                                      SELECT DISTINCT startAt FROM program
                                      WHERE serviceId = :serviceId AND networkId = :networkId
                                        AND startAt <= :now
                                      ORDER BY startAt DESC LIMIT 2
                                  )
                              ), :now)
                              AND startAt < :until
                        ) WHERE rn = 1
                        ORDER BY startAt
                        """,
                    arguments: [
                        "serviceId": service.serviceId, "networkId": service.networkId,
                        "now": now, "until": date,
                    ]
                )
            }
        } catch {
            reportDatabaseFailureIfNeeded(operation: "load player schedule", error: error)
            return []
        }
    }

    /// 同じチャンネルのサービスは優先順で受け取り、補完した番組にも表示中のチャンネル名を使う。
    private nonisolated struct ProgramQuery {
        let channels: String
        var arguments: StatementArguments

        init(services: [TVService]) {
            var arguments = StatementArguments()
            let groups = Dictionary(grouping: services, by: \.unifiedServiceKey)
            let rows = groups.values.map { variants in
                let service = variants[0]
                arguments += [service.serviceId, service.networkId, service.name]
                arguments += StatementArguments(variants.map(\.serverId))
                return "(?, ?, ?, json_array(\(databaseQuestionMarks(count: variants.count))))"
            }
            self.arguments = arguments
            channels = """
                channels(serviceId, networkId, name, serverIds) AS MATERIALIZED (
                    VALUES \(rows.joined(separator: ", "))
                )
                """
        }

        // 同じ放送枠で優先順位が最も高いサーバーを選び、その中で保存日時とIDを比較する。
        // 検索語や終了時刻で候補を絞る前の全番組から選ぶ。
        static let isPreferred = """
            p.rowid = (
                SELECT candidate.rowid
                FROM program candidate
                JOIN json_each(s.serverIds) source ON source.value = candidate.serverId
                WHERE candidate.serviceId = p.serviceId
                  AND candidate.networkId = p.networkId
                  AND candidate.startAt = p.startAt
                ORDER BY source.key, candidate.updatedAt DESC, candidate.id ASC
                LIMIT 1
            )
            """
    }

    func loadCachedPrograms(
        for services: [TVService], from: Date? = nil, until date: Date
    ) async -> [Program] {
        guard !services.isEmpty else { return [] }
        do {
            return try await dbQueue.read { db in
                var selection = ProgramQuery(services: services)
                selection.arguments += ["until": date]
                let timeRange: String
                if let from {
                    selection.arguments += ["from": from]
                    timeRange = "p.startAt < :until AND (p.startAt >= :from OR p.endAt > :from)"
                } else {
                    timeRange = "(p.startAt < :until OR p.duration = 0)"
                }
                let sql = """
                    WITH \(selection.channels)
                    SELECT p.*
                    FROM channels s
                    JOIN program p ON p.serviceId = s.serviceId AND p.networkId = s.networkId
                    WHERE \(timeRange) AND \(ProgramQuery.isPreferred)
                    """
                return try Program.fetchAll(db, sql: sql, arguments: selection.arguments)
            }
        } catch {
            reportDatabaseFailureIfNeeded(operation: "load cached programs", error: error)
            return []
        }
    }

    func searchPrograms(query: String, services: [TVService], limit: Int = 200) async -> [Program] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !services.isEmpty else { return [] }

        do {
            return try await dbQueue.read { db in
                var selection = ProgramQuery(services: services)
                selection.arguments += ["limit": limit]
                let matches = Self.programSearchConditions(
                    query: trimmed, in: db, arguments: &selection.arguments)
                // チャンネル名の一致判定は番組と結合する前にチャンネルごとに1回だけ実行する。
                let sql = """
                    WITH \(selection.channels),
                    searchChannels AS MATERIALIZED (
                        SELECT *, CASE WHEN \(matches.channel) THEN 1 ELSE 0 END AS nameMatches
                        FROM channels
                    )
                    SELECT p.*
                    FROM searchChannels s
                    JOIN program p ON p.serviceId = s.serviceId AND p.networkId = s.networkId
                    WHERE (s.nameMatches OR \(matches.program)) AND \(ProgramQuery.isPreferred)
                    ORDER BY p.startAt DESC, s.name ASC, p.id ASC
                    LIMIT :limit
                    """

                return try Program.fetchAll(db, sql: sql, arguments: selection.arguments)
            }
        } catch {
            reportDatabaseFailureIfNeeded(operation: "search programs", error: error)
            return []
        }
    }

    // 半角カナ・半角記号と、分離した濁点・半濁点。保存時と検索時で同じ範囲を使う。
    private nonisolated static let kanaVariantPattern = "*[\u{FF61}-\u{FF9F}\u{3099}\u{309A}]*"

    private nonisolated static func programSearchConditions(
        query: String, in db: Database, arguments: inout StatementArguments
    ) -> (channel: String, program: String) {
        let folded = query.foldedForProgramSearch
        let includeOriginal = !folded.utf8.elementsEqual(query.utf8)
        var glyphs = folded.aribSearchGlyphCandidates
        let widthVariants = folded.programSearchWidthVariants
        let expandGlyphs = !glyphs.isEmpty
        // 絞り込みに使う英数字は、通常の文字か、その文字を含む放送記号で現れる。
        if let character = widthVariants.first, expandGlyphs {
            let matching = character.aribSearchGlyphCandidates
            glyphs = glyphs.filter { matching.contains($0) }
        }
        // 「4K」に対する「🆞」など、記号だけで一致する場合は文字列全体の変換を省く。
        let lowercase = folded.lowercased()
        let direct = glyphs.filter {
            String($0).replacingARIBGlyphsForSearch().lowercased().contains(lowercase)
        }
        glyphs.removeAll { direct.contains($0) }
        let singleCharacter = folded.count == 1
        let variants = widthVariants.dropFirst(singleCharacter ? 1 : 0)
        // 英数字で候補を絞れない場合は、半角カナや分離した濁点・半濁点も変換する。
        let checkKana =
            widthVariants.isEmpty
            && folded.unicodeScalars.contains {
                (0x3040...0x30FF).contains($0.value)
            }
        let needsConversion =
            checkKana || (!singleCharacter && (!glyphs.isEmpty || !variants.isEmpty))

        arguments += ["pattern": folded.programSearchPattern]
        if includeOriginal {
            arguments += ["raw": query.programSearchPattern]
        }
        if !direct.isEmpty {
            arguments += ["direct": direct.programSearchGlyphPattern]
        }
        if !glyphs.isEmpty {
            arguments += ["glyphs": glyphs.programSearchGlyphPattern]
        }
        if checkKana {
            arguments += ["kana": kanaVariantPattern]
        }
        for (index, variant) in variants.enumerated() {
            arguments += ["variant\(index)": "%\(variant)%"]
        }
        if needsConversion {
            db.add(
                function: DatabaseFunction("program_text", argumentCount: 1, pure: true) {
                    guard let raw = String.fromDatabaseValue($0[0]) else { return nil }
                    let value = expandGlyphs ? raw.replacingARIBGlyphsForSearch() : raw
                    return value.foldedForProgramSearch
                })
        }
        func matches(_ column: String, isChannelName: Bool = false) -> String {
            var condition = "\(column) LIKE :pattern ESCAPE '\\'"
            if includeOriginal {
                condition += " OR \(column) LIKE :raw ESCAPE '\\'"
            }
            if !direct.isEmpty {
                condition += " OR \(column) GLOB :direct"
            }
            var candidates = variants.enumerated().map { index, _ in
                "\(column) LIKE :variant\(index)"
            }
            if !glyphs.isEmpty {
                candidates.append("\(column) GLOB :glyphs")
            }
            if checkKana {
                let kana = "\(column) GLOB :kana"
                candidates.append(isChannelName ? kana : "(p.needsKanaNormalization AND \(kana))")
            }
            if !candidates.isEmpty {
                let check = candidates.joined(separator: " OR ")
                // 英数字1文字は幅違いの候補に含まれる時点で一致する。
                condition +=
                    needsConversion
                    ? " OR ((\(check)) AND program_text(\(column)) LIKE :pattern ESCAPE '\\')"
                    : " OR (\(check))"
            }
            return condition
        }
        return (
            channel: matches("name", isChannelName: true),
            program: ["p.name", "p.desc", "p.extended"].map { matches($0) }.joined(
                separator: " OR ")
        )
    }

    func cacheLogos(_ serviceLogos: [TVServiceLogo]) async {
        do {
            try await self.dbQueue.write { db in
                for serviceLogo in serviceLogos {
                    _ = try Self.upsertServiceLogo(serviceLogo, in: db)
                }
            }
        } catch {
            self.logger.error("Failed to cache logos: \(error)")
            reportDatabaseFailureIfNeeded(operation: "cache logos", error: error)
        }
    }

    func cacheLogo(
        serviceId: Int,
        networkId: Int,
        data: Data,
        preferredID: String? = nil,
        updatedAt: Date = Date()
    ) async -> TVServiceLogo? {
        do {
            return try await dbQueue.write { db in
                let logo = TVServiceLogo(
                    id: preferredID ?? "\(networkId)-\(serviceId)",
                    serviceId: serviceId,
                    networkId: networkId,
                    data: data,
                    updatedAt: updatedAt
                )
                return try Self.upsertServiceLogo(logo, in: db)
            }
        } catch {
            logger.error(
                "Failed to cache logo for service \(networkId)-\(serviceId): \(error)")
            reportDatabaseFailureIfNeeded(operation: "cache logo", error: error)
            return nil
        }
    }

    func loadServiceLogos() async -> [TVServiceLogo] {
        do {
            return try await dbQueue.read { db in
                try TVServiceLogo.fetchAll(db)
            }
        } catch {
            reportDatabaseFailureIfNeeded(operation: "load service logos", error: error)
            return []
        }
    }

    func cleanupOldPrograms(referenceDate: Date = Date()) async {
        let cutoffDate = referenceDate.addingTimeInterval(-24 * 60 * 60)
        do {
            let didDelete = try await dbQueue.write { db in
                try db.execute(
                    sql: """
                        DELETE FROM program
                        WHERE (duration = 0 AND startAt <= :cutoffDate)
                           OR (duration != 0 AND endAt <= :cutoffDate)
                        """,
                    arguments: ["cutoffDate": cutoffDate]
                )
                return db.changesCount > 0
            }
            if didDelete {
                programCatalogRevision &+= 1
            }
        } catch {
            self.logger.error("Failed to cleanup old programs: \(error)")
            reportDatabaseFailureIfNeeded(operation: "cleanup old programs", error: error)
        }
    }

    func fetchCurrentProgram(for service: TVService) async -> Program? {
        let now = Date()
        do {
            return try await dbQueue.read { db in
                let sql = """
                    SELECT * FROM (
                        SELECT *, ROW_NUMBER() OVER (PARTITION BY serviceId, networkId, startAt ORDER BY updatedAt DESC) as rn
                        FROM program
                        WHERE serviceId = :serviceId AND networkId = :networkId
                          AND startAt < :now
                          AND (endAt > :now OR duration = 0)
                    ) WHERE rn = 1
                    ORDER BY startAt ASC
                    LIMIT 1
                    """
                return try Program.fetchOne(
                    db, sql: sql,
                    arguments: StatementArguments([
                        "serviceId": service.serviceId,
                        "networkId": service.networkId,
                        "now": now,
                    ]))
            }
        } catch {
            reportDatabaseFailureIfNeeded(operation: "fetch current program", error: error)
            return nil
        }
    }

    func fetchNextProgram(for service: TVService) async -> Program? {
        let now = Date()
        do {
            return try await dbQueue.read { db in
                let sql = """
                    SELECT * FROM (
                        SELECT *, ROW_NUMBER() OVER (PARTITION BY serviceId, networkId, startAt ORDER BY updatedAt DESC) as rn
                        FROM program
                        WHERE serviceId = :serviceId AND networkId = :networkId
                          AND startAt >= :now
                    ) WHERE rn = 1
                    ORDER BY startAt ASC
                    LIMIT 1
                    """
                return try Program.fetchOne(
                    db, sql: sql,
                    arguments: StatementArguments([
                        "serviceId": service.serviceId,
                        "networkId": service.networkId,
                        "now": now,
                    ]))
            }
        } catch {
            reportDatabaseFailureIfNeeded(operation: "fetch next program", error: error)
            return nil
        }
    }

    func fetchNextProgram(for service: TVService, currentProgram: Program?) async -> Program? {
        guard let currentProgram else {
            return await fetchNextProgram(for: service)
        }

        do {
            return try await dbQueue.read { db in
                var sql = """
                    SELECT * FROM (
                        SELECT *, ROW_NUMBER() OVER (PARTITION BY serviceId, networkId, startAt ORDER BY updatedAt DESC) as rn
                        FROM program
                        WHERE serviceId = :serviceId AND networkId = :networkId
                    """

                var args: [String: (any DatabaseValueConvertible)?] = [
                    "serviceId": service.serviceId,
                    "networkId": service.networkId,
                ]

                if currentProgram.endAt > currentProgram.startAt,
                    currentProgram.duration > 0,
                    currentProgram.duration != 604_065
                {
                    sql += " AND startAt >= :endAt"
                    args["endAt"] = currentProgram.endAt
                } else {
                    sql += " AND startAt > :startAt"
                    args["startAt"] = currentProgram.startAt
                }

                if let currentEventId = currentProgram.eventId {
                    sql += " AND eventId != :eventId"
                    args["eventId"] = currentEventId
                }

                sql += """
                    ) WHERE rn = 1
                    ORDER BY startAt ASC
                    LIMIT 1
                    """

                let statementArgs = StatementArguments(args)
                return try Program.fetchOne(db, sql: sql, arguments: statementArgs)
            }
        } catch {
            reportDatabaseFailureIfNeeded(
                operation: "fetch next program from current", error: error)
            return nil
        }
    }

    func fetchProgramDisplaySnapshot(
        for services: [TVService],
        at date: Date = Date()
    ) async -> ProgramDisplaySnapshot {
        guard !services.isEmpty else { return .empty }

        let signpostID = OSSignpostID(log: cacheStorePerformanceLog)
        os_signpost(
            .begin,
            log: cacheStorePerformanceLog,
            name: "Program Display Snapshot Query",
            signpostID: signpostID
        )
        defer {
            os_signpost(
                .end,
                log: cacheStorePerformanceLog,
                name: "Program Display Snapshot Query",
                signpostID: signpostID
            )
        }

        do {
            let programs = try await dbQueue.read { db in
                var selection = ProgramQuery(services: services)
                selection.arguments += ["now": date]
                let sql = """
                    WITH \(selection.channels),
                    selected(rowid) AS MATERIALIZED (
                        SELECT (
                            SELECT p.rowid
                            FROM program p
                            WHERE p.serviceId = s.serviceId AND p.networkId = s.networkId
                              AND p.startAt < :now AND (p.endAt > :now OR p.duration = 0)
                              AND \(ProgramQuery.isPreferred)
                            ORDER BY p.startAt
                            LIMIT 1
                        )
                        FROM channels s
                        UNION ALL
                        SELECT (
                            SELECT p.rowid
                            FROM program p
                            WHERE p.serviceId = s.serviceId AND p.networkId = s.networkId
                              AND p.startAt >= :now
                              AND \(ProgramQuery.isPreferred)
                            ORDER BY p.startAt
                            LIMIT 1
                        )
                        FROM channels s
                    )
                    SELECT p.*
                    FROM selected s
                    INNER JOIN program p ON p.rowid = s.rowid
                    """
                return try Program.fetchAll(db, sql: sql, arguments: selection.arguments)
            }

            var currentPrograms: [ProgramServiceKey: Program] = [:]
            var nextPrograms: [ProgramServiceKey: Program] = [:]
            for program in programs {
                let key = ProgramServiceKey(
                    serviceId: program.serviceId, networkId: program.networkId)
                if program.startAt < date {
                    currentPrograms[key] = program
                } else {
                    nextPrograms[key] = program
                }
            }
            return ProgramDisplaySnapshot(
                currentPrograms: currentPrograms,
                nextPrograms: nextPrograms
            )
        } catch {
            reportDatabaseFailureIfNeeded(operation: "fetch program display snapshot", error: error)
            return .empty
        }
    }

    func cacheCaptureHistoryItem(_ item: CaptureHistoryItem) async {
        do {
            try await self.dbQueue.write { db in
                try item.insert(db, onConflict: .replace)
            }
        } catch {
            self.logger.error("Failed to cache capture history item: \(error)")
            reportDatabaseFailureIfNeeded(operation: "cache capture history item", error: error)
        }
    }

    func updateCaptureHistoryItemVariantPaths(id: String, variantPaths: [String]) async {
        let json: String?
        if variantPaths.isEmpty {
            json = nil
        } else if let data = try? JSONEncoder().encode(variantPaths),
            let str = String(data: data, encoding: .utf8)
        {
            json = str
        } else {
            json = nil
        }
        do {
            try await dbQueue.write { db in
                try db.execute(
                    sql: "UPDATE capture_history SET variantPaths = ? WHERE id = ?",
                    arguments: [json, id]
                )
            }
        } catch {
            self.logger.error("Failed to update variant paths: \(error)")
            reportDatabaseFailureIfNeeded(
                operation: "update capture history variant paths", error: error)
        }
    }

    func fetchCaptureHistoryItem(id: String) async -> CaptureHistoryItem? {
        do {
            return try await dbQueue.read { db in
                try CaptureHistoryItem
                    .filter(CaptureHistoryItem.Columns.id == id)
                    .fetchOne(db)
            }
        } catch {
            self.logger.error("Failed to fetch capture history item: \(error)")
            reportDatabaseFailureIfNeeded(operation: "fetch capture history item", error: error)
            return nil
        }
    }

    func deleteCaptureHistoryItem(id: String) async {
        do {
            _ = try await self.dbQueue.write { db in
                try CaptureHistoryItem.filter(CaptureHistoryItem.Columns.id == id).deleteAll(db)
            }
        } catch {
            self.logger.error("Failed to delete capture history item: \(error)")
            reportDatabaseFailureIfNeeded(operation: "delete capture history item", error: error)
        }
    }

    func clearCaptureHistory() async {
        do {
            _ = try await self.dbQueue.write { db in
                try CaptureHistoryItem.deleteAll(db)
            }
        } catch {
            self.logger.error("Failed to clear capture history: \(error)")
            reportDatabaseFailureIfNeeded(operation: "clear capture history", error: error)
        }
    }

    func removeCaptureHistoryBatch(limit: Int) async throws -> [CaptureHistoryItem] {
        guard limit > 0 else { return [] }
        do {
            return try await dbQueue.write { db in
                let items = try CaptureHistoryItem.all()
                    .order(CaptureHistoryItem.Columns.date.desc)
                    .limit(limit)
                    .fetchAll(db)
                guard !items.isEmpty else { return [] }
                let ids = items.map(\.id)
                _ =
                    try CaptureHistoryItem
                    .filter(ids.contains(CaptureHistoryItem.Columns.id))
                    .deleteAll(db)
                return items
            }
        } catch {
            logger.error("Failed to remove capture history batch: \(error)")
            reportDatabaseFailureIfNeeded(operation: "remove capture history batch", error: error)
            throw error
        }
    }

    func fetchCaptureHistory(searchText: String, limit: Int, offset: Int) async
        -> [CaptureHistoryItem]
    {
        do {
            return try await dbQueue.read { db in
                var request = CaptureHistoryItem.all()
                if !searchText.isEmpty {
                    request = request.filter(
                        CaptureHistoryItem.Columns.programName.like("%\(searchText)%")
                            || CaptureHistoryItem.Columns.serviceName.like("%\(searchText)%")
                            || CaptureHistoryItem.Columns.caption.like("%\(searchText)%")
                    )
                }
                return
                    try request
                    .order(CaptureHistoryItem.Columns.date.desc)
                    .limit(limit, offset: offset)
                    .fetchAll(db)
            }
        } catch {
            reportDatabaseFailureIfNeeded(operation: "fetch capture history", error: error)
            return []
        }
    }

    /// 同じ録画への古い保存を取り消し、書き込み中なら完了を待ってから最新の位置を反映する。
    @discardableResult
    func setPlaybackPosition(_ position: Float?, for playableID: String) -> Task<Void, Never> {
        let previous = positionWrites[playableID]
        previous?.cancel()
        let value = position.map { min(max(0, $0), 1) }
        let write = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            defer {
                if !Task.isCancelled { positionWrites[playableID] = nil }
            }
            do {
                try await dbQueue.write { db in
                    if let value {
                        try db.execute(
                            sql: """
                                INSERT INTO playback_position (playableId, position, updatedAt)
                                VALUES (?, ?, ?)
                                ON CONFLICT(playableId)
                                DO UPDATE SET position = excluded.position, updatedAt = excluded.updatedAt
                                """,
                            arguments: [playableID, Double(value), Date()]
                        )
                    } else {
                        try db.execute(
                            sql: "DELETE FROM playback_position WHERE playableId = ?",
                            arguments: [playableID])
                    }
                }
                guard !Task.isCancelled else { return }
                if let value {
                    logger.info("Saved playback position: id=\(playableID), position=\(value)")
                } else {
                    logger.info("Deleted playback position: id=\(playableID)")
                }
                lastSavedPlaybackPosition = (playableID: playableID, position: value)
                playbackPositionSaveToken &+= 1
            } catch {
                guard !Task.isCancelled else { return }
                logger.error("Failed to update playback position: \(error)")
                reportDatabaseFailureIfNeeded(operation: "update playback position", error: error)
            }
        }
        positionWrites[playableID] = write
        return write
    }

    func loadPlaybackPosition(playableID: String) async -> Float? {
        do {
            return try await dbQueue.read { db in
                let value = try Double.fetchOne(
                    db,
                    sql: "SELECT position FROM playback_position WHERE playableId = ?",
                    arguments: [playableID]
                )
                return value.map { Float($0) }
            }
        } catch is CancellationError {
            return nil
        } catch {
            logger.error("Failed to load playback position: \(error)")
            reportDatabaseFailureIfNeeded(operation: "load playback position", error: error)
            return nil
        }
    }

    func saveLocalRecord(_ item: LocalRecordItem) async {
        do {
            try await self.dbQueue.write { db in
                try item.insert(db, onConflict: .replace)
            }
        } catch {
            self.logger.error("Failed to save local record: \(error)")
            reportDatabaseFailureIfNeeded(operation: "save local record", error: error)
        }
    }

    func loadLocalRecords() async -> [LocalRecordItem] {
        do {
            return try await dbQueue.read { db in
                try LocalRecordItem.order(LocalRecordItem.Columns.createdAt.desc).fetchAll(db)
            }
        } catch {
            reportDatabaseFailureIfNeeded(operation: "load local records", error: error)
            return []
        }
    }

    func deleteLocalRecord(id: String) async {
        do {
            _ = try await self.dbQueue.write { db in
                try LocalRecordItem.filter(LocalRecordItem.Columns.id == id).deleteAll(db)
            }
        } catch {
            self.logger.error("Failed to delete local record: \(error)")
            reportDatabaseFailureIfNeeded(operation: "delete local record", error: error)
        }
    }
}

extension CacheStore {
    nonisolated fileprivate static func upsertServiceLogo(
        _ serviceLogo: TVServiceLogo, in db: Database
    ) throws
        -> TVServiceLogo?
    {
        let normalizedData = normalizedLogoData(serviceLogo.data)

        let request =
            TVServiceLogo
            .filter(TVServiceLogo.Columns.serviceId == serviceLogo.serviceId)
            .filter(TVServiceLogo.Columns.networkId == serviceLogo.networkId)
        let existingLogos = try request.fetchAll(db)

        if existingLogos.contains(where: { normalizedLogoData($0.data) == normalizedData }) {
            return nil
        }

        if !existingLogos.isEmpty {
            try request.deleteAll(db)
        }

        var normalizedLogo = serviceLogo
        normalizedLogo.data = normalizedData
        if let existingID = existingLogos.first?.id {
            normalizedLogo.id = existingID
        }

        try normalizedLogo.insert(db, onConflict: .replace)
        return normalizedLogo
    }

    nonisolated fileprivate static func normalizedLogoData(_ data: Data) -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            return data
        }
        let mutableData = NSMutableData()
        guard
            let dest = CGImageDestinationCreateWithData(
                mutableData, "public.png" as CFString, 1, nil
            )
        else {
            return data
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            return data
        }
        return mutableData as Data
    }

    nonisolated fileprivate static func upsertLastProgramFullFetchDate(
        _ date: Date,
        serverId: String,
        in db: Database
    ) throws {
        try db.execute(
            sql: """
                INSERT INTO program_fetch_status (serverId, lastSuccessfulProgramFullFetchAt)
                VALUES (:serverId, :fetchedAt)
                ON CONFLICT(serverId)
                DO UPDATE SET lastSuccessfulProgramFullFetchAt = excluded.lastSuccessfulProgramFullFetchAt
                """,
            arguments: ["serverId": serverId, "fetchedAt": date]
        )
    }

    fileprivate static func persistentDatabaseURL() -> URL {
        if let storage = AppEnvironment.testStorage {
            return storage.directory.appendingPathComponent("cache.sqlite")
        }
        let appSupportURL = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first!
        let directoryURL = appSupportURL.appendingPathComponent("kiririn", isDirectory: true)
        return directoryURL.appendingPathComponent("cache.sqlite")
    }

    fileprivate static func persistentDatabaseFileURLs() -> [URL] {
        let databaseURL = persistentDatabaseURL()
        return [
            databaseURL,
            URL(fileURLWithPath: databaseURL.path + "-wal"),
            URL(fileURLWithPath: databaseURL.path + "-shm"),
        ]
    }

    fileprivate static func makeDatabaseQueue(at databaseURL: URL) throws -> DatabaseQueue {
        let directoryURL = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        Logging.Logger(label: "CacheStore").info("cache store path: \(databaseURL.path)")
        return try DatabaseQueue(path: databaseURL.path)
    }

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("init-20260508") { db in
            try db.create(table: "service") { t in
                t.primaryKey("id", .text)
                t.column("serviceId", .integer).notNull()
                t.column("networkId", .integer).notNull()
                t.column("transportStreamId", .integer)
                t.column("name", .text).notNull()
                t.column("type", .integer).notNull()
                t.column("hasLogoData", .boolean).notNull()
                t.column("remoteControlKeyId", .integer)
                t.column("channel", .jsonText)
                t.column("serverId", .text).notNull()
                t.column("providerIdentifier", .text)
            }

            try db.create(table: "program") { t in
                t.column("id", .text).notNull()
                t.column("serverId", .text).notNull()
                t.primaryKey(["id", "serverId"])

                t.column("eventId", .integer)
                t.column("startAt", .datetime).notNull()
                t.column("endAt", .datetime).notNull()
                t.column("duration", .integer).notNull()
                t.column("genres", .any).notNull()
                t.column("name", .text).notNull()
                t.column("desc", .text)
                t.column("extended", .jsonText)
                t.column("serviceId", .integer).notNull()
                t.column("networkId", .integer).notNull()
                t.column("updatedAt", .datetime)
            }

            try db.create(table: "service_logo") { t in
                t.primaryKey("id", .text)
                t.column("serviceId", .integer).notNull()
                t.column("networkId", .integer).notNull()
                t.column("data", .blob).notNull()
                t.column("updatedAt", .datetime).notNull()
            }

            try db.create(table: "capture_history") { t in
                t.column("id", .text).primaryKey()
                t.column("date", .datetime).notNull().indexed()
                t.column("filePath", .text).notNull()
                t.column("type", .text).notNull()
                t.column("programName", .text).indexed()
                t.column("serviceName", .text).indexed()
                t.column("caption", .text)
                t.column("broadcastTime", .datetime)
                t.column("variantPaths", .text)
            }

            try db.create(table: "playback_position") { t in
                t.column("playableId", .text).primaryKey()
                t.column("position", .double).notNull()
                t.column("updatedAt", .datetime).notNull().indexed()
            }

            try db.create(table: "local_record") { t in
                t.column("id", .text).primaryKey()
                t.column("serverId", .text).notNull()
                t.column("name", .text).notNull()
                t.column("serviceName", .text)
                t.column("startAt", .datetime)
                t.column("duration", .double)
                t.column("data", .blob).notNull()
                t.column("videoFileName", .text).notNull()
                t.column("thumbnailData", .blob)
                t.column("downloadStateRaw", .text)
                t.column("downloadErrorMessage", .text)
                t.column("downloadedAt", .datetime)
                t.column("createdAt", .datetime).notNull().indexed()
            }

            try db.create(table: "favorite_service") { t in
                t.column("networkId", .integer).notNull()
                t.column("serviceId", .integer).notNull()
                t.column("displayOrder", .integer)
                t.primaryKey(["networkId", "serviceId"])
            }

            try db.create(table: "program_fetch_status") { t in
                t.column("serverId", .text).primaryKey()
                t.column("lastSuccessfulProgramFullFetchAt", .datetime).notNull()
            }

            try db.create(
                index: "index_program_on_serverId", on: "program", columns: ["serverId"])
            try db.create(
                index: "index_program_on_serviceId_networkId_startAt", on: "program",
                columns: ["serviceId", "networkId", "startAt"])
        }

        migrator.registerMigration(
            "program-display-snapshot-current-index-20260801"
        ) { db in
            try db.create(
                index: "index_program_on_serviceId_networkId_startAt_updatedAt",
                on: "program",
                columns: ["serviceId", "networkId", "startAt", "updatedAt"]
            )

            let cutoffDate = Date().addingTimeInterval(-24 * 60 * 60)
            try db.execute(
                sql: """
                    DELETE FROM program
                    WHERE (duration = 0 AND startAt <= :cutoffDate)
                       OR (duration != 0 AND endAt <= :cutoffDate)
                    """,
                arguments: ["cutoffDate": cutoffDate]
            )
            try db.create(
                index: "index_program_on_serviceId_networkId_endAt_startAt", on: "program",
                columns: ["serviceId", "networkId", "endAt", "startAt"])
            try db.execute(
                sql: """
                    CREATE INDEX index_program_on_serviceId_networkId_zeroDuration_startAt
                    ON program(serviceId, networkId, startAt)
                    WHERE duration = 0
                    """)
            try db.drop(index: "index_program_on_serviceId_networkId_startAt")
        }

        migrator.registerMigration("program-kana-normalization-20261215") { db in
            func containsKanaVariant(_ prefix: String) -> String {
                ["name", "desc", "extended"].map {
                    "\(prefix)\($0) GLOB '\(Self.kanaVariantPattern)'"
                }.joined(separator: " OR ")
            }
            // キャッシュの差し替えではINSERT OR REPLACEが使われる。
            // 通常の番組は初期値のままにして、変換が必要な行だけを書き換える。
            try db.execute(
                sql: """
                    ALTER TABLE program ADD COLUMN needsKanaNormalization INTEGER NOT NULL DEFAULT 0;
                    UPDATE program SET needsKanaNormalization = 1
                    WHERE \(containsKanaVariant(""));

                    CREATE TRIGGER program_kana_after_insert
                    AFTER INSERT ON program
                    WHEN \(containsKanaVariant("NEW."))
                    BEGIN
                        UPDATE program SET needsKanaNormalization = 1 WHERE rowid = NEW.rowid;
                    END;

                    CREATE TRIGGER program_kana_after_update
                    AFTER UPDATE OF name, desc, extended ON program
                    BEGIN
                        UPDATE program SET needsKanaNormalization =
                            CASE WHEN \(containsKanaVariant("NEW.")) THEN 1 ELSE 0 END
                        WHERE rowid = NEW.rowid;
                    END;
                    """)
        }

        return migrator

    }
}
