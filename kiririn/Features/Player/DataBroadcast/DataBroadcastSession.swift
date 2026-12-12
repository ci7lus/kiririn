import Foundation
import Logging
import WebKit

#if os(macOS)
    import AppKit
#elseif os(iOS)
    import UIKit
#endif

struct DataBroadcastCaptureLayout {
    let sourceFrame: CGRect
    let canvasSize: CGSize
    let videoFrame: CGRect

    init?(sourceFrame: CGRect, videoFrame: CGRect, outputHeight: CGFloat) {
        guard sourceFrame.width > 0, sourceFrame.height > 0,
            videoFrame.width > 0, videoFrame.height > 0,
            outputHeight > 0
        else { return nil }

        let scale = outputHeight / sourceFrame.height
        self.sourceFrame = sourceFrame
        self.canvasSize = CGSize(width: sourceFrame.width * scale, height: outputHeight)
        self.videoFrame = CGRect(
            x: (videoFrame.minX - sourceFrame.minX) * scale,
            y: (videoFrame.minY - sourceFrame.minY) * scale,
            width: videoFrame.width * scale,
            height: videoFrame.height * scale
        )
    }
}

struct DataBroadcastCaptureSnapshot {
    let image: CGImage
    let layout: DataBroadcastCaptureLayout
}

/// Owns everything needed to run データ放送 for one live playback session:
/// the Mahiron SSE subscription, module fetch scheduling, and the WKWebView
/// hosting the vendored web-bml bundle. Lifecycle is tied to `PlayerState`
/// (created in `play()`, torn down in `cleanup()`/on channel change - see
/// the plan at ~/.claude/plans/mahiron-api-buzzing-pascal.md).
///
/// Design: thin-Swift / fat-JS. This class only does transport (SSE bytes,
/// module manifest/resource GETs) and lifecycle. Mahiron expands each
/// completed DSM-CC module into logical BML resources server-side (zlib,
/// multipart entities, Type descriptors), so the only ARIB byte-level parsing
/// left in kiririn is the PMT section, done in the JS adapter
/// (web/bml/src/mahiron.ts, pmt.ts) with web-bml/aribts code. The minimal
/// Mahiron JSON structs here exist only to decide *which* modules to fetch.
@MainActor
@Observable
final class DataBroadcastSession {
    private struct LayoutRects {
        let stage: CGRect?
        let video: CGRect?
    }

    struct InputRequest: Identifiable, Equatable {
        let id: Int
        let characterType: String
        let allowedCharacters: String?
        let maxLength: Int
        let value: String
        let isSecure: Bool
        let isMultiline: Bool
    }

    enum Status: Equatable {
        case idle
        case connecting
        case active
        case unsupported
        case failed(String)
    }

    private(set) var status: Status = .idle
    private(set) var stageRect: CGRect?
    private(set) var videoRect: CGRect?
    /// コンテンツのbody@invisible。文書が提示されるまでは「非提示」が正しい
    /// 初期値なのでtrueから始める(falseで始めると提示直前に一瞬合成される)。
    private(set) var isInvisible = true
    /// 文書がひとつでも提示されたか。BMLエンジン起動前は合成しない。
    private var hasPresentedDocument = false
    /// dボタンを押したがまだ文書が提示されていない状態(「データ取得中...」用)。
    private var isAwaitingPresentation = false
    /// 実機の「データ取得中...」に相当。コンテンツが待っているモジュール取得が
    /// 保留中のあいだtrue (web-bmlのIndicator.setReceivingStatus由来)。
    private(set) var isReceiving = false
    /// 実機の「通信中...」に相当。通信コンテンツのHTTP GET/POSTが進行中の
    /// あいだtrue (web-bmlのIndicator.setNetworkingGet/PostStatus由来)。
    private(set) var isNetworking = false
    private(set) var usedKeyGroups: Set<String> = []
    private(set) var inputRequest: InputRequest?
    private var receivingClearTask: Task<Void, Never>?
    private var networkingClearTask: Task<Void, Never>?
    private var invisibleUpdateTask: Task<Void, Never>?

    let webView: WKWebView

    func captureLayout(outputHeight: CGFloat) -> DataBroadcastCaptureLayout? {
        guard let stageRect, let videoRect else { return nil }
        return DataBroadcastCaptureLayout(
            sourceFrame: stageRect,
            videoFrame: videoRect,
            outputHeight: outputHeight
        )
    }

    /// データ放送面を合成するか。受信機側のゲートは持たず、コンテンツの
    /// `invisible`だけに従う (TR-B14 第三編 2.1.10.4)。
    ///
    /// 「invisible=false」は「データ放送が見えている」とは限らない点に注意:
    /// 多くの局は選局後、映像を全画面のまま何も描かない透過の待機文書
    /// (NTVなら/40/0001/tvdata.bml)をinvisible=falseで提示し、dボタンで
    /// 実体の文書へ遷移する。合成しても見た目は変わらないので、受信機側が
    /// 「まだ出さない」と抑える必要はない。抑えると押下が状態合わせに消費
    /// されて、実機なら1回で済むところが3回必要になる(実測)。
    var isContentVisible: Bool {
        hasPresentedDocument && !isInvisible
    }

    /// dボタンを押したが、起動文書がまだ提示されていない状態。選局直後は
    /// カルーセルの取得待ちでまるごとここに入る(「データ取得中...」を出す)。
    var isPresentationPending: Bool {
        switch status {
        case .unsupported, .failed:
            return false
        case .idle, .connecting, .active:
            return isAwaitingPresentation && !isContentVisible
        }
    }

