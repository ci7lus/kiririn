import SwiftUI

struct PlayerPlaybackErrorView: View {
    private struct DiagnosticsSelection: Identifiable {
        let id: UUID
    }

    let playerState: PlayerState
    var prefersCompactLayout = false

    @State private var presentedError: DiagnosticsSelection?

    var body: some View {
        let context = playerState.playbackErrorContext
        let errorID = context?.id

        Group {
            if let message = playerState.playbackErrorDisplayMessage {
                let showDiagnostics: (() -> Void)? = errorID.map { id in
                    { presentedError = DiagnosticsSelection(id: id) }
                }
                ReloadErrorView(
                    title: "再生エラー",
                    message: message,
                    details: context?.summary
                        ?? playerState.playbackErrorMessage.map { "元のエラー：\($0)" },
                    prefersCompactLayout: prefersCompactLayout,
                    onShowDiagnostics: showDiagnostics,
                    onReload: playerState.reloadCurrentPlayable
                )
                .id(errorID)
            }
        }
        .sheet(item: $presentedError) { selection in
            PlayerPlaybackDiagnosticsSheet(playerState: playerState, errorID: selection.id)
        }
        .onChange(of: errorID) { _, _ in
            presentedError = nil
        }
    }
}

private struct PlayerPlaybackDiagnosticsSheet: View {
    let playerState: PlayerState
    let errorID: UUID

    var body: some View {
        let context = playerState.playbackErrorContext
        PlayerDiagnosticsSheet(
            title: "再生の診断情報",
            text: context?.id == errorID ? context?.diagnosticText : nil,
            canCopy: { playerState.playbackErrorContext?.id == errorID }
        )
    }
}

struct PlayerDiagnosticsSheet: View {
    let title: String
    let text: String?
    var canCopy: () -> Bool = { true }

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(verbatim: text ?? "")
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle(title)
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("すべてコピー") {
                        guard let text, canCopy() else { return }
                        copyTextToClipboard(text)
                    }
                    .disabled(text == nil)
                }
            }
        }
        #if os(macOS)
            .frame(minWidth: 540, idealWidth: 720, minHeight: 340, idealHeight: 480)
        #endif
    }
}
