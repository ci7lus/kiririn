import Foundation
import KirinoPlayer
import Logging
import Observation

@MainActor @Observable
final class PlayerDVRController {
    typealias Mode = PlayerDVRMode
    private(set) var mode: Mode = .live
    private(set) var progress: Double = 0
    private(set) var timeline = PlayerDVRTimeline(segments: [])
    private(set) var snapshot: DVRSnapshot?
    private(set) var status: DVRStatus?
    private(set) var catchUpProgress: DVRReturnProgress?
    var errorAlert: PlayerDVRErrorPresentation.Alert?
    var duration: Double { timeline.duration }
    var time: Double { progress * duration }
    var isDVRMode: Bool { mode.isDVRMode }
    var usesBufferedPlayback: Bool { mode.usesBufferedPlayback }
    var showsReturnToLive: Bool { mode.showsReturnToLive }
    var isTransitioning: Bool { mode.isTransitioning }
    var recordingAvailability: DVRRecordingAvailability? { conditions.recordingAvailability }
    var hasDuration: Bool { conditions.hasDuration }
    var canRecord: Bool {
        !closed && PlayerDVRPolicy.canRecord(availability: recordingAvailability)
    }
    var canRestartReception: Bool {
        !closed
            && PlayerDVRPolicy.canRestartReception(
                availability: recordingAvailability, mode: mode,
                readers: conditions.readerCount, jobs: conditions.jobCount)
    }
    var canEnter: Bool {
        PlayerDVRPolicy.canEnter(enabled: settings.isEnabled, ready: ready, mode: mode)
            && conditions.lifecycle == .receiving && conditions.window == .rolling
            && conditions.isPositionRetained
    }
    var canSeek: Bool {
        ready && (mode == .history || mode == .catchingUp) && hasDuration
    }
    var canCatchUp: Bool {
        guard ready, conditions.isPositionRetained, let window = conditions.snapshotWindow,
            let lifecycle = conditions.snapshotLifecycle
        else { return false }
        return PlayerDVRPolicy.canCatchUp(window: window, lifecycle: lifecycle, mode: mode)
    }

    var canPreserveDelay: Bool { canCatchUp }

    /// 受信中は`status`や`snapshot`の受信量と保持範囲が毎秒変わる。
    /// 操作の可否を決める値だけを取り出し、画面にはこちらを読ませる。
    private struct Conditions: Equatable {
        var recordingAvailability: DVRRecordingAvailability?
        var readerCount: UInt64 = 0
        var jobCount: UInt64 = 0
        var lifecycle: DVRLifecycle?
        var window: DVRWindowState?
        var snapshotLifecycle: DVRLifecycle?
        var snapshotWindow: DVRWindowState?
        var isPositionRetained = false
        var hasDuration = false
    }

    private var conditions = Conditions()
    private var stableMode: Mode = .live
    private let engine: PlaybackSession
    private let logger = Logger(label: "PlayerDVRController")
    private let session: DVRSession
    private let settings: PlayerDVRSettings
    private let beforeTransition: @MainActor () async -> Void
    private let afterTransition: @MainActor (_ resetsInformation: Bool) -> Void
    private var ready = false
    private var closed = false
    private var currentPosition: DVRPosition?
    private var bookmarks: [UUID: DVRPosition] = [:]
    private var pollTask: Task<Void, Never>?
    private var returnTask: Task<Void, Never>?
    private let operations = PlayerDVROperation()
    private var operationID: UUID { operations.id }
    private var retainedCaptionIDs: Set<UUID> = []

    init(
        engine: PlaybackSession, session: DVRSession, settings: PlayerDVRSettings,
        beforeTransition: @escaping @MainActor () async -> Void = {},
        afterTransition: @escaping @MainActor (_ resetsInformation: Bool) -> Void = { _ in }
    ) {
        self.engine = engine
        self.session = session
        self.settings = settings
        self.beforeTransition = beforeTransition
        self.afterTransition = afterTransition
    }

