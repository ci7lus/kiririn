import Foundation
import Testing

@testable import kiririn

struct CaptureImageSettingsTests {
    @Test func pickerLabelsAndChoices() {
        #expect(CaptureHDRImageFormat.pickerLabel == "出力フォーマット（HDR）")
        #expect(CaptureSDRImageFormat.pickerLabel == "出力フォーマット（SDR）")
        #expect(CaptureHDRImageFormat.allCases == [.hdrHEIF, .sdrHEIF, .sdrJPEG])
        #expect(
            CaptureHDRImageFormat.allCases.map(\.localizedName) == [
                "HDR HEIF", "SDR HEIF", "SDR JPEG",
            ])
        #expect(CaptureSDRImageFormat.allCases == [.heif, .jpeg])
        #expect(CaptureSDRImageFormat.allCases.map(\.localizedName) == ["SDR HEIF", "SDR JPEG"])
    }

    @Test func defaultsAreHDRHEIFAndSDRJPEG() throws {
        try withDefaults { defaults in
            let settings = CaptureImageSettings.load(from: defaults)
            #expect(settings.hdrFormat == .hdrHEIF)
            #expect(settings.sdrFormat == .jpeg)
        }
    }

    @Test(arguments: CaptureHDRImageFormat.allCases, CaptureSDRImageFormat.allCases)
    func selectionsPersistIndependently(hdr: CaptureHDRImageFormat, sdr: CaptureSDRImageFormat)
        throws
    {
        try withDefaults { defaults in
            defaults.set("sdr", forKey: legacyDynamicRangeKey)
            let settings = CaptureImageSettings(hdrFormat: hdr, sdrFormat: sdr)
            settings.save(to: defaults)
            #expect(CaptureImageSettings.load(from: defaults) == settings)
            #expect(defaults.string(forKey: CaptureImageSettings.hdrFormatKey) == hdr.rawValue)
            #expect(defaults.string(forKey: CaptureImageSettings.sdrFormatKey) == sdr.rawValue)
            #expect(defaults.object(forKey: legacyDynamicRangeKey) == nil)
        }
    }

    @Test(arguments: [
        ("source", "jpeg", CaptureHDRImageFormat.hdrHEIF, CaptureSDRImageFormat.jpeg),
        ("source", "heif", .hdrHEIF, .heif),
        ("sdr", "jpeg", .sdrJPEG, .jpeg),
        ("sdr", "heif", .sdrHEIF, .heif),
        ("invalid", "heif", .hdrHEIF, .heif),
        ("sdr", "invalid", .sdrJPEG, .jpeg),
    ])
    func legacySettingsMigrate(
        range: String, format: String, expectedHDR: CaptureHDRImageFormat,
        expectedSDR: CaptureSDRImageFormat
    ) throws {
        try withDefaults { defaults in
            defaults.set(range, forKey: legacyDynamicRangeKey)
            defaults.set(format, forKey: CaptureImageSettings.sdrFormatKey)
            let settings = CaptureImageSettings.load(from: defaults)
            #expect(
                settings == CaptureImageSettings(hdrFormat: expectedHDR, sdrFormat: expectedSDR))
            #expect(
                defaults.string(forKey: CaptureImageSettings.hdrFormatKey) == expectedHDR.rawValue)
            #expect(defaults.object(forKey: legacyDynamicRangeKey) == nil)
        }
    }

    @Test func existingSDRChoiceSurvivesWithoutLegacyRange() throws {
        try withDefaults { defaults in
            defaults.set("heif", forKey: CaptureImageSettings.sdrFormatKey)
            let settings = CaptureImageSettings.load(from: defaults)
            #expect(settings.hdrFormat == .hdrHEIF)
            #expect(settings.sdrFormat == .heif)
        }
    }

    @Test(arguments: CaptureHDRImageFormat.allCases)
    func explicitHDRSelectionWinsOverLegacy(hdr: CaptureHDRImageFormat) throws {
        try withDefaults { defaults in
            defaults.set(hdr.rawValue, forKey: CaptureImageSettings.hdrFormatKey)
            defaults.set("sdr", forKey: legacyDynamicRangeKey)
            defaults.set("heif", forKey: CaptureImageSettings.sdrFormatKey)
            #expect(CaptureImageSettings.load(from: defaults).hdrFormat == hdr)
        }
    }

    @Test func invalidNewValuesUseDefaultsInsteadOfLegacy() throws {
        try withDefaults { defaults in
            defaults.set("invalid", forKey: CaptureImageSettings.hdrFormatKey)
            defaults.set("invalid", forKey: CaptureImageSettings.sdrFormatKey)
            defaults.set("sdr", forKey: legacyDynamicRangeKey)
            let settings = CaptureImageSettings.load(from: defaults)
            #expect(settings.hdrFormat == .hdrHEIF)
            #expect(settings.sdrFormat == .jpeg)
        }
    }

    @Test func wrongStoredHDRTypeUsesDefaultInsteadOfLegacy() throws {
        try withDefaults { defaults in
            defaults.set(7, forKey: CaptureImageSettings.hdrFormatKey)
            defaults.set("sdr", forKey: legacyDynamicRangeKey)
            defaults.set("heif", forKey: CaptureImageSettings.sdrFormatKey)
            #expect(CaptureImageSettings.load(from: defaults).hdrFormat == .hdrHEIF)
        }
    }

    @Test func migratedHDRChoiceDoesNotDriftWhenSDRChoiceChanges() throws {
        try withDefaults { defaults in
            defaults.set("sdr", forKey: legacyDynamicRangeKey)
            defaults.set("jpeg", forKey: CaptureImageSettings.sdrFormatKey)
            #expect(CaptureImageSettings.load(from: defaults).hdrFormat == .sdrJPEG)
            defaults.set("heif", forKey: CaptureImageSettings.sdrFormatKey)
            let reloaded = CaptureImageSettings.load(from: defaults)
            #expect(reloaded.hdrFormat == .sdrJPEG)
            #expect(reloaded.sdrFormat == .heif)
        }
    }

    private let legacyDynamicRangeKey = "kiririn.capture.dynamic_range"

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "kiririn.capture-settings.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }
}