    /// dボタン押下。TR-B14 第三編 2.1.10.4 / 5.3.1のとおり、BMLエンジン起動後の
    /// 押下はそのままコンテンツへ渡す。出す/消すはコンテンツの責務 - NTVは
    /// 待機文書と実体文書の間をlaunchDocumentで往復して実現している。
    /// 起動文書がまだ提示されていない場合はJS側が保留し、提示され次第渡す。
    func pressDataButton() {
        if !hasPresentedDocument {
            isAwaitingPresentation = true
        }
        logger.info("BML data button pressed (presented=\(hasPresentedDocument))")
        post(#"{"type":"dataButton"}"#)
    }

    func takeCaptureSnapshot(layout: DataBroadcastCaptureLayout) async
        -> DataBroadcastCaptureSnapshot?
    {
        await withCheckedContinuation { continuation in
            let configuration = WKSnapshotConfiguration()
            configuration.rect = layout.sourceFrame
            webView.takeSnapshot(with: configuration) { image, _ in
                #if os(macOS)
                    let cgImage = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                #else
                    let cgImage = image?.cgImage
                #endif
                continuation.resume(
                    returning: cgImage.map {
                        DataBroadcastCaptureSnapshot(image: $0, layout: layout)
                    })
            }
        }
    }

    private let endpoint: DataBroadcastEndpoint
    private let postalCode: String?
    private let programInfoProvider: () -> BMLProgramInfoPayload?
    private let tuneHandler: (BMLTuneRequest) -> Void
    private let audioStreamHandler: (BMLAudioStreamRequest) -> Void
    private let sseClient = SSEClient()
    private let logger = Logger(label: "DataBroadcastSession")

    private var sseTask: Task<Void, Never>?
    private var stateFetchTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var started = false
    private var lifecycleID = UUID()
    private var isReady = false
    private var pendingMessages: [String] = []
    private var consecutiveFailures = 0
    /// Set once the SSE `snapshot` event (always `origin: "live"`) has been
    /// applied, so a slow-arriving `fetchInitialState()` response - which may
    /// be a stale `cache` snapshot - is discarded instead of clobbering
    /// live/newer module state.
    private var hasReceivedLiveSnapshot = false

    // Module fetch scheduling.
    private struct FetchRequest {
        let componentTag: Int
        let moduleId: Int
        let downloadId: UInt32
        let version: Int
        let priority: Int

        /// Immutable module generation identity, matching the URL Mahiron
        /// serves it under.
        var key: String { "\(componentTag)/\(moduleId)/\(downloadId)/\(version)" }
    }

    /// How a failed module GET should be retried, derived from Mahiron's
    /// status codes (see internal/web/api/data_broadcast.go).
    private enum ModuleFetchFailure: Error {
        /// This generation will never be servable (404 unknown/superseded,
        /// 422 undecodable entity, 507 over receiver resource limits).
        case permanent(String)
        /// 425: announced but not yet complete. Only reachable in a race
        /// (Mahiron restarted, or the payload was released before the cache
        /// caught up), so poll rather than give up.
        case notReady
        /// 410 (evicted from the completed-module cache), 5xx, transport
        /// errors - worth a bounded number of retries.
        case transient(String)
    }
    private var fetchQueue: [FetchRequest] = []
    private var fetchTasks: [String: Task<Void, Never>] = [:]
    private var delivered: Set<String> = []
    private var inflight: Set<String> = []
    private var activeFetchCount = 0
    private let maxConcurrentFetches = 4
    private let maxConcurrentResourceFetches = 4
    /// Latest module metadata seen per "componentTag/moduleId". Drives the
    /// periodic reconciliation pass: a module whose fetch failed (or whose
    /// completion event we somehow missed) has no other retry trigger on a
    /// static carousel, and web-bml would wait on it forever showing
    /// データ取得中. Reconciliation re-schedules anything complete-but-
    /// undelivered until it succeeds or is abandoned.
    private var knownModules: [String: MahironModule] = [:]
    private var fetchFailureCounts: [String: Int] = [:]
    private var notReadyCounts: [String: Int] = [:]
    private var abandonedFetches: Set<String> = []
    private var reconcileTask: Task<Void, Never>?
    private let maxFetchFailures = 5
    /// 425 polls are driven by the 5s reconciliation pass, so this is roughly
    /// two minutes of waiting for a module Mahiron says it hasn't finished.
    private let maxNotReadyPolls = 24

    private let scriptMessageProxy: LeakAversionBMLMessageHandler

    init(
        endpoint: DataBroadcastEndpoint, postalCode: String?,
        programInfoProvider: @escaping () -> BMLProgramInfoPayload?,
        tuneHandler: @escaping (BMLTuneRequest) -> Void,
        audioStreamHandler: @escaping (BMLAudioStreamRequest) -> Void
    ) {
        self.endpoint = endpoint
        self.postalCode = DataBroadcastSettings.validatedPostalCode(postalCode)
        self.programInfoProvider = programInfoProvider
        self.tuneHandler = tuneHandler
        self.audioStreamHandler = audioStreamHandler
        let proxy = LeakAversionBMLMessageHandler()
        self.scriptMessageProxy = proxy
        self.webView = Self.makeWebView(
            messageHandler: proxy,
            allowsInternetAccess: DataBroadcastSettings.internetAccessEnabled())
        proxy.session = self
        loadContent()
    }

    // MARK: - Lifecycle

    /// Starts the SSE subscription if not already started. Idempotent -
    /// callers don't need to track whether they've already called this.
    func startIfIdle() {
        guard !started else { return }
        lifecycleID = UUID()
        started = true
        status = .connecting
        let expectedLifecycleID = lifecycleID
        sendProgramInfo(asInit: true)
        fetchInitialState(lifecycleID: expectedLifecycleID)
        connectSSE(lifecycleID: expectedLifecycleID)
        startReconciliation(lifecycleID: expectedLifecycleID)
    }

    func stop() {
        lifecycleID = UUID()
        started = false
        stateFetchTask?.cancel()
        stateFetchTask = nil
        hasReceivedLiveSnapshot = false
        sseTask?.cancel()
        sseTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        reconcileTask?.cancel()
        reconcileTask = nil
        for task in fetchTasks.values {
            task.cancel()
        }
        fetchTasks.removeAll()
        activeFetchCount = 0
        receivingClearTask?.cancel()
        receivingClearTask = nil
        isReceiving = false
        networkingClearTask?.cancel()
        networkingClearTask = nil
        isNetworking = false
        invisibleUpdateTask?.cancel()
        invisibleUpdateTask = nil
        stageRect = nil
        videoRect = nil
        isInvisible = true
        hasPresentedDocument = false
        isAwaitingPresentation = false
        usedKeyGroups.removeAll()
        inputRequest = nil
        consecutiveFailures = 0
        sseClient.cancelAll()
        fetchQueue.removeAll()
        inflight.removeAll()
        delivered.removeAll()
        knownModules.removeAll()
        fetchFailureCounts.removeAll()
        notReadyCounts.removeAll()
        abandonedFetches.removeAll()
        pendingMessages.removeAll(keepingCapacity: false)
        isReady = false
        webView.stopLoading()
        scriptMessageProxy.session = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "bml")
        status = .idle
    }

