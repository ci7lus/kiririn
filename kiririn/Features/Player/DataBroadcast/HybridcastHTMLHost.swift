import Foundation
import Observation
import WebKit

@MainActor
@Observable
final class HybridcastHTMLHost: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    private struct Document {
        let view: HybridcastHTMLView
        let application: HybridcastAIT.Application
        let entryURL: URL
        let isCurrent: @MainActor () async -> Bool
        var committedURL: URL?
        var receipt = UUID()
        var scriptDocument: String?
    }

    private struct Pending {
        let document: Document
        let navigation: WKNavigation?
        let validate: @MainActor () async -> Bool
        let continuation: CheckedContinuation<Bool, Never>
    }

    private var active: Document?
    var webView: WKWebView? { active?.view }
    private let videoLayout = DataBroadcastLayout<CGRect?>(nil)
    var videoRect: CGRect? { videoLayout.value }
    struct BMLReturn {
        let startup: ISDBResourceReference.Startup
        let greg: [String]
    }

    var onClose: ((BMLReturn?) -> Void)?
    var onReceiverDocumentChange: ((UUID?) -> Void)?
    private var layoutMessageRevision: UInt64 = 0

    @ObservationIgnored private var pending: Pending?
    @ObservationIgnored private var timeout: Task<Void, Never>?
    @ObservationIgnored private var receiver: HybridcastReceiverSnapshot?
    @ObservationIgnored private var receiverSeed: String?
    @ObservationIgnored private var operations: [HybridcastReceiverOperation] = []
    @ObservationIgnored private var operationTask: Task<Void, Never>?
    private static let hostBundle = BMLURLSchemeHandler.script(named: "hybridcast-host")
    private static let receiverBundle = BMLURLSchemeHandler.script(named: "hybridcast-receiver")

    static var supportsPhaseZero: Bool { hostBundle != nil && receiverBundle != nil }

    func present(
        _ application: HybridcastAIT.Application, frame: CGRect,
        receiver: HybridcastReceiverSnapshot,
        validate: @escaping @MainActor () async -> Bool,
        isCurrent: @escaping @MainActor () async -> Bool
    ) async -> Bool {
        guard let entry = application.entryURL,
            Self.permission(application, at: entry) != nil,
            let hostBundle = Self.hostBundle, let receiverBundle = Self.receiverBundle,
            !Task.isCancelled
        else { return false }
        stop()
        self.receiver = receiver
        let view = makeWebView(
            application, service: receiver.service, frame: frame, entry: entry,
            hostBundle: hostBundle, receiverBundle: receiverBundle)
        let document = Document(
            view: view, application: application, entryURL: entry, isCurrent: isCurrent)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: false)
                    return
                }
                let navigation = view.load(URLRequest(url: entry))
                pending = .init(
                    document: document, navigation: navigation,
                    validate: validate, continuation: continuation)
                timeout = Task { @MainActor [weak self, weak view] in
                    try? await Task.sleep(for: .seconds(15))
                    guard !Task.isCancelled, let view else { return }
                    self?.failPreparation(of: view)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self, weak view] in
                guard let view else { return }
                self?.failPreparation(of: view)
            }
        }
    }

    func stop() {
        if let view = pending?.document.view { failPreparation(of: view) }
        if let view = active?.view { discard(view) }
        active = nil
        receiver = nil
        receiverSeed = nil
        resetReceiverDocument()
        videoLayout.reset(to: nil)
    }

    private func close(returning: BMLReturn? = nil) {
        stop()
        onClose?(returning)
    }

    func dismiss() {
        if let active { enqueue(.close, for: active) }
    }

    private func failPreparation(of view: WKWebView) {
        guard let pending, pending.document.view === view else { return }
        self.pending = nil
        timeout?.cancel()
        timeout = nil
        discard(pending.document.view)
        receiver = nil
        receiverSeed = nil
        pending.continuation.resume(returning: false)
    }

    private func discard(_ view: HybridcastHTMLView) {
        view.onZoomChange = nil
        view.setCanvasSize(nil)
        view.navigationDelegate = nil
        view.configuration.userContentController.removeScriptMessageHandler(
            forName: "hybridcastHost")
        view.stopLoading()
        view.pauseAllMediaPlayback(completionHandler: nil)
    }

    private func makeWebView(
        _ application: HybridcastAIT.Application, service: ISDBResourceReference.Service,
        frame: CGRect, entry: URL, hostBundle: String, receiverBundle: String
    ) -> HybridcastHTMLView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.applicationNameForUserAgent = HybridcastUserAgent.applicationName(
            version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
                as? String ?? "",
            revision: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "")
        let controller = WKUserContentController()
        controller.add(WeakHybridcastMessageHandler(self), name: "hybridcastHost")
        let bootstrap = """
            window.__kiririnHybridcastConfig = {
                organizationID: \(application.organizationID), applicationID: \(application.applicationID),
                originalNetworkID: \(service.originalNetworkID), transportStreamID: \(service.transportStreamID),
                serviceID: \(service.serviceID)
            };
            \(hostBundle)
            """
        controller.addUserScript(
            .init(source: bootstrap, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        configuration.userContentController = controller
        BundledWebFont.install(in: configuration)
        controller.addUserScript(
            .init(source: receiverBundle, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        installReceiverSeed(
            in: controller, application: application, entry: entry, destination: entry)
        let view = HybridcastHTMLView(frame: frame, configuration: configuration)
        view.onZoomChange = { [weak self, weak view] in
            guard let self, let view, self.active?.view === view,
                self.active?.scriptDocument != nil
            else { return }
            self.layoutMessageRevision &+= 1
            self.videoLayout.reset(to: nil)
            self.refreshVideoRect(in: view)
        }
        view.navigationDelegate = self
        #if os(macOS)
            view.setValue(false, forKey: "drawsBackground")
        #else
            view.isOpaque = false
            view.backgroundColor = .clear
            view.scrollView.backgroundColor = .clear
            view.scrollView.contentInsetAdjustmentBehavior = .never
        #endif
        return view
    }

    private func installReceiverSeed(
        in controller: WKUserContentController, application: HybridcastAIT.Application,
        entry: URL, destination: URL
    ) {
        let source = receiverScript(for: application, entry: entry, destination: destination)
        guard receiverSeed != source else { return }
        if let previous = receiverSeed {
            let otherScripts = controller.userScripts.filter { $0.source != previous }
            controller.removeAllUserScripts()
            otherScripts.forEach(controller.addUserScript)
        }
        receiverSeed = source
        if let source {
            controller.addUserScript(
                .init(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
    }

    private func receiverScript(
        for application: HybridcastAIT.Application, entry: URL, destination: URL
    ) -> String? {
        guard let receiver,
            HybridcastReceiverAccess.allowsReceiver(
                application, document: destination, entry: entry),
            let addressData = try? JSONEncoder().encode(destination.absoluteString)
        else { return nil }
        let configuration: [String: Any] = [
            "originalNetworkID": receiver.originalNetworkID,
            "transportStreamID": receiver.transportStreamID,
            "serviceID": receiver.serviceID, "program": receiver.programValue,
            "storage": receiver.storage.snapshot(
                from: DataBroadcastSettings.webStorage(),
                postalCode: DataBroadcastSettings.postalCode()),
            "greg": receiver.greg,
        ]
        guard
            let data = try? JSONSerialization.data(
                withJSONObject: configuration, options: [.sortedKeys])
        else { return nil }
        return """
            (() => {
                const target = new URL(\(String(decoding: addressData, as: UTF8.self)));
                if (location.origin !== target.origin || location.pathname !== target.pathname) return;
                window.kiririnHybridcastReceiver?.install({
                    ...\(String(decoding: data, as: UTF8.self)), document: window.__kiririnHybridcastDocument
                });
            })();
            """
    }

    private func document(for view: WKWebView) -> Document? {
        if let active, active.view === view { return active }
        if let pending, pending.document.view === view { return pending.document }
        return nil
    }

    private static func permission(_ application: HybridcastAIT.Application, at url: URL) -> UInt16?
    {
        guard HybridcastAIT.httpURL(url.absoluteString) != nil else { return nil }
        return application.permission(for: url)
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        guard navigationAction.targetFrame?.isMainFrame == true,
            let document = document(for: webView), let url = navigationAction.request.url,
            Self.permission(document.application, at: url) != nil
        else {
            if navigationAction.targetFrame?.isMainFrame == true { failPreparation(of: webView) }
            return .cancel
        }
        if active?.view === webView {
            await operationTask?.value
            guard active?.receipt == document.receipt else { return .cancel }
            installReceiverSeed(
                in: webView.configuration.userContentController,
                application: document.application, entry: document.entryURL, destination: url)
        }
        return .allow
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse
    ) async -> WKNavigationResponsePolicy {
        guard navigationResponse.isForMainFrame, navigationResponse.canShowMIMEType,
            let response = navigationResponse.response as? HTTPURLResponse,
            (200..<300).contains(response.statusCode),
            ["text/html", "application/xhtml+xml"].contains(response.mimeType?.lowercased() ?? ""),
            let url = response.url, let document = document(for: webView),
            Self.permission(document.application, at: url) != nil
        else {
            failPreparation(of: webView)
            return .cancel
        }
        installReceiverSeed(
            in: webView.configuration.userContentController,
            application: document.application, entry: document.entryURL, destination: url)
        return .allow
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard let active, active.view === webView else { return }
        sendReceiver(["kind": "reset"], to: active)
        webView.pauseAllMediaPlayback(completionHandler: nil)
        self.active?.scriptDocument = nil
        self.active?.receipt = UUID()
        active.view.setCanvasSize(nil)
        resetReceiverDocument()
        videoLayout.reset(to: nil)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard let url = webView.url else { return }
        if let pending, pending.document.view === webView, pending.navigation === navigation {
            Task { @MainActor [weak self, weak webView] in
                guard let webView else { return }
                let scriptDocument = await Self.scriptDocument(in: webView)
                let valid = await pending.validate()
                guard let self,
                    self.pending?.navigation === navigation,
                    self.pending?.document.view === webView
                else { return }
                guard valid, let scriptDocument, webView.url == url,
                    Self.permission(pending.document.application, at: url) != nil
                else {
                    self.failPreparation(of: webView)
                    return
                }
                var document = pending.document
                document.committedURL = url
                document.scriptDocument = scriptDocument
                self.pending = nil
                self.timeout?.cancel()
                self.timeout = nil
                self.active = document
                pending.continuation.resume(returning: true)
                self.didActivate(document)
            }
        } else if var active, active.view === webView {
            guard Self.permission(active.application, at: url) != nil else {
                close()
                return
            }
            active.committedURL = url
            active.receipt = UUID()
            active.scriptDocument = nil
            self.active = active
            resetReceiverDocument()
            videoLayout.reset(to: nil)
            let receipt = active.receipt
            Task { @MainActor [weak self, weak webView] in
                guard let webView, let scriptDocument = await Self.scriptDocument(in: webView),
                    let self, self.active?.receipt == receipt, webView.url == url
                else { return }
                guard var document = self.active else { return }
                document.scriptDocument = scriptDocument
                self.active = document
                self.didActivate(document)
            }
        }
    }

    func webView(
        _ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error
    ) {
        failPreparation(of: webView)
        if active?.view === webView { close() }
    }

    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: any Error
    ) {
        failPreparation(of: webView)
        if active?.view === webView, active?.scriptDocument == nil { close() }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        failPreparation(of: webView)
        if active?.view === webView { close() }
    }

    private static func scriptDocument(in view: WKWebView) async -> String? {
        try? await view.callAsyncJavaScript(
            "return window.__kiririnHybridcastDocument", arguments: [:], in: nil,
            contentWorld: .page
        ) as? String
    }

    private func didActivate(_ document: Document) {
        refreshVideoRect(in: document.view)
        guard let receiver, receiverIsAvailable(in: document) else { return }
        sendReceiver(["kind": "program", "program": receiver.programValue], to: document)
        onReceiverDocumentChange?(document.receipt)
    }

    private func receiverIsAvailable(in document: Document) -> Bool {
        guard document.scriptDocument != nil,
            let url = document.committedURL,
            HybridcastReceiverAccess.allowsReceiver(
                document.application, document: url, entry: document.entryURL)
        else { return false }
        return true
    }

    func updateProgram(_ program: BMLProgramInfoPayload?) {
        receiver?.program = program
        if let active, let receiver, receiverIsAvailable(in: active) {
            sendReceiver(["kind": "program", "program": receiver.programValue], to: active)
        }
    }

    func deliverGeneralEvent(
        receipt: UUID, componentTag: UInt8, groupID: UInt16, messageID: UInt16, privateData: Data
    ) {
        guard let active, active.receipt == receipt, receiverIsAvailable(in: active),
            privateData.count <= 4096
        else { return }
        sendReceiver(
            [
                "kind": "generalEvent", "componentTag": componentTag, "groupID": groupID,
                "packedMessageID": messageID, "privateData": privateData.base64EncodedString(),
            ], to: active)
    }

    func receiverEventsLost(receipt: UUID) {
        guard let active, active.receipt == receipt else { return }
        sendReceiver(["kind": "reset"], to: active)
    }

    private func sendReceiver(_ payload: [String: Any], to document: Document) {
        guard let identity = document.scriptDocument else { return }
        var message = payload
        message["document"] = identity
        document.view.callAsyncJavaScript(
            "window.kiririnHybridcastReceiver?.receive(message)", arguments: ["message": message],
            in: nil, in: .page, completionHandler: nil)
    }

    private func resetReceiverDocument() {
        operationTask?.cancel()
        operationTask = nil
        operations.removeAll()
        onReceiverDocumentChange?(nil)
    }

    private func refreshVideoRect(in view: WKWebView) {
        guard let document = document(for: view), let url = document.committedURL,
            let permission = Self.permission(document.application, at: url)
        else { return }
        view.evaluateJavaScript(
            "window.__kiririnHybridcastLayout?.(\(Self.allowsVideo(permission)))"
        ) { _, _ in }
    }

    func acceptsKey(_ key: ARIBRemoteKey) -> Bool { Self.key(key) != nil }

    func sendKey(down: Bool, aribKeyCode: Int) {
        guard let active, let document = active.scriptDocument,
            let remote = ARIBRemoteKey(rawValue: aribKeyCode),
            let key = Self.key(remote)
        else { return }
        active.view.callAsyncJavaScript(
            "window.__kiririnHybridcastKey?.(documentID, down, key, code)",
            arguments: ["documentID": document, "down": down, "key": key.name, "code": key.code],
            in: nil, in: .page, completionHandler: nil)
    }

    func userContentController(
        _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
    ) {
        guard let active, let url = active.committedURL, active.view === message.webView,
            message.frameInfo.isMainFrame,
            let source = message.frameInfo.request.url,
            HybridcastReceiverAccess.sameOrigin(source, url),
            let permission = Self.permission(active.application, at: url),
            let sourcePermission = Self.permission(active.application, at: source),
            let document = active.scriptDocument,
            let body = message.body as? [String: Any], body["document"] as? String == document,
            let operation = body["operation"] as? String
        else { return }
        if operation == "layout" {
            layoutMessageRevision &+= 1
            let layoutRevision = layoutMessageRevision
            Task { @MainActor [weak self] in
                guard await active.isCurrent(), let self, self.active?.receipt == active.receipt,
                    self.layoutMessageRevision == layoutRevision
                else { return }
                if active.view.updateCanvas(from: body) { return }
                let rect =
                    Self.allowsVideo(permission) && Self.allowsVideo(sourcePermission)
                    ? active.view.videoRect(from: body) : nil
                self.videoLayout.schedule(rect)
            }
            return
        }
        guard let request = HybridcastReceiverOperation(operation, body: body) else { return }
        switch request {
        case .close:
            break
        case .returnToBML, .storage, .greg:
            guard receiverIsAvailable(in: active),
                HybridcastReceiverAccess.hasFullPermission(active.application, at: source)
            else { return }
        }
        enqueue(request, for: active)
    }

    private func enqueue(_ operation: HybridcastReceiverOperation, for document: Document) {
        guard operations.count < 128 else {
            close()
            return
        }
        operations.append(operation)
        guard operationTask == nil else { return }
        operationTask = Task { @MainActor [weak self] in
            await self?.processOperations(for: document)
        }
    }

    private func processOperations(for document: Document) async {
        while active?.receipt == document.receipt, !Task.isCancelled, !operations.isEmpty {
            let operation = operations.removeFirst()
            let current = await document.isCurrent()
            guard active?.receipt == document.receipt, !Task.isCancelled else { return }
            guard current else {
                close()
                return
            }
            switch operation {
            case .close:
                close()
                return
            case .returnToBML(let reference):
                guard let receiver, let startup = reference.startup(in: receiver.service) else {
                    continue
                }
                close(returning: .init(startup: startup, greg: receiver.greg))
                return
            case .storage(let uri, let value):
                guard let write = receiver?.storage.write(uri: uri, value: value) else { continue }
                DataBroadcastSettings.setWebStorageItem(key: write.key, value: write.value)
            case .greg(let index, let value):
                receiver?.greg[index] = value
            }
        }
        if active?.receipt == document.receipt { operationTask = nil }
    }

    private static func allowsVideo(_ permission: UInt16) -> Bool {
        permission == 0x1fff || (permission & 0xe000 == 0x2000 && permission & 0x1000 != 0)
    }

    private static func key(_ key: ARIBRemoteKey) -> (name: String, code: Int)? {
        switch key {
        case .up: ("ArrowUp", 38)
        case .down: ("ArrowDown", 40)
        case .left: ("ArrowLeft", 37)
        case .right: ("ArrowRight", 39)
        case .enter: ("Enter", 13)
        case .back: ("Backspace", 461)
        case .red: ("ColorF0Red", 403)
        case .green: ("ColorF1Green", 404)
        case .yellow: ("ColorF2Yellow", 405)
        case .blue: ("ColorF3Blue", 406)
        case .digit0, .digit1, .digit2, .digit3, .digit4, .digit5, .digit6, .digit7, .digit8,
            .digit9:
            (
                String(key.rawValue - ARIBRemoteKey.digit0.rawValue),
                48 + key.rawValue - ARIBRemoteKey.digit0.rawValue
            )
        case .digit10: ("10", 480)
        case .digit11: ("11", 481)
        case .digit12: ("12", 482)
        default: nil
        }
    }
}

@MainActor
private final class WeakHybridcastMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var host: HybridcastHTMLHost?

    init(_ host: HybridcastHTMLHost) { self.host = host }

    func userContentController(
        _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
    ) {
        host?.userContentController(userContentController, didReceive: message)
    }
}
