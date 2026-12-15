import CoreGraphics
import Foundation
import Testing

@testable import kiririn

@Suite struct DataBroadcastBrowserModelsTests {
    private let base = URL(string: "kiririn-bml://app/bml.html")!

    @Test func pageIdentityRoundTripsThroughTheContentURL() throws {
        let url = try #require(BMLPageIdentity.url(base: base, page: 7))
        #expect(url.absoluteString == "kiririn-bml://app/bml.html?page=7")
        #expect(url.path == "/bml.html")
        #expect(BMLPageIdentity.page(of: url) == 7)
    }

    @Test func urlWithoutPageHasNoIdentity() {
        #expect(BMLPageIdentity.page(of: base) == nil)
        #expect(BMLPageIdentity.page(of: nil) == nil)
    }

    @MainActor @Test func reusedBridgeRequestIDStartsANewInput() {
        func request() -> DataBroadcastSession.InputRequest {
            .init(
                bridgeRequestID: 1, characterType: "number", maxLength: 4, value: "",
                isSecure: false)
        }

        let first = request()
        let next = request()
        #expect(first.bridgeRequestID == next.bridgeRequestID)
        #expect(first.id != next.id)
    }

    @Test func mmtFullScreenVideoStaysCenteredInPortrait() {
        let layout = MMTDisplayLayout(
            aspectRatio: 16.0 / 9, unitVideoRect: CGRect(x: 0, y: 0, width: 1, height: 1))
        let portrait = CGRect(x: 0, y: 0, width: 393, height: 759)
        let stage = layout.stageFrame(in: portrait)
        #expect(stage.midY == portrait.midY)
        #expect(stage.width == portrait.width)
        #expect(stage.height == 393.0 * 9 / 16)
        #expect(layout.videoFrame(in: stage) == stage)
    }

    @Test func mmtInsetVideoFollowsTheSameStageAcrossRotation() {
        let layout = MMTDisplayLayout(
            aspectRatio: 16.0 / 9,
            unitVideoRect: CGRect(x: 864.0 / 3840, y: 56.0 / 2160, width: 0.75, height: 0.75))
        let expanded = CGRect(x: 0, y: 0, width: 480, height: 270)
        let landscape = CGRect(x: 0, y: 0, width: 1200, height: 540)
        #expect(layout.stageFrame(in: expanded) == expanded)
        #expect(layout.videoFrame(in: expanded) == CGRect(x: 108, y: 7, width: 360, height: 202.5))
        let stage = layout.stageFrame(in: landscape)
        #expect(stage == CGRect(x: 120, y: 0, width: 960, height: 540))
        #expect(layout.videoFrame(in: stage) == CGRect(x: 336, y: 14, width: 720, height: 405))
    }

    @MainActor @Test func layoutPublishesOnlyTheLastRegionAfterChangesSettle() async throws {
        let layout = DataBroadcastLayout<CGRect?>(nil)
        let intermediate = CGRect(x: 20, y: 10, width: 400, height: 225)
        let settled = CGRect(x: 80, y: 40, width: 480, height: 270)

        layout.schedule(intermediate)
        layout.schedule(settled)
        #expect(layout.value == nil)

        try await Task.sleep(for: .milliseconds(350))
        #expect(layout.value == settled)
    }

    @MainActor @Test func resettingLayoutDiscardsUpdatesFromTheOldPage() async throws {
        let oldRegion = CGRect(x: 20, y: 10, width: 400, height: 225)
        let layout = DataBroadcastLayout<CGRect?>(oldRegion)

        layout.schedule(CGRect(x: 80, y: 40, width: 480, height: 270))
        layout.reset(to: nil)
        #expect(layout.value == nil)

        try await Task.sleep(for: .milliseconds(350))
        #expect(layout.value == nil)
    }

    @Test func reloadLimitStopsARepeatingCrashAndRecoversAfterTheWindow() {
        var limit = BMLBrowserReloadLimit()
        let start = Date(timeIntervalSince1970: 1000)
        let results = [0.0, 1, 2, 3, 61].map {
            limit.allowsReload(at: start.addingTimeInterval($0))
        }
        #expect(results == [true, true, true, false, true])
    }

    @Test func heldKeyIsReleasedOnceByItsPhysicalKey() {
        var held = BMLHeldKeys<UInt16, Int>()
        held.press(126, key: 1)
        let first = held.release(126)
        let second = held.release(126)
        #expect(first == 1)
        #expect(second == nil)
    }

    @Test func releaseAllEmptiesEveryHeldKey() {
        var held = BMLHeldKeys<UInt16, Int>()
        held.press(126, key: 1)
        held.press(36, key: 18)
        let first = held.releaseAll()
        let second = held.releaseAll()
        #expect(first.sorted() == [1, 18])
        #expect(second.isEmpty)
    }
}
