import Foundation
import KirinoPlayer

enum PlayerDeinterlaceSettings {
    static let outputKey = "kirinoDeinterlaceOutput"

    enum Output: String, CaseIterable, Sendable {
        case perField
        case perFrame

        var mode: DeinterlaceMode {
            switch self {
            case .perField: DeinterlaceMode(.yadif, output: .perField)
            case .perFrame: DeinterlaceMode(.yadif, output: .perFrame)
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
}
