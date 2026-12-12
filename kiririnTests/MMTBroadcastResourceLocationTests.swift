import Foundation
import Testing

@testable import kiririn

@Suite struct MMTBroadcastResourceLocationTests {
    @Test func resolvesTheEntireDirectory() throws {
        let value = try #require(
            MMTBroadcastResourceLocation(
                url: URL(string: "kiririn-mmt://test/data-broadcast/app/")!,
                baseDirectories: ["app"], defaultBase: "app"))
        #expect(value.baseDirectory == "app")
        #expect(value.path == "")
    }
    @Test func preservesSubdirectoryRequests() throws {
        let value = try #require(
            MMTBroadcastResourceLocation(
                url: URL(string: "kiririn-mmt://test/data-broadcast/app/sub/?version=2#top")!,
                baseDirectories: ["app"], defaultBase: "app"))
        #expect(value.path == "sub/")
    }
    @Test func choosesTheMostSpecificScope() throws {
        let value = try #require(
            MMTBroadcastResourceLocation(
                url: URL(string: "kiririn-mmt://test/data-broadcast/app/sub/a%20b.html?version=2")!,
                baseDirectories: ["app", "app/sub"], defaultBase: "app"))
        #expect(value.baseDirectory == "app/sub")
        #expect(value.path == "a b.html")
    }
    @Test func resolvesLegacyRootRelativeFiles() throws {
        let value = try #require(
            MMTBroadcastResourceLocation(
                url: URL(string: "kiririn-mmt://test/legacy/file.html")!,
                baseDirectories: ["app"], defaultBase: "app"))
        #expect(value.baseDirectory == "app")
        #expect(value.path == "legacy/file.html")
    }
    @Test func refusesAnUnavailableScope() {
        #expect(
            MMTBroadcastResourceLocation(
                url: URL(string: "kiririn-mmt://test/data-broadcast/app/")!,
                baseDirectories: [], defaultBase: "app") == nil)
    }
}
