import Foundation

nonisolated enum PlayerCommercialSkipSettings {
    static let enabledKey = "kirinoCommercialSkipEnabled"

    static func isEnabled(in defaults: UserDefaults = AppEnvironment.defaults) -> Bool {
        defaults.object(forKey: enabledKey) as? Bool ?? true
    }
}
