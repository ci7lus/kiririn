import Foundation
import KirinoPlayer
import Sentry
import Testing

@testable import kiririn

@MainActor
@Suite struct PlaybackCrashContextTests {
    @Test func contextOmitsIdentifiersOfThePlayedItem() throws {
        let url = try #require(URL(string: "https://user:pass@tv.example.com/secret?token=abc"))
        let sources: [PlayableSource] = [
            .liveService(serviceUniqueId: "secret-service"),
            .recordedFile(recordId: "secret-record", variantId: "v", serverId: "secret-server"),
            .fileURL(URL(fileURLWithPath: "/Users/someone/secret.ts"), bookmarkData: nil),
            .directURL(url),
        ]
        for source in sources {
            let reporter = PlaybackCrashReporter()
            reporter.begin(
                engine: .kirino, source: source,
                deinterlace: DeinterlaceMode(.bwdif, output: .perFrame, inverseTelecine: true))
            let dictionary = try #require(reporter.context?.dictionary)
            let text = String(describing: dictionary)
            #expect(!text.contains("secret"))
            #expect(!text.contains("example"))
            #expect(dictionary["deinterlace"] as? String == "bwdif")
            #expect(dictionary["inverse_telecine"] as? Bool == true)
            #expect(JSONSerialization.isValidJSONObject(dictionary))
            reporter.end()
            #expect(reporter.context == nil)
        }
    }

    @Test func updatesAreIgnoredAfterPlaybackEnds() {
        let reporter = PlaybackCrashReporter()
        reporter.update { $0.state = .playing }
        #expect(reporter.context == nil)
        reporter.begin(engine: .vlc, source: .liveService(serviceUniqueId: "1"))
        reporter.update { $0.state = .playing }
        #expect(reporter.context?.state == .playing)
        reporter.end()
        reporter.update { $0.state = .paused }
        #expect(reporter.context == nil)
    }

    @Test func closingTheLatestPlayerFallsBackToTheRemainingOne() {
        let first = PlaybackCrashReporter()
        let second = PlaybackCrashReporter()
        first.begin(engine: .kirino, source: .liveService(serviceUniqueId: "1"))
        second.begin(engine: .vlc, source: .liveService(serviceUniqueId: "2"))
        #expect(PlaybackCrashReporter.latest === second)
        second.end()
        #expect(PlaybackCrashReporter.latest === first)
        first.end()
        #expect(PlaybackCrashReporter.latest !== first)
    }

    @Test func closingAnOlderPlayerKeepsTheLatestOne() {
        let first = PlaybackCrashReporter()
        let second = PlaybackCrashReporter()
        first.begin(engine: .kirino, source: .liveService(serviceUniqueId: "1"))
        second.begin(engine: .vlc, source: .liveService(serviceUniqueId: "2"))
        first.end()
        #expect(PlaybackCrashReporter.latest === second)
        second.end()
    }
}

@Suite struct CrashPrivacyFilterTests {
    private func makeEvent(mechanismType: String, value: String) -> Event {
        let event = Event(level: .fatal)
        let exception = Exception(value: value, type: "EXC_BAD_ACCESS")
        exception.mechanism = Mechanism(type: mechanismType)
        event.exceptions = [exception]
        return event
    }

    @Test func automaticBreadcrumbsKeepOnlyKnownKeys() {
        let breadcrumb = Breadcrumb(level: .info, category: "ui.lifecycle")
        breadcrumb.message = "secret"
        breadcrumb.setData(value: "番組名", key: "title")
        breadcrumb.setData(value: "server.secret", key: "accessibilityIdentifier")
        breadcrumb.setData(value: "PlayerViewController", key: "screen")
        let filtered = CrashPrivacyFilter.filter(breadcrumb)
        #expect(filtered.message == nil)
        #expect(filtered.data?.keys.sorted() == ["screen"])
    }

