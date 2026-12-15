#if os(macOS)
    import AppKit
    import Testing

    @testable import kiririn

    @Suite @MainActor struct PlayerControlsVisibilityTests {
        @Test func cursorHidesOnlyOverAnEligibleForegroundPlayer() {
            for blocked in [
                \.isApplicationActive, \.isWindowVisible, \.isWindowKey,
                \.isPointerInsideWindow, \.isPlayerWindowAtPointer,
            ] as [WritableKeyPath<PlayerCursorHidingContext_macOS, Bool>] {
                let fixture = Fixture()
                fixture.context[keyPath: blocked] = false
                fixture.controller.appear()
                fixture.fireTimeout()
                #expect(!fixture.controller.isVisible)
                #expect(fixture.cursorChanges.isEmpty)
            }
            for blocked in [
                \.hasAttachedSheet, \.hasModalWindow, \.hasInputRequest,
                \.hasOperationError, \.isPointerOverTitlebar,
            ] as [WritableKeyPath<PlayerCursorHidingContext_macOS, Bool>] {
                let fixture = Fixture()
                fixture.context[keyPath: blocked] = true
                fixture.controller.appear()
                fixture.fireTimeout()
                #expect(fixture.cursorChanges.isEmpty)
            }
            let fixture = Fixture()
            fixture.controller.appear()
            fixture.fireTimeout()
            #expect(fixture.cursorChanges == [true])
        }

        @Test func timeoutSamplesCurrentWindowAndInteractionState() {
            let fixture = Fixture()
            fixture.controller.appear()
            fixture.context.isPlayerWindowAtPointer = false
            fixture.fireTimeout()
            #expect(!fixture.controller.isCursorHidden)
            fixture.controller.pointerMoved()
            fixture.context.isPlayerWindowAtPointer = true
            fixture.fireTimeout()
            #expect(fixture.controller.isCursorHidden)
        }

        @Test func movementRestoresControlsAndRenewsTheirTimeout() throws {
            let fixture = Fixture()
            fixture.controller.appear()
            let initial = try #require(fixture.timeouts.last)
            fixture.controller.pointerMoved()
            #expect(initial.isCancelled)
            fixture.fireTimeout()
            #expect(!fixture.controller.isVisible)
            #expect(fixture.controller.isCursorHidden)
            fixture.controller.pointerMoved()
            #expect(fixture.controller.isVisible)
            #expect(!fixture.controller.isCursorHidden)
            #expect(fixture.cursorChanges == [true, false])
        }

        @Test func focusLossClearsHoverCancelsTimeoutAndBalancesCursor() {
            for initiallyVisible in [true, false] {
                let fixture = Fixture()
                fixture.controller.appear()
                if !initiallyVisible { fixture.fireTimeout() }
                fixture.controller.bottomControllerHoverChanged(true)
                fixture.controller.focusLost()
                #expect(!fixture.controller.isVisible)
                #expect(!fixture.controller.isPointerOverBottomController)
                #expect(!fixture.controller.isCursorHidden)
                #expect(fixture.timeouts.allSatisfy { $0.isCancelled })
                let changes = fixture.cursorChanges
                fixture.controller.focusLost()
                #expect(fixture.cursorChanges == changes)
                fixture.controller.pointerMoved()
                #expect(fixture.controller.isVisible)
                fixture.fireTimeout()
                #expect(!fixture.controller.isVisible)
            }
        }

        @Test func persistentControlsSurvivePointerExitAndResumeAutoHideWhenReleased() {
            let fixture = Fixture()
            fixture.controller.appear()
            fixture.fireTimeout()
            fixture.controller.setPersistentVisibility(true)
            #expect(fixture.controller.isVisible)
            #expect(!fixture.controller.isCursorHidden)
            fixture.controller.pointerMoved()
            fixture.controller.pointerExited()
            fixture.fireTimeout()
            #expect(fixture.controller.isVisible)
            fixture.controller.focusLost()
            #expect(!fixture.controller.isVisible)
            fixture.controller.appear()
            fixture.fireTimeout()
            #expect(fixture.controller.isVisible)
            fixture.controller.setPersistentVisibility(false)
            fixture.fireTimeout()
            #expect(!fixture.controller.isVisible)
        }

        @Test func controllerAndTitlebarHoverKeepControlsVisible() {
            let fixture = Fixture()
            fixture.controller.appear()
            fixture.controller.bottomControllerHoverChanged(true)
            fixture.fireTimeout()
            #expect(fixture.controller.isVisible)
            fixture.controller.bottomControllerHoverChanged(false)
            fixture.fireTimeout()
            #expect(!fixture.controller.isVisible)
            fixture.controller.titlebarHoverChanged(true)
            #expect(fixture.controller.isVisible)
            #expect(!fixture.controller.isCursorHidden)
            fixture.controller.pointerMoved()
            fixture.fireTimeout()
            #expect(fixture.controller.isVisible)
            fixture.controller.titlebarHoverChanged(false)
            fixture.fireTimeout()
            #expect(!fixture.controller.isVisible)
        }

        @Test func exitToTitlebarPreservesControlsButExitOutsideRestoresCursor() {
            let fixture = Fixture()
            fixture.controller.appear()
            fixture.context.isPointerOverTitlebar = true
            fixture.controller.pointerExited()
            #expect(fixture.controller.isVisible)
            fixture.context.isPointerOverTitlebar = false
            fixture.fireTimeout()
            fixture.controller.pointerExited()
            #expect(!fixture.controller.isVisible)
            #expect(!fixture.controller.isCursorHidden)
            #expect(fixture.cursorChanges == [true, false])
            #expect(fixture.timeouts.allSatisfy { $0.isCancelled })
        }

        @Test func inputOrErrorPresentationRestoresCursorAndCancelsTimeout() {
            let fixture = Fixture()
            fixture.controller.appear()
            fixture.fireTimeout()
            fixture.context.hasInputRequest = true
            fixture.controller.interactionStateChanged(isPresented: true)
            #expect(fixture.controller.isVisible)
            #expect(!fixture.controller.isCursorHidden)
            #expect(fixture.timeouts.allSatisfy { $0.isCancelled })
            fixture.context.hasInputRequest = false
            fixture.context.hasOperationError = true
            fixture.controller.interactionStateChanged(isPresented: true)
            #expect(fixture.controller.isVisible)
            fixture.context.hasOperationError = false
            fixture.controller.interactionStateChanged(isPresented: false)
            fixture.fireTimeout()
            #expect(!fixture.controller.isVisible)
        }

        @Test func disappearanceIsIdempotentAndCancelsPendingWork() {
            let fixture = Fixture()
            fixture.controller.appear()
            fixture.fireTimeout()
            fixture.controller.disappear()
            fixture.controller.disappear()
            #expect(fixture.controller.isVisible)
            #expect(!fixture.controller.isCursorHidden)
            #expect(fixture.cursorChanges == [true, false])
            #expect(fixture.timeouts.allSatisfy { $0.isCancelled })
        }

        @MainActor private final class Fixture {
            var context = PlayerCursorHidingContext_macOS(
                isApplicationActive: true, isWindowVisible: true, isWindowKey: true,
                isPointerInsideWindow: true, isPlayerWindowAtPointer: true)
            var timeouts: [DispatchWorkItem] = []
            var cursorChanges: [Bool] = []
            lazy var controller = PlayerControlsVisibility_macOS(
                scheduleHide: { [unowned self] in timeouts.append($0) },
                hideCursor: { [unowned self] in cursorChanges.append(true) },
                showCursor: { [unowned self] in cursorChanges.append(false) },
                cursorContext: { [unowned self] in context }
            )

            func fireTimeout() { timeouts.last?.perform() }
        }
    }
#endif
