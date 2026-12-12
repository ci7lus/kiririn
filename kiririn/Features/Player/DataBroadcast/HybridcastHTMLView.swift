import WebKit

@MainActor
final class HybridcastHTMLView: WKWebView {
    var onZoomChange: (() -> Void)?
    private var canvasSize: CGSize?

    func updateCanvas(from layout: [String: Any]) -> Bool {
        guard let width = layout["canvasWidth"] as? Double,
            let height = layout["canvasHeight"] as? Double
        else { return setCanvasSize(nil) }
        return setCanvasSize(CGSize(width: width, height: height))
    }

    func videoRect(from body: [String: Any]) -> CGRect? {
        guard let x = body["x"] as? Double, let y = body["y"] as? Double,
            let width = body["width"] as? Double, let height = body["height"] as? Double,
            let viewportWidth = body["viewportWidth"] as? Double,
            let viewportHeight = body["viewportHeight"] as? Double,
            [x, y, width, height, viewportWidth, viewportHeight].allSatisfy(\.isFinite),
            width > 0, height > 0, viewportWidth > 0, viewportHeight > 0,
            bounds.width > 0, bounds.height > 0
        else { return nil }
        let rect = CGRect(
            x: x * bounds.width / viewportWidth,
            y: y * bounds.height / viewportHeight,
            width: width * bounds.width / viewportWidth,
            height: height * bounds.height / viewportHeight
        ).intersection(bounds)
        return rect.isEmpty || rect.isNull ? nil : rect
    }

    @discardableResult
    func setCanvasSize(_ size: CGSize?) -> Bool {
        canvasSize = size.flatMap { size in
            size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
                ? size : nil
        }
        return updateZoom()
    }

    private func updateZoom() -> Bool {
        let zoom: Double
        if let canvasSize, bounds.width > 0, bounds.height > 0 {
            zoom = min(1, bounds.width / canvasSize.width, bounds.height / canvasSize.height)
        } else {
            zoom = 1
        }
        guard abs(pageZoom - zoom) > 0.0001 else { return false }
        pageZoom = zoom
        onZoomChange?()
        return true
    }

    #if os(macOS)
        override func layout() {
            super.layout()
            _ = updateZoom()
        }
    #else
        override func layoutSubviews() {
            super.layoutSubviews()
            _ = updateZoom()
        }
    #endif
}
