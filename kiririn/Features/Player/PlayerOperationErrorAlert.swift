import SwiftUI

struct PlayerOperationErrorAlert: ViewModifier {
    let playerState: PlayerState

    @State private var presentedFailure: PlayerDVRErrorPresentation.Failure?

    func body(content: Content) -> some View {
        content
            .alert(
                playerState.operationErrorTitle,
                isPresented: Binding(
                    get: { playerState.operationErrorMessage != nil },
                    set: { if !$0 { playerState.clearOperationError() } }
                )
            ) {
                if playerState.canRestartDVRReception {
                    Button("過去バッファを消去して受信を再開") { playerState.restartDVRReception() }
                }
                if playerState.requiresDVRInputReload {
                    Button("再読み込み") { playerState.reloadCurrentPlayable() }
                }
                if case .failure(let failure)? = playerState.dvrErrorAlert {
                    Button("診断情報を開く") { presentedFailure = failure }
                }
                Button("閉じる", role: .cancel) { playerState.clearOperationError() }
            } message: {
                Text(playerState.operationErrorMessage ?? "")
            }
            .sheet(item: $presentedFailure) { failure in
                PlayerDiagnosticsSheet(title: "DVRの診断情報", text: failure.diagnosticText)
            }
    }
}
