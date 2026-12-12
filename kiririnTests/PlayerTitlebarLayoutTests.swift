#if os(macOS)
    import AppKit
    import Testing

    @testable import kiririn

    @Suite(.serialized) @MainActor struct PlayerTitlebarLayoutTests {
        @Test func bundledBroadcastFontLoads() throws {
            _ = try #require(SourceHanSansFont.shared)
        }

        @Test func fileSubtitleShowsProgramTitleAndAvailableDetails() {
            let content = PlayerTitlebarContent_macOS(
                title: "番組名", serviceName: "放送局", timeRange: "10:00-10:30",
                nextProgram: "番組説明", subtitleTitle: "番組名"
            )
            #expect(content.subtitle == "番組名｜放送局｜10:00-10:30｜番組説明")

            let titleOnly = PlayerTitlebarContent_macOS(
                title: "番組名", serviceName: nil, timeRange: nil, nextProgram: nil,
                subtitleTitle: "番組名"
            )
            #expect(titleOnly.subtitle == "番組名")
        }

        @Test func programAvailabilityPreservesWindowOwnerTextAndToolbarLayout() {
            _ = NSApplication.shared
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 640, height: 360),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            let controller = PlayerTitlebarController_macOS()
            defer {
                controller.detach()
                window.close()
            }

            let known = PlayerTitlebarContent_macOS(
                title: "ニュース", serviceName: "放送局", timeRange: "10:00-10:30",
                nextProgram: "次の番組 10:30-11:00 天気予報"
            )
            let unknown = PlayerTitlebarContent_macOS(
                title: "放送局", serviceName: "放送局", timeRange: nil, nextProgram: nil
            )
            controller.update(known)
            controller.attach(to: window)

            for content in [known, unknown, known] {
                window.title = content.title
                window.subtitle = content.subtitle
                controller.update(content)
                #expect(window.title == (content == known ? "ニュース" : "放送局"))
                #expect(
                    window.subtitle
                        == (content == known
                            ? "放送局｜10:00-10:30｜次の番組 10:30-11:00 天気予報" : ""))
                #expect(window.toolbarStyle == .unified)
            }
        }

        @Test func controllerContentDoesNotOverwriteWindowOwnerText() {
            _ = NSApplication.shared
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 640, height: 360),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            let controller = PlayerTitlebarController_macOS()
            defer {
                controller.detach()
                window.close()
            }

            window.title = "ウィンドウ所有者の番組名"
            window.subtitle = "ウィンドウ所有者の放送局"
            controller.attach(to: window)
            #expect(window.title == "ウィンドウ所有者の番組名")
            #expect(window.subtitle == "ウィンドウ所有者の放送局")

            controller.update(
                PlayerTitlebarContent_macOS(
                    title: "フォント照合用の番組名", serviceName: "フォント照合用の放送局",
                    timeRange: nil, nextProgram: nil
                )
            )
            #expect(window.title == "ウィンドウ所有者の番組名")
            #expect(window.subtitle == "ウィンドウ所有者の放送局")
            #expect(window.toolbarStyle == .unified)
        }

        @Test func resizeAndWindowUpdatesPreserveProgramChanges() async throws {
            _ = NSApplication.shared
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 640, height: 360),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            let controller = PlayerTitlebarController_macOS()
            defer {
                controller.detach()
                window.close()
            }

            let known = PlayerTitlebarContent_macOS(
                title: "ニュース🈑", serviceName: "放送局", timeRange: "19:00-19:30",
                nextProgram: "次の番組19:30-20:00天気予報"
            )
            let unknown = PlayerTitlebarContent_macOS(
                title: "放送局", serviceName: "放送局", timeRange: nil, nextProgram: nil
            )
            controller.attach(to: window)

            for (index, content) in [known, unknown, known].enumerated() {
                window.title = content.title
                window.subtitle = content.subtitle
                controller.update(content)
                let expectedToolbar = try #require(window.toolbar)
                window.setContentSize(
                    NSSize(width: 800 + index * 40, height: 450 + index * 20)
                )
                window.contentView?.layoutSubtreeIfNeeded()
                NotificationCenter.default.post(
                    name: NSWindow.didUpdateNotification, object: window)
                try await Task.sleep(for: .milliseconds(80))

                #expect(window.title == (index == 1 ? "放送局" : "ニュース🈑"))
                #expect(
                    window.subtitle
                        == (index == 1 ? "" : "放送局｜19:00-19:30｜次の番組19:30-20:00天気予報")
                )
                #expect(window.toolbar === expectedToolbar)
                #expect(window.toolbarStyle == .unified)
            }
        }
    }
#endif