    @Test func playbackBreadcrumbsAreKept() {
        let breadcrumb = Breadcrumb(level: .info, category: CrashPrivacyFilter.playbackCategory)
        breadcrumb.message = "operation"
        breadcrumb.setData(value: "シーク", key: "operation")
        let filtered = CrashPrivacyFilter.filter(breadcrumb)
        #expect(filtered.message == "operation")
        #expect(filtered.data?["operation"] as? String == "シーク")
    }

    @Test(arguments: ["mach", "signal", "nsexception", "cpp_exception", "NSError", "user"])
    func exceptionTextIsDropped(mechanismType: String) throws {
        let event = makeEvent(mechanismType: mechanismType, value: "secret")
        let mechanism = try #require(event.exceptions?.first?.mechanism)
        mechanism.desc = "secret"
        mechanism.data = ["crash_info_messages": ["secret"], "relevant_address": "0x8"]
        let exception = try #require(CrashPrivacyFilter.filter(event).exceptions?.first)
        #expect(exception.value == nil)
        #expect(exception.mechanism?.desc == nil)
        #expect(exception.mechanism?.data?.keys.sorted() == ["relevant_address"])
    }

    @Test func typeTakenFromTheReasonIsReplaced() {
        let event = makeEvent(mechanismType: "user", value: "secret")
        event.exceptions?.first?.type = "secret"
        #expect(
            CrashPrivacyFilter.filter(event).exceptions?.first?.type == "User Reported Exception")
    }

    @Test(arguments: ["AppHang", "mx_hang_diagnostic"])
    func hangDurationIsKept(mechanismType: String) {
        let event = makeEvent(mechanismType: mechanismType, value: "App hanging for 2 s.")
        #expect(
            CrashPrivacyFilter.filter(event).exceptions?.first?.value == "App hanging for 2 s.")
    }

    @Test func eventsDropFreeTextAndUnknownContexts() {
        let event = Event(level: .fatal)
        event.message = SentryMessage(formatted: "secret")
        event.extra = ["key": "secret"]
        event.context = ["user info": ["url": "secret"], "playback": ["dvr": true]]
        let breadcrumb = Breadcrumb(level: .info, category: "touch")
        breadcrumb.message = "secret"
        event.breadcrumbs = [breadcrumb]
        let filtered = CrashPrivacyFilter.filter(event)
        #expect(filtered.message == nil)
        #expect(filtered.extra == nil)
        #expect(filtered.context?.keys.sorted() == ["playback"])
        #expect(filtered.breadcrumbs?.first?.message == nil)
    }

    @Test(arguments: [
        ("/Users/someone/Applications/kiririn.app/Contents/MacOS/kiririn", "kiririn"),
        ("/Volumes/someone/kiririn.app/Contents/MacOS/kiririn", "kiririn"),
        (
            "/Applications/kiririn.app/Contents/MacOS/kiririn",
            "/Applications/kiririn.app/Contents/MacOS/kiririn"
        ),
        ("/usr/lib/libobjc.A.dylib", "/usr/lib/libobjc.A.dylib"),
    ])
    func imagePathsOmitUserFolders(path: String, expected: String) {
        let event = makeEvent(mechanismType: "mach", value: "")
        let image = DebugMeta()
        image.codeFile = path
        event.debugMeta = [image]
        let exceptionFrame = Frame()
        exceptionFrame.package = path
        event.exceptions?.first?.stacktrace = SentryStacktrace(
            frames: [exceptionFrame], registers: [:])
        let threadFrame = Frame()
        threadFrame.package = path
        let thread = SentryThread(threadId: 0)
        thread.stacktrace = SentryStacktrace(frames: [threadFrame], registers: [:])
        event.threads = [thread]

        let filtered = CrashPrivacyFilter.filter(event)
        #expect(filtered.debugMeta?.first?.codeFile == expected)
        #expect(filtered.exceptions?.first?.stacktrace?.frames.first?.package == expected)
        #expect(filtered.threads?.first?.stacktrace?.frames.first?.package == expected)
    }
}
