import SwiftUI

extension View {
    func playbackPositionAccessibility(_ player: PlayerState) -> some View {
        modifier(PlaybackPositionAccessibility(player: player))
    }
}

/// 読み上げる再生位置は毎秒変わるため、呼び出し元の画面ではなくここで読む。
private struct PlaybackPositionAccessibility: ViewModifier {
    let player: PlayerState

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("再生位置")
            .accessibilityValue(player.spokenPlaybackPosition)
            .accessibilityAdjustableAction { direction in
                guard player.isPlaybackSeekable else { return }
                let step: Double
                switch direction {
                case .increment: step = 1
                case .decrement: step = -1
                @unknown default: return
                }
                if player.canSeekByTime {
                    player.skip(by: step * 10)
                } else {
                    let fraction = player.playbackTimelineProgress + step / 100
                    player.seek(to: Float(min(max(fraction, 0), 1)))
                }
            }
            .disabled(!player.isPlaybackSeekable)
    }
}

extension PlayerState {
    func playbackNavigationShortcut(_ key: KeyEquivalent) -> KeyboardShortcut? {
        guard !keepsControlsVisible, dataBroadcastSession?.inputRequest == nil else { return nil }
        return KeyboardShortcut(key, modifiers: [])
    }

    fileprivate var spokenPlaybackPosition: String {
        guard canSeekByTime else {
            return playbackTimelineProgress.formatted(.percent.precision(.fractionLength(0)))
        }
        let time = playbackTimelineTime.spokenDuration
        let duration = playbackTimelineDuration
        return duration > 0 ? "\(duration.spokenDuration)中、\(time)" : time
    }
}

extension TimeInterval {
    fileprivate var spokenDuration: String {
        Duration.seconds(self.isFinite ? max(0, rounded(.down)) : 0)
            .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
    }
}
