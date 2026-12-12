import Foundation
import KirinoPlayer
import Logging
import Observation
import WebKit

@MainActor
@Observable
final class MMTDataBroadcastHost: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    private struct VideoLayout: Equatable {
        var unitRect: CGRect?
        var isVisible = true
    }

    private(set) var webView: WKWebView?
    private(set) var status: DataBroadcastSession.Status = .connecting
    private let videoLayout = DataBroadcastLayout(VideoLayout())
    private var screenAspectRatio: CGFloat = 16.0 / 9
    var displayLayout: MMTDisplayLayout {
        MMTDisplayLayout(aspectRatio: screenAspectRatio, unitVideoRect: videoLayout.value.unitRect)
    }
    private(set) var backgroundColorRGB: UInt32?
    private var stageBackgroundColorRGB: UInt32?
    private(set) var isVisible = false
    private(set) var isReady = false
    var isVideoVisible: Bool { videoLayout.value.isVisible }
    var onStatus: ((DataBroadcastSession.Status) -> Void)?
    var programInfoProvider: (() -> BMLProgramInfoPayload?)?

    private let logger = Logger(label: "MMTDataBroadcastHost")
    private var isRecording = false
    private var eventSelectionTask: Task<Void, Never>?
    private var observation: MMTApplicationPresentationObservation?
    private var latest: MMTApplicationPresentationState?
    private var application: MMTApplication?
    private var task: Task<Void, Never>?
    private var clockTask: Task<Void, Never>?
    private var launchTask: Task<Void, Never>?
    private var schemeHandler: MMTBroadcastURLSchemeHandler?
    private let resourceStore = MMTDataBroadcastResourceStore()
    private var resourceCachePage: String?
    private var resourceCacheIsNavigating = false
    private var origin: URL?
    private var documentID = UUID().uuidString
    private var lifecycle = UUID()
    private var dismissedAIT: UInt64?
    private var requestedTags: Set<UInt8> = []
    private var selectsAllTags = false
    private var mayPresent = false
    private var lastStateSummary: String?
    private var suspendedPresentation: MMTApplicationPresentationState?
    private var layoutMessageRevision: UInt64 = 0

    var canPressDataButton: Bool {
        suspendedPresentation == nil && launchTask == nil
            && (isReady || dataButtonApplication != nil)
    }

    private var dataButtonApplication: MMTApplication? {
        MMTApplicationLaunchPolicy.dataButtonApplication(
            in: latest?.ait?.applications ?? [], controlCode: { $0.controlCode },
            priority: priority, eligible: eligible)
    }
    var isPresentationPending: Bool { launchTask != nil && mayPresent }

    func start(_ access: PlaybackSession, recording: Bool) {
        stop()
        isRecording = recording
        let lifecycle = self.lifecycle
        task = Task { [weak self] in
            while !Task.isCancelled, self?.lifecycle == lifecycle {
                do {
                    let observation = try await access.observeMMTApplicationPresentation()
                    guard self?.lifecycle == lifecycle, !Task.isCancelled else {
                        await observation.cancel()
                        return
                    }
                    self?.observation = observation
                    self?.logger.info("MMT application observation started")
                    for try await delivery in observation {
                        guard self?.lifecycle == lifecycle, !Task.isCancelled else { break }
                        await self?.receive(delivery, observation: observation)
                    }
                    guard self?.lifecycle == lifecycle, !Task.isCancelled else { return }
                    if await access.state == .ended { return }
                    await observation.cancel()
                    guard self?.lifecycle == lifecycle, !Task.isCancelled else { return }
                    self?.observation = nil
                    self?.latest = nil
                    self?.clearDocument()
                    self?.setStatus(.connecting)
                } catch is CancellationError { return } catch {
                    guard self?.lifecycle == lifecycle, !Task.isCancelled else { return }
                    let observation = self?.observation
                    self?.observation = nil
                    self?.latest = nil
                    self?.clearDocument()
                    if error as? MMTApplicationDataError == .unsupported {
                        self?.clockTask?.cancel()
                        self?.setStatus(.unsupported)
                        await observation?.cancel()
                        return
                    }
                    self?.setStatus(.connecting)
                    if error as? MMTApplicationDataError != .notActive {
                        self?.logger.warning("MMT application observation: \(error)")
                    }
                    await observation?.cancel()
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        clockTask = Task { [weak self] in
            do {
                let subscription = try await access.observeInformation([
                    .presentedProgram, .progress,
                ])
                defer { Task { await subscription.cancel() } }
                var scope: InformationScope?
                var program: PresentedProgramValue?
                var progress: PlaybackPositionSnapshot?
                for try await delivery in subscription {
                    guard !Task.isCancelled, self?.lifecycle == lifecycle else { return }
                    if scope != delivery.scope {
                        program = nil
                        progress = nil
                    }
                    scope = delivery.scope
                    for value in delivery.values {
                        switch value {
                        case .presentedProgram(let value):
                            program = value
                            self?.refreshProgramInfo()
                        case .progress(let value): progress = value
                        default: break
                        }
                    }
                    if let program, let progress, let offset = program.utcLowerOffset,
                        offset.valid, progress.mediaTime.valid,
                        program.provenance?.scope.sourceID == scope?.sourceID,
                        program.provenance?.scope.generation == scope?.generation,
                        program.provenance?.scope.epoch == scope?.epoch,
                        progress.sourceID == scope?.sourceID,
                        progress.generation == scope?.generation, progress.epoch == scope?.epoch
                    {
                        let time =
                            Double(offset.value) / Double(offset.timescale)
                            + Double(progress.mediaTime.value)
                            / Double(progress.mediaTime.timescale)
                        if time.isFinite {
                            self?.send(["event": "clock", "milliseconds": time * 1000])
                        }
                    } else {
                        self?.send(["event": "clock"])
                    }
                }
            } catch {
                if !Task.isCancelled { self?.logger.warning("MMT broadcast clock: \(error)") }
            }
        }
    }

    func stop() {
        lifecycle = UUID()
        task?.cancel()
        task = nil
        clockTask?.cancel()
        clockTask = nil
        eventSelectionTask?.cancel()
        eventSelectionTask = nil
        if let observation { Task { await observation.cancel() } }
        observation = nil
        latest = nil
        lastStateSummary = nil
        dismissedAIT = nil
        clearDocument()
        setStatus(.idle)
    }

    private func setStatus(_ status: DataBroadcastSession.Status) {
        guard self.status != status else { return }
        self.status = status
        onStatus?(status)
    }

    private func clearDocument() {
        resourceStore.reset()
        resourceCachePage = nil
        resourceCacheIsNavigating = false
        suspendedPresentation = nil
        selectEvents(.init())
        launchTask?.cancel()
        launchTask = nil
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.configuration.userContentController.removeScriptMessageHandler(
            forName: "html5Host")
        webView?.configuration.userContentController.removeScriptMessageHandler(
            forName: "html5Cache")
        webView = nil
        schemeHandler?.stop()
        schemeHandler = nil
        origin = nil
        application = nil
        documentID = UUID().uuidString
        videoLayout.reset(to: .init())
        screenAspectRatio = 16.0 / 9
        backgroundColorRGB = nil
        stageBackgroundColorRGB = nil
        isVisible = false
        isReady = false
        requestedTags = []
        selectsAllTags = false
    }

    private func eligible(_ application: MMTApplication) -> Bool {
        guard application.entry != nil, case .declared(let descriptor) = application.descriptor,
            descriptor.visibility != .reserved, application.permissions != .invalid
        else { return false }
        return true
    }

    private func isBroadcastURL(_ url: URL) -> Bool {
        guard let origin else { return false }
        return url.scheme == MMTBroadcastURLSchemeHandler.scheme
            && url.host == origin.host && url.port == origin.port
            && url.user == nil && url.password == nil
    }

    private func permission(for url: URL) -> UInt16? {
        if isBroadcastURL(url) { return 0x1fff }
        guard HybridcastAIT.httpURL(url.absoluteString) != nil else { return nil }
        guard let application else { return nil }
        switch application.permissions {
        case .missing: return 0x1fff
        case .invalid: return nil
        case .declared(let rules):
            return HybridcastAIT.permission(
                for: url, declarations: rules.map { ($0.managedURLs, $0.bitmap) })
        }
    }

    private func receive(
        _ delivery: MMTApplicationPresentationDelivery,
        observation: MMTApplicationPresentationObservation
    ) async {
        switch delivery {
        case .baseline(let state):
            apply(state)
            await refreshResourceCache([], observation: observation)
        case .changes(let changes):
            for change in changes {
                apply(change.state)
            }
            await refreshResourceCache([], observation: observation)
        case .resourcesChanged(let changes):
            await refreshResourceCache(changes, observation: observation)
        case .event(let event):
            guard await observation.isCurrent(event.application),
                self.observation === observation, webView != nil
            else { return }
            let program = programInfoProvider?()
            var source: [String: Any] = ["event_message_tag": Int(event.signal.tag)]
            source["original_network_id"] = program?.originalNetworkId
            source["tlv_stream_id"] = program?.transportStreamId
            source["service_id"] = program?.serviceId
            send([
                "event": "stream-event",
                "value": [
                    "source": source,
                    "message_group_id": Int(event.groupID), "message_id": Int(event.messageID),
                    "message_version": Int(event.messageVersion),
                    "private_data_byte": event.privateData.base64EncodedString(),
                ],
            ])
        case .gap:
            latest = nil
            dismissedAIT = nil
            clearDocument()
            setStatus(.connecting)
        case .viewerParticipation:
            // 視聴者参加通知は番組のアプリケーション起動指示と区別する。
            break
        case .unsupported(let signal):
            logger.debug("MMT application signal unsupported: \(signal.reason)")
        }
    }

    private func refreshResourceCache(
        _ changes: [MMTApplicationDirectoryResourceChange],
        observation: MMTApplicationPresentationObservation
    ) async {
        guard suspendedPresentation == nil, let latest, latest.status == .available else { return }
        let notifications = await resourceStore.changes(
            changes, currentScopes: Set(latest.directories.map(\.scope)), observation: observation)
        guard self.observation === observation else { return }
        for notification in notifications {
            send([
                "event": "resource-change", "path": notification.url.absoluteString,
                "change": notification.change,
            ])
        }
    }

    private func apply(_ state: MMTApplicationPresentationState) {
        let previous = suspendedPresentation ?? latest
        if state.status == .pending,
            state.reason == .noEvidence || state.reason == .noClock || state.reason == .noUTC,
            webView != nil, let previous, previous.status == .available,
            previous.presentationEpoch == state.presentationEpoch,
            state.service == nil || state.service == previous.service,
            state.observation == nil || state.observation == previous.observation
        {
            if suspendedPresentation == nil {
                suspendedPresentation = previous
                layoutMessageRevision &+= 1
                videoLayout.cancelPending()
            }
            latest = state
            setStatus(.connecting)
            return
        }
        let summary =
            "status=\(state.status) reason=\(state.reason) epoch=\(state.presentationEpoch) applications=\(state.ait?.applications.count ?? 0) directories=\(state.directories.count) resourceError=\(String(describing: state.resourceError))"
        if lastStateSummary != summary {
            lastStateSummary = summary
            logger.debug("MMT application state: \(summary)")
        }
        if let previous, application != nil,
            previous.presentationEpoch != state.presentationEpoch
                || previous.service != state.service || previous.observation != state.observation
        {
            clearDocument()
        }
        let routeChanged = latest?.route != state.route
        latest = state
        if routeChanged { updateEventSelection() }
        guard state.status == .available, let ait = state.ait else {
            clearDocument()
            setStatus(.connecting)
            return
        }
        backgroundColorRGB = state.layout?.backgroundColorRGB ?? stageBackgroundColorRGB
        if let application {
            guard
                let current = ait.applications.first(where: {
                    $0.organizationID == application.organizationID
                        && $0.applicationID == application.applicationID
                }), current.controlCode != 4, eligible(current), current.entry == application.entry
            else {
                clearDocument()
                startAutostart(in: ait)
                return
            }
            self.application = current
            mayPresent = visibility(of: current)
            let resumed = suspendedPresentation != nil
            if resumed {
                suspendedPresentation = nil
                setStatus(isReady ? .active : .connecting)
            }
            if !mayPresent { isVisible = false }
            send(["event": "application-information", "value": applicationInformation(current)])
            if resumed {
                refreshProgramInfo()
                send(["event": "refresh-presentation"])
            }
            return
        }
        startAutostart(in: ait)
    }

    private func startAutostart(in ait: MMTApplicationAIT) {
        guard launchTask == nil, dismissedAIT != ait.receipt.incarnation else { return }
        let candidates = ait.applications.filter { $0.controlCode == 1 && eligible($0) }.sorted {
            priority($0) > priority($1)
        }
        if let selected = candidates.first {
            if case .broadcast(let base, _) = selected.entry,
                latest?.directories.contains(where: { $0.baseDirectory == base }) != true
            {
                setStatus(.connecting)
                return
            }
            launch(selected)
        } else {
            setStatus(.unsupported)
        }
    }

    private func priority(_ application: MMTApplication) -> UInt8 {
        if case .declared(let descriptor) = application.descriptor {
            return descriptor.applicationPriority
        }
        return 0
    }

    private func visibility(of application: MMTApplication) -> Bool {
        if case .declared(let descriptor) = application.descriptor {
            return descriptor.visibility == .usersAndApplications
        }
        return false
    }

    private func applicationInformation(_ application: MMTApplication) -> [String: Any] {
        var value: [String: Any] = [
            "organizationId": Int(application.organizationID),
            "applicationId": Int(application.applicationID),
            "autostartPriority": Int(priority(application)),
            "controlCode": application.controlCode == 1 ? "AUTOSTART" : "PRESENT",
        ]
        if case .declared(let rules) = application.permissions {
            value["permissionManagedAreas"] = rules.map {
                ["permissionBitmaps": [Int($0.bitmap)], "managedUrls": $0.managedURLs]
                    as [String: Any]
            }
        }
        return value
    }

    private func launch(_ selected: MMTApplication) {
        guard let observation, let ait = latest?.ait else { return }
        clearDocument()
        application = selected
        backgroundColorRGB = latest?.layout?.backgroundColorRGB
        mayPresent = visibility(of: selected)
        let document = documentID
        setStatus(.connecting)
        launchTask = Task { [weak self] in
            guard let self else { return }
            defer { if self.documentID == document { self.launchTask = nil } }
            do {
                let url: URL
                let broadcastBase: URL
                switch selected.entry {
                case .broadcast(let directory, let initial):
                    guard
                        let scope = self.latest?.directories.first(where: {
                            $0.baseDirectory == directory
                        })?.scope
                    else {
                        throw MMTApplicationDataError.stale
                    }
                    let path = String(initial.prefix { $0 != "?" && $0 != "#" })
                    let entryResource = try await observation.resource(
                        path: path, in: scope, timeout: .seconds(30))
                    guard self.documentID == document, !Task.isCancelled else { return }
                    guard await observation.isCurrent(entryResource.receipt) else {
                        self.retryDocument(document)
                        return
                    }
                    let handler = MMTBroadcastURLSchemeHandler()
                    self.schemeHandler = handler
                    handler.resource = { [weak self] url in
                        await self?.resource(url, observation: observation) ?? .init(status: 410)
                    }
                    let origin = handler.origin
                    guard self.documentID == document, !Task.isCancelled else {
                        handler.stop()
                        return
                    }
                    self.origin = origin
                    broadcastBase = origin.appendingPathComponent(
                        "data-broadcast", isDirectory: true)
                    let base = broadcastBase.appendingPathComponent(
                        directory.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
                        isDirectory: true)
                    guard let entry = URL(string: initial, relativeTo: base)?.absoluteURL,
                        isBroadcastURL(entry)
                    else { throw URLError(.badURL) }
                    url = entry
                case .http(let address):
                    guard DataBroadcastSettings.internetAccessEnabled(),
                        let entry = HybridcastAIT.httpURL(address), permission(for: entry) != nil
                    else {
                        throw URLError(.notConnectedToInternet)
                    }
                    url = entry
                    broadcastBase = URL(string: "/data-broadcast/", relativeTo: entry)!.absoluteURL
                case nil: throw URLError(.badURL)
                }
                guard self.documentID == document, !Task.isCancelled else { return }
                guard await observation.isCurrent(ait.receipt) else {
                    self.retryDocument(document)
                    return
                }
                guard let runtime = BMLURLSchemeHandler.script(named: "html5") else {
                    throw URLError(.fileDoesNotExist)
                }
                let options: [String: Any] = [
                    "document": document, "broadcastBaseUrl": broadcastBase.absoluteString,
                    "recorded": isRecording,
                    "broadcastSchemes": [MMTBroadcastURLSchemeHandler.scheme],
                    "allowsInternet": DataBroadcastSettings.internetAccessEnabled(),
                    "application": self.applicationInformation(selected),
                ]
                let encoded = try JSONSerialization.data(
                    withJSONObject: options, options: [.sortedKeys])
                let configuration = WKWebViewConfiguration()
                BundledWebFont.install(in: configuration)
                configuration.websiteDataStore = .nonPersistent()
                if let schemeHandler {
                    configuration.setURLSchemeHandler(
                        schemeHandler, forURLScheme: MMTBroadcastURLSchemeHandler.scheme)
                }
                #if os(iOS)
                    configuration.allowsInlineMediaPlayback = true
                    // 放送画面は行間も座標も固定なので、縮小時に文字だけを拡大させない。
                    configuration.userContentController.addUserScript(
                        WKUserScript(
                            source: "document.documentElement.style.webkitTextSizeAdjust = 'none';",
                            injectionTime: .atDocumentEnd, forMainFrameOnly: true))
                #endif
                let controller = configuration.userContentController
                controller.add(MMTHTMLMessageHandler(self), name: "html5Host")
                controller.addScriptMessageHandler(
                    MMTCacheMessageHandler(self), contentWorld: .page, name: "html5Cache")
                controller.addUserScript(
                    WKUserScript(
                        source: runtime
                            + "\nwindow.kiririnHTML5.install(\(String(decoding: encoded, as: UTF8.self)));",
                        injectionTime: .atDocumentStart, forMainFrameOnly: true))
                if !DataBroadcastSettings.internetAccessEnabled() {
                    let rules =
                        #"[{"trigger":{"url-filter":".*","resource-type":["raw","image","style-sheet","script","font","media","document"],"load-type":["third-party"]},"action":{"type":"block"}}]"#
                    let list = try await WKContentRuleListStore.default().compileContentRuleList(
                        forIdentifier: "kiririn-mmt-offline", encodedContentRuleList: rules)
                    guard self.documentID == document, !Task.isCancelled else { return }
                    if let list { controller.add(list) }
                }
                let view = MMTHTMLView(frame: .zero, configuration: configuration)
                switch latest?.route?.documentResolution {
                case 0: view.logicalWidth = 1920
                case 2: view.logicalWidth = 7680
                default: view.logicalWidth = 3840
                }
                view.navigationDelegate = self
                #if os(macOS)
                    view.setValue(false, forKey: "drawsBackground")
                #else
                    view.isOpaque = false
                    view.backgroundColor = .clear
                    view.scrollView.isScrollEnabled = false
                #endif
                self.webView = view
                view.onLayout = { [weak self, weak view] in
                    guard let self, self.webView === view else { return }
                    self.send(["event": "refresh-presentation"])
                }
                self.logger.info("MMT application document loading")
                view.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
            } catch {
                guard self.documentID == document, !Task.isCancelled else { return }
                if error as? MMTApplicationDataError == .stale {
                    self.retryDocument(document)
                    return
                }
                self.clearDocument()
                self.setStatus(.failed("データ放送を読み込めませんでした"))
                self.logger.warning("MMT application load: \(error)")
            }
        }
    }

    private func retryDocument(_ document: String) {
        guard documentID == document else { return }
        clearDocument()
        if let latest { apply(latest) }
    }

    private func resource(_ url: URL, observation: MMTApplicationPresentationObservation) async
        -> MMTBroadcastURLSchemeHandler.Response
    {
        guard self.observation === observation, let state = latest, let ait = state.ait,
            await observation.isCurrent(ait.receipt)
        else { return .init(status: 410) }
        guard let location = resourceLocation(url) else { return .init(status: 404) }
        do {
            let resource: MMTApplicationResource
            if let cached = resourceStore.resource(path: location.path, scope: location.scope) {
                resource = cached
            } else {
                resource = try await observation.resource(
                    path: location.path, in: location.scope, timeout: .seconds(5))
                guard await observation.isCurrent(resource.receipt) else {
                    return .init(status: 410)
                }
            }
            guard self.observation === observation, await observation.isCurrent(ait.receipt)
            else { return .init(status: 410) }
            return .init(contentType: resource.contentType, body: resource.body)
        } catch MMTApplicationDataError.absent { return .init(status: 404) } catch {
            return .init(status: 503)
        }
    }

    private func resourceLocation(_ url: URL) -> (scope: MMTApplicationResourceScope, path: String)?
    {
        guard let state = latest else { return nil }
        let defaultBase: String?
        if case .broadcast(let base, _) = application?.entry {
            defaultBase = base
        } else {
            defaultBase = nil
        }
        guard
            let location = MMTBroadcastResourceLocation(
                url: url, baseDirectories: state.directories.map(\.baseDirectory),
                defaultBase: defaultBase),
            let directory = state.directories.first(where: {
                $0.baseDirectory == location.baseDirectory
            })
        else { return nil }
        return (directory.scope, location.path)
    }

    fileprivate func receiveCache(
        _ message: WKScriptMessage, reply: @escaping (Any?, String?) -> Void
    ) {
        guard let view = webView, view === message.webView, message.frameInfo.isMainFrame,
            let pageURL = message.frameInfo.request.url, permission(for: pageURL) != nil,
            let body = message.body as? [String: Any], body["document"] as? String == documentID,
            let page = body["page"] as? String, !page.isEmpty, page.count <= 128,
            let operation = body["operation"] as? String
        else {
            reply(nil, "stale")
            return
        }
        if operation == "open" {
            guard !resourceCacheIsNavigating, resourceCachePage == nil || resourceCachePage == page
            else {
                reply(nil, "stale")
                return
            }
            resourceCachePage = page
            reply(true, nil)
            return
        }
        guard resourceCachePage == page else {
            reply(nil, "stale")
            return
        }
        switch operation {
        case "cancel":
            guard let request = body["request"] as? String else {
                reply(nil, "invalid request")
                return
            }
            resourceStore.cancel(request: request)
            reply(true, nil)
        case "release":
            guard let address = body["url"] as? String, let url = URL(string: address),
                isBroadcastURL(url)
            else {
                reply(nil, "invalid URL")
                return
            }
            resourceStore.release(url)
            reply(true, nil)
        case "store":
            guard !resourceCacheIsNavigating, suspendedPresentation == nil, let observation,
                let receipt = latest?.ait?.receipt,
                let request = body["request"] as? String, !request.isEmpty, request.count <= 128,
                let address = body["url"] as? String, let url = URL(string: address),
                isBroadcastURL(url), let location = resourceLocation(url)
            else {
                reply(nil, "unavailable")
                return
            }
            let document = documentID
            resourceStore.store(
                request: request, url: url, scope: location.scope, path: location.path,
                observation: observation,
                validate: { [weak self, weak view] in
                    guard await observation.isCurrent(receipt), let self, let view else {
                        return false
                    }
                    return self.observation === observation && self.webView === view
                        && self.documentID == document && self.suspendedPresentation == nil
                        && self.resourceCachePage == page && !self.resourceCacheIsNavigating
                        && self.permission(for: pageURL) != nil
                },
                reply: reply)
        default: reply(nil, "unsupported operation")
        }
    }

    func pressDataButton() {
        guard canPressDataButton else { return }
        if !isReady, let candidate = dataButtonApplication {
            launch(candidate)
        } else {
            sendKey(down: true, aribKeyCode: ARIBRemoteKey.data.rawValue)
            sendKey(down: false, aribKeyCode: ARIBRemoteKey.data.rawValue)
        }
    }

    func acceptsKey(_ key: ARIBRemoteKey) -> Bool { Self.keyCode(key) != nil }

    func sendKey(down: Bool, aribKeyCode: Int) {
        guard suspendedPresentation == nil, isReady, let key = ARIBRemoteKey(rawValue: aribKeyCode),
            let code = Self.keyCode(key)
        else { return }
        webView?.callAsyncJavaScript(
            "window.kiririnHTML5.key(down, code)", arguments: ["down": down, "code": code], in: nil,
            in: .page, completionHandler: nil)
    }

    private static func keyCode(_ key: ARIBRemoteKey) -> Int? {
        switch key {
        case .up: 38
        case .down: 40
        case .left: 37
        case .right: 39
        case .enter: 13
        case .back: 461
        case .data: 457
        case .blue: 406
        case .red: 403
        case .green: 404
        case .yellow: 405
        case .digit0, .digit1, .digit2, .digit3, .digit4, .digit5, .digit6, .digit7, .digit8,
            .digit9:
            48 + key.rawValue - ARIBRemoteKey.digit0.rawValue
        default: nil
        }
    }

    private func send(_ message: [String: Any]) {
        guard suspendedPresentation == nil else { return }
        webView?.callAsyncJavaScript(
            "window.kiririnHTML5?.receive(message)", arguments: ["message": message], in: nil,
            in: .page, completionHandler: nil)
    }

    func refreshProgramInfo() {
        guard isReady, let value = programInfoProvider?() else { return }
        send(["event": "program-info", "value": value.aribHTML5Information])
    }

    private func updateEventSelection() {
        guard observation != nil else { return }
        let declared = Set(latest?.route?.eventRoutes.map(\.tag) ?? [])
        let tags = selectsAllTags ? declared : requestedTags.intersection(declared)
        guard tags.count <= 3 else {
            logger.warning("MMT event subscription exceeds three tags")
            return
        }
        selectEvents(.init(generalTags: tags))
    }

    private func selectEvents(_ selection: MMTApplicationEventSelection) {
        guard let observation else { return }
        let previous = eventSelectionTask
        eventSelectionTask = Task { [weak self] in
            await previous?.value
            guard !Task.isCancelled else { return }
            do { try await observation.setEventSelection(selection) } catch {
                if !Task.isCancelled { self?.logger.debug("MMT event selection: \(error)") }
            }
        }
    }

    func userContentController(
        _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
    ) {
        guard let view = webView, view === message.webView, message.frameInfo.isMainFrame,
            let url = message.frameInfo.request.url, permission(for: url) != nil,
            let body = message.body as? [String: Any], body["document"] as? String == documentID,
            let operation = body["operation"] as? String
        else { return }
        guard let observation, let receipt = latest?.ait?.receipt else { return }
        let document = documentID
        if operation == "layout" { layoutMessageRevision &+= 1 }
        let layoutRevision = layoutMessageRevision
        Task { [weak self, weak view] in
            guard await observation.isCurrent(receipt), let self, let view,
                self.webView === view, self.documentID == document,
                self.permission(for: url) != nil,
                operation != "layout" || self.layoutMessageRevision == layoutRevision
            else { return }
            self.handle(body, operation: operation, view: view, url: url)
        }
    }

    private func handle(_ body: [String: Any], operation: String, view: WKWebView, url: URL) {
        guard suspendedPresentation == nil else { return }
        switch operation {
        case "installed", "runtime-ready":
            if operation == "runtime-ready", isReady { return }
            isReady = true
            isVisible = mayPresent
            logger.info("MMT application ready")
            setStatus(.active)
            refreshProgramInfo()
            send(["event": "refresh-presentation"])
        case "application-presentation":
            isVisible = mayPresent && (body["visible"] as? Bool == true)
        case "stage-style":
            stageBackgroundColorRGB = Self.opaqueRGB(body["backgroundColor"] as? String)
            backgroundColorRGB = latest?.layout?.backgroundColorRGB ?? stageBackgroundColorRGB
        case "layout":
            guard let permission = permission(for: url), permission & 0x1000 != 0 else {
                videoLayout.schedule(.init())
                return
            }
            guard let plane = body["plane"] as? [String: Any], plane["visible"] as? Bool == true
            else {
                videoLayout.schedule(.init(isVisible: false))
                return
            }
            guard
                let x = plane["x"] as? Double, let y = plane["y"] as? Double,
                let width = plane["width"] as? Double, let height = plane["height"] as? Double,
                let screenWidth = plane["screenWidth"] as? Double,
                let screenHeight = plane["screenHeight"] as? Double,
                [x, y, width, height, screenWidth, screenHeight].allSatisfy(\.isFinite),
                width > 0, height > 0, screenWidth > 0, screenHeight > 0
            else { return }
            videoLayout.schedule(
                .init(
                    unitRect: CGRect(
                        x: x / screenWidth, y: y / screenHeight,
                        width: width / screenWidth, height: height / screenHeight)))
        case "screen-size":
            if let width = body["width"] as? Double, width.isFinite, width > 0,
                let height = body["height"] as? Double, height.isFinite, height > 0
            {
                screenAspectRatio = width / height
                (view as? MMTHTMLView)?.logicalWidth = width
            }
        case "events":
            requestedTags = Set((body["tags"] as? [Int] ?? []).compactMap { UInt8(exactly: $0) })
            selectsAllTags = body["allTags"] as? Bool == true
            updateEventSelection()
        case "replace-application":
            guard body["aitUrl"] == nil || body["aitUrl"] is NSNull,
                let organization = body["organizationId"] as? Int,
                let identifier = body["applicationId"] as? Int,
                let next = latest?.ait?.applications.first(where: {
                    Int($0.organizationID) == organization && Int($0.applicationID) == identifier
                }),
                next.controlCode == 1 || next.controlCode == 2, eligible(next)
            else { return }
            launch(next)
        case "destroy", "application-boundary-exit":
            dismissedAIT = latest?.ait?.receipt.incarnation
            clearDocument()
        case "error": logger.debug("ARIB HTML5: \(body["message"] as? String ?? "unknown")")
        default: break
        }
    }

    private static func opaqueRGB(_ value: String?) -> UInt32? {
        guard let value, value.hasPrefix("rgb("), value.hasSuffix(")") else { return nil }
        let components = value.dropFirst(4).dropLast().split(separator: ",")
        guard components.count == 3 else { return nil }
        let channels = components.compactMap { UInt8($0.trimmingCharacters(in: .whitespaces)) }
        guard channels.count == 3 else { return nil }
        return UInt32(channels[0]) << 16 | UInt32(channels[1]) << 8 | UInt32(channels[2])
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async
        -> WKNavigationActionPolicy
    {
        guard self.webView === webView, navigationAction.targetFrame?.isMainFrame != false,
            let url = navigationAction.request.url,
            url.scheme == MMTBroadcastURLSchemeHandler.scheme
                || HybridcastAIT.httpURL(url.absoluteString) != nil, let observation
        else { return .cancel }
        let isBroadcastURL = isBroadcastURL(url)
        guard
            isBroadcastURL
                || (DataBroadcastSettings.internetAccessEnabled() && permission(for: url) != nil)
        else { return .cancel }
        let document = documentID
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline {
            guard self.webView === webView, documentID == document,
                self.observation === observation
            else { return .cancel }
            if suspendedPresentation == nil, latest?.status == .available,
                let receipt = latest?.ait?.receipt
            {
                let current = await observation.isCurrent(receipt)
                guard self.webView === webView, documentID == document,
                    self.observation === observation
                else { return .cancel }
                if current, suspendedPresentation == nil, latest?.status == .available,
                    latest?.ait?.receipt.incarnation == receipt.incarnation
                {
                    let allowed =
                        isBroadcastURL
                        || (DataBroadcastSettings.internetAccessEnabled()
                            && permission(for: url) != nil)
                    if allowed {
                        var destination = URLComponents(url: url, resolvingAgainstBaseURL: true)
                        var current = webView.url.flatMap {
                            URLComponents(url: $0, resolvingAgainstBaseURL: true)
                        }
                        destination?.fragment = nil
                        current?.fragment = nil
                        let sameDocument =
                            navigationAction.navigationType != .reload
                            && (url.fragment != nil || webView.url?.fragment != nil)
                            && destination?.url == current?.url
                        if !sameDocument { resourceCacheIsNavigating = true }
                        if isBroadcastURL { schemeHandler?.prepareNavigation(to: url) }
                    }
                    return allowed ? .allow : .cancel
                }
            }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return .cancel }
        }
        if !isReady {
            retryDocument(document)
        }
        return .cancel
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse
    ) async -> WKNavigationResponsePolicy {
        let response = navigationResponse.response
        let status = response.url.flatMap { url in
            isBroadcastURL(url)
                ? schemeHandler?.status(forNavigationTo: url)
                : (response as? HTTPURLResponse)?.statusCode
        }
        guard self.webView === webView, navigationResponse.isForMainFrame,
            let url = response.url, permission(for: url) != nil,
            let status, (200..<300).contains(status),
            ["text/html", "application/xhtml+xml"].contains(response.mimeType?.lowercased() ?? ""),
            let observation, let receipt = latest?.ait?.receipt,
            await observation.isCurrent(receipt)
        else {
            if self.webView === webView {
                logger.warning(
                    "MMT application navigation rejected: mainFrame=\(navigationResponse.isForMainFrame) status=\(status ?? 0) mime=\(response.mimeType ?? "unknown")"
                )
                clearDocument()
                setStatus(.failed("データ放送を読み込めませんでした"))
            }
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard self.webView === webView else { return }
        layoutMessageRevision &+= 1
        videoLayout.cancelPending()
        resourceStore.reset()
        resourceCachePage = nil
        resourceCacheIsNavigating = false
    }

    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        guard self.webView === webView else { return }
        resourceCacheIsNavigating = false
        guard (error as NSError).code != NSURLErrorCancelled else { return }
        logger.warning(
            "MMT application navigation failed: domain=\((error as NSError).domain) code=\((error as NSError).code)"
        )
        clearDocument()
        setStatus(.failed("データ放送を読み込めませんでした"))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard self.webView === webView else { return }
        clearDocument()
        setStatus(.failed("データ放送の表示が終了しました"))
    }
}

@MainActor
private final class MMTHTMLView: WKWebView {
    var logicalWidth: CGFloat = 3840 { didSet { updateScale() } }
    var onLayout: (() -> Void)?
    private var reportedSize = CGSize.zero

    private func updateScale() {
        guard logicalWidth > 0, bounds.width > 0, bounds.height > 0 else { return }
        let sizeChanged = reportedSize != bounds.size
        reportedSize = bounds.size
        let zoom = Double(bounds.width / logicalWidth)
        if abs(pageZoom - zoom) > 0.0001 { pageZoom = zoom }
        if sizeChanged { onLayout?() }
    }

    #if os(macOS)
        override func layout() {
            super.layout()
            updateScale()
        }
    #else
        override func layoutSubviews() {
            super.layoutSubviews()
            updateScale()
        }
    #endif
}

@MainActor
private final class MMTHTMLMessageHandler: NSObject, WKScriptMessageHandler {
    weak var host: MMTDataBroadcastHost?
    init(_ host: MMTDataBroadcastHost) { self.host = host }
    func userContentController(
        _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
    ) {
        host?.userContentController(userContentController, didReceive: message)
    }
}

@MainActor
private final class MMTCacheMessageHandler: NSObject, WKScriptMessageHandlerWithReply {
    weak var host: MMTDataBroadcastHost?
    init(_ host: MMTDataBroadcastHost) { self.host = host }
    func userContentController(
        _ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
        replyHandler: @escaping (Any?, String?) -> Void
    ) {
        guard let host else {
            replyHandler(nil, "cancelled")
            return
        }
        host.receiveCache(message, reply: replyHandler)
    }
}
