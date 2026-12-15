import SwiftUI

enum PlayerCommercialSkipSymbol {
    static let skip = "arrowshape.zigzag.forward"
    static let undo = "arrow.uturn.backward"
}

struct PlayerCommercialSkipButton<Icon: View>: View {
    let playerState: PlayerState
    @ViewBuilder let icon: (String) -> Icon
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let control = playerState.commercialSkipControl {
            let isUndo = control == .undo || control == .undoing
            let isSkipping = control == .skipping
            let label =
                switch control {
                case .skip: "CMスキップ"
                case .skipping: "CMスキップ中"
                case .undo: "CMスキップを取り消す"
                case .undoing: "CMスキップを取り消し中"
                }

            Button {
                if isUndo {
                    playerState.undoCommercialSkip()
                } else {
                    playerState.skipCommercial()
                }
            } label: {
                icon(isUndo ? PlayerCommercialSkipSymbol.undo : PlayerCommercialSkipSymbol.skip)
                    .opacity(control == .undoing ? 0 : 1)
                    .overlay {
                        if control == .undoing {
                            ProgressView().controlSize(.small)
                                .accessibilityHidden(true)
                        }
                    }
                    .symbolEffect(
                        .pulse.wholeSymbol, options: .repeat(.continuous),
                        isActive: isSkipping && !reduceMotion)
            }
            .buttonStyle(.plain)
            .disabled(isUndo ? !playerState.canUndoCommercialSkip : !playerState.canSkipCommercial)
            .contextMenu {
                if control == .undo { additionalSkipAction }
            }
            .accessibilityActions {
                if control == .undo { additionalSkipAction }
            }
            .accessibilityLabel(label)
            .accessibilityIdentifier("commercialSkip.control")
            .help(label)
        }
    }

    private var additionalSkipAction: some View {
        Button("CMスキップ", systemImage: PlayerCommercialSkipSymbol.skip) {
            playerState.skipCommercial()
        }
        .disabled(!playerState.canSkipCommercial)
    }
}
