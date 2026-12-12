import AppKit
import WebKit

@MainActor private final class Broadcast: NSObject, WKURLSchemeHandler {
    let base = "kiririn-mmt://fixture/data-broadcast/"

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let body = Data("<!doctype html><title>Broadcast</title>".utf8)
        task.didReceive(
            URLResponse(
                url: task.request.url!, mimeType: "text/html", expectedContentLength: body.count,
                textEncodingName: "utf-8"))
        task.didReceive(body)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

@main private struct HTML5NavigationTest {
    @MainActor static func main() async {
        do { try await run() } catch {
            FileHandle.standardError.write(Data("FAIL: \(error)\n".utf8))
            exit(1)
        }
    }

    @MainActor static func run() async throws {
        _ = NSApplication.shared
        let broadcast = Broadcast()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(broadcast, forURLScheme: "kiririn-mmt")
        let runtime = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
        let options =
            #"{"document":"fixture","broadcastBaseUrl":"kiririn-mmt://fixture/data-broadcast/","broadcastSchemes":["kiririn-mmt"],"allowsInternet":true}"#
        config.userContentController.addUserScript(
            .init(
                source: "window.fixtureError = ''; try {\n" + runtime
                    + "\nkiririnHTML5.install(\(options)); } catch(error) { window.fixtureError = String(error); }",
                injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let view = WKWebView(
            frame: CGRect(x: 0, y: 0, width: 1280, height: 720), configuration: config)
        let entry = URL(string: CommandLine.arguments[2])!
        view.load(URLRequest(url: entry))
        for _ in 0..<100 {
            if !view.isLoading, view.url == entry { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let initialization = try await view.evaluateJavaScript("window.fixtureError") as? String
        guard initialization == "" else {
            throw Failure(
                "HTTPS/HTTP runtime initialization: \(initialization ?? "missing document")")
        }
        let base =
            try await view.evaluateJavaScript(
                "navigator.receiverDevice.getSystemInformation(null).baseurl") as? String
        guard base == broadcast.base else {
            throw Failure("Lost native broadcast base: \(base ?? "nil")")
        }
        let maker =
            try await view.evaluateJavaScript(
                "navigator.receiverDevice.getSystemInformation(null).makerid") as? String
        guard maker == "00" else {
            throw Failure("Unexpected communication manufacturer: \(maker ?? "nil")")
        }
        let refused =
            try await view.evaluateJavaScript(
                "navigator.applicationManager.getOwnerApplication().createApplication('kiririn-mmt://other/data-broadcast/app/index.html') === null"
            ) as? Bool
        guard refused == true else { throw Failure("Accepted a different native broadcast origin") }
        let differentPort =
            try await view.evaluateJavaScript(
                "navigator.applicationManager.getOwnerApplication().createApplication('kiririn-mmt://fixture:123/data-broadcast/app/index.html') === null"
            ) as? Bool
        guard differentPort == true else {
            throw Failure("Accepted a different native broadcast port")
        }
        let launched =
            try await view.evaluateJavaScript(
                "navigator.applicationManager.getOwnerApplication().createApplication('\(broadcast.base)app/index.html') !== null"
            ) as? Bool
        guard launched == true else { throw Failure("Failed to return to native broadcast") }
        for _ in 0..<100 {
            if !view.isLoading, view.url?.scheme == "kiririn-mmt" { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard view.url?.absoluteString == broadcast.base + "app/index.html" else {
            throw Failure(
                "Did not navigate back to native broadcast: \(String(describing: view.url))")
        }
        let broadcastMaker =
            try await view.evaluateJavaScript(
                "navigator.receiverDevice.getSystemInformation(null).makerid") as? String
        guard broadcastMaker == "00" else {
            throw Failure("Unexpected broadcast manufacturer: \(broadcastMaker ?? "nil")")
        }
        for (base, schemes, expectedError) in [
            ("https://other.test/data-broadcast/", ["https"], "must be same-origin"),
            ("kiririn-mmt://fixture/data-broadcast/", [], "must use HTTP(S)"),
            ("other-app://fixture/data-broadcast/", ["other-app"], "must be same-origin"),
            ("file:///data-broadcast/", ["file"], "must use HTTP(S)"),
        ] {
            let invalidConfig = WKWebViewConfiguration()
            invalidConfig.websiteDataStore = .nonPersistent()
            let invalidOptions = try JSONSerialization.data(withJSONObject: [
                "document": "fixture", "broadcastBaseUrl": base,
                "broadcastSchemes": schemes, "allowsInternet": true,
            ])
            invalidConfig.userContentController.addUserScript(
                .init(
                    source: "window.fixtureError = ''; try {\n" + runtime
                        + "\nkiririnHTML5.install(\(String(decoding: invalidOptions, as: UTF8.self))); } catch(error) { window.fixtureError = String(error); }",
                    injectionTime: .atDocumentStart, forMainFrameOnly: true))
            let invalidView = WKWebView(frame: .zero, configuration: invalidConfig)
            invalidView.load(URLRequest(url: entry))
            for _ in 0..<100 {
                if !invalidView.isLoading, invalidView.url == entry { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            let error = try await invalidView.evaluateJavaScript("window.fixtureError") as? String
            guard error?.contains(expectedError) == true else {
                throw Failure(
                    "Invalid broadcast base accepted: \(base), \(error ?? "missing error")")
            }
        }
        print(
            "PASS: communication receiver API, native base, origin isolation and broadcast return")
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}
