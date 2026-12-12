import Foundation
import ImageIO

nonisolated enum CaptureImageFile {
    static func applyMetadata(
        to url: URL,
        programName: String?,
        serviceName: String?,
        caption: String?,
        date: Date?,
        overlayPluginManifestIDsCSV: String? = nil
    ) throws {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let type = CGImageSourceGetType(source)
        else { throw ImageFileError.invalidImage }

        var iptc: [CFString: Any] = [:]

        if let programName = programName {
            iptc[kCGImagePropertyIPTCHeadline] = programName
        }
        if let serviceName = serviceName {
            iptc[kCGImagePropertyIPTCCredit] = serviceName
        }
        if let caption = caption, !caption.isEmpty {
            iptc[kCGImagePropertyIPTCCaptionAbstract] = caption
        }
        if let date = date {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZZZZZ"
            // ImageIOはIPTCの日付・時刻を単一のXMP DateCreatedタグにマッピングする。
            iptc[kCGImagePropertyIPTCDateCreated] = formatter.string(from: date)
        }
        if let overlayPluginManifestIDsCSV {
            iptc[kCGImagePropertyIPTCSpecialInstructions] =
                "overlay_plugin_manifest_ids=\(overlayPluginManifestIDsCSV)"
            iptc[kCGImagePropertyIPTCKeywords] = [overlayPluginManifestIDsCSV]
        }

        let metadata = CGImageMetadataCreateMutable()
        for (property, value) in iptc {
            guard
                CGImageMetadataSetValueMatchingImageProperty(
                    metadata, kCGImagePropertyIPTCDictionary, property, value as CFTypeRef)
            else { throw ImageFileError.metadataUpdateFailed }
        }

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type, 1, nil) else {
            throw ImageFileError.metadataUpdateFailed
        }
        var error: Unmanaged<CFError>?
        guard
            CGImageDestinationCopyImageSource(
                destination, source,
                [
                    kCGImageDestinationMetadata: metadata,
                    kCGImageDestinationMergeMetadata: true,
                ] as CFDictionary,
                &error)
        else {
            if let error { throw error.takeRetainedValue() as Error }
            throw ImageFileError.metadataUpdateFailed
        }
        try (data as Data).write(to: url, options: .atomic)
    }

    private enum ImageFileError: Error {
        case invalidImage
        case metadataUpdateFailed
    }
}
