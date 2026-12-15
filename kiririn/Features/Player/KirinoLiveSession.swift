import Foundation
import KirinoPlayer

actor KirinoLiveSession {
    nonisolated let dvr: DVRSession
    private let input: LiveInputSession
    private var closed = false

    init(request: HTTPRequest, settings: PlayerDVRSettings) throws {
        input = try LiveInputSession(
            request: request, configuration: settings.liveInputConfiguration)
        dvr = try DVRSession(configuration: settings.configuration)
    }

    func prepare(engine: PlaybackSession) async throws -> PlaybackCatalog {
        guard !closed else { throw CancellationError() }
        let input = input
        let dvr = dvr
        do {
            let catalog = try await withThrowingTaskGroup(of: PlaybackCatalog?.self) { group in
                group.addTask {
                    try await dvr.start(input)
                    return nil
                }
                group.addTask { try await engine.prepare(input) }
                var catalog: PlaybackCatalog?
                for try await result in group {
                    if let result { catalog = result }
                }
                guard let catalog else { throw CancellationError() }
                return catalog
            }
            guard !closed, !Task.isCancelled else { throw CancellationError() }
            return catalog
        } catch {
            await close()
            throw error
        }
    }

    func close() async {
        guard !closed else { return }
        closed = true
        _ = await dvr.cancel()
    }
}
