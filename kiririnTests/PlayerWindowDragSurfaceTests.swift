#if os(macOS)
    import AppKit
    import Testing

    @testable import kiririn

    @Suite @MainActor struct PlayerWindowDragSurfaceTests {
        private final class RecordingWindow: NSWindow {
            var dragStarts: [NSEvent] = []

            override func performDrag(with event: NSEvent) {
                dragStarts.append(event)
            }
        }

        @Test func leavesWindowMovementToAppKitAfterDragStarts() throws {
            _ = NSApplication.shared
            let window = RecordingWindow(
                contentRect: NSRect(x: 150, y: 150, width: 320, height: 180),
                styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let view = PlayerWindowDragSurface_macOS.DragView()
            window.contentView = view
            var clicks = 0
            view.onClick = { _ in clicks += 1 }
            var dragStarts = 0
            view.onDragStart = { dragStarts += 1 }

            func mouse(_ type: NSEvent.EventType, x: CGFloat, y: CGFloat = 30) throws -> NSEvent {
                try #require(
                    NSEvent.mouseEvent(
                        with: type, location: NSPoint(x: x, y: y), modifierFlags: [],
                        timestamp: 1, windowNumber: window.windowNumber, context: nil,
                        eventNumber: 1, clickCount: 1, pressure: 0))
            }

            let origin = window.frame.origin
            let press = try mouse(.leftMouseDown, x: 20)
            #expect(view.acceptsFirstMouse(for: press))
            view.mouseDown(with: press)
            view.mouseDragged(with: try mouse(.leftMouseDragged, x: 24))
            #expect(dragStarts == 1)
            #expect(window.dragStarts.count == 1)
            #expect(window.dragStarts.first === press)
            #expect(window.frame.origin == origin)

            // AppKit の移動中もドラッグは届き、frame は遅れて更新される。
            view.mouseDragged(with: try mouse(.leftMouseDragged, x: 40, y: 42))
            #expect(window.frame.origin == origin)
            let nativeOrigin = CGPoint(x: origin.x + 20, y: origin.y + 12)
            window.setFrameOrigin(nativeOrigin)
            view.mouseDragged(with: try mouse(.leftMouseDragged, x: 25, y: 26))
            #expect(window.frame.origin == nativeOrigin)
            #expect(dragStarts == 1)
            #expect(window.dragStarts.count == 1)
            view.mouseUp(with: try mouse(.leftMouseUp, x: 20))
            #expect(clicks == 0)

            view.mouseDown(with: try mouse(.leftMouseDown, x: 20))
            view.mouseDragged(with: try mouse(.leftMouseDragged, x: 21))
            view.mouseUp(with: try mouse(.leftMouseUp, x: 21))
            #expect(clicks == 1)
            #expect(dragStarts == 1)
            #expect(window.dragStarts.count == 1)
            #expect(window.frame.origin == nativeOrigin)

            view.mouseDown(with: try mouse(.leftMouseDown, x: 20))
            view.mouseUp(with: try mouse(.leftMouseUp, x: 24))
            #expect(dragStarts == 2)
            #expect(clicks == 1)

            // AppKit が mouseUp を渡さずにドラッグを終えても、次の操作を受け付ける。
            view.mouseDown(with: try mouse(.leftMouseDown, x: 20))
            view.mouseDragged(with: try mouse(.leftMouseDragged, x: 24))
            #expect(window.dragStarts.count == 2)
            view.mouseDown(with: try mouse(.leftMouseDown, x: 20))
            view.mouseUp(with: try mouse(.leftMouseUp, x: 20))
            #expect(clicks == 2)
        }
    }
#endif
