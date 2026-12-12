import AppKit
import WebKit

@MainActor
private final class Page: NSObject, WKScriptMessageHandler {
    let view: HybridcastHTMLView
    private let window: NSWindow
    private(set) var layouts: [CGRect?] = []

    init(bootstrap: String) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let controller = configuration.userContentController
        // Offscreen WKWebView throttles frames. Keep the layout callback asynchronous.
        let frames = "window.requestAnimationFrame = callback => setTimeout(callback, 0)"
        for script in [frames, bootstrap] {
            controller.addUserScript(
                WKUserScript(
                    source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        view = HybridcastHTMLView(
            frame: CGRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
        view.setValue(false, forKey: "drawsBackground")
        window = NSWindow(
            contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        super.init()
        controller.add(self, name: "hybridcastHost")
        view.onZoomChange = { [weak self] in
            Task { @MainActor in
                try? await self?.run("window.__kiririnHybridcastLayout(true)")
            }
        }
    }

    func userContentController(_: WKUserContentController, didReceive message: WKScriptMessage) {
        if let body = message.body as? [String: Any], body["operation"] as? String == "layout" {
            if view.updateCanvas(from: body) { return }
            layouts.append(view.videoRect(from: body))
        }
    }

    func close() {
        view.configuration.userContentController.removeScriptMessageHandler(
            forName: "hybridcastHost")
        window.close()
    }

    func load(_ html: String, origin: String) async throws {
        layouts = []
        view.setCanvasSize(nil)
        view.loadHTMLString(html, baseURL: URL(string: origin))
        try await eventually("initial document layout") {
            self.layouts.isEmpty ? "no document layout" : nil
        }
        try await run("window.__kiririnHybridcastLayout(true)")
    }

    func resize(width: CGFloat, height: CGFloat) {
        window.setContentSize(CGSize(width: width, height: height))
        view.frame.size = CGSize(width: width, height: height)
    }

    func expect(_ label: String, _ expression: String) async throws {
        try await eventually(label) {
            let value = try await self.view.evaluateJavaScript(expression)
            return value as? Bool == true ? nil : "condition was false"
        }
        print("PASS \(label)")
    }

    func expectLayout(_ label: String, x: Double, y: Double, width: Double, height: Double)
        async throws
    {
        try await eventually(label) {
            guard let rect = self.layouts.last ?? nil else { return "missing video" }
            let expected = CGRect(x: x, y: y, width: width, height: height)
            guard abs(rect.minX - expected.minX) < 0.1, abs(rect.minY - expected.minY) < 0.1,
                abs(rect.width - expected.width) < 0.1, abs(rect.height - expected.height) < 0.1
            else { return "expected \(expected), saw \(rect)" }
            return nil
        }
        print("PASS \(label)")
    }

    func run(_ script: String) async throws {
        _ = try await view.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
    }

    func check(_ label: String, _ pixels: [Pixel]) async throws {
        try await eventually(label) {
            let image = try await self.view.takeSnapshot(configuration: nil)
            guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff)
            else {
                return "snapshot has no bitmap"
            }
            for pixel in pixels {
                let x = pixel.x * bitmap.pixelsWide / Int(self.view.bounds.width)
                let y = pixel.y * bitmap.pixelsHigh / Int(self.view.bounds.height)
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.genericRGB) else {
                    return "missing pixel at (\(pixel.x), \(pixel.y))"
                }
                let actual = [
                    color.redComponent, color.greenComponent, color.blueComponent,
                    color.alphaComponent,
                ]
                if zip(actual, pixel.rgba).contains(where: { abs($0 - $1) > 0.08 }) {
                    return "(\(pixel.x), \(pixel.y)) expected RGBA \(pixel.rgba), saw \(actual)"
                }
            }
            return nil
        }
        print("PASS \(label)")
    }
}

private struct Pixel {
    let x: Int
    let y: Int
    let rgba: [CGFloat]

    init(_ x: Int, _ y: Int, _ rgba: [CGFloat]) {
        self.x = x
        self.y = y
        self.rgba = rgba
    }
}

private struct Failure: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

@MainActor
private func eventually(_ label: String, _ mismatch: () async throws -> String?) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(3)
    while let reason = try await mismatch() {
        guard clock.now < deadline else { throw Failure("\(label): \(reason)") }
        try await Task.sleep(for: .milliseconds(50))
    }
}

@main
private struct HybridcastCompositing {
    static let transparent: [CGFloat] = [0, 0, 0, 0]
    static let blue: [CGFloat] = [0, 0, 1, 1]
    static let green: [CGFloat] = [0, 1, 0, 1]
    static let red: [CGFloat] = [1, 0, 0, 1]
    static let yellow: [CGFloat] = [1, 1, 0, 1]

