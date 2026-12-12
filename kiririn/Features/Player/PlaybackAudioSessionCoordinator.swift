import Foundation

@MainActor
protocol PlaybackAudioSessionManaging {
    func activate() throws
    func deactivate() throws
}

@MainActor
final class PlaybackAudioSessionCoordinator {
    static let shared = PlaybackAudioSessionCoordinator(session: PlatformPlaybackAudioSession())

    private let session: any PlaybackAudioSessionManaging
    private var owners: Set<ObjectIdentifier> = []
    private var activatedSession = false

    init(session: any PlaybackAudioSessionManaging) {
        self.session = session
    }

    /// VLCが管理するセッションも、Kirinoの停止時に解放しないよう保持する。
    func retain(owner: AnyObject) {
        owners.insert(ObjectIdentifier(owner))
    }

    func activate(owner: AnyObject) throws {
        try session.activate()
        activatedSession = true
        retain(owner: owner)
    }

    /// エンジンの停止完了後に呼び、最後の利用者だけがセッションを解放する。
    func release(owner: AnyObject) throws {
        guard owners.remove(ObjectIdentifier(owner)) != nil else { return }
        guard owners.isEmpty, activatedSession else { return }
        try session.deactivate()
        activatedSession = false
    }
}
