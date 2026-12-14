import Foundation
import OSLog
import WebKit

@MainActor
enum BundledWebFont {
    private static let world = WKContentWorld.world(name: "kiririn.bundled-font")
    private static let logger = Logger(subsystem: "jp.pronama.kiririn", category: "BundledWebFont")

    static func install(
        in configuration: WKWebViewConfiguration,
        fontURL: URL? = Bundle.main.url(forResource: "SourceHanSans-VF", withExtension: "ttf")
    ) {
        guard let fontURL, let data = try? Data(contentsOf: fontURL, options: .mappedIfSafe) else {
            logger.error("Bundled web font could not be loaded")
            return
        }
        let controller = configuration.userContentController
        controller.addScriptMessageHandler(
            FontDataHandler(data: data), contentWorld: world, name: "kiririnBundledFont")
        controller.addUserScript(
            WKUserScript(
                source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true,
                in: world))
    }

    private final class FontDataHandler: NSObject, WKScriptMessageHandlerWithReply {
        private let data: Data
        private let chunkSize = 256 * 1024

        init(data: Data) { self.data = data }

        func userContentController(
            _ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
            replyHandler: @escaping (Any?, String?) -> Void
        ) {
            if message.body as? String == "size" {
                replyHandler(["size": data.count, "chunkSize": chunkSize], nil)
                return
            }
            guard let request = message.body as? [String: Any],
                let number = request["offset"] as? NSNumber,
                CFGetTypeID(number) != CFBooleanGetTypeID(),
                number.doubleValue.isFinite, number.doubleValue >= 0,
                number.doubleValue < Double(data.count),
                number.doubleValue.rounded(.towardZero) == number.doubleValue
            else {
                replyHandler(nil, "Invalid font offset")
                return
            }
            let offset = number.intValue
            guard offset.isMultiple(of: chunkSize) else {
                replyHandler(nil, "Invalid font offset")
                return
            }
            let end = min(offset + chunkSize, data.count)
            replyHandler(data.subdata(in: offset..<end).base64EncodedString(), nil)
        }
    }

    // Transfer only font bytes through a private world. This also works in
    // extension pages whose CSP disallows URLs outside the extension origin.
    private static let script = #"""
        void (async () => {
            const bridge = window.webkit.messageHandlers.kiririnBundledFont;
            const { size, chunkSize } = await bridge.postMessage('size');
            const bytes = new Uint8Array(size);
            for (let offset = 0; offset < size; offset += chunkSize) {
                const chunk = atob(await bridge.postMessage({ offset }));
                for (let index = 0; index < chunk.length; index++) {
                    bytes[offset + index] = chunk.charCodeAt(index);
                }
            }
            const font = new FontFace('Source Han Sans VF', bytes, {
                weight: '250 900', style: 'normal', display: 'swap'
            });
            document.fonts.add(await font.load());
            if (document.readyState === 'loading') {
                await new Promise(resolve => document.addEventListener('DOMContentLoaded', resolve, { once: true }));
            }
            const family = getComputedStyle(document.documentElement).fontFamily;
            const fallback = new CSSStyleSheet();
            fallback.insertRule(`:where(html) { font-family: ${family}, "Source Han Sans VF"; }`);
            document.adoptedStyleSheets = [fallback, ...document.adoptedStyleSheets];
        })().catch(error => console.warn('[kiririn] Bundled web font unavailable:', String(error)));
        """#
}
