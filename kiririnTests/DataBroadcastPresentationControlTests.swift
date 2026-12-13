import Testing

@testable import kiririn

@Suite struct DataBroadcastPresentationControlTests {
    @Test func initialProfileWaitsForCatalogAndHidesOneSegUntilUserOpensIt() {
        var control = DataBroadcastPresentationControl()
        control.awaitInitialProfile()
        #expect(control.isHiddenByUser)
        #expect(!control.canPressDataButton(isReady: true, isDocumentDisplayable: false))
        control.resolveInitialProfile(isOneSeg: true)
        #expect(control.isHiddenByUser)
        #expect(
            control.pressDataButton(isReady: true, isDocumentDisplayable: true)
                == .restore)
        control.resolveInitialProfile(isOneSeg: true)
        #expect(!control.isHiddenByUser)
    }

    @Test func ordinaryProfilePreservesAutomaticPresentation() {
        var control = DataBroadcastPresentationControl()
        control.awaitInitialProfile()
        control.resolveInitialProfile(isOneSeg: false)
        #expect(!control.isHiddenByUser)
        #expect(control.presentationRequest == .none)
    }

    @Test func initialBusyPressesAreDiscardedEvenForTransparentStandby() {
        var control = DataBroadcastPresentationControl()
        for _ in 0..<2 {
            #expect(!control.canPressDataButton(isReady: false, isDocumentDisplayable: true))
            #expect(
                control.pressDataButton(
                    isReady: false, isDocumentDisplayable: true) == nil)
        }
        #expect(!control.isHiddenByUser)
        #expect(
            control.pressDataButton(isReady: true, isDocumentDisplayable: true)
                == .sendDataButton)
    }

    @Test func activationWaitsForWebAcceptanceAndDiscardsRepeatedPresses() {
        var control = DataBroadcastPresentationControl()
        _ = control.pressDataButton(isReady: true, isDocumentDisplayable: true)
        for _ in 0..<2 {
            #expect(!control.canPressDataButton(isReady: true, isDocumentDisplayable: true))
            #expect(
                control.pressDataButton(
                    isReady: true, isDocumentDisplayable: true) == nil)
        }
        control.finishActivation(accepted: true)
        #expect(control.canPressDataButton(isReady: false, isDocumentDisplayable: true))
    }

    @Test func rejectedOpenCannotActivateOrHideTransparentStandby() {
        var control = DataBroadcastPresentationControl()
        _ = control.pressDataButton(isReady: true, isDocumentDisplayable: true)
        control.finishActivation(accepted: false)
        #expect(control.presentationRequest == .none)
        #expect(!control.canPressDataButton(isReady: false, isDocumentDisplayable: true))
        #expect(
            control.pressDataButton(isReady: false, isDocumentDisplayable: true)
                == nil)
        #expect(!control.isHiddenByUser)
        #expect(
            control.pressDataButton(isReady: true, isDocumentDisplayable: true)
                == .sendDataButton)
    }

    @Test func busyVisibleContentCanBeHiddenWithoutSendingAKey() {
        var control = activated()
        #expect(control.canPressDataButton(isReady: false, isDocumentDisplayable: true))
        #expect(
            control.pressDataButton(isReady: false, isDocumentDisplayable: true)
                == .hide)
        #expect(control.isHiddenByUser)
        #expect(control.presentationRequest == .none)
    }

    @Test func readyCloseAsksTheContentBeforeHiding() {
        var control = activated()
        #expect(
            control.pressDataButton(isReady: true, isDocumentDisplayable: true)
                == .sendCloseKey)
        #expect(!control.isHiddenByUser)
        #expect(!control.canPressDataButton(isReady: true, isDocumentDisplayable: true))
        #expect(control.presentationRequest == .none)
    }

    @Test func answeredCloseLeavesTheContentOnScreen() {
        var control = activated()
        _ = control.pressDataButton(isReady: true, isDocumentDisplayable: true)
        control.finishClose(contentResponded: true)
        #expect(!control.isHiddenByUser)
        #expect(
            control.pressDataButton(isReady: true, isDocumentDisplayable: true)
                == .sendCloseKey)
    }

    @Test func unansweredCloseHidesLocally() {
        var control = activated()
        _ = control.pressDataButton(isReady: true, isDocumentDisplayable: true)
        control.finishClose(contentResponded: false)
        #expect(control.isHiddenByUser)
        #expect(control.isAudioSuppressed)
    }

    @Test func lateCloseResultCannotChangeTheFollowingState() {
        var control = activated()
        _ = control.pressDataButton(isReady: true, isDocumentDisplayable: true)
        control.finishClose(contentResponded: true)
        control.finishClose(contentResponded: false)
        #expect(!control.isHiddenByUser)
    }

    @Test(arguments: [false, true])
    func explicitReopenRestoresRetainedDocumentWithoutAnotherKey(isReady: Bool) {
        var control = activatedAndHidden()
        #expect(control.canPressDataButton(isReady: isReady, isDocumentDisplayable: true))
        #expect(control.isHiddenByUser)
        #expect(
            control.pressDataButton(isReady: isReady, isDocumentDisplayable: true) == .restore)
        #expect(!control.isHiddenByUser)
        #expect(control.presentationRequest == .presented)
    }

    @Test func busyInvisibleContentCannotReopen() {
        var control = activatedAndHidden()
        #expect(!control.canPressDataButton(isReady: false, isDocumentDisplayable: false))
        #expect(
            control.pressDataButton(isReady: false, isDocumentDisplayable: false)
                == nil)
        #expect(control.isHiddenByUser)
    }

    @Test func oneSegBusyStandbyWaitsForTheInitialActivation() {
        var control = DataBroadcastPresentationControl()
        control.awaitInitialProfile()
        control.resolveInitialProfile(isOneSeg: true)
        #expect(!control.canPressDataButton(isReady: false, isDocumentDisplayable: true))
        #expect(
            control.pressDataButton(isReady: false, isDocumentDisplayable: true)
                == nil)
        #expect(control.isHiddenByUser)
    }

    @Test func rejectedOneSegActivationStillWaitsWhileBusy() {
        var control = DataBroadcastPresentationControl()
        control.awaitInitialProfile()
        control.resolveInitialProfile(isOneSeg: true)
        #expect(
            control.pressDataButton(isReady: true, isDocumentDisplayable: false)
                == .sendDataButton)
        control.finishActivation(accepted: false)
        #expect(control.isHiddenByUser)
        #expect(control.isAudioSuppressed)
        #expect(!control.canPressDataButton(isReady: false, isDocumentDisplayable: true))
        #expect(
            control.pressDataButton(isReady: false, isDocumentDisplayable: true) == nil)
        #expect(control.isHiddenByUser)
    }

    @Test func unansweredCloseCanRestoreWhenReceptionStarts() {
        var control = activated()
        _ = control.pressDataButton(isReady: true, isDocumentDisplayable: true)
        control.finishClose(contentResponded: false)
        #expect(control.canPressDataButton(isReady: false, isDocumentDisplayable: true))
        #expect(
            control.pressDataButton(isReady: false, isDocumentDisplayable: true) == .restore)
        #expect(!control.isHiddenByUser)
    }

    @Test func reopeningInvisibleContentWaitsForAcceptanceBeforeUnhiding() {
        var control = activatedAndHidden()
        #expect(
            control.pressDataButton(isReady: true, isDocumentDisplayable: false)
                == .sendDataButton)
        #expect(control.isHiddenByUser)
        #expect(!control.isAudioSuppressed)
        #expect(!control.canPressDataButton(isReady: true, isDocumentDisplayable: false))
        control.finishActivation(accepted: true)
        #expect(!control.isHiddenByUser)
    }

    @Test func rejectedHiddenActivationKeepsTheUserOverride() {
        var control = activatedAndHidden()
        _ = control.pressDataButton(isReady: true, isDocumentDisplayable: false)
        control.finishActivation(accepted: false)
        #expect(control.isHiddenByUser)
        #expect(control.isAudioSuppressed)
        #expect(
            control.pressDataButton(isReady: true, isDocumentDisplayable: true)
                == .restore)
    }

    @Test func contentThatHidesItselfCanBeOpenedWithOneAcceptedKey() {
        var control = activated()
        #expect(
            control.pressDataButton(isReady: true, isDocumentDisplayable: false)
                == .sendDataButton)
        control.finishActivation(accepted: true)
        #expect(control.canPressDataButton(isReady: false, isDocumentDisplayable: true))
    }

    @Test func realSessionResetRemovesLocalVisibilityOverride() {
        var control = activatedAndHidden()
        control.reset()
        #expect(!control.isHiddenByUser)
        #expect(!control.canPressDataButton(isReady: false, isDocumentDisplayable: true))
    }

    @Test func lateAcceptanceAfterResetDoesNotActivateTheNewSession() {
        var control = DataBroadcastPresentationControl()
        _ = control.pressDataButton(isReady: true, isDocumentDisplayable: false)
        control.reset()
        control.finishActivation(accepted: true)
        #expect(!control.canPressDataButton(isReady: false, isDocumentDisplayable: true))
        #expect(
            control.pressDataButton(isReady: true, isDocumentDisplayable: true)
                == .sendDataButton)
    }

    @Test func openingAwaitsPresentationUntilTheDocumentFinishes() {
        var control = DataBroadcastPresentationControl()
        _ = control.pressDataButton(isReady: true, isDocumentDisplayable: false)
        #expect(control.presentationRequest == .pending)
        control.finishActivation(accepted: true)
        #expect(control.presentationRequest == .pending)
        control.finishPresentation()
        #expect(control.presentationRequest == .presented)
    }

    @Test(arguments: [false, true])
    func standbyUpdatesDoNotInterruptViewing(isContentVisible: Bool) {
        let control = DataBroadcastPresentationControl()
        #expect(
            BMLReceivingIndicator.current(
                request: control.presentationRequest, isContentVisible: isContentVisible,
                isReceiving: true, isNetworking: true) == nil)
    }

    @Test func showsReceptionWhileWaitingForTheRequestedDocument() {
        // 起動文書がdボタンを受け付け、遷移先のモジュールを取得している。
        var control = activated()
        #expect(
            BMLReceivingIndicator.current(
                request: control.presentationRequest, isContentVisible: false,
                isReceiving: true, isNetworking: false) == .receiving)
        control.finishPresentation()
        #expect(
            BMLReceivingIndicator.current(
                request: control.presentationRequest, isContentVisible: false,
                isReceiving: true, isNetworking: false) == nil)
    }

    @Test func visibleDataBroadcastPrefersNetworkingAndHidesProgressWhenIdle() {
        var control = activated()
        control.finishPresentation()
        #expect(
            BMLReceivingIndicator.current(
                request: control.presentationRequest, isContentVisible: true,
                isReceiving: true, isNetworking: true) == .networking)
        #expect(
            BMLReceivingIndicator.current(
                request: control.presentationRequest, isContentVisible: true,
                isReceiving: false, isNetworking: false) == nil)
    }

    @Test func returningToTransparentStandbySilencesUpdatesUntilTheNextPress() {
        var control = activated()
        control.finishPresentation()
        _ = control.pressDataButton(isReady: true, isDocumentDisplayable: true)
        control.finishClose(contentResponded: true)
        control.finishPresentation()
        #expect(
            BMLReceivingIndicator.current(
                request: control.presentationRequest, isContentVisible: true,
                isReceiving: true, isNetworking: false) == nil)

        _ = control.pressDataButton(isReady: true, isDocumentDisplayable: true)
        control.finishClose(contentResponded: true)
        #expect(
            BMLReceivingIndicator.current(
                request: control.presentationRequest, isContentVisible: false,
                isReceiving: true, isNetworking: false) == .receiving)
    }

    private func activated() -> DataBroadcastPresentationControl {
        var control = DataBroadcastPresentationControl()
        _ = control.pressDataButton(isReady: true, isDocumentDisplayable: false)
        control.finishActivation(accepted: true)
        return control
    }

    private func activatedAndHidden() -> DataBroadcastPresentationControl {
        var control = activated()
        _ = control.pressDataButton(isReady: false, isDocumentDisplayable: true)
        return control
    }
}
