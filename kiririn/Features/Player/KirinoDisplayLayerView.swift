import AVFoundation
import KirinoPlayer
import Logging
import SwiftUI

#if os(macOS)
    import AppKit

    struct KirinoDisplayLayerView: NSViewRepresentable {
        let session: PlaybackSession
        var playerState: PlayerState? = nil

        func makeNSView(context: Context) -> NSView {
            let view = KirinoSurfaceHostView()
            view.wantsLayer = true
            view.attach(session)
            return view
        }

        func updateNSView(_ view: NSView, context: Context) {
            (view as? KirinoSurfaceHostView)?.attach(session)
        }

        static func dismantleNSView(_ view: NSView, coordinator: ()) {
            (view as? KirinoSurfaceHostView)?.detach()
        }
    }

    private final class KirinoSurfaceHostView: NSView {
        private var session: PlaybackSession?
        private var captionDisplayBinding: CaptionDisplayBinding?

        func attach(_ session: PlaybackSession) {
            if self.session !== session {
                detach()
                self.session = session
                captionDisplayBinding = CaptionDisplayBinding(session: session, view: self)
            }
            if let display = session.displayLayer, display.superlayer !== layer {
                display.backgroundColor = NSColor.black.cgColor
                layer?.addSublayer(display)
            }
            if session.captionOverlay.layer.superlayer !== layer {
                layer?.addSublayer(session.captionOverlay.layer)
            }
            needsLayout = true
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            session?.displayLayer?.frame = bounds
            session?.captionOverlay.layout(in: bounds)
            CATransaction.commit()
        }

        func detach() {
            captionDisplayBinding?.detach()
            captionDisplayBinding = nil
            if session?.displayLayer?.superlayer === layer {
                session?.displayLayer?.removeFromSuperlayer()
            }
            if session?.captionOverlay.layer.superlayer === layer {
                session?.captionOverlay.layer.removeFromSuperlayer()
            }
            session = nil
        }
    }
