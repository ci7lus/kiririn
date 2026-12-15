import Foundation

actor PlaybackHTTPHeaders {
    private let fetch: @MainActor @Sendable () async throws -> [String: String]
    private var refreshTask: Task<[String: String], Error>?

    init(fetch: @escaping @MainActor @Sendable () async throws -> [String: String]) {
        self.fetch = fetch
    }

    func latest() async throws -> [String: String] {
        try Task.checkCancellation()
        let latest: [String: String]
        if let refreshTask {
            latest = try await refreshTask.value
        } else {
            let task = Task { try await fetch() }
            refreshTask = task
            defer { refreshTask = nil }
            latest = try await task.value
        }
        try Task.checkCancellation()
        return latest.filter { name, _ in
            !["range", "if-range", "accept-encoding"].contains(name.lowercased())
        }
    }
}
