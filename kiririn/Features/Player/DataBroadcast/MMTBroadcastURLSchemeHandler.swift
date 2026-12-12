import Foundation
import WebKit

@MainActor
final class MMTBroadcastURLSchemeHandler: NSObject, WKURLSchemeHandler {
    struct Response: Sendable {
        var status = 200
        var contentType = "application/octet-stream"
        var body = Data()
    }

    static let scheme = "kiririn-mmt"
    let origin = URL(string: "kiririn-mmt://\(UUID().uuidString.lowercased())/")!
    var resource: ((URL) async -> Response)?

    private struct Request {
        let generation: UUID
        let task: Task<Void, Never>
    }

    private var requests: [ObjectIdentifier: Request] = [:]
    // WebKit exposes a plain URLResponse for custom-scheme navigations, so retain
    // the provider status for the main-frame policy independently of that response.
    private var navigationURL: URL?
    private var navigationStatus: Int?

    func prepareNavigation(to url: URL) {
        navigationURL = Self.navigationRequestURL(url)
        navigationStatus = nil
    }

    func status(forNavigationTo url: URL) -> Int? {
        navigationURL == Self.navigationRequestURL(url) ? navigationStatus : nil
    }

    private static func navigationRequestURL(_ url: URL) -> URL {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: true)
        components?.fragment = nil
        return components?.url ?? url
    }

    func stop() {
        resource = nil
        navigationURL = nil
        navigationStatus = nil
        let pending = requests.values
        requests.removeAll()
        for request in pending { request.task.cancel() }
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url,
            url.scheme == Self.scheme, url.host == origin.host, url.port == nil,
            url.user == nil, url.password == nil,
            ["GET", "HEAD"].contains(urlSchemeTask.request.httpMethod ?? "GET")
        else {
            urlSchemeTask.didFailWithError(URLError(.unsupportedURL))
            return
        }
        let identifier = ObjectIdentifier(urlSchemeTask)
        let generation = UUID()
        let task = Task { [weak self] in
            guard let self else { return }
            let response = await resource?(url) ?? Response(status: 410)
            guard !Task.isCancelled, requests[identifier]?.generation == generation else { return }
            requests.removeValue(forKey: identifier)
            guard
                let reply = HTTPURLResponse(
                    url: url, statusCode: response.status, httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": response.contentType.replacingOccurrences(
                            of: "\r", with: ""
                        )
                        .replacingOccurrences(of: "\n", with: ""),
                        "Content-Length": String(response.body.count),
                        "Cache-Control": "no-store",
                    ])
            else {
                urlSchemeTask.didFailWithError(URLError(.badServerResponse))
                return
            }
            if navigationURL == Self.navigationRequestURL(url) {
                navigationStatus = response.status
            }
            urlSchemeTask.didReceive(reply)
            if urlSchemeTask.request.httpMethod != "HEAD" {
                urlSchemeTask.didReceive(response.body)
            }
            urlSchemeTask.didFinish()
        }
        requests[identifier] = Request(generation: generation, task: task)
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        requests.removeValue(forKey: ObjectIdentifier(urlSchemeTask))?.task.cancel()
    }
}
