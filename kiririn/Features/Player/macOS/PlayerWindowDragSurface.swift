#if os(macOS)
    import AppKit
    import SwiftUI

    struct PlayerWindowDragSurface_macOS: NSViewRepresentable {
        let onClick: (CGPoint) -> Void
        let onDragStart: () -> Void

        func makeNSView(context: Context) -> DragView {
            let view = DragView()
            updateNSView(view, context: context)
            return view
        }

        func updateNSView(_ view: DragView, context: Context) {
            view.onClick = onClick
            view.onDragStart = onDragStart
        }

        final class DragView: NSView {
            var onClick: ((CGPoint) -> Void)?
            var onDragStart: (() -> Void)?
            private var pressEvent: NSEvent?

            override var isFlipped: Bool { true }

            override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

            override func mouseDown(with event: NSEvent) {
                pressEvent = event
            }

            override func mouseDragged(with event: NSEvent) {
                guard let start = pressEvent, isDrag(from: start, to: event) else { return }
                pressEvent = nil
                onDragStart?()
                // 移動は WindowServer が非同期に行う。その間もドラッグは届き、window.frame は遅れて
                // 更新されるため、ここで位置を変更すると移動が競合する。
                movableWindow?.performDrag(with: start)
            }

            override func mouseUp(with event: NSEvent) {
                guard let start = pressEvent else { return }
                pressEvent = nil
                if isDrag(from: start, to: event) {
                    onDragStart?()
                    return
                }
                onClick?(convert(event.locationInWindow, from: nil))
            }

            private var movableWindow: NSWindow? {
                guard let window, window.isMovable, !window.styleMask.contains(.fullScreen),
                    window.attachedSheet == nil
                else { return nil }
                return window
            }

            private func isDrag(from start: NSEvent, to event: NSEvent) -> Bool {
                let from = start.locationInWindow
                let to = event.locationInWindow
                return hypot(to.x - from.x, to.y - from.y) >= 3
            }
        }
    }
#endif
