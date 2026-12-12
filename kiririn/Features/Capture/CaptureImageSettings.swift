import Foundation

nonisolated enum CaptureHDRImageFormat: String, CaseIterable, Sendable {
    case hdrHEIF = "hdr_heif"
    case sdrHEIF = "sdr_heif"
    case sdrJPEG = "sdr_jpeg"

    static let pickerLabel = "出力フォーマット（HDR）"

    var localizedName: String {
        switch self {
        case .hdrHEIF: "HDR HEIF"
        case .sdrHEIF: "SDR HEIF"
        case .sdrJPEG: "SDR JPEG"
        }
    }

}

nonisolated enum CaptureSDRImageFormat: String, CaseIterable, Sendable {
    case heif
    case jpeg

    static let pickerLabel = "出力フォーマット（SDR）"

    var localizedName: String {
        switch self {
        case .heif: "SDR HEIF"
        case .jpeg: "SDR JPEG"
        }
    }

}

nonisolated struct CaptureImageSettings: Equatable, Sendable {
    static let hdrFormatKey = "kiririn.capture.hdr_format"
    static let sdrFormatKey = "kiririn.capture.sdr_format"
    private static let legacyDynamicRangeKey = "kiririn.capture.dynamic_range"

    var hdrFormat: CaptureHDRImageFormat = .hdrHEIF
    var sdrFormat: CaptureSDRImageFormat = .jpeg

    static func load(from defaults: UserDefaults) -> Self {
        let sdrFormat =
            CaptureSDRImageFormat(
                rawValue: defaults.string(forKey: sdrFormatKey) ?? "") ?? .jpeg
        if defaults.object(forKey: hdrFormatKey) != nil {
            return Self(
                hdrFormat: CaptureHDRImageFormat(
                    rawValue: defaults.string(forKey: hdrFormatKey) ?? "") ?? .hdrHEIF,
                sdrFormat: sdrFormat)
        }

        let hdrFormat: CaptureHDRImageFormat
        if defaults.string(forKey: legacyDynamicRangeKey) == "sdr" {
            switch sdrFormat {
            case .heif: hdrFormat = .sdrHEIF
            case .jpeg: hdrFormat = .sdrJPEG
            }
        } else {
            hdrFormat = .hdrHEIF
        }
        let settings = Self(hdrFormat: hdrFormat, sdrFormat: sdrFormat)
        settings.save(to: defaults)
        return settings
    }

    func save(to defaults: UserDefaults) {
        defaults.set(hdrFormat.rawValue, forKey: Self.hdrFormatKey)
        defaults.set(sdrFormat.rawValue, forKey: Self.sdrFormatKey)
        defaults.removeObject(forKey: Self.legacyDynamicRangeKey)
    }

}
