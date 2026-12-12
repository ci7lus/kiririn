import KirinoPlayer

nonisolated enum PlayerDVRMode: Sendable {
    case live, entering, history, catchingUp, returning, restartingReception
    case delayedLive, resumingDelayedLive, returningDelayedLive

    var isDVRMode: Bool {
        switch self {
        case .entering, .history, .catchingUp, .returning: true
        case .live, .restartingReception, .delayedLive, .resumingDelayedLive,
            .returningDelayedLive:
            false
        }
    }

    var usesBufferedPlayback: Bool { self != .live && self != .restartingReception }
    var showsReturnToLive: Bool { usesBufferedPlayback }

    var isTransitioning: Bool {
        switch self {
        case .entering, .returning, .restartingReception, .resumingDelayedLive,
            .returningDelayedLive:
            true
        case .live, .history, .catchingUp, .delayedLive: false
        }
    }
}

nonisolated enum PlayerDVRPolicy {
    static func canRecord(availability: DVRRecordingAvailability?) -> Bool {
        availability == .canAttempt
    }

    static func canRestartReception(
        availability: DVRRecordingAvailability?, mode: PlayerDVRMode, readers: UInt64, jobs: UInt64
    ) -> Bool {
        guard case .requiresRecovery = availability else { return false }
        return mode == .live && readers == 0 && jobs == 0
    }

    static func acceptsCaption(
        expected: PlayerDVRPresentationScope, before: PlayerDVRPresentationScope,
        after: PlayerDVRPresentationScope, operationUnchanged: Bool
    ) -> Bool {
        operationUnchanged && expected == before && expected == after
    }

    static func canSkip(seconds: Double, seekable: Bool, canRewind: Bool) -> Bool {
        seconds.isFinite && (seekable || (seconds < 0 && canRewind))
    }

    static func canEnter(enabled: Bool, ready: Bool, mode: PlayerDVRMode) -> Bool {
        enabled && ready && (mode == .live || mode == .delayedLive)
    }

    static func canCatchUp(window: DVRWindowState, lifecycle: DVRLifecycle, mode: PlayerDVRMode)
        -> Bool
    {
        window == .active && lifecycle == .receiving && mode == .history
    }
}

nonisolated struct PlayerDVRPresentationScope: Equatable, Sendable {
    let sourceID: PlaybackSourceID?
    let generation: UInt64
    let epoch: UInt64

    init(sourceID: PlaybackSourceID?, generation: UInt64, epoch: UInt64) {
        self.sourceID = sourceID
        self.generation = generation
        self.epoch = epoch
    }

    init(_ position: PlaybackPositionSnapshot) {
        self.init(
            sourceID: position.sourceID, generation: position.generation, epoch: position.epoch)
    }

}
