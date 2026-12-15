import KirinoPlayer

nonisolated enum PlayerKirinoAudioOutput: Hashable, Sendable {
    case direct, surround51, stereo

    var displayName: String {
        switch self {
        case .direct: "元のまま"
        case .surround51: "5.1ch"
        case .stereo: "ステレオ"
        }
    }

    var mode: AudioOutputMode {
        switch self {
        case .direct: .direct
        case .surround51: .surround51
        case .stereo: .stereo
        }
    }

    static func options(for audio: TrackAudioMetadata?) -> [Self] {
        options(layout: audio?.layout, channels: audio?.channels)
    }

    static func options(layout: TrackAudioMetadata.Layout?, channels: UInt32?) -> [Self] {
        switch (layout, channels) {
        case (.other, 24): [.direct, .surround51, .stereo]
        case (.surround51, 6): [.direct, .stereo]
        default: [.direct]
        }
    }

    func resolved(for audio: TrackAudioMetadata?) -> Self {
        Self.options(for: audio).contains(self) ? self : .direct
    }
}
