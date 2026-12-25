import Foundation
import Testing

@testable import kiririn

struct SSEClientTests {
    /// 接続前のTaskが残っている間にセッションを無効化すると、
    /// 捕捉できないNSExceptionでプロセスごと落ちる。
    @Test func pendingStreamKeepsSessionValidAfterClientIsReleased() async throws {
        let url = try #require(URL(string: "kiririn-test://sse"))
        // 無効化とTaskの開始の前後関係は実行ごとに変わるため、繰り返して確かめる。
        for _ in 0..<100 {
            let stream = SSEClient().events(url: url, headers: [:])
            do {
                for try await _ in stream {}
                Issue.record("Unexpected network request succeeded")
            } catch let error as URLError {
                #expect(error.code == .notConnectedToInternet)
            }
        }
    }
}
