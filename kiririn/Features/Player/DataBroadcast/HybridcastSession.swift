import Foundation

@MainActor
final class HybridcastSession {
    enum Value: Equatable {
        case number(Int)
        case text(String)

        var bridgeValue: Any {
            switch self {
            case .number(let value): value
            case .text(let value): value
            }
        }
    }

    enum Reply {
        case success(Int)
        case table([[Value]])
        case failure

        var number: Int? {
            if case .success(let value) = self { return value }
            return nil
        }

        var rows: [[Value]]? {
            if case .table(let values) = self { return values }
            return nil
        }

        var isFailure: Bool {
            if case .failure = self { return true }
            return false
        }

        var bridgeValue: Any {
            switch self {
            case .success(let value): value
            case .table(let values): values.map { $0.map(\.bridgeValue) }
            case .failure: NSNull()
            }
        }
    }

    struct Loaded {
        let table: HybridcastAIT
        let carousel: Bool
        let isCurrent: @MainActor () async -> Bool

        var reply: Reply {
            .table(
                [[.number(0x10)]]
                    + table.applications.map { application in
                        [
                            .text(String(application.organizationID, radix: 16)),
                            .text(String(application.applicationID, radix: 16)),
                            .number(Int(application.controlCode)),
                            carousel
                                ? .number(Int(application.priority))
                                : .text(application.entryURL?.absoluteString ?? ""),
                        ]
                    })
        }
    }

    typealias Load = @MainActor () async throws -> Loaded
    typealias Present =
        @MainActor (
            HybridcastAIT.Application, @escaping @MainActor () async -> Bool
        ) async -> Bool

    private enum Prefetch {
        case loading(Task<Void, Never>)
        case complete(Reply)
    }

    private var document: UInt64?
    private var prefetches: [String: Prefetch] = [:]
    private var prefetchOrder: [String] = []
    private var launchID: UUID?
    private var launching: Task<Reply, Never>?

    func beginDocument(_ newDocument: UInt64) {
        guard newDocument > (document ?? 0) else { return }
        invalidate()
        document = newDocument
    }

    func resetPage() {
        invalidate()
        document = nil
    }

    func invalidate() {
        for case .loading(let task) in prefetches.values {
            task.cancel()
        }
        prefetches.removeAll()
        prefetchOrder.removeAll()
        launchID = nil
        launching?.cancel()
        launching = nil
    }

    func accepts(document: UInt64) -> Bool { self.document == document }

    func prefetch(document: UInt64, uri: String, load: @escaping Load) -> Reply {
        guard accepts(document: document) else { return .failure }
        if case .loading = prefetches[uri] { return .success(1) }
        if prefetches[uri] == nil, prefetches.count == 10 {
            guard
                let evicted = prefetchOrder.first(where: {
                    if case .complete = prefetches[$0] { return true }
                    return false
                })
            else { return .failure }
            prefetches[evicted] = nil
            prefetchOrder.removeAll { $0 == evicted }
        }
        prefetchOrder.removeAll { $0 == uri }
        prefetchOrder.append(uri)
        prefetches[uri] = .loading(
            Task { @MainActor [weak self] in
                let result: Reply
                do {
                    let value = try await load()
                    result = await value.isCurrent() ? value.reply : .success(-1)
                } catch {
                    result = .success(-1)
                }
                guard !Task.isCancelled, let self, self.accepts(document: document) else { return }
                self.prefetches[uri] = .complete(result)
            })
        return .success(1)
    }

    func query(document: UInt64, uri: String) -> Reply {
        guard accepts(document: document) else { return .failure }
        if case .complete(let result) = prefetches[uri] { return result }
        return .success(0)
    }

    func launch(
        document: UInt64, organization: String, application: String,
        load: @escaping Load, present: @escaping Present
    ) async -> Reply {
        guard accepts(document: document) else { return .failure }
        launching?.cancel()
        let id = UUID()
        launchID = id
        let task = Task<Reply, Never> { @MainActor [weak self] in
            guard let self, let loaded = try? await load(),
                let row = loaded.table.select(organization: organization, application: application)
            else { return .failure }
            let current: @MainActor () async -> Bool = { [weak self] in
                guard self?.launchID == id, !Task.isCancelled, await loaded.isCurrent() else {
                    return false
                }
                return self?.launchID == id && !Task.isCancelled
            }
            guard await current(), await present(row, current) else { return .failure }
            return .success(1)
        }
        launching = task
        let reply = await task.value
        guard launchID == id else { return .failure }
        launchID = nil
        launching = nil
        return reply
    }
}
