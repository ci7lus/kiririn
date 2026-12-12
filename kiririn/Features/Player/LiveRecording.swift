import Foundation

nonisolated struct LiveRecordingMetadata {
    let programName: String?
    let serviceName: String?
    let caption: String?
    let broadcastTime: Date

    init(
        playable: Playable?, received: PlayableProgramOverride?, usesBufferedPlayback: Bool,
        caption: String, broadcastTime: Date = Date()
    ) {
        self.broadcastTime = broadcastTime
        serviceName = playable?.serviceName
        // 録画は常にライブ端から始まる。DVRの再生位置に由来する番組情報は使わない。
        let current = [received?.toProgramOrNil(), playable?.program].compactMap { $0 }.first {
            $0.startAt <= broadcastTime && broadcastTime < $0.endAt && !$0.name.isEmpty
        }
        programName = current?.name ?? (usesBufferedPlayback ? nil : playable?.title)
        self.caption = usesBufferedPlayback ? nil : caption
    }
}

/// プレイヤーのウインドウを閉じた後も、録画ファイルの移動と履歴の保存を待てるようにする。
@MainActor
final class PendingRecordingSaves {
    static let shared = PendingRecordingSaves()
    private var tasks: [UUID: Task<Void, Never>] = [:]

    var isEmpty: Bool { tasks.isEmpty }

    func start(_ save: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let id = UUID()
        let task = Task {
            await save()
            tasks[id] = nil
        }
        tasks[id] = task
        return task
    }

    func waitForAll() async {
        while let task = tasks.values.first {
            await task.value
        }
    }
}
