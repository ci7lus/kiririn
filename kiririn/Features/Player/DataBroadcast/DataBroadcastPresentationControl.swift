nonisolated struct DataBroadcastPresentationControl {
    enum Mode: Equatable {
        case awaitingProfile
        case unactivated
        case hiddenUntilActivation
        case awaitingInitialActivation
        case followingContent
        case hiddenByUser
        case awaitingHiddenActivation(wasInitial: Bool)
        case awaitingCloseResponse
    }

    enum Action: Equatable {
        case sendDataButton
        case sendCloseKey
        case hide
        case restore
    }

    /// 取得状況を表示するための状態。キーの配送や文書の表示可否には使わない。
    enum PresentationRequest {
        case none
        case pending
        case presented
    }

    private(set) var mode: Mode = .unactivated
    private(set) var presentationRequest: PresentationRequest = .none

    var isHiddenByUser: Bool {
        switch mode {
        case .awaitingProfile, .hiddenUntilActivation, .hiddenByUser, .awaitingHiddenActivation:
            true
        default:
            false
        }
    }

    /// 非表示からの起動中は、キーで鳴り始める音を消さないよう音声を止めない。
    var isAudioSuppressed: Bool {
        mode == .awaitingProfile || mode == .hiddenUntilActivation || mode == .hiddenByUser
    }

    func canPressDataButton(isReady: Bool, isDocumentDisplayable: Bool) -> Bool {
        switch mode {
        case .awaitingProfile, .awaitingInitialActivation, .awaitingHiddenActivation,
            .awaitingCloseResponse:
            return false
        case .followingContent, .hiddenByUser:
            return isDocumentDisplayable || isReady
        case .unactivated, .hiddenUntilActivation:
            return isReady
        }
    }

    mutating func pressDataButton(
        isReady: Bool, isDocumentDisplayable: Bool
    ) -> Action? {
        guard canPressDataButton(isReady: isReady, isDocumentDisplayable: isDocumentDisplayable)
        else {
            return nil
        }
        if mode == .followingContent && isDocumentDisplayable {
            guard isReady else {
                presentationRequest = .none
                mode = .hiddenByUser
                return .hide
            }
            // 局側が閉じる操作を処理すると、透明な待機文書でもfollowingContentが続く。
            // 次のdボタンで再び開くまで、待機文書の更新は表示しない。
            presentationRequest = presentationRequest == .none ? .pending : .none
            mode = .awaitingCloseResponse
            return .sendCloseKey
        }
        if isHiddenByUser && isDocumentDisplayable {
            presentationRequest = .presented
            mode = .followingContent
            return .restore
        }
        mode =
            isHiddenByUser
            ? .awaitingHiddenActivation(wasInitial: mode == .hiddenUntilActivation)
            : .awaitingInitialActivation
        presentationRequest = .pending
        return .sendDataButton
    }

    mutating func finishPresentation() {
        if presentationRequest == .pending { presentationRequest = .presented }
    }

    mutating func finishActivation(accepted: Bool) {
        if !accepted { presentationRequest = .none }
        switch mode {
        case .awaitingInitialActivation:
            mode = accepted ? .followingContent : .unactivated
        case .awaitingHiddenActivation(let wasInitial):
            if accepted {
                mode = .followingContent
            } else {
                mode = wasInitial ? .hiddenUntilActivation : .hiddenByUser
            }
        case .awaitingProfile, .unactivated, .hiddenUntilActivation, .followingContent,
            .hiddenByUser,
            .awaitingCloseResponse:
            break
        }
    }

    mutating func finishClose(contentResponded: Bool) {
        guard mode == .awaitingCloseResponse else { return }
        if !contentResponded { presentationRequest = .none }
        mode = contentResponded ? .followingContent : .hiddenByUser
    }

    mutating func awaitInitialProfile() {
        mode = .awaitingProfile
    }

    mutating func resolveInitialProfile(isOneSeg: Bool) {
        guard mode == .awaitingProfile else { return }
        mode = isOneSeg ? .hiddenUntilActivation : .unactivated
    }

    mutating func reset() {
        self = Self()
    }
}
