import Foundation
import KirinoPlayer

@MainActor
final class MMTDataBroadcastResourceStore {
    private enum Value {
        case file(MMTApplicationResource)
        case directory(MMTApplicationDirectoryCache)

        func release() {
            if case .directory(let cache) = self { cache.release() }
        }

        func isCurrent(in observation: MMTApplicationPresentationObservation) async -> Bool {
            switch self {
            case .file(let resource): await observation.isCurrent(resource.receipt)
            case .directory(let cache): await observation.isCurrent(cache.receipt)
            }
        }
    }

    private struct Entry {
        let identity = UUID()
        let order: UInt64
        let request: String
        let url: URL
        let scope: MMTApplicationResourceScope
        let path: String
        let value: Value
    }

    private struct Pending {
        let identity: UUID
        let url: URL
        let scope: MMTApplicationResourceScope
        let task: Task<Void, Never>
        let reply: (Any?, String?) -> Void
    }

    private var entries: [URL: Entry] = [:]
    private var pending: [String: Pending] = [:]
    private var order: UInt64 = 0

    func store(
        request: String, url: URL, scope: MMTApplicationResourceScope, path: String,
        observation: MMTApplicationPresentationObservation,
        validate: @escaping @MainActor () async -> Bool,
        reply: @escaping (Any?, String?) -> Void
    ) {
        cancel(request: request)
        for id in pending.filter({ $0.value.url == url }).map(\.key) { cancel(request: id) }
        let identity = UUID()
        let task = Task { [weak self] in
            do {
                guard await validate() else { throw MMTApplicationDataError.stale }
                let value: Value
                if path.isEmpty || path.hasSuffix("/") {
                    value = .directory(
                        try await observation.storeDirectory(
                            prefix: path, in: scope, timeout: .seconds(30)))
                } else {
                    value = .file(
                        try await observation.resource(
                            path: path, in: scope, timeout: .seconds(30)))
                }
                guard !Task.isCancelled, await value.isCurrent(in: observation), await validate()
                else {
                    value.release()
                    throw MMTApplicationDataError.stale
                }
                guard let self, pending[request]?.identity == identity else {
                    value.release()
                    return
                }
                entries.removeValue(forKey: url)?.value.release()
                order &+= 1
                entries[url] = Entry(
                    order: order, request: request, url: url, scope: scope, path: path, value: value
                )
                pending.removeValue(forKey: request)
                reply(true, nil)
            } catch {
                guard let self, pending[request]?.identity == identity else { return }
                pending.removeValue(forKey: request)
                reply(nil, String(describing: error))
            }
        }
        pending[request] = Pending(
            identity: identity, url: url, scope: scope, task: task, reply: reply)
    }

    func cancel(request: String) {
        if let work = pending.removeValue(forKey: request) {
            work.task.cancel()
            work.reply(nil, "cancelled")
        }
        for entry in entries.values.filter({ $0.request == request }) {
            entries.removeValue(forKey: entry.url)?.value.release()
        }
    }

    func release(_ url: URL) {
        for id in pending.filter({ $0.value.url == url }).map(\.key) { cancel(request: id) }
        entries.removeValue(forKey: url)?.value.release()
    }

    func reset() {
        for id in Array(pending.keys) { cancel(request: id) }
        for entry in entries.values { entry.value.release() }
        entries.removeAll()
    }

    func resource(path: String, scope: MMTApplicationResourceScope) -> MMTApplicationResource? {
        for entry in entries.values.sorted(by: { $0.order > $1.order }) where entry.scope == scope {
            switch entry.value {
            case .file(let resource) where entry.path == path: return resource
            case .directory(let cache):
                if let resource = try? cache.resource(path: path) { return resource }
            default: break
            }
        }
        return nil
    }

    func changes(
        _ changes: [MMTApplicationDirectoryResourceChange],
        currentScopes: Set<MMTApplicationResourceScope>,
        observation: MMTApplicationPresentationObservation
    ) async -> [(url: URL, change: String)] {
        let retainedScopes = Set(entries.values.map(\.scope) + pending.values.map(\.scope))
        let changes =
            changes
            + retainedScopes.subtracting(currentScopes).map {
                MMTApplicationDirectoryResourceChange.withdrawn(scope: $0)
            }
        var notifications: [URL: String] = [:]
        for change in changes {
            let scope: MMTApplicationResourceScope
            let withdrawn: Bool
            switch change {
            case .updated(let value, _):
                scope = value
                withdrawn = false
            case .withdrawn(let value):
                scope = value
                withdrawn = true
            }
            if withdrawn {
                for id in pending.filter({ $0.value.scope == scope }).map(\.key) {
                    cancel(request: id)
                }
            }
            for entry in Array(entries.values) where entry.scope == scope {
                if !withdrawn {
                    guard !pending.values.contains(where: { $0.url == entry.url }),
                        !(await entry.value.isCurrent(in: observation))
                    else { continue }
                }
                var deleted = withdrawn
                if !deleted {
                    let prefix: String
                    switch entry.value {
                    case .directory: prefix = entry.path
                    case .file:
                        prefix =
                            entry.path.lastIndex(of: "/").map {
                                String(entry.path[...$0])
                            } ?? ""
                    }
                    if let contents = try? await observation.directoryContents(
                        prefix: prefix, in: scope)
                    {
                        deleted = contents.status == .absent
                        if case .file = entry.value, contents.membershipComplete {
                            deleted = deleted || !contents.files.contains { $0.path == entry.path }
                        }
                    }
                }
                guard entries[entry.url]?.identity == entry.identity else { continue }
                if deleted { release(entry.url) }
                notifications[entry.url] = deleted ? "deleted" : "updated"
            }
        }
        return notifications.map { ($0.key, $0.value) }
    }
}
