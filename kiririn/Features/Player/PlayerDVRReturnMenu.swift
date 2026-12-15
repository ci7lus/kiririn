import KirinoPlayer
import SwiftUI

struct PlayerDVRReturnMenu: View {
    static let liveSymbol = "arrow.uturn.right"

    let playerState: PlayerState

    var body: some View {
        Menu {
            Self.actions(playerState: playerState)
        } label: {
            Label(
                playerState.isCatchingUpToLive ? "追いつき中" : "ライブへ",
                systemImage: Self.liveSymbol
            )
            .foregroundStyle(Color.primary)
        }
        .font(.caption)
        .accessibilityLabel("DVR：ライブへ")
    }

    @ViewBuilder
    static func actions(playerState: PlayerState) -> some View {
        Button("即時に戻る", systemImage: "forward.end.fill") {
            playerState.returnToLive(mode: .immediate)
        }
        .disabled(!playerState.canReturnToLive)
        Button("2倍速で追いつく", systemImage: "forward.fill") {
            playerState.returnToLive(mode: .catchUp(rate: 2))
        }
        .disabled(!playerState.canCatchUpToLive)
        Button("遅れを保って再生", systemImage: "play.fill") {
            playerState.returnToLive(mode: .preserveDelay)
        }
        .disabled(!playerState.canPreservePlaybackDelay)
    }
}