#else
    import AVKit
    import UIKit

    struct KirinoDisplayLayerView: UIViewRepresentable {
        let session: PlaybackSession
        var playerState: PlayerState? = nil
        @Environment(\.scenePhase) private var scenePhase

        func makeCoordinator() -> KirinoPipCoordinator { KirinoPipCoordinator() }

        func makeUIView(context: Context) -> UIView {
            let view = KirinoSurfaceHostView()
            view.backgroundColor = .black
            view.attach(session)
            context.coordinator.update(
                session: session, sourceView: view.pipSourceView, playerState: playerState,
                scenePhase: scenePhase
            ) { [weak view] active in
                view?.setPictureInPictureActive(active)
            }
            return view
        }

        func updateUIView(_ view: UIView, context: Context) {
            guard let view = view as? KirinoSurfaceHostView else { return }
            view.attach(session)
            context.coordinator.update(
                session: session, sourceView: view.pipSourceView, playerState: playerState,
                scenePhase: scenePhase
            ) { [weak view] active in
                view?.setPictureInPictureActive(active)
            }
        }

        static func dismantleUIView(_ view: UIView, coordinator: KirinoPipCoordinator) {
            coordinator.invalidate()
            (view as? KirinoSurfaceHostView)?.detach()
        }
    }

    @MainActor
    final class KirinoPipCoordinator {
        private let logger = Logger(label: "KirinoPipCoordinator")
        private weak var playerState: PlayerState?
        private var session: PlaybackSession?
        private weak var sourceView: PictureInPictureSourceView?
        private var pip: PictureInPictureAdapter?
        private var monitor: Task<Void, Never>?
        private var playbackMonitor: Task<Void, Never>?
        private var operation: Task<Void, Never>?
        private var preparation: Task<Void, Never>?
        private var visibility: Task<Void, Never>?
        private var inlineVisible: Bool?
        private weak var boundScene: UIWindowScene?
        private var binding: Task<Void, Never>?
        private var retirement: Task<Void, Never>?
        private var bindingID = UUID()
        private var requestID: UUID?
        private var scenePhase = ScenePhase.active
        private var hasEnteredBackground = false
        private var setPictureInPictureActive: (@MainActor (Bool) -> Void)?

        func update(
            session: PlaybackSession, sourceView: PictureInPictureSourceView,
            playerState: PlayerState?, scenePhase: ScenePhase,
            setPictureInPictureActive: @escaping @MainActor (Bool) -> Void
        ) {
            if self.session !== session || self.sourceView !== sourceView {
                invalidate()
                requestID = playerState?.pipRequest?.id
                self.session = session
                self.sourceView = sourceView
                let id = bindingID
                let retirement = retirement
                binding = Task { [weak self, weak sourceView] in
                    await retirement?.value
                    guard !Task.isCancelled, let self, let sourceView,
                        self.bindingID == id, self.session === session
                    else { return }
                    self.bind(session: session, sourceView: sourceView)
                }
            }
            self.playerState = playerState
            self.scenePhase = scenePhase
            if scenePhase == .background { hasEnteredBackground = true }
            self.setPictureInPictureActive = setPictureInPictureActive
            refresh()
        }

        private func bind(session: PlaybackSession, sourceView: PictureInPictureSourceView) {
            let pip = PictureInPictureAdapter(session: session, sourceView: sourceView)
            self.pip = pip
            pip.automaticallyStartsFromInline = true
            pip.restoreUserInterface = { [weak self, weak pip, weak sourceView] in
                guard let self, let pip, self.pip === pip, let sourceView,
                    let scene = sourceView.window?.windowScene ?? self.boundScene
                else { return false }
                if scene.activationState != .foregroundActive {
                    UIApplication.shared.requestSceneSessionActivation(
                        scene.session, userActivity: nil, options: nil)
                }
                let deadline = ContinuousClock.now + .seconds(3)
                while ContinuousClock.now < deadline {
                    guard !Task.isCancelled, self.pip === pip,
                        self.session === session
                    else { return false }
                    sourceView.superview?.layoutIfNeeded()
                    if sourceView.window?.windowScene === scene,
                        scene.activationState == .foregroundActive,
                        sourceView.bounds.width > 0, sourceView.bounds.height > 0
                    {
                        return true
                    }
                    do { try await Task.sleep(for: .milliseconds(50)) } catch { return false }
                }
                return false
            }
            monitor = Task { [weak self] in
                var active = false
                for await update in pip.updates() {
                    guard !Task.isCancelled, let self, self.pip === pip else { return }
                    if let failure = update.failure {
                        self.logger.warning("PiP: \(String(reflecting: failure))")
                    }
                    switch update.state {
                    case .active:
                        active = true
                    case .idle, .ready, .failed, .unavailable:
                        active = false
                    case .preparing, .starting, .stopping:
                        break
                    }
                    self.setPictureInPictureActive?(active)
                    self.playerState?.isPipEnabled = active || update.state == .starting
                    self.playerState?.isPipAvailable =
                        active || update.state == .starting
                        || (update.state == .ready && update.isPossible)
                }
            }
            playbackMonitor = Task { [weak self] in
                for await event in await session.events() {
                    guard !Task.isCancelled, let self, self.pip === pip else { return }
                    if case .state(let state) = event, state == .playing || state == .paused {
                        self.prepareIfNeeded()
                    }
                }
            }
            refresh()
        }

        private func refresh() {
            guard let pip else { return }
            if let scene = sourceView?.window?.windowScene { boundScene = scene }
            let visible = scenePhase != .background
            if inlineVisible != visible {
                inlineVisible = visible
                let previous = visibility
                visibility = Task { [weak self] in
                    await previous?.value
                    guard !Task.isCancelled, let self, self.pip === pip else { return }
                    await pip.setInlinePresentationVisible(visible)
                }
            }
            prepareIfNeeded()
            let returnedFromBackground = scenePhase == .active && hasEnteredBackground
            if returnedFromBackground { hasEnteredBackground = false }
            guard let request = playerState?.pipRequest, request.id != requestID else {
                if returnedFromBackground {
                    let previous = operation
                    let visibility = visibility
                    let bindingID = bindingID
                    let requestID = requestID
                    operation = Task { [weak self] in
                        await previous?.value
                        await visibility?.value
                        guard !Task.isCancelled, let self, self.pip === pip,
                            self.bindingID == bindingID, self.scenePhase != .background,
                            self.playerState?.pipRequest?.id == requestID,
                            pip.state == .active || pip.state == .starting
                        else { return }
                        await pip.stop()
                        guard !Task.isCancelled, self.pip === pip,
                            self.bindingID == bindingID,
                            self.playerState?.pipRequest?.id == requestID,
                            pip.state == .ready
                        else { return }
                        pip.automaticallyStartsFromInline = false
                        pip.automaticallyStartsFromInline = true
                    }
                }
                return
            }
            requestID = request.id
            let previous = operation
            previous?.cancel()
            operation = Task { [weak self] in
                await previous?.value
                guard !Task.isCancelled, let self, self.pip === pip,
                    self.playerState?.pipRequest?.id == request.id
                else { return }
                if request.enabled {
                    pip.automaticallyStartsFromInline = false
                    pip.automaticallyStartsFromInline = true
                    do { try await pip.start() } catch {
                        guard !Task.isCancelled, self.pip === pip,
                            self.playerState?.pipRequest?.id == request.id
                        else { return }
                        self.playerState?.isPipEnabled = pip.state == .active
                    }
                } else {
                    await pip.stop()
                }
            }
        }

        private func prepareIfNeeded() {
            guard scenePhase == .active, preparation == nil, let session, let pip,
                pip.state == .idle
            else { return }
            preparation = Task { [weak self] in
                guard let self else { return }
                defer { if self.pip === pip { self.preparation = nil } }
                let state = await session.state
                guard !Task.isCancelled, self.pip === pip, self.session === session,
                    self.scenePhase == .active, state == .playing || state == .paused
                else { return }
                do { try await pip.prepare() } catch {}
            }
        }

        func invalidate() {
            bindingID = UUID()
            binding?.cancel()
            binding = nil
            pip?.automaticallyStartsFromInline = false
            setPictureInPictureActive?(false)
            setPictureInPictureActive = nil
            monitor?.cancel()
            monitor = nil
            playbackMonitor?.cancel()
            playbackMonitor = nil
            preparation?.cancel()
            let preparation = preparation
            self.preparation = nil
            operation?.cancel()
            let operation = operation
            self.operation = nil
            visibility?.cancel()
            let visibility = visibility
            self.visibility = nil
            inlineVisible = nil
            hasEnteredBackground = false
            boundScene = nil
            let previous = retirement
            let retired = pip
            retirement = Task {
                await previous?.value
                await operation?.value
                await preparation?.value
                await visibility?.value
                await retired?.invalidate()
            }
            pip = nil
            session = nil
            sourceView = nil
            requestID = nil
            playerState = nil
        }
    }

    private final class KirinoSurfaceHostView: UIView {
        let pipSourceView = PictureInPictureSourceView(frame: .zero)
        private var session: PlaybackSession?
        private var captionDisplayBinding: CaptionDisplayBinding?
        private let normalSurfaceView = UIView()
        private let pipPlaceholder = UILabel()

        override init(frame: CGRect) {
            super.init(frame: frame)
            configureSubviews()
        }

        required init?(coder: NSCoder) {
            super.init(coder: coder)
            configureSubviews()
        }

        private func configureSubviews() {
            normalSurfaceView.backgroundColor = .black
            normalSurfaceView.isUserInteractionEnabled = false
            pipPlaceholder.backgroundColor = .black
            pipPlaceholder.isOpaque = true
            pipPlaceholder.textColor = .white
            pipPlaceholder.textAlignment = .center
            pipPlaceholder.numberOfLines = 0
            pipPlaceholder.text = "ピクチャ・イン・ピクチャで再生中"
            pipPlaceholder.isUserInteractionEnabled = false
            pipPlaceholder.isHidden = true
            addSubview(pipSourceView)
            addSubview(normalSurfaceView)
            addSubview(pipPlaceholder)
        }

        func setPictureInPictureActive(_ active: Bool) {
            pipPlaceholder.isHidden = !active
        }

        func attach(_ session: PlaybackSession) {
            if self.session !== session {
                detach()
                self.session = session
                captionDisplayBinding = CaptionDisplayBinding(
                    session: session, view: normalSurfaceView)
            }
            if let display = session.displayLayer, display.superlayer !== normalSurfaceView.layer {
                display.backgroundColor = UIColor.black.cgColor
                normalSurfaceView.layer.addSublayer(display)
            }
            if session.captionOverlay.layer.superlayer !== normalSurfaceView.layer {
                normalSurfaceView.layer.addSublayer(session.captionOverlay.layer)
            }
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            pipSourceView.frame = bounds
            normalSurfaceView.frame = bounds
            pipPlaceholder.frame = bounds
            session?.displayLayer?.frame = bounds
            session?.captionOverlay.layout(in: bounds)
            CATransaction.commit()
        }

        func detach() {
            captionDisplayBinding?.detach()
            captionDisplayBinding = nil
            setPictureInPictureActive(false)
            if session?.displayLayer?.superlayer === normalSurfaceView.layer {
                session?.displayLayer?.removeFromSuperlayer()
            }
            if session?.captionOverlay.layer.superlayer === normalSurfaceView.layer {
                session?.captionOverlay.layer.removeFromSuperlayer()
            }
            session = nil
        }
    }
#endif
