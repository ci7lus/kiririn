import Foundation
import KirinoPlayer
import Logging
import WebKit

#if os(macOS)
    import AppKit
#elseif os(iOS)
    import UIKit
#endif

struct DataBroadcastCaptureSnapshot {
    let image: CGImage
    let layout: DataBroadcastCaptureLayout
}

/// 再生セッションのデータ放送表示と入力を管理する。VLCではサーバーのSSEと
/// 資源取得、KirinoPlayerではBMLまたはARIB HTML5の取得と描画を管理する。
@MainActor
@Observable
final class DataBroadcastSession {
    private struct LayoutRects: Equatable {
        let stage: CGRect?
        let video: CGRect?
    }

    struct InputRequest: Identifiable, Equatable {
        // ページの再読み込みでJavaScript側のIDが再利用されるため、入力画面では要求ごとにUUIDを使う。
        let id = UUID()
        let bridgeRequestID: Int
        let characterType: String
        let maxLength: Int
        let value: String
        let isSecure: Bool
    }

    enum Status: Equatable {
        case idle
        case connecting
        case active
        case unsupported
        case failed(String)
    }

    private(set) var status: Status = .idle
    private let bmlLayout = DataBroadcastLayout(LayoutRects(stage: nil, video: nil))
    var backgroundColorRGB: UInt32? { mmtHost?.backgroundColorRGB }
    var hidesVideo: Bool { mmtHost?.isVideoVisible == false }
    /// コンテンツのbody@invisible。文書が提示されるまでは「非提示」が正しい
    /// 初期値なのでtrueから始める(falseで始めると提示直前に一瞬合成される)。
    private(set) var isInvisible = true
    /// 文書がひとつでも提示されたか。BMLエンジン起動前は合成しない。
    private var hasPresentedDocument = false
    private(set) var isDocumentReady = false
    /// web-bmlが番組情報または放送モジュールの取得を待っている間はtrue。
    private var isReceiving = false
    /// 実機の「通信中...」に相当。通信コンテンツのHTTP GET/POSTが進行中の
    /// あいだtrue (web-bmlのIndicator.setNetworkingGet/PostStatus由来)。
    private var isNetworking = false
    private var bmlKeyGroups: Set<String> = []
    var usedKeyGroups: Set<String> {
        if mmtHost != nil { return ["basic", "data-button", "numeric-tuning"] }
        return hybridcastHost.webView == nil
            ? bmlKeyGroups : ["basic", "data-button", "numeric-tuning"]
    }
    private(set) var inputRequest: InputRequest?
    var isTextInputEnabled = true {
        didSet {
            if !isTextInputEnabled, let request = inputRequest {
                cancelInput(requestId: request.id)
            }
        }
    }
    private var presentationControl = DataBroadcastPresentationControl()
    private var dataButtonRequestID: UUID?
    private var audioOutput: (volume: Float, isMuted: Bool) = (100, false)
    private var receivingClearTask: Task<Void, Never>?
    private var networkingClearTask: Task<Void, Never>?
    private var invisibleUpdateTask: Task<Void, Never>?
    private var closeResponseTask: Task<Void, Never>?
    private var loadedPage: UInt64 = 0
    private var reloadLimit = BMLBrowserReloadLimit()
    private let bmlWebView: WKWebView
    var webView: WKWebView { mmtHost?.webView ?? hybridcastHost.webView ?? bmlWebView }
    var isHybridcastActive: Bool { hybridcastHost.webView != nil }
    var isInputActive: Bool { isHybridcastActive || status == .active }

    private let hybridcast = HybridcastSession()
    private let hybridcastHost = HybridcastHTMLHost()
    private var hybridcastPlayback: HybridcastPlayback?
    private var hybridcastScope: HybridcastPlayback.Scope?
    private var hybridcastObservation: Task<Void, Never>?
    private var hybridcastEvents: Task<Void, Never>?
    private var resumeBMLAfterHybridcast = false
    private var returningBML: HybridcastHTMLHost.BMLReturn?
    private var bmlPageSeed: WKUserScript?
    private let canUseHybridcast: () -> Bool
    private var mmtHost: MMTDataBroadcastHost?
    private var isDVRPlayback = false
    private var kirinoStartupTask: Task<Void, Never>?

    // プラグインはMMTのWebViewの外にある余白も含めてプレイヤー全体に重なる。
    var playerSize: CGSize = .zero
    var displayBounds: CGRect {
        guard mmtHost != nil, playerSize.width > 0, playerSize.height > 0 else {
            return webView.bounds
        }
        return CGRect(origin: .zero, size: playerSize)
    }
    var stageRect: CGRect? {
        mmtHost?.displayLayout.stageFrame(in: displayBounds) ?? bmlLayout.value.stage
    }
    var videoRect: CGRect? {
        if let mmtHost, let stageRect { return mmtHost.displayLayout.videoFrame(in: stageRect) }
        return webVideoRect
    }

    func stageFrame(in surface: CGRect) -> CGRect {
        mmtHost?.displayLayout.stageFrame(in: surface) ?? surface
    }

