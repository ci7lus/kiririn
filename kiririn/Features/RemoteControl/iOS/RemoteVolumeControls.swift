#if os(iOS)
    import SwiftUI

    struct RemoteVolumeControls: View, Equatable {
        let player: RemotePlayerSnapshot
        let send: (RemoteControlCommand) -> Void
        @State private var volume = 100.0
        @State private var isAdjustingVolume = false
        @State private var isSnappedToNormalVolume = false

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.player.id == rhs.player.id
                && lhs.player.volume == rhs.player.volume
                && lhs.player.isMuted == rhs.player.isMuted
        }

        var body: some View {
            RemoteControlRow(spacing: 10) {
                Button("音量を下げる", systemImage: "minus", action: decreaseVolume)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.bordered)
                    .frame(minWidth: 44, minHeight: 44)

                Slider(
                    value: Binding(
                        get: { volume },
                        set: { newValue in
                            let isSnapped = (98...102).contains(newValue)
                            volume = isSnapped ? 100 : newValue
                            isSnappedToNormalVolume = isSnapped
                        }
                    ),
                    in: 0...200,
                    onEditingChanged: volumeEditingChanged
                )
                .tint(.controlFill)
                .accessibilityLabel("音量")
                .accessibilityValue("\(Int(volume.rounded()))パーセント")
                .sensoryFeedback(.selection, trigger: isSnappedToNormalVolume) { _, isSnapped in
                    isSnapped && isAdjustingVolume
                }

                Button("音量を上げる", systemImage: "plus", action: increaseVolume)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.bordered)
                    .frame(minWidth: 44, minHeight: 44)

                Button(
                    player.isMuted ? "ミュート解除" : "ミュート",
                    systemImage: player.isMuted ? "speaker.wave.2.fill" : "speaker.slash.fill",
                    action: toggleMute
                )
                .labelStyle(.iconOnly)
                .buttonStyle(.bordered)
                .frame(minWidth: 44, minHeight: 44)
            }
            .onAppear {
                volume = Double(player.volume)
            }
            .onChange(of: player.volume) { _, newVolume in
                if !isAdjustingVolume {
                    volume = Double(newVolume)
                }
            }
            .remoteControlCard()
        }

        private func toggleMute() {
            send(.setMuted(!player.isMuted))
        }

        private func decreaseVolume() {
            updateVolume(to: volume - 5)
        }

        private func increaseVolume() {
            updateVolume(to: volume + 5)
        }

        private func updateVolume(to newValue: Double) {
            volume = min(max(newValue, 0), 200)
            send(.setVolume(Float(volume)))
        }

        private func volumeEditingChanged(_ editing: Bool) {
            isAdjustingVolume = editing
            if !editing {
                send(.setVolume(Float(volume)))
                isSnappedToNormalVolume = false
            }
        }
    }
#endif
