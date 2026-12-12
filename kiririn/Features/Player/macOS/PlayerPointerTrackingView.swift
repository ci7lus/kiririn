#if os(macOS)
    import AppKit
    import SwiftUI

    struct PlayerPointerTrackingView_macOS: NSViewRepresentable {
        let onHover: (HoverPhase) -> Void

        func makeNSView(context: Context) -> PlayerPointerTrackingNSView_macOS {
            let view = PlayerPointerTrackingNSView_macOS()
            view.onHover = onHover
            return view
        }

        func updateNSView(_ view: PlayerPointerTrackingNSView_macOS, context: Context) {
            view.onHover = onHover
        }

        static func dismantleNSView(_ view: PlayerPointerTrackingNSView_macOS, coordinator: ()) {
            view.invalidate()
        }
    }

    final class PlayerPointerTrackingNSView_macOS: NSView {
        var onHover: ((HoverPhase) -> Void)?
        private var pointerTrackingArea: NSTrackingArea?

        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let pointerTrackingArea { removeTrackingArea(pointerTrackingArea) }
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self, userInfo: nil
            )
            pointerTrackingArea = area
            addTrackingArea(area)
        }

        override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

        override func mouseMoved(with event: NSEvent) {
            onHover?(.active(convert(event.locationInWindow, from: nil)))
        }

        override func mouseExited(with event: NSEvent) { onHover?(.ended) }

        func invalidate() {
            onHover = nil
            if let pointerTrackingArea { removeTrackingArea(pointerTrackingArea) }
            pointerTrackingArea = nil
        }
    }

#endif