    func videoFrame(in stage: CGRect) -> CGRect {
        if let mmtHost { return mmtHost.displayLayout.videoFrame(in: stage) }
        let size = webView.bounds.size
        guard let rect = webVideoRect, size.width > 0, size.height > 0 else { return stage }
        let scaleX = stage.width / size.width
        let scaleY = stage.height / size.height
        return CGRect(
            x: stage.minX + rect.minX * scaleX, y: stage.minY + rect.minY * scaleY,
            width: rect.width * scaleX, height: rect.height * scaleY)
    }

    private var webVideoRect: CGRect? {
        hybridcastHost.webView == nil ? bmlLayout.value.video : hybridcastHost.videoRect
    }

    func captureLayout(outputHeight: CGFloat) -> DataBroadcastCaptureLayout? {
        guard
            let stageRect = mmtHost?.webView?.bounds ?? hybridcastHost.webView?.bounds
                ?? bmlLayout.value.stage
        else { return nil }
        return DataBroadcastCaptureLayout(
            sourceFrame: stageRect,
            videoFrame: mmtHost?.displayLayout.videoFrame(in: stageRect) ?? webVideoRect
                ?? stageRect,
            outputHeight: outputHeight,
            backgroundColorRGB: backgroundColorRGB,
            hidesVideo: hidesVideo
        )
    }

    private var canStartDataBroadcast: Bool {
        status == .active && isDocumentReady && !isReceiving && !isNetworking
    }

    var canPressDataButton: Bool {
        if let mmtHost { return mmtHost.canPressDataButton }
        if hybridcastHost.webView != nil { return true }
        switch status {
        case .idle, .unsupported, .failed:
            return false
        case .connecting, .active:
            return presentationControl.canPressDataButton(
                isReady: canStartDataBroadcast, isDocumentDisplayable: isBMLDocumentDisplayable)
        }
    }

    /// 操作中の二重押下を防いでいる間は、リモコンの表示を切り替えない。
    var dataButtonStatusText: String? {
        guard !canPressDataButton else { return nil }
        if mmtHost != nil && isDVRPlayback { return "利用不可" }
        switch status {
        case .unsupported: return "非対応"
        case .failed: return "利用不可"
        case .idle, .connecting: return "準備中"
        case .active:
            return canStartDataBroadcast ? nil : "準備中"
        }
    }

    private var isBMLDocumentDisplayable: Bool {
        hasPresentedDocument && !isInvisible
    }

    var isContentVisible: Bool {
        if let mmtHost { return mmtHost.isVisible }
        return hybridcastHost.webView != nil
            || (isBMLDocumentDisplayable && !presentationControl.isHiddenByUser)
    }

    var receivingIndicator: BMLReceivingIndicator? {
        guard mmtHost == nil, !isHybridcastActive, status == .active || status == .connecting
        else { return nil }
        return BMLReceivingIndicator.current(
            request: presentationControl.presentationRequest, isContentVisible: isContentVisible,
            isReceiving: isReceiving, isNetworking: isNetworking)
    }

    /// 連続取得に備えた終了後の300msは、表示済みの案内だけを残す。
    var isWaitingForData: Bool {
        (isReceiving && receivingClearTask == nil) || (isNetworking && networkingClearTask == nil)
    }

    func pressDataButton() {
        if let mmtHost {
            mmtHost.pressDataButton()
            return
        }
        if hybridcastHost.webView != nil {
            hybridcastHost.dismiss()
            return
        }
        guard canPressDataButton else { return }
        let action = presentationControl.pressDataButton(
            isReady: canStartDataBroadcast, isDocumentDisplayable: isBMLDocumentDisplayable)
        switch action {
        case .sendDataButton:
            logger.info("BML data button pressed (presented=\(hasPresentedDocument))")
            refreshAudioOutput()
            sendDataButton()
        case .sendCloseKey:
            logger.info("BML data button sent to close the content")
            clearHybridcast()
            sendCloseKey()
        case .hide:
            clearHybridcast()
            hideLocally()
        case .restore:
            refreshAudioOutput()
            logger.info("BML retained display restored")
        case nil:
            break
        }
    }

    private func hideLocally() {
        if let request = inputRequest {
            cancelInput(requestId: request.id)
        }
        refreshAudioOutput()
        logger.info("BML display hidden locally")
    }

    private func sendDataButton() {
        deliverDataButton { [weak self] accepted in
            guard let self else { return }
            self.presentationControl.finishActivation(accepted: accepted)
            self.refreshAudioOutput()
        }
    }

