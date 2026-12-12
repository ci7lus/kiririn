import AppKit
import WebKit

@main
private struct HybridcastBMLReturnTest {
    @MainActor static func main() async {
        do { try await run() } catch {
            FileHandle.standardError.write(Data("FAIL \(error)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    @MainActor static func run() async throws {
        _ = NSApplication.shared
        let bundle = try String(contentsOfFile: "web/bml/dist/bml.js", encoding: .utf8)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let handler = Messages()
        config.userContentController.add(handler, name: "bml")
        config.userContentController.addUserScript(
            .init(
                source: """
                    addEventListener("error", event => webkit.messageHandlers.bml.postMessage({
                        type: "fixtureError", message: event.message || String(event.error)
                    }));
                    addEventListener("unhandledrejection", event => webkit.messageHandlers.bml.postMessage({
                        type: "fixtureError", message: String(event.reason)
                    }));
                    window.requestAnimationFrame = callback => setTimeout(callback, 0);
                    """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        for source in [
            """
            window.kiririnBMLConfig = {greg: Array(64).fill(""), startup: {
                service: {originalNetworkID: 32744, transportStreamID: 2, serviceID: 3},
                componentTag: 97, moduleID: 19, resourceName: "selected.bml"
            }};
            window.kiririnBMLConfig.greg[5] = "kept across launch";
            """, bundle,
        ] {
            config.userContentController.addUserScript(
                .init(
                    source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        let view = WKWebView(
            frame: CGRect(x: 0, y: 0, width: 320, height: 180), configuration: config)
        view.loadHTMLString(
            "<!doctype html><meta charset=utf-8><div id=stage></div>",
            baseURL: URL(string: "https://bml-return.test/")!)
        try await handler.waitFor { $0.contains { $0["type"] as? String == "ready" } }

        let common = """
            function emit(message) { window.kiririnBML.onNativeMessage({type:"broadcast", message}); }
            function doc(name, width) {
                return btoa('<bml><head></head><body style="resolution:' + width + '">' + name + '</body></bml>');
            }
            function module(id, componentId, name, data, version) {
                emit({type:"moduleDownloaded", componentId, moduleId:id, dataEventId:1, version,
                    files:[{contentLocation:name, contentType:{type:"application",subtype:"x-arib-bml",parameters:[]},dataBase64:data}]});
            }
            """
        _ = try await view.evaluateJavaScript(
            common + """
                emit({type:"programInfo",originalNetworkId:32744,transportStreamId:2,serviceId:3,eventId:1});
                emit({type:"pmt",components:[64,97].map(componentId=>({componentId,pid:componentId,streamType:13,dataComponentId:12}))});
                emit({type:"moduleListUpdated",componentId:64,dataEventId:1,modules:[{id:0,version:1,size:100}]});
                emit({type:"moduleListUpdated",componentId:97,dataEventId:1,modules:[{id:19,version:4,size:100}]});
                module(0,64,"startup.bml",doc("default", "240x480"),1);
                """)
        try await Task.sleep(for: .milliseconds(500))
        guard
            !handler.messages.contains(where: {
                ["loaded", "hybridcastBMLStartup"].contains($0["type"] as? String ?? "")
            })
        else { throw Failure("BML ran the default startup while the requested target was pending") }

        let requested = Data(
            """
            <bml><head><script>function start() { if (browser.Greg[5] != "kept across launch") browser.launchDocument("/40/0000/startup.bml"); }</script></head>
            <body style="resolution:720x480" onload="start()">requested</body></bml>
            """.utf8
        ).base64EncodedString()
        _ = try await view.evaluateJavaScript(
            common + "module(19,97,\"selected.bml\",\"\(requested)\",4);")
        try await handler.waitFor { messages in
            messages.contains {
                $0["type"] as? String == "documentReady" && $0["value"] as? Bool == true
            }
        }
        let completed = handler.messages.filter { $0["type"] as? String == "hybridcastBMLStartup" }
        let loaded = handler.messages.filter { $0["type"] as? String == "loaded" }
        guard completed.count == 1, completed[0]["value"] as? Bool == true,
            loaded.count == 1, loaded[0]["width"] as? Int == 720
        else {
            throw Failure("BML did not present just the requested document: \(handler.messages)")
        }
        print(
            "PASS WKWebView received the default module first and loaded only /61/0013/selected.bml"
        )

        let beforeExit = handler.messages.count
        _ = try await view.evaluateJavaScript(
            common + """
                emit({type:"pmt",components:[{componentId:97,pid:97,streamType:13,dataComponentId:12}]});
                """)
        try await handler.waitFor { messages in
            messages.dropFirst(beforeExit).contains {
                $0["type"] as? String == "invisible" && $0["value"] as? Bool == true
            }
        }
        let beforeDefault = handler.messages.count
        _ = try await view.evaluateJavaScript(
            common + """
                emit({type:"pmt",components:[64,97].map(componentId=>({componentId,pid:componentId,streamType:13,dataComponentId:12}))});
                emit({type:"moduleListUpdated",componentId:64,dataEventId:1,modules:[{id:0,version:2,size:100}]});
                module(0,64,"startup.bml",doc("default after carousel restart", "240x480"),2);
                """)
        try await handler.waitFor { messages in
            messages.dropFirst(beforeDefault).contains {
                $0["type"] as? String == "documentReady" && $0["value"] as? Bool == true
            }
        }
        let afterExit = handler.messages.dropFirst(beforeDefault).filter {
            $0["type"] as? String == "loaded"
        }
        let acknowledgments = handler.messages.filter {
            $0["type"] as? String == "hybridcastBMLStartup"
        }
        guard acknowledgments.count == 1,
            afterExit.count == 1, afterExit[0]["width"] as? Int == 240
        else { throw Failure("normal startup did not return after the requested document exited") }
        print(
            "PASS WKWebView restored normal default startup after the requested BML document exited"
        )
    }
}

private struct Failure: Error, CustomStringConvertible {
    let message: String
    init(_ message: String) { self.message = message }
    var description: String { message }
}

@MainActor
private final class Messages: NSObject, WKScriptMessageHandler {
    private(set) var messages: [[String: Any]] = []

    func userContentController(
        _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
    ) {
        if let body = message.body as? [String: Any], body["type"] as? String != "storageChanged" {
            messages.append(body)
        }
    }

    func waitFor(_ ready: ([[String: Any]]) -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(6)
        while !ready(messages) {
            guard clock.now < deadline else { throw Failure("BML timed out: \(messages)") }
            try await Task.sleep(for: .milliseconds(25))
        }
    }
}
