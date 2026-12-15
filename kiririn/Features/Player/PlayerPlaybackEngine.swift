import Foundation

enum PlayerPlaybackEngine: String, CaseIterable, Identifiable {
    case vlc
    case kirino

    var id: String { rawValue }

    private static let defaultsKey = "playbackEngine"

    static var selected: Self {
        get { Self(rawValue: AppEnvironment.defaults.string(forKey: defaultsKey) ?? "") ?? .vlc }
        set { AppEnvironment.defaults.set(newValue.rawValue, forKey: defaultsKey) }
    }
}