    /// 閉じる操作はコンテンツへ渡し、文書が反応しないときだけ受信機側で隠す。
    private func sendCloseKey() {
        closeResponseTask?.cancel()
        deliverDataButton { [weak self] accepted in
            guard let self else { return }
            guard accepted else {
                self.finishClose(contentResponded: false)
                return
            }
            self.closeResponseTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self?.finishClose(contentResponded: false)
            }
        }
    }

    private func finishClose(contentResponded: Bool) {
        closeResponseTask?.cancel()
        closeResponseTask = nil
        let wasHidden = presentationControl.isHiddenByUser
        presentationControl.finishClose(contentResponded: contentResponded)
        if !wasHidden && presentationControl.isHiddenByUser {
            hideLocally()
        }
    }

    private func deliverDataButton(_ completion: @escaping @MainActor (Bool) -> Void) {
        let requestID = UUID()
        dataButtonRequestID = requestID
        bmlWebView.evaluateJavaScript(#"window.kiririnBML.onNativeMessage({"type":"dataButton"})"#)
        {
            [weak self] value, error in
            let accepted = error == nil && (value as? Bool) == true
            let errorMessage = error.map { String(describing: $0) }
            Task { @MainActor [weak self] in
                guard let self, self.dataButtonRequestID == requestID else { return }
                self.dataButtonRequestID = nil
                completion(accepted)
                self.logger.debug("BML data button accepted: \(accepted)")
                if let errorMessage {
                    self.logger.warning("BML data button delivery failed: \(errorMessage)")
                }
            }
        }
    }

    func takeCaptureSnapshot(layout: DataBroadcastCaptureLayout) async
        -> DataBroadcastCaptureSnapshot?
    {
        let image: CGImage? = await withCheckedContinuation { continuation in
            let configuration = WKSnapshotConfiguration()
            configuration.rect = layout.sourceFrame
            webView.takeSnapshot(with: configuration) { image, _ in
                #if os(macOS)
                    let cgImage = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                #else
                    let cgImage = image?.cgImage
                #endif
                continuation.resume(returning: cgImage)
            }
        }
        guard let image,
            await Task.detached(
                priority: .userInitiated,
                operation: { CaptureService.hasVisibleContent(in: image) }
            ).value
        else { return nil }

        return DataBroadcastCaptureSnapshot(image: image, layout: layout)
    }

    private let endpoint: DataBroadcastEndpoint?
    private var kirinoSource: KirinoDataBroadcastSource?
    /// Completes when the previous source has disabled its broadcast request.
    private var kirinoRelease: Task<Void, Never>?
    private let allowsBMLInternetAccess: Bool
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
        endpoint: DataBroadcastEndpoint? = nil,
        canUseHybridcast: @escaping () -> Bool = { false },
        programInfoProvider: @escaping () -> BMLProgramInfoPayload?,
        tuneHandler: @escaping (BMLTuneRequest) -> Void,
        audioStreamHandler: @escaping (BMLAudioStreamRequest) -> Void
    ) {
        let allowsBMLInternetAccess = DataBroadcastSettings.internetAccessEnabled()
        self.endpoint = endpoint
        self.allowsBMLInternetAccess = allowsBMLInternetAccess
        self.canUseHybridcast = canUseHybridcast
        self.programInfoProvider = programInfoProvider
        self.tuneHandler = tuneHandler
        self.audioStreamHandler = audioStreamHandler
        let proxy = LeakAversionBMLMessageHandler()
        let hybridcastProxy = HybridcastBMLMessageHandler()
        self.scriptMessageProxy = proxy
        self.bmlWebView = Self.makeWebView(
            messageHandler: proxy, hybridcastHandler: hybridcastProxy,
            allowsInternetAccess: allowsBMLInternetAccess)
        proxy.session = self
        hybridcastProxy.session = self
        hybridcastHost.onClose = { [weak self] returning in
            self?.closeHybridcast(returning: returning)
        }
        hybridcastHost.onReceiverDocumentChange = { [weak self] receipt in
            self?.observeHybridcastEvents(receipt: receipt)
        }
        bmlWebView.navigationDelegate = proxy
        loadContent()
    }

    // MARK: - Lifecycle

    private var fallbackKirinoAccess: PlaybackSession?

    func setDVRPlayback(_ enabled: Bool, access: PlaybackSession) {
        guard isDVRPlayback != enabled else { return }
        isDVRPlayback = enabled
        if enabled {
            mmtHost?.stop()
        } else {
            mmtHost?.start(access, recording: false)
        }
    }

    func startKirino(_ access: PlaybackSession) {
        kirinoStartupTask?.cancel()
        kirinoStartupTask = Task { [weak self] in
            let input = await access.inputInformation()
            guard let self, !Task.isCancelled else { return }
            self.logger.info(
                "Kirino data broadcast input: state=\(input.state) format=\(String(describing: input.format?.inner))"
            )
            if input.format?.inner == .mmt {
                guard self.mmtHost == nil else { return }
                self.kirinoStartupTask = nil
                self.stopInput(detachWebBridge: false)
                let host = MMTDataBroadcastHost()
                self.mmtHost = host
                self.started = true
                host.programInfoProvider = self.programInfoProvider
                host.onStatus = { [weak self, weak host] status in
                    guard let self, self.mmtHost === host else { return }
                    self.status = status
                    self.isDocumentReady = host?.isReady == true
                }
                if !self.isDVRPlayback {
                    host.start(access, recording: input.capabilities?.finite == true)
                }
            } else {
                self.startKirinoBML(access)
            }
        }
    }

    private func startKirinoBML(_ access: PlaybackSession) {
        attachHybridcast(access)
        if endpoint != nil {
            fallbackKirinoAccess = access
            if status == .unsupported {
                startKirinoFallback()
            } else if case .failed = status {
                startKirinoFallback()
            } else {
                startIfIdle()
            }
            return
        }
        startKirinoInput(access)
    }

    private func startKirinoFallback() {
        guard let access = fallbackKirinoAccess else { return }
        let returning = returningBML
        fallbackKirinoAccess = nil
        stopInput(detachWebBridge: false)
        returningBML = returning
        resumeBMLAfterHybridcast = returning != nil
        resetKirinoContent()
        logger.info("Mahiron BML stream unavailable; switching to KirinoPlayer input")
        attachHybridcast(access)
        startKirinoInput(access)
    }

    private func startKirinoInput(_ access: PlaybackSession) {
        guard !started else { return }
        started = true
        status = .connecting
        presentationControl.awaitInitialProfile()
        refreshAudioOutput()
        sendProgramInfo(asInit: true)
        kirinoSource = KirinoDataBroadcastSource(
            access: access,
            send: { [weak self] message in
                self?.post(#"{"type":"broadcast","message":\#(message)}"#)
            },
            reset: { [weak self] in self?.resetKirinoContent() },
            setAvailable: { [weak self] state in
                guard let self else { return }
                let status: Status
                switch state {
                case .available: status = .active
                case .absent, .unsupported: status = .unsupported
                case .limited: status = .failed("データ放送の読み込み上限に達しました")
                default: status = .connecting
                }
                if self.status != status {
                    self.logger.info(
                        "BML availability: \(state) status=\(self.status) -> \(status) presented=\(self.hasPresentedDocument)"
                    )
                    self.status = status
                }
                self.resumeBMLIfReady()
            },
            setInitialProfile: { [weak self] isOneSeg in
                guard let self, self.presentationControl.mode == .awaitingProfile else { return }
                self.presentationControl.resolveInitialProfile(isOneSeg: isOneSeg)
                self.refreshAudioOutput()
            },
            isReady: { [weak self] in self?.isReady == true }, after: kirinoRelease)
        kirinoSource?.start()
    }

    private func resetKirinoContent() {
        receivingClearTask?.cancel()
        receivingClearTask = nil
        networkingClearTask?.cancel()
        networkingClearTask = nil
        invisibleUpdateTask?.cancel()
        invisibleUpdateTask = nil
        closeResponseTask?.cancel()
        closeResponseTask = nil
        isReceiving = false
        isNetworking = false
        pendingMessages.removeAll()
        isReady = false
        isInvisible = true
        hasPresentedDocument = false
        isDocumentReady = false
        dataButtonRequestID = nil
        presentationControl.reset()
        presentationControl.awaitInitialProfile()
        refreshAudioOutput()
        bmlKeyGroups.removeAll()
        inputRequest = nil
        loadContent()
        sendProgramInfo(asInit: true)
    }

    /// Starts the SSE subscription if not already started. Idempotent -
    /// callers don't need to track whether they've already called this.
    func startIfIdle() {
        guard endpoint != nil else { return }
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
        stopInput(detachWebBridge: true)
    }

    private func stopInput(detachWebBridge: Bool) {
        kirinoStartupTask?.cancel()
        kirinoStartupTask = nil
        mmtHost?.stop()
        mmtHost = nil
        clearHybridcast(resetPage: true)
        kirinoRelease = hybridcastPlayback?.stop(after: kirinoRelease) ?? kirinoRelease
        hybridcastPlayback = nil
        resumeBMLAfterHybridcast = false
        returningBML = nil
        fallbackKirinoAccess = nil
        if let kirinoSource { kirinoRelease = kirinoSource.stop() }
        kirinoSource = nil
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
        closeResponseTask?.cancel()
        closeResponseTask = nil
        bmlLayout.reset(to: LayoutRects(stage: nil, video: nil))
        isInvisible = true
        hasPresentedDocument = false
        isDocumentReady = false
        dataButtonRequestID = nil
        presentationControl.reset()
        bmlKeyGroups.removeAll()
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
        bmlWebView.stopLoading()
        if detachWebBridge {
            scriptMessageProxy.session = nil
            let controller = bmlWebView.configuration.userContentController
            controller.removeScriptMessageHandler(forName: "bml")
            controller.removeScriptMessageHandler(forName: "hybridcastAIT")
        }
        status = .idle
    }

    /// Call when the app's own program/EPG state changes for the currently
    /// tuned service (see PlayerState.refreshProgramInfo). web-bml has no
    /// internal recovery if a ProgramInfoMessage never arrives at all, but
    /// re-sending on every program change is what drives its
    /// DataEventChanged-adjacent relaunch behavior for program boundaries.
    func refreshProgramInfo() {
        if let mmtHost {
            mmtHost.refreshProgramInfo()
            return
        }
        guard started else { return }
        sendProgramInfo(asInit: false)
    }

    func setAudioOutput(volume: Float, isMuted: Bool) {
        audioOutput = (volume, isMuted)
        refreshAudioOutput()
    }

    private func refreshAudioOutput() {
        let isMuted = audioOutput.isMuted || presentationControl.isAudioSuppressed
        post(
            #"{"type":"audioOutput","volume":\#(audioOutput.volume),"muted":\#(isMuted)}"#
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
        guard let endpoint else { return }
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
        guard let endpoint else { return }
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
                    self.startKirinoFallback()
                } else {
                    self.maybeReconnect(reason: "stream ended", lifecycleID: lifecycleID)
                }
            } catch is CancellationError {
                // Expected on stop()/teardown.
            } catch let SSEClientError.httpError(statusCode) where statusCode == 404 {
                guard let self, self.started, self.lifecycleID == lifecycleID else { return }
                logger.info("data-broadcast events not supported (404)")
                self.status = .unsupported
                self.startKirinoFallback()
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
            startKirinoFallback()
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
        guard let endpoint else { throw ModuleFetchFailure.permanent("SSE endpoint unavailable") }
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
        hybridcastHost.updateProgram(payload)
        let programInfoJSON = payload.flatMap { try? Self.jsonText(for: $0) } ?? "null"
        if asInit {
            let postalCodeJSON =
                DataBroadcastSettings.postalCode().map(Self.jsonEscapedString) ?? "null"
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
    func acceptsKey(_ key: ARIBRemoteKey) -> Bool {
        if let mmtHost { return mmtHost.acceptsKey(key) }
        return hybridcastHost.webView == nil || hybridcastHost.acceptsKey(key)
    }

    func sendKey(down: Bool, aribKeyCode: Int) {
        if let mmtHost {
            mmtHost.sendKey(down: down, aribKeyCode: aribKeyCode)
            return
        }
        if hybridcastHost.webView != nil {
            guard canUseHybridcast(), DataBroadcastSettings.internetAccessEnabled() else {
                invalidateHybridcastPlayback()
                return
            }
            hybridcastHost.sendKey(down: down, aribKeyCode: aribKeyCode)
            return
        }
        post(#"{"type":"key","action":"\#(down ? "down" : "up")","aribKeyCode":\#(aribKeyCode)}"#)
    }

    func submitInput(_ value: String, requestId: InputRequest.ID) {
        guard let bridgeRequestID = takeInputRequest(id: requestId) else { return }
        post(
            #"{"type":"inputResult","requestId":\#(bridgeRequestID),"value":\#(Self.jsonEscapedString(value))}"#
        )
    }

    func cancelInput(requestId: InputRequest.ID) {
        guard let bridgeRequestID = takeInputRequest(id: requestId) else { return }
        post(#"{"type":"inputCancel","requestId":\#(bridgeRequestID)}"#)
    }

    private func takeInputRequest(id: InputRequest.ID) -> Int? {
        guard let request = inputRequest, request.id == id else { return nil }
        inputRequest = nil
        return request.bridgeRequestID
    }

    private func post(_ json: String) {
        guard hybridcastHost.webView == nil else { return }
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
        bmlWebView.evaluateJavaScript("window.kiririnBML.onNativeMessage(\(json))") {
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

    private func attachHybridcast(_ access: PlaybackSession) {
        guard hybridcastPlayback?.access !== access else { return }
        if let previous = hybridcastPlayback {
            clearHybridcast()
            kirinoRelease = previous.stop(after: kirinoRelease)
            hybridcastPlayback = nil
        }
        guard let program = programInfoProvider(),
            let onid = program.originalNetworkId.flatMap(UInt16.init(exactly:)),
            let sid = program.serviceId.flatMap(UInt16.init(exactly:)),
            (0x7880...0x7fe8).contains(onid)
        else { return }
        let transport = program.transportStreamId.flatMap(UInt16.init(exactly:))
        hybridcastPlayback = HybridcastPlayback(
            access: access, service: .init(network: onid, transport: transport, id: sid),
            canPlay: { [weak self] in
                self?.canUseHybridcast() == true && DataBroadcastSettings.internetAccessEnabled()
            },
            existingCollector: { [weak self] in self?.kirinoSource != nil }, after: kirinoRelease)
        if isReady { postHybridcastAvailability() }
    }

    private func postHybridcastAvailability() {
        let enabled =
            HybridcastHTMLHost.supportsPhaseZero && hybridcastPlayback != nil && canUseHybridcast()
            && DataBroadcastSettings.internetAccessEnabled()
        evaluate(#"{"type":"hybridcastAvailability","enabled":\#(enabled)}"#)
    }

    fileprivate func handleHybridcastMessage(_ body: [String: Any], pageURL: URL?) async -> Any {
        guard let pageURL, pageURL.scheme == BMLURLSchemeHandler.contentURL?.scheme,
            pageURL.host == BMLURLSchemeHandler.contentURL?.host,
            pageURL.path == BMLURLSchemeHandler.contentURL?.path,
            BMLPageIdentity.page(of: pageURL) == loadedPage,
            let document = body["document"] as? UInt64, document > 0,
            let operation = body["operation"] as? String,
            hybridcastHost.webView == nil
        else { return NSNull() }
        if operation == "document" {
            hybridcast.beginDocument(document)
            return 1
        }
        let page = loadedPage
        guard hybridcast.accepts(document: document),
            let uri = body["uri"] as? String, let reference = HybridcastAITReference(uri),
            let playback = hybridcastPlayback, let scope = await playback.scope(),
            page == loadedPage, hybridcast.accepts(document: document),
            hybridcastPlayback === playback, hybridcastHost.webView == nil
        else { return NSNull() }
        if hybridcastScope != scope {
            hybridcast.invalidate()
            hybridcastScope = scope
        }
        let load: HybridcastSession.Load = { try await playback.load(reference, in: scope) }
        switch operation {
        case "prefetch":
            return hybridcast.prefetch(document: document, uri: uri, load: load).bridgeValue
        case "query":
            return hybridcast.query(document: document, uri: uri).bridgeValue
        case "launch":
            guard !presentationControl.isHiddenByUser,
                presentationControl.mode != .awaitingCloseResponse,
                let organization = body["organization"] as? String,
                let application = body["application"] as? String
            else { return NSNull() }
            let reply = await hybridcast.launch(
                document: document, organization: organization, application: application,
                load: load,
                present: { [weak self, playback] application, validate in
                    let storage = await playback.receiverStorage(in: scope)
                    guard let self, await playback.scope() == scope, await validate() else {
                        return false
                    }
                    let receiver = HybridcastReceiverSnapshot(
                        originalNetworkID: playback.service.network,
                        transportStreamID: scope.transportID,
                        serviceID: playback.service.id, program: self.programInfoProvider(),
                        greg: HybridcastReceiverSnapshot.registers(from: body["greg"]),
                        storage: storage)
                    return await self.hybridcastHost.present(
                        application, frame: self.bmlWebView.bounds, receiver: receiver,
                        validate: validate,
                        isCurrent: { [weak playback] in await playback?.scope() == scope })
                })
            if reply.number == 1, let view = hybridcastHost.webView {
                if let request = inputRequest { cancelInput(requestId: request.id) }
                watchHybridcast(playback, scope: scope, view: view)
            }
            return reply.bridgeValue
        default:
            return NSNull()
        }
    }

    private func observeHybridcastEvents(receipt: UUID?) {
        hybridcastEvents?.cancel()
        hybridcastEvents = nil
        guard let receipt, let playback = hybridcastPlayback, let scope = hybridcastScope else {
            return
        }
        hybridcastEvents = Task { @MainActor [weak self] in
            let delivery:
                (subscription: BroadcastEventSubscription, baseline: BroadcastPresentationBaseline)
            do {
                delivery = try await playback.broadcastEvents(in: scope)
            } catch {
                return
            }
            events: for await update in delivery.subscription.updates {
                guard !Task.isCancelled, await playback.scope() == scope, let self else { break }
                switch update {
                case .events(let values):
                    for presented in values {
                        let event = presented.event
                        guard event.observation == scope.acquisition,
                            event.service == scope.service,
                            presented.presentationEpoch == delivery.baseline.presentationEpoch,
                            presented.subscriptionEpoch == delivery.baseline.subscriptionEpoch,
                            event.sequence >= delivery.baseline.cursor.nextSequence,
                            event.npt == nil
                        else { continue }
                        self.hybridcastHost.deliverGeneralEvent(
                            receipt: receipt, componentTag: event.componentTag,
                            groupID: event.groupID,
                            messageID: event.messageID, privateData: event.privateBytes)
                    }
                case .gap:
                    break events
                }
            }
            await delivery.subscription.cancel()
            if !Task.isCancelled { self?.hybridcastHost.receiverEventsLost(receipt: receipt) }
        }
    }

    private func watchHybridcast(
        _ playback: HybridcastPlayback, scope: HybridcastPlayback.Scope, view: WKWebView
    ) {
        hybridcastObservation?.cancel()
        hybridcastObservation = Task { @MainActor [weak self, weak view] in
            guard
                let observation = try? await playback.access.observeInformation([.input, .progress])
            else {
                if let self, let view, self.hybridcastHost.webView === view {
                    self.closeHybridcast()
                }
                return
            }
            do {
                for try await update in observation {
                    guard !Task.isCancelled, let self, let view,
                        self.hybridcastHost.webView === view
                    else { break }
                    if update.scope.generation != scope.generation
                        || update.scope.epoch != scope.epoch
                        || update.scope.sourceID != scope.acquisition.source
                        || update.scope.acquisitionEpoch != scope.acquisition.acquisitionEpoch
                        || !self.canUseHybridcast()
                        || !DataBroadcastSettings.internetAccessEnabled()
                        || update.values.contains(where: { value in
                            switch value {
                            case .input(let input): input.selectedService != scope.service
                            case .progress(let position):
                                position.state != .playing && position.state != .buffering
                            default: false
                            }
                        })
                    {
                        break
                    }
                }
            } catch {}
            await observation.cancel()
            if !Task.isCancelled, let self, let view, self.hybridcastHost.webView === view {
                self.closeHybridcast()
            }
        }
    }

    func invalidateHybridcastPlayback() {
        if hybridcastHost.webView != nil {
            closeHybridcast()
        } else {
            clearHybridcast()
        }
    }

    private func clearHybridcast(resetPage: Bool = false) {
        hybridcastEvents?.cancel()
        hybridcastEvents = nil
        hybridcastObservation?.cancel()
        hybridcastObservation = nil
        hybridcastScope = nil
        if resetPage { hybridcast.resetPage() } else { hybridcast.invalidate() }
        hybridcastHost.stop()
    }

    private func closeHybridcast(returning: HybridcastHTMLHost.BMLReturn? = nil) {
        clearHybridcast()
        if let kirinoSource {
            resumeBMLAfterHybridcast = returning != nil
            returningBML = returning
            kirinoSource.reloadBrowser(reason: "Hybridcast presentation ended")
        } else {
            let access = hybridcastPlayback?.access
            stopInput(detachWebBridge: false)
            resumeBMLAfterHybridcast = returning != nil
            returningBML = returning
            loadContent()
            if let access { startKirino(access) } else { startIfIdle() }
        }
    }

    private func resumeBMLIfReady() {
        guard resumeBMLAfterHybridcast, canStartDataBroadcast, canPressDataButton else { return }
        resumeBMLAfterHybridcast = false
        if !isContentVisible { pressDataButton() }
    }

    // MARK: - Web -> Native

    /// WebContentプロセスが落ちたページには何も届かないので、読み込み直して全て送り直す。
    fileprivate func handleWebContentTermination() {
        guard hybridcastHost.webView == nil else { return }
        logger.warning("BML web content process terminated")
        guard reloadLimit.allowsReload(at: Date()) else {
            stopInput(detachWebBridge: false)
            status = .failed("データ放送の表示処理が繰り返し停止しました")
            return
        }
        if let kirinoSource {
            kirinoSource.reloadBrowser(reason: "web content process terminated")
        } else if started {
            let access = fallbackKirinoAccess
            stopInput(detachWebBridge: false)
            loadContent()
            if let access { startKirino(access) } else { startIfIdle() }
        } else {
            isReady = false
            loadContent()
        }
    }

    fileprivate func handleBridgeMessage(_ body: [String: Any], pageURL: URL?) {
        guard mmtHost == nil, hybridcastHost.webView == nil, let type = body["type"] as? String
        else { return }
        if let page = BMLPageIdentity.page(of: pageURL), page != loadedPage {
            logger.debug("BML ignored \(type) from replaced page \(page)")
            return
        }
        switch type {
        case "ready":
            logger.info("BML web bundle ready (flushing \(pendingMessages.count) pending messages)")
            isReady = true
            postHybridcastAvailability()
            flushPendingMessages()
            refreshAudioOutput()
            kirinoSource?.requestRefresh()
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
            bmlLayout.schedule(layoutRects)
        case "invisible":
            let nextValue = (body["value"] as? Bool) ?? false
            if nextValue != isInvisible { finishClose(contentResponded: true) }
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
                // 文書を切り替えずに表示する局では、documentReadyは再通知されない。
                if !nextValue && self.isDocumentReady {
                    self.presentationControl.finishPresentation()
                }
                self.logger.debug(
                    "BML presentation state: status=\(String(describing: self.status)) invisible=\(self.isInvisible) presented=\(self.hasPresentedDocument) contentVisible=\(self.isContentVisible)"
                )
            }
        case "documentReady":
            let wasDocumentReady = isDocumentReady
            isDocumentReady = (body["value"] as? Bool) ?? false
            if !isDocumentReady { finishClose(contentResponded: true) }
            if isDocumentReady && !wasDocumentReady { presentationControl.finishPresentation() }
            resumeBMLIfReady()
            logger.debug("BML document ready: \(isDocumentReady)")
        case "hybridcastBMLStartup":
            guard BMLPageIdentity.page(of: pageURL) == loadedPage, returningBML != nil,
                let succeeded = body["value"] as? Bool
            else { return }
            returningBML = nil
            if !succeeded {
                resumeBMLAfterHybridcast = false
                status = .failed("指定されたデータ放送文書を表示できません")
            }
        case "receiving":
            logger.debug("BML receiving: \((body["value"] as? Bool) ?? false)")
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
                    self?.resumeBMLIfReady()
                }
            }
        case "networking":
            logger.debug("BML networking: \((body["value"] as? Bool) ?? false)")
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
                    self?.resumeBMLIfReady()
                }
            }
        case "usedKeyList":
            bmlKeyGroups = Set((body["groups"] as? [String]) ?? [])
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
                let inputMode = body["inputMode"] as? String
            else {
                logger.warning("invalid BML input request")
                return
            }
            guard isTextInputEnabled, !presentationControl.isHiddenByUser else {
                post(#"{"type":"inputCancel","requestId":\#(requestId)}"#)
                return
            }
            inputRequest = InputRequest(
                bridgeRequestID: requestId,
                characterType: characterType,
                maxLength: maxLength,
                value: value,
                isSecure: inputMode == "password"
            )
        case "inputCancelled":
            guard let requestId = body["requestId"] as? Int,
                inputRequest?.bridgeRequestID == requestId
            else { return }
            inputRequest = nil
        case "error":
            logger.warning("BML error: \(body["message"] as? String ?? "unknown")")
        case "log":
            logger.debug("[bml] \(body["message"] as? String ?? "")")
        case "loaded":
            hasPresentedDocument = true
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
    // message handler on `bmlWebView.configuration` afterwards can silently do
    // nothing. Build the content controller into the configuration BEFORE
    // creating the web view (same order as PluginOverlayView).
    private static func makeWebView(
        messageHandler: WKScriptMessageHandler, hybridcastHandler: WKScriptMessageHandlerWithReply,
        allowsInternetAccess: Bool
    ) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(
            BMLURLSchemeHandler(allowsInternetAccess: allowsInternetAccess),
            forURLScheme: BMLURLSchemeHandler.scheme)
        let contentController = WKUserContentController()
        contentController.add(messageHandler, name: "bml")
        contentController.addScriptMessageHandler(
            hybridcastHandler, contentWorld: .page, name: "hybridcastAIT")
        config.userContentController = contentController
        BundledWebFont.install(in: config)
        let bmlWebView = WKWebView(frame: .zero, configuration: config)
        #if DEBUG
            bmlWebView.isInspectable = true
        #endif
        #if os(macOS)
            bmlWebView.setValue(false, forKey: "drawsBackground")
        #else
            bmlWebView.isOpaque = false
            bmlWebView.backgroundColor = .clear
            bmlWebView.scrollView.backgroundColor = .clear
            bmlWebView.scrollView.isScrollEnabled = false
            bmlWebView.scrollView.contentInsetAdjustmentBehavior = .never
        #endif
        return bmlWebView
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
        bmlLayout.reset(to: LayoutRects(stage: nil, video: nil))
        guard let url = BMLURLSchemeHandler.contentURL,
            BMLURLSchemeHandler.resourceURL(for: url) != nil
        else {
            logger.error("BML web bundle not found in app bundle (run setup.sh)")
            status = .failed("Webバンドルが見つかりません")
            return
        }
        clearHybridcast(resetPage: true)
        let controller = bmlWebView.configuration.userContentController
        if let bmlPageSeed {
            let otherScripts = controller.userScripts.filter { $0 !== bmlPageSeed }
            controller.removeAllUserScripts()
            otherScripts.forEach(controller.addUserScript)
        }
        let registers = returningBML.flatMap { try? Self.jsonText(for: $0.greg) } ?? "null"
        let startup = returningBML.flatMap { try? Self.jsonText(for: $0.startup) } ?? "null"
        let source = """
            window.kiririnBMLConfig = { internetAccess: \(allowsBMLInternetAccess), greg: \(registers), startup: \(startup) };
            \(Self.storageSeedScript(snapshot: DataBroadcastSettings.webStorage()))
            """
        let seed = WKUserScript(
            source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        controller.addUserScript(seed)
        bmlPageSeed = seed
        loadedPage += 1
        bmlWebView.load(URLRequest(url: BMLPageIdentity.url(base: url, page: loadedPage) ?? url))
    }
    deinit {
        let bmlWebView = self.bmlWebView
        Task { @MainActor in
            let contentController = bmlWebView.configuration.userContentController
            contentController.removeScriptMessageHandler(forName: "bml")
            contentController.removeScriptMessageHandler(forName: "hybridcastAIT")
            contentController.removeAllUserScripts()
        }
    }
}

/// `WKUserContentController` retains its message handlers strongly; this
/// proxy breaks the cycle back to `DataBroadcastSession`, which itself owns
/// the `WKWebView` (and therefore the content controller). Mirrors
/// PluginOverlayView's `LeakAversionScriptMessageHandler`.
private final class LeakAversionBMLMessageHandler: NSObject, WKScriptMessageHandler,
    WKNavigationDelegate
{
    weak var session: DataBroadcastSession?

    nonisolated func userContentController(
        _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
    ) {
        Task { @MainActor [weak self] in
            guard let self, let body = message.body as? [String: Any] else { return }
            self.session?.handleBridgeMessage(body, pageURL: message.frameInfo.request.url)
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        session?.handleWebContentTermination()
    }
}

@MainActor
private final class HybridcastBMLMessageHandler: NSObject, WKScriptMessageHandlerWithReply {
    weak var session: DataBroadcastSession?

    func userContentController(
        _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
    ) async -> (Any?, String?) {
        guard message.frameInfo.isMainFrame,
            let session, let body = message.body as? [String: Any]
        else { return (NSNull(), nil) }
        return (
            await session.handleHybridcastMessage(body, pageURL: message.frameInfo.request.url), nil
        )
    }
}
