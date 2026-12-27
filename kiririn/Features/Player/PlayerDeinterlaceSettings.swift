import Foundation
import KirinoPlayer

enum PlayerDeinterlaceSettings {
    static let useBWDIFKey = "kirinoUseBWDIF"
    static let outputKey = "kirinoDeinterlaceOutput"

    enum Output: String, CaseIterable, Sendable {
        case perField
        case perFrame

        fileprivate var value: DeinterlaceMode.Output {
            switch self {
            case .perField: .perField
            case .perFrame: .perFrame
            }
        }
    }

    /// iOSは電池消費と発熱を抑えるため、1フレームごと(30fps)を既定にする。
    static let platformDefault: Output = {
        #if os(iOS)
            .perFrame
        #else
            .perField
        #endif
    }()

    static func output(in defaults: UserDefaults = AppEnvironment.defaults) -> Output {
        defaults.string(forKey: outputKey).flatMap(Output.init(rawValue:)) ?? platformDefault
    }

    static func mode(in defaults: UserDefaults = AppEnvironment.defaults) -> DeinterlaceMode {
        DeinterlaceMode(
            defaults.bool(forKey: useBWDIFKey) ? .bwdif : .yadif,
            output: output(in: defaults).value,
            inverseTelecine: false)
    }
}

extension VideoProcessing {
    var label: String {
        switch self {
        case .progressive: return "適用なし"
        case .deinterlaced(let algorithm, let output):
            let method =
                switch algorithm {
                case .yadif: "YADIF"
                case .bwdif: "BWDIF"
                }
            let unit =
                switch output {
                case .perField: "フィールドごと"
                case .perFrame: "フレームごと"
                }
            return "\(method)（\(unit)）"
        case .inverseTelecine: return "逆テレシネ"
        }
    }
}