    func start() {
        guard pollTask == nil, !closed else { return }
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                let interval: Duration = self?.mode == .live ? .seconds(1) : .milliseconds(500)
                do { try await Task.sleep(for: interval) } catch { break }
            }
        }
        let updates = engine.dvrReturnUpdates()
        returnTask = Task { @MainActor [weak self] in
            for await update in updates {
                guard !Task.isCancelled, let self, !closed else { break }
                guard mode == .catchingUp else { continue }
                if update.phase == .starting || update.phase == .catchingUp {
                    catchUpProgress = update
                }
            }
        }
    }

    func close() async {
        closed = true
        pollTask?.cancel()
        returnTask?.cancel()
        await operations.cancelAndWait()
        pollTask = nil
        returnTask = nil
        bookmarks.removeAll()
        snapshot = nil
        status = nil
        currentPosition = nil
        updateConditions()
    }

    private func updateConditions() {
        let next = Conditions(
            recordingAvailability: status?.recordingAvailability,
            readerCount: status?.readerCount ?? 0, jobCount: status?.jobCount ?? 0,
            lifecycle: status?.lifecycle, window: status?.window,
            snapshotLifecycle: snapshot?.lifecycle, snapshotWindow: snapshot?.window,
            isPositionRetained: currentPosition.flatMap { rangeIndex(for: $0) } != nil,
            hasDuration: duration > 0)
        if conditions != next { conditions = next }
    }

    func requestReceptionRestart() {
        guard canRestartReception else { return }
        errorAlert = .restartConfirmation
    }

    func restartReception() {
        guard canRestartReception else { return }
        run(mode: .restartingReception, resetsInformation: false) { controller in
            let result = try await controller.session.restartReception()
            try Task.checkCancellation()
            guard !controller.closed else { return }
            switch result {
            case .alreadyReceiving(let status):
                controller.status = status
            case .restarted(_, let status):
                controller.status = status
                controller.clearHistory()
            }
            controller.updateConditions()
            controller.mode = .live
        }
    }

    func rewind(seconds: Double) {
        guard canEnter, seconds.isFinite, seconds > 0 else { return }
        run(mode: .entering) { controller in
            controller.logger.debug("DVR rewind: requesting presented source position")
            let proof = try await controller.engine.presentedDVRSourcePosition()
            controller.logger.debug("DVR rewind: resolving presented source position")
            let current = try await controller.session.resolvePresentedPosition(proof)
            controller.logger.debug("DVR rewind: entering DVR")
            let snapshot = try await controller.engine.enterDVR(controller.session)
            try Task.checkCancellation()
            controller.snapshot = snapshot
            controller.timeline = PlayerDVRTimeline(snapshot: snapshot)
            controller.updateConditions()
            do {
                guard let index = controller.rangeIndex(for: current),
                    let target = controller.timeline.target(
                        secondsBefore: current.time, in: index, seconds: seconds)
                else { throw PlayerDVRError.positionUnavailable }
                let position = try snapshot.position(in: target.rangeIndex, at: target.time)
                controller.logger.debug("DVR rewind: playing retained position")
                _ = try await controller.engine.playDVR(controller.session, at: position)
                try Task.checkCancellation()
                controller.mode = .history
            } catch {
                if !Task.isCancelled { controller.mode = .history }
                throw error
            }
        }
    }

    func seek(to fraction: Double) {
        guard canSeek, fraction.isFinite else { return }
        run(mode: .entering) { controller in
            let snapshot = try await controller.session.snapshot()
            let timeline = PlayerDVRTimeline(snapshot: snapshot)
            guard let target = timeline.target(at: fraction) else {
                throw PlayerDVRError.positionUnavailable
            }
            let position = try snapshot.position(in: target.rangeIndex, at: target.time)
            _ = try await controller.engine.seekDVR(to: position)
            try Task.checkCancellation()
            controller.mode = .history
        }
    }

    func skip(seconds: Double) {
        guard seconds.isFinite else { return }
        if mode == .live || mode == .delayedLive {
            if seconds < 0 { rewind(seconds: -seconds) }
            return
        }
        guard canSeek, duration > 0 else { return }
        seek(to: (time + seconds) / duration)
    }

    func returnToLive(mode returnMode: DVRReturnMode) {
        guard showsReturnToLive, !closed else { return }
        let next: Mode
        let resetsInformation: Bool
        switch returnMode {
        case .catchUp:
            guard canCatchUp else { return }
            next = .catchingUp
            resetsInformation = false
        case .preserveDelay:
            guard canPreserveDelay else { return }
            next = .returning
            resetsInformation = false
        case .immediate:
            next = stableMode == .delayedLive ? .returningDelayedLive : .returning
            resetsInformation = true
        }
        run(mode: next, resetsInformation: resetsInformation) { controller in
            let id = controller.operationID
            let result = try await controller.engine.returnToLive(mode: returnMode)
            guard !controller.closed, controller.operationID == id else { return }
            if result.reason != .delayPreserved { try Task.checkCancellation() }
            controller.mode = result.reason == .delayPreserved ? .delayedLive : .live
            controller.catchUpProgress = nil
            controller.bookmarks.removeAll()
        }
    }

    func resume() {
        guard mode == .history || mode == .delayedLive else { return }
        let resumedMode = mode
        let retainedPosition = currentPosition
        run(mode: resumedMode == .delayedLive ? .resumingDelayedLive : .entering) { controller in
            let id = controller.operationID
            let position: DVRPosition
            if resumedMode == .delayedLive {
                let proof = try await controller.engine.presentedDVRSourcePosition()
                position = try await controller.session.resolvePresentedPosition(proof)
            } else if let retainedPosition {
                position = retainedPosition
            } else {
                throw PlayerDVRError.positionUnavailable
            }
            _ = try await controller.engine.playDVR(controller.session, at: position)
            try Task.checkCancellation()
            guard !controller.closed, controller.operationID == id else { return }
            controller.mode = resumedMode
        }
    }

    func prepareToPause() async {
        await cancelCatchUp()
        await refresh()
    }

    func cancelCatchUp() async {
        guard mode == .catchingUp else { return }
        let id = operationID
        await operations.cancelAndWait()
        if operationID == id, mode == .catchingUp { mode = .history }
    }

    func rememberCaption(_ id: UUID, retaining ids: Set<UUID>, scope: PlayerDVRPresentationScope) {
        retainedCaptionIDs = ids
        bookmarks = bookmarks.filter { ids.contains($0.key) }
        guard mode == .history || mode == .catchingUp else { return }
        let operationID = operationID
        Task { @MainActor [weak self] in
            guard let self else { return }
            let before = PlayerDVRPresentationScope(await engine.position())
            guard let proof = try? await engine.presentedDVRSourcePosition(),
                let position = try? await session.resolvePresentedPosition(proof)
            else { return }
            let after = PlayerDVRPresentationScope(await engine.position())
            guard !closed, retainedCaptionIDs.contains(id),
                PlayerDVRPolicy.acceptsCaption(
                    expected: scope,
                    before: before, after: after,
                    operationUnchanged: self.operationID == operationID),
                rangeIndex(for: position) != nil
            else { return }
            bookmarks[id] = position
        }
    }

    func canSeekCaption(_ id: UUID) -> Bool {
        canSeek && bookmarks[id].flatMap { rangeIndex(for: $0) } != nil
    }

    func seekCaption(_ id: UUID) {
        guard canSeekCaption(id), let position = bookmarks[id] else { return }
        run(mode: .entering) { controller in
            _ = try await controller.engine.seekDVR(to: position)
            try Task.checkCancellation()
            controller.mode = .history
        }
    }

    private func rangeIndex(for position: DVRPosition) -> Int? {
        snapshot?.ranges.firstIndex {
            $0.begin.sourceID == position.sourceID && $0.begin.time.epoch == position.time.epoch
                && PlayerDVRTimeline.seconds(position.time)
                    >= PlayerDVRTimeline.seconds($0.begin.time)
                && PlayerDVRTimeline.seconds(position.time)
                    <= PlayerDVRTimeline.seconds($0.end.time)
        }
    }

    func refreshStatus() async {
        let id = operationID
        guard !closed else { return }
        let value = await session.status()
        guard !closed, !Task.isCancelled, operationID == id else { return }
        receive(value)
    }

    func receive(_ value: DVRStatus) {
        if let previousID = status?.dvrID, previousID != value.dvrID {
            clearHistory()
        }
        guard status != value else { return }
        status = value
        updateConditions()
    }

    private func clearHistory() {
        snapshot = nil
        timeline = PlayerDVRTimeline(segments: [])
        currentPosition = nil
        progress = 0
        bookmarks.removeAll()
        retainedCaptionIDs.removeAll()
        ready = false
    }

    private func refresh() async {
        let id = operationID
        guard !closed else { return }
        await refreshStatus()
        guard !closed, !Task.isCancelled, operationID == id else { return }
        guard settings.isEnabled else { return }
        let before = await engine.observation()
        let state = await engine.state
        let snapshot: DVRSnapshot
        do {
            snapshot = try await session.snapshot()
        } catch {
            guard !closed, !Task.isCancelled, operationID == id else { return }
            ready = false
            currentPosition = nil
            updateConditions()
            return
        }
        var position: DVRPosition?
        if let proof = try? await engine.presentedDVRSourcePosition() {
            position = try? await session.resolvePresentedPosition(proof)
        }
        let after = await engine.observation()
        guard !closed, !Task.isCancelled, operationID == id,
            before.generation == after.generation, before.epoch == after.epoch
        else { return }
        receive(snapshot, position: position, state: state)
    }

    func receive(_ snapshot: DVRSnapshot, position: DVRPosition?, state: PlaybackState) {
        let isReady =
            state == .playing || state == .paused || state == .buffering || state == .ended
        if ready != isReady { ready = isReady }
        self.snapshot = snapshot
        timeline = PlayerDVRTimeline(snapshot: snapshot)
        currentPosition = position
        updateConditions()
        if let position, let index = rangeIndex(for: position),
            let fraction = timeline.progress(at: position.time, in: index)
        {
            progress = fraction
        }
    }

    private func run(
        mode next: Mode, resetsInformation: Bool = true,
        _ work: @escaping @MainActor (PlayerDVRController) async throws -> Void
    ) {
        guard !closed else { return }
        let (id, previous) = operations.begin()
        currentPosition = nil
        updateConditions()
        let fallback = stableMode
        mode = next
        errorAlert = nil
        let task = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, !closed, !Task.isCancelled, operationID == id else { return }
            if resetsInformation { await beforeTransition() }
            do {
                try Task.checkCancellation()
                try await work(self)
            } catch {
                if operationID == id {
                    if mode.isTransitioning || mode == .catchingUp {
                        mode = fallback
                    }
                    if !Task.isCancelled, !(error is CancellationError) {
                        let failure = PlayerDVRErrorPresentation.Failure(error: error)
                        logger.error("\(failure.diagnosticText)")
                        errorAlert = .failure(failure)
                    }
                }
            }
            guard operationID == id, !closed else { return }
            if !mode.isTransitioning, mode != .catchingUp { stableMode = mode }
            afterTransition(resetsInformation)
            await refresh()
            operations.finish(id: id)
        }
        operations.install(task, id: id)
    }

}
