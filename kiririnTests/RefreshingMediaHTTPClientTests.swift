import Foundation
import Testing

@testable import kiririn

@MainActor
struct RefreshingMediaHTTPClientTests {
    private final class Credentials {
        var values = ["Authorization": "Bearer first", "Cookie": "session=first"]
    }

    @Test func refreshKeepsCredentialsBoundToTheStreamEndpoint() async throws {
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let store = ServerConfigStore(localDefaults: defaults)
        var config = ServerConfiguration(
            name: "EPG", type: .epgstation, baseURL: "https://example.com/tv",
            auth: .bearer(token: "first"))
        store.configurations = [config]
        let manager = ServerManager(configStore: store)
        let serverID = config.id
        let url = try #require(URL(string: "https://example.com/tv/api/videos/1"))
        let headers = PlaybackHTTPHeaders {
            try await manager.playbackHeaders(serverID: serverID, streamURL: url)
        }
        #expect(try await headers.latest()["Authorization"] == "Bearer first")

        config.auth = .bearer(token: "fresh")
        store.configurations = [config]
        manager.setupProviders()
        #expect(try await headers.latest()["Authorization"] == "Bearer fresh")

        for baseURL in [
            "https://other.example.com/tv", "https://example.com/other",
            "http://example.com/tv", "https://example.com:8443/tv",
        ] {
            config.baseURL = baseURL
            config.auth = .bearer(token: "other")
            store.configurations = [config]
            manager.setupProviders()
            await #expect(throws: ServerManagerError.self) { try await headers.latest() }
        }
    }

    @Test func refreshesCredentialsAndFiltersProtocolHeaders() async throws {
        let credentials = Credentials()
        let headers = PlaybackHTTPHeaders { credentials.values }
        let first = try await headers.latest()
        #expect(first == ["Authorization": "Bearer first", "Cookie": "session=first"])
        credentials.values = [
            "Authorization": "Bearer second", "range": "bytes=0-1",
            "IF-RANGE": "wrong", "Accept-Encoding": "gzip",
        ]
        let second = try await headers.latest()
        #expect(second == ["Authorization": "Bearer second"])
    }

    @Test func authenticationFailureCanBeRetried() async throws {
        var attempts = 0
        let headers = PlaybackHTTPHeaders {
            attempts += 1
            if attempts == 1 { throw URLError(.userAuthenticationRequired) }
            return ["Authorization": "Bearer fresh"]
        }
        await #expect(throws: URLError.self) { try await headers.latest() }
        let latest = try await headers.latest()
        #expect(latest == ["Authorization": "Bearer fresh"])
        #expect(attempts == 2)
    }

    @Test func cancellationWhileRefreshingDoesNotReturnCredentials() async throws {
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let headers = PlaybackHTTPHeaders {
            started.continuation.yield(())
            for await _ in release.stream { break }
            return ["Authorization": "Bearer fresh"]
        }
        let task = Task { try await headers.latest() }
        for await _ in started.stream { break }
        task.cancel()
        release.continuation.yield(())
        await #expect(throws: CancellationError.self) { try await task.value }
        started.continuation.finish()
        release.continuation.finish()
    }

    @Test func concurrentRequestsShareRefresh() async throws {
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        var attempts = 0
        let headers = PlaybackHTTPHeaders {
            attempts += 1
            started.continuation.yield(())
            for await _ in release.stream { break }
            return ["Authorization": "Bearer fresh"]
        }
        async let first = headers.latest()
        async let second = headers.latest()
        for await _ in started.stream { break }
        release.continuation.finish()
        let values = try await [first, second]
        #expect(values == Array(repeating: ["Authorization": "Bearer fresh"], count: 2))
        #expect(attempts == 1)
        started.continuation.finish()
        release.continuation.finish()
    }

    @Test func alreadyCancelledRequestDoesNotRefreshCredentials() async throws {
        var attempts = 0
        let headers = PlaybackHTTPHeaders {
            attempts += 1
            return [:]
        }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await headers.latest()
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(attempts == 0)
    }
}
