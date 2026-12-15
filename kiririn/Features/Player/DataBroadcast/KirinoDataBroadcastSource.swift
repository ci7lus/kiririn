import Foundation
import KirinoPlayer
import Logging

extension BroadcastRequest {
    static var playbackDefault: Self {
        #if os(macOS)
            Self(information: .catalog)
        #else
            .disabled
        #endif
    }
}

@MainActor
final class KirinoDataBroadcastSource {
    private let access: PlaybackSession
    private let send: (String) -> Void
    private let reset: () -> Void
    private let setAvailable: (InformationState) -> Void
    private let setInitialProfile: (Bool) -> Void
    private let isReady: () -> Bool
    private var previousRelease: Task<Void, Never>?
    private let logger = Logger(label: "KirinoDataBroadcastSource")
    private var task: Task<Void, Never>?
    private var updatesTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var wake: AsyncStream<Void>.Continuation?
    private var informationTask: Task<Void, Never>?
    private var informationSubscription: InformationObservation?
    private var informationScope: InformationScope?
    private var informationRevision = UUID()
    private var services: ServiceContentValue?
    private var presented: PresentedProgramValue?
    private var progress: PlaybackPositionSnapshot?
    private var eventTask: Task<Void, Never>?
    private var subscription: BroadcastEventSubscription?
    private var delivered: Set<BroadcastModuleKey> = []
    private var unencodableModules: Set<BroadcastModuleKey> = []
    private var reportedUndeliverable: Set<BroadcastModuleKey> = []
    private var lastMessages: [String: String] = [:]
    private var selectedService: PlaybackServiceID?
    private var continuity = DataBroadcastContentContinuity()
    private var generation = UUID()

    init(
        access: PlaybackSession, send: @escaping (String) -> Void,
        reset: @escaping () -> Void, setAvailable: @escaping (InformationState) -> Void,
        setInitialProfile: @escaping (Bool) -> Void, isReady: @escaping () -> Bool,
        after previousRelease: Task<Void, Never>? = nil
    ) {
        self.access = access
        self.send = send
        self.reset = reset
        self.setAvailable = setAvailable
        self.setInitialProfile = setInitialProfile
        self.isReady = isReady
        self.previousRelease = previousRelease
    }

    /// Refreshes on the next turn of the source loop. Repeated requests coalesce.
    func requestRefresh() {
        wake?.yield()
    }

    /// ページを作り直し、これまでに送った内容も含めて全て送り直す。
    func reloadBrowser(reason: String) {
        restartContent(reason: reason)
        requestRefresh()
    }

