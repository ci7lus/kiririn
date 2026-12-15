import AppKit

/// Routes keyboard input to a `DataBroadcastSession`'s BML content.
/// Installed while the session is active (regardless of ARIB visibility,
/// which is checked per-event) by DetachedPlayerOverlayView_macOS - see
/// `syncBMLKeyMonitor()` there. While the content hides itself, keyDowns
/// pass through untouched; only keyUps of mapped keys are still delivered
/// (see the comment in `handle`).
///
/// Key ownership is split statically so it never depends on BML state:
/// plain arrows always belong to the player's volume/seek shortcuts, and
/// BML navigation is on ⌥+arrows instead. Keys the player leaves unbound
/// (Return/Delete/Esc, digits, b/r/g/y) go to BML unmodified. This
/// replaced an earlier design where plain arrows were swallowed while the
/// content was visible: visibility flaps across page transitions (ARIB
/// invisible), so arrow presses kept leaking into volume/seek.
///
/// Uses a *local* event monitor (fires before AppKit's own key-equivalent
/// dispatch) rather than making the BML WKWebView first responder: the
/// hidden-button `.keyboardShortcut` bindings in the player overlay would
/// otherwise win before a focused-view-based approach ever saw the event.
/// Returning `nil` from the monitor swallows the event ahead of both
/// mechanisms.
@MainActor
final class BMLKeyMonitor {
    private weak var session: DataBroadcastSession?
    private let characterShortcutsEnabled: Bool
    private let targetWindow: () -> NSWindow?
    private var monitor: Any?
    private var heldKeys = BMLHeldKeys<UInt16, ARIBRemoteKey>()
    private var focusObservers: [NSObjectProtocol] = []

    init(
        session: DataBroadcastSession, characterShortcutsEnabled: Bool,
        targetWindow: @escaping () -> NSWindow?
    ) {
        self.characterShortcutsEnabled = characterShortcutsEnabled
        self.session = session
        self.targetWindow = targetWindow
    }

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) {
            [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
        // フォーカスが移るとkeyUpがこのウィンドウへ届かないので、その時点で離したことにする。
        let center = NotificationCenter.default
        focusObservers = [
            center.addObserver(
                forName: NSWindow.didResignKeyNotification, object: nil, queue: .main
            ) { [weak self] notification in
                let window = notification.object as? NSWindow
                MainActor.assumeIsolated {
                    guard let self, window === self.targetWindow() else { return }
                    self.releaseHeldKeys()
                }
            },
            center.addObserver(
                forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.releaseHeldKeys() }
            },
        ]
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        focusObservers.forEach(NotificationCenter.default.removeObserver)
        focusObservers = []
        releaseHeldKeys()
    }

    private func releaseHeldKeys() {
        for key in heldKeys.releaseAll() {
            session?.sendKey(down: false, aribKeyCode: key.rawValue)
        }
    }

    /// Returns the event to let it fall through, or `nil` to swallow it.
    private func handle(_ event: NSEvent) -> NSEvent? {
        // 押したキーのkeyUpは、修飾キーやウィンドウが変わっていても必ず届ける。
        if event.type == .keyUp, let session, let key = heldKeys.release(event.keyCode) {
            session.sendKey(down: false, aribKeyCode: key.rawValue)
            return session.isInputActive && session.isContentVisible ? nil : event
        }
        guard let session, let window = targetWindow(), event.window === window else {
            return event
        }
        guard event.modifierFlags.intersection([.command, .control]).isEmpty else {
            return event
        }
        guard let key = aribKey(for: event) else {
            return event
        }
        let contentVisible = session.isInputActive && session.isContentVisible

        guard event.type == .keyDown else {
            // keyUp is always delivered for mapped keys: web-bml holds
            // keyProcessStatus from keyDown until the matching keyUp, and
            // the declared groups / visibility may have changed in between
            // (e.g. the press itself navigated or closed the content) -
            // dropping the up would wedge all subsequent key handling.
            session.sendKey(down: false, aribKeyCode: key.rawValue)
            return contentVisible ? nil : event
        }

        guard contentVisible else {
            return event
        }

        // Delivery is limited to declared groups (matching receiver
        // behavior), but the swallow is unconditional: usedKeyList
        // arrives async from JS and is briefly empty/stale across page
        // transitions.
        if let requiredGroup = key.requiredGroup,
            session.usedKeyGroups.contains(requiredGroup.rawValue)
        {
            if event.isARepeat {
                // web-bml ignores further keyDowns until the previous
                // press completes with a keyUp (keyProcessStatus), so
                // expand OS key repeats into full up->down cycles to get
                // hold-to-repeat navigation.
                session.sendKey(down: false, aribKeyCode: key.rawValue)
            }
            session.sendKey(down: true, aribKeyCode: key.rawValue)
            heldKeys.press(event.keyCode, key: key)
        }
        return nil
    }

    // MARK: - AribKeyCode mapping (see web-bml/client/content.ts's AribKeyCode)

    private func aribKey(for event: NSEvent) -> ARIBRemoteKey? {
        // Plain arrows are the player's volume/seek keys, so BML
        // navigation requires ⌥ - see the type-level comment.
        let hasOption = event.modifierFlags.contains(.option)
        switch event.keyCode {
        case 126: return hasOption ? .up : nil
        case 125: return hasOption ? .down : nil
        case 123: return hasOption ? .left : nil
        case 124: return hasOption ? .right : nil
        case 36: return .enter
        case 51, 53: return .back
        default: break
        }
        guard characterShortcutsEnabled,
            let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first,
            event.charactersIgnoringModifiers?.unicodeScalars.count == 1
        else {
            return nil
        }
        switch Character(scalar).lowercased() {
        case "0": return .digit0
        case "1": return .digit1
        case "2": return .digit2
        case "3": return .digit3
        case "4": return .digit4
        case "5": return .digit5
        case "6": return .digit6
        case "7": return .digit7
        case "8": return .digit8
        case "9": return .digit9
        // "d" is intentionally not mapped to AribKeyCode.DataButton (20) -
        // it's reserved for the native overlay toggle (see
        // DetachedPlayerOverlayView_macOS's d-button/shortcut).
        case "b": return .blue
        case "r": return .red
        case "g": return .green
        case "y": return .yellow
        default: return nil
        }
    }
}
