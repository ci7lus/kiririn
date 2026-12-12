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
            private enum Interaction {
                case pressed(NSEvent)
                case dragging(anchor: CGPoint, expectedOrigin: CGPoint)
            }

            var onClick: ((CGPoint) -> Void)?
            var onDragStart: (() -> Void)?
            private var interaction: Interaction?

            override var isFlipped: Bool { true }

            override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

            override func mouseDown(with event: NSEvent) {
                interaction = .pressed(event)
            }

            override func mouseDragged(with event: NSEvent) {
                switch interaction {
                case .pressed(let start):
                    guard isDrag(from: start, to: event) else { return }
                    // performDrag が mouseUp まで処理する場合も、先にクリックの連続を切る。
                    onDragStart?()
                    guard let window = movableWindow else {
                        interaction = nil
                        return
                    }
                    interaction = .dragging(
                        anchor: start.locationInWindow, expectedOrigin: window.frame.origin)
                    window.performDrag(with: start)
                case .dragging(let anchor, let expectedOrigin):
                    // 移動を依頼しても位置が変わらず、ドラッグが引き続きビューに届く場合だけ追従する。
                    guard let window = movableWindow, window.frame.origin == expectedOrigin else {
                        interaction = nil
                        return
                    }
                    let pointer = window.convertPoint(toScreen: event.locationInWindow)
                    var frame = window.frame
                    frame.origin = CGPoint(x: pointer.x - anchor.x, y: pointer.y - anchor.y)
                    let screen = NSScreen.screens.first { $0.frame.contains(pointer) }
                    let target = window.constrainFrameRect(frame, to: screen ?? window.screen)
                    window.setFrameOrigin(target.origin)
                    interaction = .dragging(anchor: anchor, expectedOrigin: window.frame.origin)
                case nil:
                    break
                }
            }

            override func mouseUp(with event: NSEvent) {
                let previous = interaction
                interaction = nil
                guard case .pressed(let start) = previous else { return }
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
