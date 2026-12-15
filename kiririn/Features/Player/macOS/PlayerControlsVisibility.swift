#if os(macOS)
    import AppKit
    import Observation
    import SwiftUI

    struct PlayerCursorHidingContext_macOS {
        var isApplicationActive: Bool
        var isWindowVisible: Bool
        var isWindowKey: Bool
        var isPointerInsideWindow: Bool
        var isPlayerWindowAtPointer: Bool
        var hasAttachedSheet = false
        var hasModalWindow = false
        var hasInputRequest = false
        var hasOperationError = false
        var isPointerOverTitlebar = false

        var canHideCursor: Bool {
            isApplicationActive && isWindowVisible && isWindowKey && isPointerInsideWindow
                && isPlayerWindowAtPointer && !hasAttachedSheet && !hasModalWindow
                && !hasInputRequest && !hasOperationError && !isPointerOverTitlebar
        }
    }

    @MainActor @Observable
    final class PlayerControlsVisibility_macOS {
        struct InteractionState {
            var hasInputRequest = false
            var hasOperationError = false
        }

        private(set) var isVisible = true
        private(set) var isPointerOverBottomController = false
        @ObservationIgnored private(set) var isCursorHidden = false
        private var isPointerOverTitlebar = false
        private var keepsControlsVisible = false
        @ObservationIgnored private weak var window: NSWindow?
        @ObservationIgnored private var interactionState: () -> InteractionState = { .init() }
        @ObservationIgnored private var hideTask: DispatchWorkItem?
        @ObservationIgnored private let scheduleHide: (DispatchWorkItem) -> Void
        @ObservationIgnored private let hideCursor: () -> Void
        @ObservationIgnored private let showCursor: () -> Void
        @ObservationIgnored private let cursorContextOverride:
            (() -> PlayerCursorHidingContext_macOS)?

        init(
            scheduleHide: @escaping (DispatchWorkItem) -> Void = {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: $0)
            },
            hideCursor: @escaping () -> Void = { NSCursor.hide() },
            showCursor: @escaping () -> Void = { NSCursor.unhide() },
            cursorContext: (() -> PlayerCursorHidingContext_macOS)? = nil
        ) {
            self.scheduleHide = scheduleHide
            self.hideCursor = hideCursor
            self.showCursor = showCursor
            cursorContextOverride = cursorContext
        }

        func attach(to window: NSWindow, interactionState: @escaping () -> InteractionState) {
            self.window = window
            self.interactionState = interactionState
        }

        func appear() {
            setVisible(true, animated: false)
            scheduleControllerHide()
        }

        func disappear() {
            cancelHide()
            setCursorHidden(false)
            isPointerOverBottomController = false
            isPointerOverTitlebar = false
            setVisible(true, animated: false)
        }

        func pointerMoved() {
            setVisible(true, animated: true)
            scheduleControllerHide()
        }

        func setPersistentVisibility(_ enabled: Bool) {
            guard keepsControlsVisible != enabled else { return }
            keepsControlsVisible = enabled
            if enabled || isVisible { interactionStateChanged(isPresented: enabled) }
        }

        func pointerExited() {
            guard !keepsControlsVisible, !cursorContext.isPointerOverTitlebar else { return }
            focusLost()
        }

        func bottomControllerHoverChanged(_ hovered: Bool) {
            isPointerOverBottomController = hovered
            if hovered {
                cancelHide()
            } else if isVisible {
                scheduleControllerHide()
            }
        }

        func titlebarHoverChanged(_ hovered: Bool) {
            isPointerOverTitlebar = hovered
            if hovered {
                cancelHide()
                setVisible(true, animated: true)
            } else if !cursorContext.isPointerInsideWindow {
                pointerExited()
            } else if isVisible {
                scheduleControllerHide()
            }
        }

        func focusLost() {
            cancelHide()
            isPointerOverBottomController = false
            setVisible(false, animated: true, manageCursor: false)
            setCursorHidden(false)
        }

        func interactionStateChanged(isPresented: Bool) {
            if isPresented {
                cancelHide()
                setVisible(true, animated: false)
            } else {
                scheduleControllerHide()
            }
        }

        private var isPointerOverController: Bool {
            isPointerOverBottomController || isPointerOverTitlebar
        }

        private var cursorContext: PlayerCursorHidingContext_macOS {
            if let cursorContextOverride { return cursorContextOverride() }
            let mouse = NSEvent.mouseLocation
            let interaction = interactionState()
            return PlayerCursorHidingContext_macOS(
                isApplicationActive: NSApp.isActive,
                isWindowVisible: window?.isVisible ?? false,
                isWindowKey: window?.isKeyWindow ?? false,
                isPointerInsideWindow: window?.frame.contains(mouse) ?? false,
                isPlayerWindowAtPointer: window.map {
                    NSWindow.windowNumber(at: mouse, belowWindowWithWindowNumber: 0)
                        == $0.windowNumber
                } ?? false,
                hasAttachedSheet: window?.attachedSheet != nil,
                hasModalWindow: NSApp.modalWindow != nil,
                hasInputRequest: interaction.hasInputRequest,
                hasOperationError: interaction.hasOperationError,
                isPointerOverTitlebar: PlayerTitlebarVisibility_macOS.containsPointer(in: window)
            )
        }

        private func scheduleControllerHide() {
            cancelHide()
            guard !keepsControlsVisible, !isPointerOverController else { return }
            let task = DispatchWorkItem { [weak self] in
                guard let self, !self.keepsControlsVisible, !self.isPointerOverController else {
                    return
                }
                self.setVisible(false, animated: true)
            }
            hideTask = task
            scheduleHide(task)
        }

        private func cancelHide() {
            hideTask?.cancel()
            hideTask = nil
        }

        private func setVisible(_ visible: Bool, animated: Bool, manageCursor: Bool = true) {
            if animated {
                withAnimation(.easeInOut(duration: 0.22)) { isVisible = visible }
            } else {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { isVisible = visible }
            }
            if manageCursor { setCursorHidden(!visible) }
        }

        private func setCursorHidden(_ hidden: Bool) {
            guard hidden != isCursorHidden else { return }
            if hidden {
                guard !isPointerOverController, cursorContext.canHideCursor else { return }
                hideCursor()
            } else {
                showCursor()
            }
            isCursorHidden = hidden
        }
    }
#endif