    /// Call when the app's own program/EPG state changes for the currently
    /// tuned service (see PlayerState.refreshProgramInfo). web-bml has no
    /// internal recovery if a ProgramInfoMessage never arrives at all, but
    /// re-sending on every program change is what drives its
    /// DataEventChanged-adjacent relaunch behavior for program boundaries.
    func refreshProgramInfo() {
        guard started else { return }
        sendProgramInfo(asInit: false)
    }

    func setAudioOutput(volume: Float, isMuted: Bool) {
        post(
            #"{"type":"audioOutput","volume":\#(volume),"muted":\#(isMuted)}"#
        )
    }

    // MARK: - Initial state fast path

    /// Fetches GET `/data-broadcast/bml/state` once, in parallel with opening
    /// SSE. If Mahiron has a `cache`-origin snapshot rebuilt from persisted
    /// PMT/DII (tuner not yet acquired) or an already-`live` one, this lets
    /// module prefetch start immediately instead of waiting for the first
    /// SSE `snapshot` event. Best-effort: a 404 (no live session, no cache)
    /// or any transport error just falls back to the SSE-only path.
    private func fetchInitialState(lifecycleID: UUID) {
        stateFetchTask?.cancel()
        var request = URLRequest(url: endpoint.stateURL)
        for (field, value) in endpoint.headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        let logger = logger
        stateFetchTask = Task { @MainActor [weak self] in
            let data: Data
            do {
                let (responseData, response) = try await URLSession.dataBroadcastShared.data(
                    for: request)
                guard let http = response as? HTTPURLResponse else {
                    logger.debug("initial state fetch: non-HTTP response")
                    return
                }
                guard (200...299).contains(http.statusCode) else {
                    logger.debug(
                        "initial state fetch: non-2xx status \(http.statusCode)")
                    return
                }
                data = responseData
            } catch {
                logger.debug("initial state fetch failed: \(error)")
                return
            }
            guard !Task.isCancelled, let self, self.started,
                self.lifecycleID == lifecycleID, !self.hasReceivedLiveSnapshot
            else { return }
            guard let snapshot = try? JSONDecoder().decode(MahironSnapshot.self, from: data) else {
                self.logger.warning("failed to decode initial state response")
                return
            }
            self.logger.info(
                "data-broadcast initial state fetched origin=\(snapshot.origin ?? "unknown")")
            self.scheduleAll(components: snapshot.components ?? snapshot.pmt?.components ?? [])
        }
    }

    // MARK: - SSE

    private func connectSSE(lifecycleID: UUID) {
        sseTask?.cancel()
        reconnectTask?.cancel()
        reconnectTask = nil
        let sseClient = sseClient
        let eventsURL = endpoint.eventsURL
        let headers = endpoint.headers
        let logger = logger
        sseTask = Task { @MainActor [weak self] in
            do {
                var receivedAnyEvent = false
                for try await event in sseClient.events(url: eventsURL, headers: headers) {
                    guard !Task.isCancelled, let self, self.started,
                        self.lifecycleID == lifecycleID
                    else { return }
                    receivedAnyEvent = true
                    // Connection is alive; reset backoff so the next drop
                    // starts with a short delay again.
                    self.consecutiveFailures = 0
                    self.handle(event)
                }
                guard let self, self.started, self.lifecycleID == lifecycleID else { return }
                // Stream ended cleanly (server closed it).
                // If we never received any event, the server likely doesn't
                // support this endpoint or has no data - don't reconnect.
                if !receivedAnyEvent {
                    self.logger.info(
                        "data-broadcast stream ended without any events (server may not support it)"
                    )
                    self.status = .unsupported
                } else {
                    self.maybeReconnect(reason: "stream ended", lifecycleID: lifecycleID)
                }
            } catch is CancellationError {
                // Expected on stop()/teardown.
            } catch let SSEClientError.httpError(statusCode) where statusCode == 404 {
                guard let self, self.started, self.lifecycleID == lifecycleID else { return }
                logger.info("data-broadcast events not supported (404)")
                self.status = .unsupported
            } catch {
                guard let self, self.started, self.lifecycleID == lifecycleID else { return }
                logger.warning("data-broadcast SSE error: \(error)")
                self.maybeReconnect(reason: "\(error)", lifecycleID: lifecycleID)
            }
        }
    }