    @MainActor static func main() async {
        do {
            _ = NSApplication.shared
            try await verify()
        } catch {
            FileHandle.standardError.write(Data("FAIL \(error)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    @MainActor private static func verify() async throws {
        let host = try String(contentsOfFile: "web/bml/dist/hybridcast-host.js", encoding: .utf8)
        let page = Page(
            bootstrap: """
                window.__kiririnHybridcastConfig = {
                    organizationID: 501, applicationID: 27, originalNetworkID: 32768,
                    transportStreamID: 2, serviceID: 3
                };
                \(host)
                """)
        defer { page.close() }

        try await page.load(
            """
            <!doctype html>
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
            <style id="paint">
            body { margin: 0 }
            main { position: relative; width: 400px; height: 300px; background: blue }
            object { position: absolute; left: 100px; top: 80px; width: 160px; height: 100px; z-index: 2 }
            button { position: absolute; left: 130px; top: 100px; width: 50px; height: 32px; z-index: 3;
                     appearance: none; border: 0; background: red }
            </style>
            <main id="content">
              <object style="display:none" type="video/x-arib-mpeg2"></object>
              <object id="tv-picture" type="video/x-iptvf-broadcast"></object>
              <button aria-label="Menu"></button>
            </main>
            """, origin: "https://example.test/arbitrary.html")
        try await page.check(
            "ancestor background reveals the broadcast and its child stays visible",
            [
                Pixel(110, 90, transparent), Pixel(20, 30, blue), Pixel(140, 115, red),
            ])
        try await page.run("document.getElementById('tv-picture').style.backgroundColor = 'black'")
        try await page.check(
            "the broadcast object's own background also reveals the native video",
            [Pixel(110, 90, transparent), Pixel(140, 115, red)])
        try await page.run(
            "document.getElementById('tv-picture').style.removeProperty('background-color')")
        try await page.run(
            """
            const video = document.getElementById('tv-picture');
            Object.assign(video.style, {left: '190px', top: '140px', width: '75px', height: '60px'});
            """)
        try await page.check(
            "movement and resizing restore the old pixels and cut the new rectangle",
            [
                Pixel(110, 90, blue), Pixel(200, 150, transparent), Pixel(270, 150, blue),
            ])
        try await page.expectLayout(
            "updated native video rectangle", x: 190, y: 140, width: 75, height: 60)
        let layoutsBeforeStyleChange = page.layouts.count
        try await page.run(
            "document.getElementById('paint').firstChild.appendData('main {background: lime}')")
        try await page.check(
            "a stylesheet update repaints the background at the same video rectangle",
            [
                Pixel(20, 30, green), Pixel(200, 150, transparent),
            ])
        guard page.layouts.count == layoutsBeforeStyleChange else {
            throw Failure("a background-only change sent a native layout message")
        }
        try await page.run("window.__kiririnHybridcastLayout(false)")
        try await page.check("video permission restores the page paint", [Pixel(200, 150, green)])
        try await page.run("window.__kiririnHybridcastLayout(true)")
        try await page.check(
            "restored video permission reopens the video hole", [Pixel(200, 150, transparent)])
        try await page.run("document.getElementById('tv-picture').style.visibility = 'hidden'")
        try await page.check(
            "hiding video restores the original background", [Pixel(200, 150, green)])
        try await page.run("document.getElementById('tv-picture').style.visibility = 'visible'")
        try await page.check(
            "showing video cuts the background again", [Pixel(200, 150, transparent)])
        try await page.run("document.getElementById('tv-picture').remove()")
        try await page.check(
            "removing video restores the original background", [Pixel(200, 150, green)])

        let stripe = """
            data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Cpath fill='lime' d='M0 0H10V10H0Z'/%3E%3Cpath fill='yellow' d='M10 0H20V10H10Z'/%3E%3C/svg%3E
            """
        try await page.load(
            """
            <!doctype html>
            <style>
            body { margin: 0 }
            object { position: absolute; left: 100px; top: 80px; width: 160px; height: 100px; z-index: 2 }
            article { position: absolute; left: 80px; top: 60px; width: 220px; height: 140px;
                      padding: 5px; border: 5px solid red; z-index: 1; pointer-events: none;
                      background: url("\(stripe)") 5px 5px / 40px 20px repeat-x content-box border-box blue }
            aside { position: absolute; left: 145px; top: 110px; width: 25px; height: 25px;
                    background: red; z-index: -50 }
            #controls { position: absolute; inset: 0; z-index: 3; pointer-events: none }
            img { position: absolute; width: 50px; height: 25px; pointer-events: none }
            #rear-decoration { left: 200px; top: 160px; z-index: -100 }
            #front-decoration { left: 175px; top: 125px; z-index: 4 }
            </style>
            <article></article><object type="video/broadcast"></object>
            <div id="controls"><aside></aside></div>
            <img alt="" id="rear-decoration" src="\(stripe)">
            <img alt="" id="front-decoration" src="\(stripe)">
            """, origin: "https://different.test/player")
        try await page.check(
            "a rear URL background keeps its origin, size, position, repeat and border",
            [
                Pixel(105, 76, green), Pixel(125, 76, yellow), Pixel(145, 76, green),
                Pixel(100, 70, blue), Pixel(81, 105, red), Pixel(110, 90, transparent),
            ])
        try await page.check(
            "paint order preserves pointer-transparent controls and only cuts the rear image",
            [
                Pixel(150, 115, red), Pixel(185, 137, green),
                Pixel(210, 170, transparent),
            ])
        try await page.run("document.documentElement.style.zoom = '0.5'")
        try await page.check(
            "CSS zoom scales the background tiles and the hole together",
            [
                Pixel(52, 38, green), Pixel(62, 38, yellow), Pixel(55, 45, transparent),
                Pixel(75, 57, red),
            ])
        try await page.run("document.documentElement.style.removeProperty('zoom')")
        try await page.run("document.querySelector('article').remove()")
        try await page.check(
            "the rear image stays visible beyond the video",
            [
                Pixel(210, 170, transparent), Pixel(210, 182, green),
            ])

        try await page.load(
            """
            <!doctype html>
            <style>
            html { background: blue }
            body { margin: 20px; background: lime; height: 120px }
            object { position: absolute; left: 70px; top: 100px; width: 180px; height: 100px }
            #gradient { position: absolute; left: 80px; top: 110px; width: 30px; height: 25px;
                        background: linear-gradient(red, red); z-index: -1 }
            #rotated { position: absolute; left: 165px; top: 117px; width: 40px; height: 30px;
                       transform: rotate(25deg); background: yellow; z-index: -1 }
            </style>
            <div id="gradient"></div><div id="rotated"></div><object type="video/x-arib-mpeg2"></object>
            """, origin: "https://backgrounds.test/root")
        try await page.check(
            "root and body backgrounds are cut independently and unsupported paint remains",
            [
                Pixel(40, 40, green), Pixel(40, 180, blue),
                Pixel(145, 115, transparent), Pixel(145, 180, transparent), Pixel(95, 115, red),
                Pixel(185, 130, yellow),
            ])
        try await page.run("document.documentElement.style.background = 'transparent'")
        try await page.check(
            "a propagated body background still covers the canvas outside the cutout",
            [
                Pixel(5, 5, green), Pixel(40, 180, green), Pixel(145, 180, transparent),
                Pixel(95, 115, red),
            ])

        try await page.load(
            """
            <!doctype html>
            <style>
            body { margin: 0 }
            @keyframes shade { from { background-color: blue } to { background-color: lime } }
            main { position: relative; width: 400px; height: 300px;
                   animation: shade 1s linear paused both }
            object { position: absolute; left: 100px; top: 80px; width: 160px; height: 100px; z-index: 2 }
            aside { position: absolute; left: 210px; top: 110px; width: 30px; height: 30px;
                    background: red; transition: background-color 1s }
            </style>
            <main><aside></aside><object type="video/x-iptvf-broadcast"></object></main>
            """, origin: "https://animation.test/player")
        try await page.run("document.querySelector('main').getAnimations()[0].currentTime = 1000")
        try await page.check(
            "animated and transitioning backgrounds retain their original paint",
            [Pixel(20, 30, green), Pixel(110, 90, green), Pixel(220, 120, red)])
        try await verifyViewport(page)
        try await verifyViewportPlacement(page)
        try await verifyFocus(page)
    }

    @MainActor private static func verifyViewport(_ page: Page) async throws {
        page.resize(width: 1280, height: 720)
        let fixed = """
            <!doctype html><meta name="viewport" content="width=1920,height=1080">
            <style>
            body { margin: 0; width: 1920px; height: 1080px; background: blue; overflow: hidden }
            object { position: absolute; left: 360px; top: 144px; width: 1200px; height: 648px }
            button { position: absolute; left: 1800px; top: 1000px; width: 80px; height: 60px;
                     appearance: none; padding: 0; border: 0; background: red }
            </style><object type="video/x-iptvf-broadcast"></object><button>Menu</button>
            """
        try await page.load(fixed, origin: "https://unknown-station.test/home")
        try await page.expectLayout(
            "an unrecognized station's fixed canvas fits", x: 240, y: 96, width: 800, height: 432)
        try await page.check(
            "scaled menus and broadcast cutout remain aligned",
            [
                Pixel(10, 10, blue), Pixel(250, 110, transparent), Pixel(1210, 680, red),
            ])
        try await page.expect(
            "the scaled menu remains clickable",
            "document.elementFromPoint(1210 * innerWidth / 1280,680 * innerHeight / 720)?.tagName === 'BUTTON'"
        )
        page.resize(width: 960, height: 540)
        try await page.expectLayout(
            "resizing recomputes the fit", x: 180, y: 72, width: 600, height: 324)
        try await page.check(
            "resizing moves menus and cutout together",
            [Pixel(190, 85, transparent), Pixel(910, 510, red)])
        page.resize(width: 2200, height: 1300)
        try await page.expectLayout(
            "a fitting canvas is never enlarged", x: 360, y: 144, width: 1200, height: 648)
        page.resize(width: 1280, height: 720)
        try await page.run("document.documentElement.style.zoom = '0.5'")
        try await page.expectLayout(
            "page-owned zoom is not applied twice", x: 180, y: 72, width: 600, height: 324)
        try await page.expect(
            "the authored zoom declaration survives",
            "document.documentElement.style.zoom === '0.5'")
        try await page.run("document.documentElement.style.zoom = '0.8'")
        try await page.expectLayout(
            "authored zoom composes with fitting", x: 240, y: 96, width: 800, height: 432)
        try await page.expect(
            "fitting preserves the authored zoom value",
            "document.documentElement.style.zoom === '0.8'")
        try await page.run(
            "document.documentElement.style.removeProperty('zoom'); document.body.style.transform = 'scale(0.5)'; document.body.style.transformOrigin = '0 0'"
        )
        try await page.expectLayout(
            "a page-owned transform that already fits stays unchanged", x: 180, y: 72, width: 600,
            height: 324)
        try await page.expect(
            "the authored transform survives", "document.body.style.transform === 'scale(0.5)'")

        try await page.run(
            "document.body.style.removeProperty('transform'); document.documentElement.style.transform = 'scale(0.5)'; document.documentElement.style.transformOrigin = '0 0'"
        )
        try await page.expectLayout(
            "a page-owned root transform is not applied twice", x: 180, y: 72, width: 600,
            height: 324)
        try await page.expect(
            "the root transform declaration survives",
            "document.documentElement.style.transform === 'scale(0.5)'")
        try await page.load(
            fixed.replacingOccurrences(of: "width: 1920px; height: 1080px;", with: ""),
            origin: "https://metadata.test/home")
        try await page.expectLayout(
            "numeric viewport dimensions fit a canvas without fixed body dimensions",
            x: 240, y: 96, width: 800, height: 432)

        page.resize(width: 960, height: 540)
        try await page.load(
            """
            <!doctype html><style>
            html, body { font-size: 100%; line-height: 100% }
            body { margin: 0 } main { position: relative; width: 1280px; height: 720px; background: blue }
            object { position: absolute; left: 160px; top: 80px; width: 800px; height: 400px }
            </style><main><object type="video/broadcast"></object></main>
            """, origin: "https://css-stage.test/watch")
        try await page.expectLayout(
            "a CSS-declared 1280 canvas fits without viewport metadata", x: 120, y: 60, width: 600,
            height: 300)
        try await page.expect(
            "inherited percentage fonts do not reject a fixed canvas",
            "Math.abs(innerWidth - 1280) <= 1")
        try await page.run(
            "document.querySelector('main').style.width = '1600px'; document.querySelector('main').style.height = '900px'"
        )
        try await page.expectLayout(
            "stage size changes update the fit", x: 96, y: 48, width: 480, height: 240)
        try await page.run(
            "document.querySelector('main').style.width = 'auto'; document.querySelector('main').style.height = 'auto'"
        )
        try await page.expectLayout(
            "removing the fixed canvas removes the fit", x: 160, y: 80, width: 800, height: 400)
        try await page.run(
            "document.querySelector('main').insertAdjacentHTML('beforeend', '<aside style=\"width:9000px;height:10px\"></aside><aside style=\"width:10px;height:9000px\"></aside>')"
        )
        try await page.expectLayout(
            "incidental scroll lists do not scale the page", x: 160, y: 80, width: 800, height: 400)
        try await page.run(
            "document.body.insertAdjacentHTML('beforeend', '<aside style=\"position:absolute;width:9000px;height:100px\"></aside><aside style=\"position:absolute;width:100px;height:9000px\"></aside>')"
        )
        try await page.expectLayout(
            "top-level positioned scroll lists do not scale the page", x: 160, y: 80, width: 800,
            height: 400)
        try await page.run(
            "document.querySelector('main').style.width = '100%'; document.querySelector('main').style.height = '100vh'"
        )
        try await page.expectLayout(
            "a responsive canvas stays responsive", x: 160, y: 80, width: 800, height: 400)
        try await page.expect(
            "responsive width remains the viewport width",
            "document.querySelector('main').getBoundingClientRect().width === innerWidth")
        try await page.run(
            "document.body.style.cssText = 'margin:0;width:1920px;height:1080px'; document.querySelector('main').style.cssText = 'position:relative;width:auto;height:auto'"
        )
        try await page.expectLayout(
            "a fixed body replaces a responsive stage", x: 80, y: 40, width: 400, height: 200)
        try await page.run("document.body.style.cssText = 'margin:0;width:100vw;height:100vh'")
        try await page.expectLayout(
            "viewport-unit body dimensions restore native zoom", x: 160, y: 80, width: 800,
            height: 400)
        try await page.expect(
            "responsive body releases the old zoom",
            "innerWidth === 960 && getComputedStyle(document.documentElement).zoom === '1'")
        try await page.run(
            "document.head.insertAdjacentHTML('beforeend', '<meta name=viewport content=\"width=1920,height=1080\">')"
        )
        try await page.expectLayout(
            "numeric metadata fits even a viewport-unit body", x: 80, y: 40, width: 400, height: 200
        )
        try await page.run(
            "document.querySelector('meta[name=viewport]').content = 'width=1280,height=720'")
        try await page.expectLayout(
            "metadata changes replace the canvas dimensions", x: 120, y: 60, width: 600, height: 300
        )
        try await page.run("document.querySelector('meta[name=viewport]').remove()")
        try await page.expectLayout(
            "removing metadata restores responsive native zoom", x: 160, y: 80, width: 800,
            height: 400)
        try await page.load(
            "<style>body{margin:0}object{width:100px;height:80px}</style><object type=video/broadcast></object>",
            origin: "https://new-document.test/home")
        try await page.expectLayout(
            "a new responsive document starts at native zoom one", x: 0, y: 0, width: 100,
            height: 80)
        try await page.load(
            "<style>body{margin:0;width:1920px;height:1080px}button{position:absolute;left:1800px;top:1000px}</style><button>Menu</button>",
            origin: "https://html-only.test/home")
        try await page.expect(
            "an HTML-only fixed canvas fits without a broadcast object",
            "Math.abs(innerWidth - 1920) <= 1 && document.querySelector('button').getBoundingClientRect().right <= innerWidth"
        )
        try await page.expect(
            "HTML-only fitting does not create a native video rectangle",
            "!document.querySelector('object')")

    }

    @MainActor private static func verifyViewportPlacement(_ page: Page) async throws {
        page.resize(width: 1280, height: 720)
        let cases = [
            (
                "body translation", "body{width:1920px;height:1080px;transform:translateX(100vw)}",
                ""
            ),
            (
                "ancestor margin", "main{position:relative;width:1920px;height:1080px}",
                "document.body.style.marginLeft='100vw'"
            ),
            ("minimum width", "body{width:1920px;height:1080px;min-width:200vw}", ""),
            ("maximum height", "body{width:1920px;height:1080px;max-height:200vh}", ""),
        ]
        for (label, css, setup) in cases {
            try await page.load(
                """
                <!doctype html><style>body{margin:0}object{width:100px;height:80px}\(css)</style>
                <main><object type=video/broadcast></object></main><script>\(setup)</script>
                """, origin: "https://viewport-position.test/home")
            let authored =
                try await page.view.evaluateJavaScript("document.documentElement.outerHTML")
                as? String
            var zooms: [Double] = []
            for _ in 0..<3 {
                try await page.run("window.__kiririnHybridcastLayout(true)")
                try await Task.sleep(for: .milliseconds(30))
                zooms.append(page.view.pageZoom)
            }
            guard zooms.allSatisfy({ abs($0 - 1) < 0.0001 }) else {
                throw Failure(
                    "viewport-dependent \(label) must not feed back into native zoom: \(zooms)")
            }
            print(
                "PASS viewport-dependent \(label) keeps native zoom stable across repeated layouts")
            let after =
                try await page.view.evaluateJavaScript("document.documentElement.outerHTML")
                as? String
            guard authored == after else {
                throw Failure("viewport-dependent \(label) changed authored markup")
            }
            print("PASS viewport-dependent \(label) leaves authored CSS untouched")
        }
    }

    @MainActor private static func verifyFocus(_ page: Page) async throws {
        page.resize(width: 1280, height: 720)
        try await page.load(
            """
            <!doctype html><style>
            html,body{margin:0;width:1920px;height:1080px;overflow:hidden}
            object{position:absolute;left:365px;top:140px;width:1200px;height:675px}
            .target{position:absolute;top:880px;width:145px;height:145px;margin:0}
            #first{left:268px}#second{left:445px}
            #focus{position:absolute;border:6px solid yellow;margin-left:-6px;margin-top:-6px}
            </style><object type=video/broadcast></object>
            <p class=target id=first></p><p class=target id=second></p><span id=focus></span>
            <script>
            const focus=document.querySelector('#focus');
            let target;
            function moveFocus(id){
                target=document.querySelector(id);
                const rect=target.getBoundingClientRect();
                Object.assign(focus.style,{left:rect.x+'px',top:rect.y+'px',width:rect.width+'px',height:rect.height+'px'});
            }
            moveFocus('#first');
            document.onkeydown=event=>{
                if(event.keyCode===VK_RIGHT)moveFocus('#second');
                if(event.keyCode===VK_LEFT)moveFocus('#first');
            };
            </script>
            """, origin: "https://cursor.test/home")
        let aligned = """
            (()=>{const t=target.getBoundingClientRect(),f=focus.getBoundingClientRect();
            return Math.abs(t.width-145)<0.1&&Math.abs(t.x-f.x-6)<0.1&&Math.abs(t.y-f.y-6)<0.1;})()
            """
        try await page.expect(
            "fitting preserves logical DOM coordinates for the focus frame", aligned)
        for (key, code, target) in [
            ("ArrowRight", 39, "second"), ("ArrowLeft", 37, "first"),
        ] {
            try await page.run(
                "window.__kiririnHybridcastKey(window.__kiririnHybridcastDocument,true,'\(key)',\(code))"
            )
            try await page.expect(
                "focus stays aligned after \(key)",
                aligned + " && target.id === '\(target)'")
        }
        page.resize(width: 960, height: 540)
        try await page.expectLayout(
            "native zoom resizes the page and broadcast together", x: 182.5, y: 70,
            width: 600, height: 337.5)
        try await page.expect("focus remains aligned after resize", aligned)
        try await page.run(
            "window.__kiririnHybridcastKey(window.__kiririnHybridcastDocument,true,'ArrowRight',39)"
        )
        try await page.expect(
            "navigation remains aligned after resize", aligned + " && target.id === 'second'")
    }

}
