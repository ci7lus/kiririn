import Dispatch
import Synchronization
import Testing

@testable import kiririn

@MainActor
struct VLCAudioOutputUpdaterTests {
    /// 音声デバイスを開いている間は設定が戻らない。その間も呼び出し元を止めず、
    /// 再開後に最後の値だけを反映する。
    @Test(.timeLimit(.minutes(1)))
    func submitDoesNotWaitForBlockedOutputAndAppliesLatestValue() async {
        let deviceReady = DispatchSemaphore(value: 0)
        let applied = Mutex<[VLCAudioOutputUpdater.Output]>([])
        let (started, startedContinuation) = AsyncStream.makeStream(of: Void.self)
        let updater = VLCAudioOutputUpdater { output in
            startedContinuation.yield()
            // 呼び出し元で実行された場合も、テストが固まらずに失敗するよう上限を設ける。
            _ = deviceReady.wait(timeout: .now() + 5)
            applied.withLock { $0.append(output) }
        }
        var starts = started.makeAsyncIterator()

        updater.submit(.init(volume: 10, isMuted: false))
        await starts.next()
        updater.submit(.init(volume: 20, isMuted: false))
        updater.submit(.init(volume: 30, isMuted: true))
        #expect(applied.withLock { $0.isEmpty })

        deviceReady.signal()
        await starts.next()
        deviceReady.signal()
        while applied.withLock({ $0.count }) < 2 { await Task.yield() }

        #expect(
            applied.withLock { $0 } == [
                .init(volume: 10, isMuted: false), .init(volume: 30, isMuted: true),
            ])
    }
}
