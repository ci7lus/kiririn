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

    private(set) var mode: Mode = .unactivated
    /// dボタンで開いてから、文書の読み込みが終わるまでの間だけtrue。
    private(set) var isAwaitingPresentation = false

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
            isAwaitingPresentation = false
            guard isReady else {
                mode = .hiddenByUser
                return .hide
            }
            mode = .awaitingCloseResponse
            return .sendCloseKey
        }
        if isHiddenByUser && isDocumentDisplayable {
            mode = .followingContent
            return .restore
        }
        mode =
            isHiddenByUser
            ? .awaitingHiddenActivation(wasInitial: mode == .hiddenUntilActivation)
            : .awaitingInitialActivation
        isAwaitingPresentation = true
        return .sendDataButton
    }

    mutating func finishPresentation() {
        isAwaitingPresentation = false
    }

    mutating func finishActivation(accepted: Bool) {
        if !accepted { isAwaitingPresentation = false }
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
