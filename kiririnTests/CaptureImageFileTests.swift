import CoreImage
import Foundation
import ImageIO
import Testing

@testable import kiririn

struct CaptureImageFileTests {
    @Test(arguments: ["heic", "jpg"])
    func metadataUpdatesPreserveEncodedImage(fileExtension: String) throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension(fileExtension)
        defer { try? FileManager.default.removeItem(at: url) }
        try fixture(fileExtension: fileExtension).write(to: url)
        let originalSource = try source(at: url)
        let originalProperties = try properties(of: originalSource)
        let originalPixels = try pixels(of: originalSource)
        let date = Date(timeIntervalSince1970: 1_700_000_000)

        for index in 1...3 {
            try CaptureImageFile.applyMetadata(
                to: url, programName: "番組\(index)", serviceName: "放送局", caption: "字幕",
                date: date, overlayPluginManifestIDsCSV: "plugin.one,plugin.two")
            let updatedSource = try source(at: url)
            let updatedProperties = try properties(of: updatedSource)
            #expect(CGImageSourceGetType(updatedSource) == CGImageSourceGetType(originalSource))
            #expect(updatedProperties[kCGImagePropertyPixelWidth] as? Int == 64)
            #expect(updatedProperties[kCGImagePropertyPixelHeight] as? Int == 48)
            #expect(
                updatedProperties[kCGImagePropertyDepth] as? Int
                    == (fileExtension == "heic" ? 10 : 8))
            #expect(
                updatedProperties[kCGImagePropertyProfileName] as? String
                    == originalProperties[kCGImagePropertyProfileName] as? String)
            if fileExtension == "heic" {
                #expect(
                    (updatedProperties[kCGImagePropertyProfileName] as? String)?.contains("HLG")
                        == true)
            }
            #expect(try pixels(of: updatedSource) == originalPixels)
            let iptc = try #require(
                updatedProperties[kCGImagePropertyIPTCDictionary] as? [CFString: Any])
            #expect(iptc[kCGImagePropertyIPTCHeadline] as? String == "番組\(index)")
            #expect(iptc[kCGImagePropertyIPTCCredit] as? String == "放送局")
            #expect(iptc[kCGImagePropertyIPTCCaptionAbstract] as? String == "字幕")
            let metadata = try #require(CGImageSourceCopyMetadataAtIndex(updatedSource, 0, nil))
            let dateTag = try #require(
                CGImageMetadataCopyTagMatchingImageProperty(
                    metadata, kCGImagePropertyIPTCDictionary, kCGImagePropertyIPTCDateCreated))
            let dateString = try #require(CGImageMetadataTagCopyValue(dateTag) as? String)
            #expect(ISO8601DateFormatter().date(from: dateString) == date)
            #expect(
                iptc[kCGImagePropertyIPTCSpecialInstructions] as? String
                    == "overlay_plugin_manifest_ids=plugin.one,plugin.two")
            #expect(iptc[kCGImagePropertyIPTCKeywords] as? [String] == ["plugin.one,plugin.two"])
        }

        try CaptureImageFile.applyMetadata(
            to: url, programName: nil, serviceName: nil, caption: "", date: nil)
        let retainedIPTC = try #require(
            properties(of: source(at: url))[kCGImagePropertyIPTCDictionary] as? [CFString: Any])
        #expect(retainedIPTC[kCGImagePropertyIPTCHeadline] as? String == "番組3")
        #expect(retainedIPTC[kCGImagePropertyIPTCCaptionAbstract] as? String == "字幕")
        #expect(
            retainedIPTC[kCGImagePropertyIPTCKeywords] as? [String] == ["plugin.one,plugin.two"])
        #expect(try pixels(of: source(at: url)) == originalPixels)
    }

    @Test func invalidImageIsUnchangedWhenMetadataFails() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString + ".heic")
        defer { try? FileManager.default.removeItem(at: url) }
        let original = Data("invalid image".utf8)
        try original.write(to: url)

        #expect(throws: (any Error).self) {
            try CaptureImageFile.applyMetadata(
                to: url, programName: "番組", serviceName: nil, caption: nil, date: nil)
        }

        #expect(try Data(contentsOf: url) == original)
    }

    private func fixture(fileExtension: String) throws -> Data {
        let image = try #require(
            CIFilter(
                name: "CILinearGradient",
                parameters: [
                    "inputPoint0": CIVector(x: 0, y: 0),
                    "inputPoint1": CIVector(x: 64, y: 48),
                    "inputColor0": CIColor(red: 0.02, green: 0.15, blue: 0.4),
                    "inputColor1": CIColor(red: 1.4, green: 0.9, blue: 0.2),
                ])?.outputImage
        ).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 48))
        let context = CIContext()
        if fileExtension == "heic" {
            let colorSpace = try #require(CGColorSpace(name: CGColorSpace.itur_2100_HLG))
            return try context.heif10Representation(of: image, colorSpace: colorSpace)
        }
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        return try #require(context.jpegRepresentation(of: image, colorSpace: colorSpace))
    }

    private func source(at url: URL) throws -> CGImageSource {
        try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
    }

    private func properties(of source: CGImageSource) throws -> [CFString: Any] {
        try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    private func pixels(of source: CGImageSource) throws -> Data {
        let image = try #require(
            CGImageSourceCreateImageAtIndex(
                source, 0,
                [
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceShouldAllowFloat: true,
                    kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR,
                ] as CFDictionary))
        return try #require(image.dataProvider?.data) as Data
    }
}
