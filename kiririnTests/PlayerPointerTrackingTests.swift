#if os(macOS)
    import AppKit
    import SwiftUI
    import Testing

    @testable import kiririn

    @Suite @MainActor struct PlayerPointerTrackingTests {
        @Test func trackingDeliversEveryEntryMovementAndExitWithoutInterceptingClicks() throws {
            let view = PlayerPointerTrackingNSView_macOS(
                frame: NSRect(x: 0, y: 0, width: 200, height: 100))
            var activeLocations: [CGPoint] = []
            var exits = 0
            view.onHover = { phase in
                switch phase {
                case .active(let location): activeLocations.append(location)
                case .ended: exits += 1
                }
            }
            view.updateTrackingAreas()
            view.updateTrackingAreas()
            #expect(view.trackingAreas.count == 1)
            let area = try #require(view.trackingAreas.first)
            #expect(area.options.contains(.mouseMoved))
            #expect(area.options.contains(.mouseEnteredAndExited))
            #expect(area.options.contains(.activeInKeyWindow))
            #expect(area.options.contains(.inVisibleRect))
            #expect(view.hitTest(CGPoint(x: 10, y: 20)) == nil)

            let event = try movementEvent()
            view.mouseEntered(with: event)
            view.mouseMoved(with: event)
            view.mouseMoved(with: event)
            view.mouseExited(with: event)
            #expect(activeLocations.count == 3)
            #expect(
                activeLocations.allSatisfy {
                    $0 == view.convert(event.locationInWindow, from: nil)
                })
            #expect(exits == 1)
            view.invalidate()
        }

        @Test func callbackReplacementAndTeardownReleaseThePreviousOwner() throws {
            let view = PlayerPointerTrackingNSView_macOS()
            var previousCalls = 0
            var replacementCalls = 0
            view.onHover = { _ in previousCalls += 1 }
            let event = try movementEvent()
            view.mouseMoved(with: event)
            view.onHover = { _ in replacementCalls += 1 }
            view.mouseMoved(with: event)
            #expect(previousCalls == 1)
            #expect(replacementCalls == 1)
            view.updateTrackingAreas()
            view.invalidate()
            view.invalidate()
            view.mouseMoved(with: event)
            view.mouseExited(with: event)
            #expect(view.trackingAreas.isEmpty)
            #expect(replacementCalls == 1)
        }

        @Test func actualTrackingCallbacksRestoreControlsAfterTimeout() throws {
            var timeouts: [DispatchWorkItem] = []
            var cursorChanges: [Bool] = []
            let controls = PlayerControlsVisibility_macOS(
                scheduleHide: { timeouts.append($0) },
                hideCursor: { cursorChanges.append(true) },
                showCursor: { cursorChanges.append(false) },
                cursorContext: {
                    PlayerCursorHidingContext_macOS(
                        isApplicationActive: true, isWindowVisible: true, isWindowKey: true,
                        isPointerInsideWindow: true, isPlayerWindowAtPointer: true)
                }
            )
            let view = PlayerPointerTrackingNSView_macOS()
            view.onHover = { phase in
                switch phase {
                case .active: controls.pointerMoved()
                case .ended: controls.pointerExited()
                }
            }
            controls.appear()
            timeouts.last?.perform()
            #expect(!controls.isVisible)
            view.mouseMoved(with: try movementEvent())
            #expect(controls.isVisible)
            #expect(!controls.isCursorHidden)
            #expect(cursorChanges == [true, false])
            controls.disappear()
            view.invalidate()
        }

        private func movementEvent() throws -> NSEvent {
            try #require(
                NSEvent.mouseEvent(
                    with: .mouseMoved, location: NSPoint(x: 20, y: 30), modifierFlags: [],
                    timestamp: 1, windowNumber: 0, context: nil, eventNumber: 2,
                    clickCount: 0, pressure: 0))
        }
    }
#endif