    /// Reconnect with exponential backoff (2s → 4s → 8s → … → 60s cap).
    /// Gives up after too many consecutive failures without a successful
    /// event in between. Servers that returned 404 are already marked
    /// `.unsupported` and never reach here.
    private func maybeReconnect(reason: String, lifecycleID: UUID) {
        guard started, self.lifecycleID == lifecycleID, status != .unsupported else { return }
        consecutiveFailures += 1
        let maxAttempts = 10
        guard consecutiveFailures <= maxAttempts else {
            status = .failed(reason)
            return
        }
        let delay = min(pow(2.0, Double(consecutiveFailures)), 60.0)
        logger.info(
            "data-broadcast reconnecting in \(Int(delay))s (attempt \(consecutiveFailures)/\(maxAttempts)): \(reason)"
        )
        reconnectTask?.cancel()
        let expectedLifecycleID = lifecycleID
        reconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self,
                self.started, self.lifecycleID == expectedLifecycleID
            else { return }
            self.reconnectTask = nil
            self.connectSSE(lifecycleID: expectedLifecycleID)
        }
    }

    private func handle(_ event: SSEEvent) {
        if status == .connecting {
            logger.info("data-broadcast SSE connected (first event: \(event.event))")
            status = .active
        }
        postSSE(event: event.event, jsonData: event.data)

        guard let bytes = event.data.data(using: .utf8) else { return }
        let decoder = JSONDecoder()
        switch event.event {
        case "snapshot":
            guard
                let snapshot = (try? decoder.decode(MahironSnapshotEnvelope.self, from: bytes))?
                    .snapshot
            else {
                logger.warning("failed to decode snapshot event")
                return
            }
            hasReceivedLiveSnapshot = true
            knownModules.removeAll()
            scheduleAll(components: snapshot.components ?? snapshot.pmt?.components ?? [])
        case "pmt":
            guard let pmt = (try? decoder.decode(MahironPMTEnvelope.self, from: bytes))?.pmt else {
                logger.warning("failed to decode pmt event")
                return
            }
            scheduleAll(components: pmt.components ?? [])
        case "moduleListUpdated":
            guard
                let list = (try? decoder.decode(MahironModuleListEnvelope.self, from: bytes))?
                    .moduleList
            else {
                logger.warning("failed to decode moduleListUpdated event")
                return
            }
            // The DII list is authoritative: drop tracked modules no longer
            // in the carousel so reconciliation doesn't hammer 404s for them.
            let prefix = "\(list.componentTag)/"
            knownModules = knownModules.filter { !$0.key.hasPrefix(prefix) }
            for module in list.modules {
                schedule(componentTag: list.componentTag, module: module)
            }
        case "moduleUpdated":
            guard
                let module = (try? decoder.decode(MahironModuleEnvelope.self, from: bytes))?.module
            else {
                logger.warning("failed to decode moduleUpdated event")
                return
            }
            schedule(componentTag: module.componentTag, module: module)
        default:
            break
        }
    }

    // MARK: - Module fetch scheduling

    private func scheduleAll(components: [MahironComponent]) {
        for component in components {
            for module in component.modules {
                schedule(componentTag: component.componentTag, module: module)
            }
        }
    }

    private func schedule(componentTag: Int, module: MahironModule) {
        let key = "\(componentTag)/\(module.moduleId)/\(module.downloadId)/\(module.version)"
        // A rejected module was refused by Mahiron's receiver and can never be
        // fetched; don't track it so reconciliation doesn't poll it forever.
        // The JS adapter drops it from the DII list web-bml sees as well.
        if module.status == "rejected" {
            knownModules.removeValue(forKey: "\(componentTag)/\(module.moduleId)")
            if abandonedFetches.insert(key).inserted {
                logger.warning(
                    "module rejected by receiver component=\(componentTag) module=\(module.moduleId): \(module.rejectionReason ?? "unknown")"
                )
            }
            return
        }
        knownModules["\(componentTag)/\(module.moduleId)"] = module
        guard module.complete else { return }
        guard !delivered.contains(key), !inflight.contains(key), !abandonedFetches.contains(key)
        else { return }

        // Startup component/module (0x40/0x0000, profile A/C) goes first so
        // the d-button feels instant; everything else follows in arrival order.
        let isStartup = componentTag == 0x40 && module.moduleId == 0x0000
        let priority = isStartup ? 0 : 1

        inflight.insert(key)
        fetchQueue.append(
            FetchRequest(
                componentTag: componentTag,
                moduleId: module.moduleId,
                downloadId: module.downloadId,
                version: module.version,
                priority: priority
            ))
        fetchQueue.sort { $0.priority < $1.priority }
        drainFetchQueue()
    }

    private func drainFetchQueue() {
        while activeFetchCount < maxConcurrentFetches, !fetchQueue.isEmpty {
            let request = fetchQueue.removeFirst()
            activeFetchCount += 1
            let expectedLifecycleID = lifecycleID
            let task = Task { @MainActor [weak self] in
                await self?.performFetch(
                    request, attempt: 1, lifecycleID: expectedLifecycleID)
                guard let self,
                    self.started, self.lifecycleID == expectedLifecycleID
                else { return }
                self.activeFetchCount = max(0, self.activeFetchCount - 1)
                self.fetchTasks[request.key] = nil
                self.drainFetchQueue()
            }
            fetchTasks[request.key] = task
        }
    }

    private func performFetch(
        _ request: FetchRequest, attempt: Int, lifecycleID: UUID
    ) async {
        let key = request.key
        guard isCurrentLifecycle(lifecycleID) else { return }
        do {
            let startedAt = ContinuousClock.now
            let files = try await fetchModuleFiles(request)
            guard isCurrentLifecycle(lifecycleID) else { return }
            let elapsed = ContinuousClock.now - startedAt
            inflight.remove(key)
            delivered.insert(key)
            fetchFailureCounts[key] = nil
            notReadyCounts[key] = nil
            logger.debug(
                "module fetched component=\(request.componentTag) module=\(request.moduleId) resources=\(files.count) in \(Int(elapsed / .milliseconds(1)))ms"
            )
            postModuleResources(request, files: files)
        } catch let failure as ModuleFetchFailure {
            guard isCurrentLifecycle(lifecycleID) else { return }
            switch failure {
            case .permanent(let reason):
                abandonedFetches.insert(key)
                inflight.remove(key)
                logger.warning(
                    "module unavailable component=\(request.componentTag) module=\(request.moduleId): \(reason)"
                )
            case .notReady:
                let polls = (notReadyCounts[key] ?? 0) + 1
                notReadyCounts[key] = polls
                inflight.remove(key)
                if polls >= maxNotReadyPolls {
                    abandonedFetches.insert(key)
                    logger.warning(
                        "module still incomplete after \(polls) polls component=\(request.componentTag) module=\(request.moduleId)"
                    )
                }
            case .transient(let reason):
                if attempt < 2 {
                    try? await Task.sleep(for: .seconds(1))
                    await performFetch(
                        request, attempt: attempt + 1, lifecycleID: lifecycleID)
                    return
                }
                recordFetchFailure(request, reason: reason)
            }
        } catch {
            guard isCurrentLifecycle(lifecycleID) else { return }
            if attempt < 2 {
                try? await Task.sleep(for: .seconds(1))
                await performFetch(
                    request, attempt: attempt + 1, lifecycleID: lifecycleID)
                return
            }
            recordFetchFailure(request, reason: "\(error)")
        }
    }

    private func isCurrentLifecycle(_ lifecycleID: UUID) -> Bool {
        !Task.isCancelled && started && self.lifecycleID == lifecycleID
    }

    private func recordFetchFailure(_ request: FetchRequest, reason: String) {
        let key = request.key
        let failureCount = (fetchFailureCounts[key] ?? 0) + 1
        fetchFailureCounts[key] = failureCount
        if failureCount >= maxFetchFailures {
            abandonedFetches.insert(key)
            logger.warning(
                "giving up on module after \(failureCount) failures component=\(request.componentTag) module=\(request.moduleId): \(reason)"
            )
        } else {
            // Reconciliation re-schedules this on its next pass.
            logger.warning(
                "module fetch failed (\(failureCount)/\(maxFetchFailures)) component=\(request.componentTag) module=\(request.moduleId): \(reason)"
            )
        }
        inflight.remove(key)
    }

    /// Fetches the module's resource manifest and every resource it lists.
    /// Mahiron serves both under the module's immutable version URL, so the
    /// bytes are content-addressed and safely cacheable by URLSession.
    private func fetchModuleFiles(_ request: FetchRequest) async throws -> [BMLModuleFile] {
        let headers = endpoint.headers
        let manifestData = try await Self.fetchDataBypassingCache(
            from: endpoint.moduleVersionURL(
                componentTag: request.componentTag, downloadId: request.downloadId,
                moduleId: request.moduleId, version: request.version),
            headers: headers)
        guard
            let manifest = try? JSONDecoder().decode(
                MahironModuleManifest.self, from: manifestData)
        else {
            throw ModuleFetchFailure.permanent("malformed module manifest")
        }
        guard !manifest.resources.isEmpty else {
            throw ModuleFetchFailure.permanent("module manifest has no resources")
        }

        let urls = manifest.resources.map { resource in
            endpoint.moduleResourceURL(
                componentTag: request.componentTag, downloadId: request.downloadId,
                moduleId: request.moduleId, version: request.version, resourceId: resource.id)
        }
        // Resource order is the broadcast entity order; keep it by index
        // rather than by completion order. A module can carry up to 256
        // resources, so keep only a few requests in flight at a time.
        var payloads: [Int: Data] = [:]
        let initialFetches = min(maxConcurrentResourceFetches, urls.count)
        try await withThrowingTaskGroup(of: (Int, Data).self) { group in
            var next = 0
            while next < initialFetches {
                let index = next
                let url = urls[index]
                group.addTask {
                    let data = try await Self.fetchData(from: url, headers: headers)
                    return (index, data)
                }
                next += 1
            }
            while let (index, data) = try await group.next() {
                payloads[index] = data
                guard next < urls.count else { continue }
                let pending = next
                let url = urls[pending]
                group.addTask {
                    let data = try await Self.fetchData(from: url, headers: headers)
                    return (pending, data)
                }
                next += 1
            }
        }
        return try manifest.resources.enumerated().map { index, resource in
            guard let data = payloads[index] else {
                throw ModuleFetchFailure.transient("missing resource \(resource.id)")
            }
            return BMLModuleFile(
                contentLocation: resource.contentLocation?.isEmpty == false
                    ? resource.contentLocation : nil,
                contentType: resource.contentType,
                dataBase64: data.base64EncodedString()
            )
        }
    }

    private nonisolated static func fetchData(from url: URL, headers: [String: String]) async throws
        -> Data
    {
        var urlRequest = URLRequest(url: url)
        for (field, value) in headers {
            urlRequest.setValue(value, forHTTPHeaderField: field)
        }
        return try await fetchData(for: urlRequest)
    }

    private nonisolated static func fetchDataBypassingCache(
        from url: URL, headers: [String: String]
    ) async throws -> Data {
        var urlRequest = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        for (field, value) in headers {
            urlRequest.setValue(value, forHTTPHeaderField: field)
        }
        urlRequest.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        return try await fetchData(for: urlRequest)
    }

    private nonisolated static func fetchData(for urlRequest: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.dataBroadcastShared.data(for: urlRequest)
        guard let http = response as? HTTPURLResponse else {
            throw ModuleFetchFailure.transient("invalid response")
        }
        switch http.statusCode {
        case 200...299:
            return data
        case 404:
            throw ModuleFetchFailure.permanent("unknown or superseded module generation")
        case 422:
            throw ModuleFetchFailure.permanent("module entity cannot be decoded")
        case 425:
            throw ModuleFetchFailure.notReady
        case 507:
            throw ModuleFetchFailure.permanent("module exceeds receiver resource limits")
        case 410:
            throw ModuleFetchFailure.transient("module evicted from cache")
        default:
            throw ModuleFetchFailure.transient("HTTP \(http.statusCode)")
        }
    }

    /// Safety net for delivery gaps: on a static carousel there is no further
    /// SSE event to re-trigger a module whose fetch failed, so a page waiting
    /// on it would show データ取得中 indefinitely. Periodically re-schedule
    /// every known complete module that hasn't been delivered yet (schedule()
    /// dedupes against delivered/inflight/abandoned, so passes are cheap
    /// no-ops in the steady state).
    private func startReconciliation(lifecycleID: UUID) {
        reconcileTask?.cancel()
        reconcileTask = Task { @MainActor [weak self] in
            while true {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self,
                    self.started, self.lifecycleID == lifecycleID
                else { return }
                self.reconcile()
            }
        }
    }

    private func reconcile() {
        for (key, module) in knownModules {
            guard module.complete else { continue }
            let fullKey = "\(key)/\(module.downloadId)/\(module.version)"
            guard !delivered.contains(fullKey), !inflight.contains(fullKey),
                !abandonedFetches.contains(fullKey)
            else { continue }
            guard let componentTag = key.split(separator: "/").first.flatMap({ Int($0) }) else {
                continue
            }
            logger.info(
                "reconcile: re-scheduling undelivered module component=\(componentTag) module=\(module.moduleId)"
            )
            schedule(componentTag: componentTag, module: module)
        }
    }

    // MARK: - Native -> Web

    private func sendProgramInfo(asInit: Bool) {
        let payload = programInfoProvider()
        let programInfoJSON = payload.flatMap { try? Self.jsonText(for: $0) } ?? "null"
        if asInit {
            let postalCodeJSON = postalCode.map(Self.jsonEscapedString) ?? "null"
            post(
                #"{"type":"init","programInfo":\#(programInfoJSON),"postalCode":\#(postalCodeJSON)}"#
            )
        } else {
            post(#"{"type":"programInfo","programInfo":\#(programInfoJSON)}"#)
        }
    }

    private func postSSE(event: String, jsonData: String) {
        let escapedEvent = Self.jsonEscapedString(event)
        post(#"{"type":"sse","event":\#(escapedEvent),"data":\#(jsonData)}"#)
    }

    private func postModuleResources(_ request: FetchRequest, files: [BMLModuleFile]) {
        let payload = BMLModuleResourcesPayload(
            componentTag: request.componentTag,
            moduleId: request.moduleId,
            downloadId: request.downloadId,
            version: request.version,
            files: files
        )
        guard let json = try? Self.jsonText(for: payload) else {
            logger.warning(
                "failed to encode module resources component=\(request.componentTag) module=\(request.moduleId)"
            )
            return
        }
        post(json)
    }

    /// Sends an ARIB key event (see AribKeyCode in
    /// web-bml/client/content.ts) to the BML browser.
    func sendKey(down: Bool, aribKeyCode: Int) {
        post(#"{"type":"key","action":"\#(down ? "down" : "up")","aribKeyCode":\#(aribKeyCode)}"#)
    }

    func submitInput(_ value: String, requestId: Int) {
        guard inputRequest?.id == requestId else { return }
        inputRequest = nil
        post(
            #"{"type":"inputResult","requestId":\#(requestId),"value":\#(Self.jsonEscapedString(value))}"#
        )
    }

    func cancelInput(requestId: Int) {
        guard inputRequest?.id == requestId else { return }
        inputRequest = nil
        post(#"{"type":"inputCancel","requestId":\#(requestId)}"#)
    }

    private func post(_ json: String) {
        guard isReady else {
            pendingMessages.append(json)
            return
        }
        evaluate(json)
    }

    private func flushPendingMessages() {
        let messages = pendingMessages
        pendingMessages.removeAll()
        for json in messages {
            evaluate(json)
        }
    }

    private func evaluate(_ json: String) {
        webView.evaluateJavaScript("window.kiririnBML.onNativeMessage(\(json))") {
            [weak self] _, error in
            if let error {
                self?.logger.warning(
                    "evaluateJavaScript failed: \(error) (payload prefix: \(json.prefix(120)))")
            }
        }
    }

    private static func jsonText<T: Encodable>(for value: T) throws -> String {
        let data = try JSONEncoder().encode(value)
        return String(decoding: data, as: UTF8.self)
    }

    private static func jsonEscapedString(_ string: String) -> String {
        let data = (try? JSONEncoder().encode(string)) ?? Data("\"\"".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Web -> Native

    fileprivate func handleBridgeMessage(_ body: [String: Any]) {
        guard let type = body["type"] as? String else { return }
        switch type {
        case "ready":
            logger.info("BML web bundle ready (flushing \(pendingMessages.count) pending messages)")
            isReady = true
            flushPendingMessages()
        case "tune":
            guard let request = BMLTuneRequest(bridgeMessage: body) else {
                logger.warning("invalid BML tune request")
                return
            }
            tuneHandler(request)
        case "setMainAudioStream":
            guard let request = BMLAudioStreamRequest(bridgeMessage: body) else {
                logger.warning("invalid BML setMainAudioStream request")
                return
            }
            logger.info(
                "BML setMainAudioStream: componentId=\(request.componentId) channelId=\(String(describing: request.channelId)) pid=\(String(describing: request.pid)) index=\(String(describing: request.audioIndex))"
            )
            audioStreamHandler(request)
        case "layoutRects":
            guard let layoutRects = Self.parseLayoutRects(from: body) else {
                logger.warning("invalid BML layoutRects message")
                return
            }
            stageRect = layoutRects.stage
            videoRect = layoutRects.video
            if let stageRect, let videoRect {
                logger.info("BML layoutRects: stage=\(stageRect) video=\(videoRect)")
            } else {
                logger.info("BML layout rect cleared by layoutRects")
            }
        case "invisible":
            let nextValue = (body["value"] as? Bool) ?? false
            logger.debug(
                "BML invisible msg: \(nextValue) (current=\(isInvisible) presented=\(hasPresentedDocument))"
            )
            // 文書遷移中のtrue→falseでちらつかないよう少し待ってから反映する。
            invisibleUpdateTask?.cancel()
            invisibleUpdateTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, let self else { return }
                if self.isInvisible != nextValue {
                    self.isInvisible = nextValue
                    self.logger.info("BML invisible: \(nextValue)")
                }
                self.logger.debug(
                    "BML presentation state: status=\(String(describing: self.status)) invisible=\(self.isInvisible) presented=\(self.hasPresentedDocument) contentVisible=\(self.isContentVisible)"
                )
            }
        case "receiving":
            receivingClearTask?.cancel()
            receivingClearTask = nil
            if (body["value"] as? Bool) ?? false {
                isReceiving = true
            } else {
                // Hold briefly before clearing so back-to-back fetches don't
                // flicker the データ取得中 badge.
                receivingClearTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(300))
                    guard !Task.isCancelled else { return }
                    self?.isReceiving = false
                }
            }
        case "networking":
            networkingClearTask?.cancel()
            networkingClearTask = nil
            if (body["value"] as? Bool) ?? false {
                isNetworking = true
            } else {
                // receivingと同様、連続するリクエストでバッジがちらつかない
                // よう少し保持してから消す。
                networkingClearTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(300))
                    guard !Task.isCancelled else { return }
                    self?.isNetworking = false
                }
            }
        case "usedKeyList":
            usedKeyGroups = Set((body["groups"] as? [String]) ?? [])
            logger.info("BML usedKeyList: \(usedKeyGroups.sorted())")
        case "storageChanged":
            guard let key = body["key"] as? String else {
                logger.warning("invalid BML storageChanged message")
                return
            }
            DataBroadcastSettings.setWebStorageItem(key: key, value: body["value"] as? String)
        case "inputRequest":
            guard let requestId = body["requestId"] as? Int,
                let characterType = body["characterType"] as? String,
                let maxLength = body["maxLength"] as? Int,
                let value = body["value"] as? String,
                let inputMode = body["inputMode"] as? String,
                let multiline = body["multiline"] as? Bool
            else {
                logger.warning("invalid BML input request")
                return
            }
            inputRequest = InputRequest(
                id: requestId,
                characterType: characterType,
                allowedCharacters: body["allowedCharacters"] as? String,
                maxLength: maxLength,
                value: value,
                isSecure: inputMode == "password",
                isMultiline: multiline
            )
        case "inputCancelled":
            guard let requestId = body["requestId"] as? Int,
                inputRequest?.id == requestId
            else { return }
            inputRequest = nil
        case "error":
            logger.warning("BML error: \(body["message"] as? String ?? "unknown")")
        case "log":
            logger.debug("[bml] \(body["message"] as? String ?? "")")
        case "loaded":
            // 文書がひとつでも提示された。以降はコンテンツのinvisibleだけで
            // 合成可否が決まる。
            hasPresentedDocument = true
            isAwaitingPresentation = false
            logger.info(
                "BML loaded: \(body["width"] as? Double ?? 0)x\(body["height"] as? Double ?? 0) profile=\(body["profile"] as? String ?? "?")"
            )
        default:
            break
        }
    }

    private static func parseLayoutRects(from body: [String: Any]) -> LayoutRects? {
        guard let stageX = body["stageX"] as? Double,
            let stageY = body["stageY"] as? Double,
            let stageWidth = body["stageWidth"] as? Double,
            let stageHeight = body["stageHeight"] as? Double,
            let videoX = body["videoX"] as? Double,
            let videoY = body["videoY"] as? Double,
            let videoWidth = body["videoWidth"] as? Double,
            let videoHeight = body["videoHeight"] as? Double,
            [
                stageX, stageY, stageWidth, stageHeight,
                videoX, videoY, videoWidth, videoHeight,
            ].allSatisfy(\.isFinite)
        else { return nil }

        return LayoutRects(
            stage: layoutRect(
                x: stageX, y: stageY, width: stageWidth, height: stageHeight),
            video: layoutRect(
                x: videoX, y: videoY, width: videoWidth, height: videoHeight)
        )
    }

    private static func layoutRect(x: Double, y: Double, width: Double, height: Double) -> CGRect? {
        guard width > 0, height > 0 else { return nil }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    // MARK: - WebView construction

    // WKWebView copies its configuration at init time; registering the
    // message handler on `webView.configuration` afterwards can silently do
    // nothing. Build the content controller into the configuration BEFORE
    // creating the web view (same order as PluginOverlayView).
    private static func makeWebView(
        messageHandler: WKScriptMessageHandler, allowsInternetAccess: Bool
    ) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(
            BMLURLSchemeHandler(allowsInternetAccess: allowsInternetAccess),
            forURLScheme: BMLURLSchemeHandler.scheme)
        let contentController = WKUserContentController()
        contentController.add(messageHandler, name: "bml")
        // BMLBrowserはバンドルスクリプト評価時(initメッセージより前)に生成
        // されるので、生成時点で確定していなければならない設定はここで
        // atDocumentStartに注入する - web/bml/src/index.tsが参照。
        contentController.addUserScript(
            WKUserScript(
                source: "window.kiririnBMLConfig = { internetAccess: \(allowsInternetAccess) };",
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true))
        // kiririn-bml://オリジンのlocalStorageはWebKitがディスク永続化しない
        // ため、ネイティブ側ミラー(dataBroadcast.webStorage)が正。バンドル
        // スクリプトより先(atDocumentStart)にミラー内容でシードし直す。
        contentController.addUserScript(
            WKUserScript(
                source: Self.storageSeedScript(
                    snapshot: DataBroadcastSettings.webStorage()),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true))
        config.userContentController = contentController
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isInspectable = true
        #if os(macOS)
            webView.setValue(false, forKey: "drawsBackground")
        #else
            webView.isOpaque = false
            webView.backgroundColor = .clear
            webView.scrollView.backgroundColor = .clear
            webView.scrollView.isScrollEnabled = false
            webView.scrollView.contentInsetAdjustmentBehavior = .never
        #endif
        return webView
    }

    /// ミラーの内容でlocalStorageを丸ごと置き換えるスクリプト。clear()して
    /// から書き戻すことで、WebKit側にセッション内で残った値とミラーの不整合
    /// (削除済みキーの復活など)を防ぎ、ミラーを単一の正とする。
    /// JSONはES2019以降JavaScriptの完全なサブセットなのでリテラル埋め込みで安全。
    static func storageSeedScript(snapshot: [String: String]) -> String {
        let entriesJSON: String =
            (try? JSONSerialization.data(withJSONObject: snapshot))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return """
            try {
                localStorage.clear();
                const entries = \(entriesJSON);
                for (const key of Object.keys(entries)) {
                    localStorage.setItem(key, entries[key]);
                }
            } catch (e) {}
            """
    }

    private func loadContent() {
        guard let url = BMLURLSchemeHandler.contentURL,
            BMLURLSchemeHandler.resourceURL(for: url) != nil
        else {
            logger.error("BML web bundle not found in app bundle (run setup.sh)")
            status = .failed("Webバンドルが見つかりません")
            return
        }
        webView.load(URLRequest(url: url))
    }
    deinit {
        let webView = self.webView
        Task { @MainActor in
            let contentController = webView.configuration.userContentController
            contentController.removeScriptMessageHandler(forName: "bml")
            contentController.removeAllUserScripts()
        }
    }
}

/// `WKUserContentController` retains its message handlers strongly; this
/// proxy breaks the cycle back to `DataBroadcastSession`, which itself owns
/// the `WKWebView` (and therefore the content controller). Mirrors
/// PluginOverlayView's `LeakAversionScriptMessageHandler`.
private final class LeakAversionBMLMessageHandler: NSObject, WKScriptMessageHandler {
    weak var session: DataBroadcastSession?

    nonisolated func userContentController(
        _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
    ) {
        Task { @MainActor [weak self] in
            guard let self, let body = message.body as? [String: Any] else { return }
            self.session?.handleBridgeMessage(body)
        }
    }
}