    func start() {
        guard task == nil else { return }
        let generation = generation
        informationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let subscription = try await access.observeInformation([
                    .services, .presentedProgram, .progress,
                ])
                do { try check(generation) } catch {
                    await subscription.cancel()
                    return
                }
                informationSubscription = subscription
                do {
                    for try await delivery in subscription {
                        try check(generation)
                        if case .baseline = delivery {
                            services = nil
                            presented = nil
                            progress = nil
                            cancelEvents()
                        }
                        informationScope = delivery.scope
                        for value in delivery.values {
                            switch value {
                            case .services(let value):
                                services = value
                                informationRevision = UUID()
                            case .presentedProgram(let value):
                                presented = value
                                informationRevision = UUID()
                            case .progress(let value): progress = value
                            default: break
                            }
                        }
                        requestRefresh()
                    }
                } catch is CancellationError {
                } catch {
                    logger.warning("BML information observation failed: \(error)")
                }
                await subscription.cancel()
            } catch is CancellationError {
            } catch {
                logger.warning("BML information subscription failed: \(error)")
            }
        }
        let (refreshes, wake) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        self.wake = wake
        wake.yield()
        let previousRelease = previousRelease
        task = Task { @MainActor [weak self] in
            await previousRelease?.value
            guard let self, self.generation == generation else { return }
            await access.setBroadcastRequest(.init(information: [.catalog, .resources, .events]))
            do {
                let updates = try await access.broadcastUpdates()
                updatesTask = Task { @MainActor [weak self] in
                    for await _ in updates { self?.requestRefresh() }
                }
            } catch {
                logger.warning("BML broadcast updates unavailable: \(error)")
            }
            for await _ in refreshes {
                guard !Task.isCancelled, self.generation == generation else { break }
                if await !refresh(generation: generation) { scheduleRetry(generation: generation) }
            }
        }
    }

    /// Retries a refresh that could not finish, such as a module that failed to load,
    /// without polling while the broadcast state is unchanged.
    private func scheduleRetry(generation: UUID) {
        guard retryTask == nil else { return }
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self, self.generation == generation else { return }
            retryTask = nil
            requestRefresh()
        }
    }

    /// Stops observation and releases the collector. The returned task completes after the
    /// broadcast request is disabled, so a following source can enable it again in order.
    @discardableResult
    func stop() -> Task<Void, Never> {
        generation = UUID()
        task?.cancel()
        task = nil
        updatesTask?.cancel()
        updatesTask = nil
        retryTask?.cancel()
        retryTask = nil
        wake?.finish()
        wake = nil
        informationTask?.cancel()
        informationTask = nil
        if let subscription = informationSubscription {
            informationSubscription = nil
            Task { await subscription.cancel() }
        }
        informationScope = nil
        services = nil
        presented = nil
        progress = nil
        cancelEvents()
        let access = access
        let previousRelease = previousRelease
        let release = Task {
            await previousRelease?.value
            await access.setBroadcastRequest(.playbackDefault)
        }
        self.previousRelease = release
        return release
    }

    private func cancelEvents() {
        eventTask?.cancel()
        eventTask = nil
        if let subscription {
            self.subscription = nil
            Task { await subscription.cancel() }
        }
    }

    private func check(_ expected: UUID) throws {
        try Task.checkCancellation()
        guard generation == expected else { throw CancellationError() }
    }

    private func restartContent(reason: String) {
        logger.info("BML browser reset: \(reason)")
        delivered.removeAll()
        unencodableModules.removeAll()
        reportedUndeliverable.removeAll()
        lastMessages.removeAll()
        cancelEvents()
        reset()
    }

    private func emit(_ message: String?, key: String) {
        guard let message, lastMessages[key] != message else { return }
        lastMessages[key] = message
        send(message)
    }

    private func authoritativeDIIs(
        _ snapshot: BroadcastSnapshot, service: PlaybackServiceID,
        map: BroadcastCatalogService
    ) -> [BroadcastDIISnapshot] {
        snapshot.diis.filter { dii in
            dii.hasDII && dii.state == .available
                && dii.identity.observation == snapshot.stamp.observation
                && dii.identity.requestRevision == snapshot.stamp.requestRevision
                && dii.identity.service == service && dii.serviceID == map.serviceID
                && map.components.contains { component in
                    guard component.componentTag == dii.identity.componentTag,
                        component.pid == dii.identity.pid
                    else { return false }
                    guard let bxml = component.bxml, bxml.hasCarouselInfo else { return true }
                    return bxml.dataEventID == 0x0f || bxml.dataEventID == dii.dataEventID
                }
        }.sorted { $0.identity.componentTag < $1.identity.componentTag }
    }

    /// 届く見込みのないモジュール。一覧から外すと、それを待つ文書の取得が失敗で終わる。
    /// 有効なDIIに載るモジュールのstaleは、ブロックの矛盾を表す。
    private func undeliverableModules(in snapshot: BroadcastSnapshot) -> Set<BroadcastModuleKey> {
        unencodableModules.formIntersection(snapshot.modules.map(\.key))
        var result = unencodableModules
        for module in snapshot.modules {
            switch module.state {
            case .stale, .limited, .unsupported: result.insert(module.key)
            case .available, .pending, .disabled: break
            }
        }
        for key in result.subtracting(reportedUndeliverable) {
            logger.warning(
                "BML module \(key.moduleID) of component \(key.componentTag) is undeliverable")
        }
        reportedUndeliverable = result
        return result
    }

    private func contains(_ key: BroadcastModuleKey, in dii: BroadcastDIISnapshot) -> Bool {
        key.observation == dii.identity.observation
            && key.requestRevision == dii.identity.requestRevision
            && key.service == dii.identity.service && key.pid == dii.identity.pid
            && key.componentTag == dii.identity.componentTag && key.dataEventID == dii.dataEventID
            && key.downloadID == dii.downloadID && key.transactionID == dii.transactionID
            && dii.modules.contains { $0.key == key }
    }

    /// Returns false when the refresh could not finish and needs a retry.
    private func refresh(generation: UUID) async -> Bool {
        guard isReady() else { return true }
        var settled = true
        do {
            let snapshot = try await access.broadcastSnapshot()
            let playback = await access.observation()
            try check(generation)
            guard let scope = informationScope, let services, let presented,
                scope.generation == playback.generation, scope.epoch == playback.epoch,
                scope.sourceID == snapshot.stamp.observation.source,
                scope.acquisitionEpoch == snapshot.stamp.observation.acquisitionEpoch
            else {
                logger.debug("BML awaiting coherent playback information")
                setAvailable(snapshot.catalogState)
                return true
            }
            let informationRevision = informationRevision
            guard
                let service = KirinoSIMapper.service(
                    in: services.services, track: presented.provenance?.trackID)
            else {
                setAvailable(snapshot.catalogState)
                return true
            }
            let serviceID = service.serviceID
            let identity = service.id
            guard snapshot.catalogState == .available else {
                setAvailable(snapshot.catalogState)
                return true
            }
            guard let catalog = snapshot.catalog,
                let map = catalog.services.first(where: { $0.serviceID == serviceID })
            else {
                setAvailable(snapshot.catalogState)
                return true
            }
            let update = continuity.synchronize(
                identity: .init(
                    sourceID: snapshot.stamp.observation.source.value,
                    acquisitionEpoch: snapshot.stamp.observation.acquisitionEpoch,
                    generation: playback.generation, serviceID: identity.value),
                presentationEpoch: playback.epoch)
            selectedService = identity
            switch update {
            case .preserve:
                break
            case .resynchronizeEvents:
                logger.info("BML event timeline changed; retaining the current browser")
                cancelEvents()
            case .replaceContent:
                restartContent(
                    reason:
                        "source=\(snapshot.stamp.observation.source.value) acquisition=\(snapshot.stamp.observation.acquisitionEpoch) generation=\(playback.generation) service=\(identity.value)"
                )
            }
            setInitialProfile(map.components.contains { $0.dataComponentID == 0x000d })
            let hasSupportedProfile = map.components.contains { component in
                switch component.dataComponentID {
                case 0x0007, 0x000b, 0x000c, 0x000d: true
                default: false
                }
            }
            setAvailable(hasSupportedProfile ? .available : .absent)
            emit(try KirinoBMLMessages.pmt(map), key: "pmt")
            if let networkID = map.originalNetworkID ?? service.originalNetworkID,
                let network = catalog.networks.first(where: { $0.originalNetworkID == networkID })
            {
                emit(try KirinoBMLMessages.bit(network), key: "bit")
            }
            if let progress, let provenance = presented.provenance,
                progress.sourceID == scope.sourceID,
                progress.generation == scope.generation, progress.epoch == scope.epoch,
                provenance.scope.sourceID == scope.sourceID,
                provenance.scope.generation == scope.generation,
                provenance.scope.epoch == scope.epoch, !presented.frozen,
                let utcLowerOffset = presented.utcLowerOffset,
                let offset = KirinoSIMapper.seconds(utcLowerOffset),
                let mediaTime = KirinoSIMapper.seconds(progress.mediaTime),
                (offset + mediaTime).isFinite
            {
                let seconds = offset + mediaTime
                emit(
                    try KirinoBMLMessages.encode([
                        "type": "currentTime", "timeUnixMillis": Int64(seconds * 1000),
                    ]), key: "clock")
            }
            let diis = authoritativeDIIs(snapshot, service: identity, map: map)
            let undeliverable = undeliverableModules(in: snapshot)
            for dii in diis {
                emit(
                    try KirinoBMLMessages.moduleList(dii, excluding: undeliverable),
                    key: "modules-\(dii.identity.componentTag)")
            }
            let modules = snapshot.modules.filter { module in
                diis.contains { contains(module.key, in: $0) }
            }
            let keys = Set(modules.map(\.key))
            delivered.formIntersection(keys)
            for metadata in modules
            where metadata.state == .available && !delivered.contains(metadata.key)
                && !undeliverable.contains(metadata.key)
            {
                do {
                    guard let dii = diis.first(where: { contains(metadata.key, in: $0) }) else {
                        continue
                    }
                    let module = try await access.module(metadata.key)
                    try check(generation)
                    guard module.key == metadata.key else { continue }
                    let message = try await Task.detached(priority: .userInitiated) {
                        try KirinoBMLMessages.module(module)
                    }.value
                    try check(generation)
                    let current = try await access.broadcastSnapshot()
                    let currentPlayback = await access.observation()
                    try check(generation)
                    guard informationScope == scope,
                        self.informationRevision == informationRevision,
                        selectedService == identity,
                        current.stamp.observation == snapshot.stamp.observation,
                        currentPlayback.generation == playback.generation,
                        currentPlayback.epoch == playback.epoch,
                        try lastMessages["modules-\(dii.identity.componentTag)"]
                            == KirinoBMLMessages.moduleList(dii, excluding: undeliverable),
                        let currentMap = current.catalog?.services.first(where: {
                            $0.serviceID == serviceID
                        }),
                        try KirinoBMLMessages.pmt(currentMap) == KirinoBMLMessages.pmt(map),
                        authoritativeDIIs(current, service: identity, map: currentMap).contains(
                            where: {
                                $0.identity == dii.identity
                                    && $0.contentRevision == dii.contentRevision
                                    && contains(metadata.key, in: $0)
                            }),
                        current.modules.contains(where: {
                            $0.key == metadata.key && $0.state == .available
                        })
                    else { return false }
                    send(message)
                    delivered.insert(metadata.key)
                } catch is CancellationError {
                    throw CancellationError()
                } catch let error as KirinoBMLMessages.UndeliverableModule {
                    try check(generation)
                    logger.warning(
                        "BML module \(metadata.key.moduleID) cannot be encoded: \(error.reason)")
                    unencodableModules.insert(metadata.key)
                    settled = false
                } catch {
                    try check(generation)
                    switch error as? BroadcastAccessError {
                    case .disabled, .pending, .cancelled:
                        throw error
                    case .unsupported:
                        unencodableModules.insert(metadata.key)
                        settled = false
                        continue
                    case .stale:
                        settled = false
                        continue
                    default:
                        break
                    }
                    settled = false
                    logger.warning("BML module \(metadata.key.moduleID) unavailable: \(error)")
                }
            }
            if subscription == nil {
                let subscription = try await access.broadcastEvents()
                do {
                    try check(generation)
                    _ = try await subscription.resynchronize()
                    try check(generation)
                    guard informationScope == scope,
                        self.informationRevision == informationRevision, selectedService == identity
                    else {
                        throw CancellationError()
                    }
                } catch {
                    await subscription.cancel()
                    throw error
                }
                self.subscription = subscription
                eventTask = Task { @MainActor [weak self] in
                    for await update in subscription.updates {
                        guard let self else { return }
                        do {
                            try self.check(generation)
                            guard self.subscription === subscription else { return }
                            switch update {
                            case .events(let values):
                                for message in try KirinoBMLMessages.events(
                                    values.filter { $0.event.service == identity })
                                {
                                    self.send(message)
                                }
                            case .gap(let gap):
                                _ = try await subscription.resynchronize()
                                try self.check(generation)
                                guard self.subscription === subscription else { return }
                                self.logger.info(
                                    "BML events resynchronized without resetting the browser (reasons=\(gap.reasons))"
                                )
                            }
                        } catch {
                            if self.subscription === subscription {
                                self.subscription = nil
                                self.eventTask = nil
                                self.requestRefresh()
                            }
                            await subscription.cancel()
                            return
                        }
                    }
                    if let self, self.subscription === subscription {
                        self.subscription = nil
                        self.eventTask = nil
                        self.requestRefresh()
                    }
                }
            }
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled, self.generation == generation else { return true }
            switch error as? BroadcastAccessError {
            case .unsupported:
                stop()
                setAvailable(.unsupported)
                return true
            case .disabled, .pending, .stale, .cancelled:
                return true
            default:
                logger.warning("BML refresh failed: \(error)")
                return false
            }
        }
        return settled
    }
}
