import Foundation
import KirinoPlayer
import Testing

@testable import kiririn

@MainActor
@Suite struct PlayerDeinterlaceSettingsTests {
    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let name = "PlayerDeinterlaceSettingsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try body(defaults)
    }

    @Test func unsetOrUnknownValuesUseDefaults() throws {
        try withDefaults { defaults in
            let expected = PlayerDeinterlaceSettings.mode(in: defaults)
            #expect(expected.algorithm == .yadif)
            #expect(!expected.inverseTelecine)

            defaults.set("bwdif", forKey: "kirinoDeinterlaceAlgorithm")
            defaults.set("unknown", forKey: PlayerDeinterlaceSettings.outputKey)
            #expect(PlayerDeinterlaceSettings.mode(in: defaults) == expected)
        }
    }

    @Test(arguments: [false, true])
    func storedDeinterlaceSettingsApplyWithInverseTelecineOff(useBWDIF: Bool) throws {
        try withDefaults { defaults in
            defaults.set(useBWDIF, forKey: PlayerDeinterlaceSettings.useBWDIFKey)
            defaults.set("perFrame", forKey: PlayerDeinterlaceSettings.outputKey)
            defaults.set(true, forKey: "kirinoInverseTelecineEnabled")
            #expect(
                PlayerDeinterlaceSettings.mode(in: defaults)
                    == DeinterlaceMode(
                        useBWDIF ? .bwdif : .yadif, output: .perFrame, inverseTelecine: false))
        }
    }

    @Test func appliedProcessingUsesTheSettingsWording() {
        #expect(VideoProcessing.progressive.label == "適用なし")
        #expect(
            VideoProcessing.deinterlaced(.yadif, output: .perField).label == "YADIF（フィールドごと）")
        #expect(
            VideoProcessing.deinterlaced(.bwdif, output: .perFrame).label == "BWDIF（フレームごと）")
        #expect(VideoProcessing.inverseTelecine.label == "逆テレシネ")
    }
}
