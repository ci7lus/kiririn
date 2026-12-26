import Dispatch
import Synchronization
import VLCKit

/// VLCの音量とミュートをメインスレッドの外で反映する。
///
/// VLCは音声デバイスを開いている間、音量とミュートの設定を待たせる。
/// デバイスの準備が遅いと、メインスレッドから設定したときに画面が固まる。
nonisolated final class VLCAudioOutputUpdater: Sendable {
    struct Output: Sendable, Equatable {
        let volume: Int32
        let isMuted: Bool
    }

    private let queue = DispatchQueue(label: "VLCAudioOutputUpdater", qos: .userInitiated)
    private let pending = Mutex<Output?>(nil)
    private let apply: @Sendable (Output) -> Void

    init(apply: @escaping @Sendable (Output) -> Void) {
        self.apply = apply
    }

    convenience init(player: VLCMediaPlayer) {
        // libvlcの音量とミュートの設定は、どのスレッドからでも呼び出せる。
        nonisolated(unsafe) weak let weakPlayer = player
        self.init { output in
            guard let audio = weakPlayer?.audio else { return }
            audio.volume = output.volume
            audio.isMuted = output.isMuted
        }
    }

    /// 反映を待たずに戻る。反映前に続けて呼ばれたときは、最後の値だけを反映する。
    func submit(_ output: Output) {
        let needsScheduling = pending.withLock { pending in
            defer { pending = output }
            return pending == nil
        }
        guard needsScheduling else { return }
        queue.async { [self] in
            let output = pending.withLock { pending in
                defer { pending = nil }
                return pending
            }
            if let output { apply(output) }
        }
    }
}
