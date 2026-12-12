#if os(macOS)
    import Accessibility
    import AppKit
    import Combine
    import KppxKit
    import SwiftUI
    import VLCKit

    struct DetachedPlayerOverlayView_macOS: View {
        private static let overlayCoordinateSpaceName = "DetachedPlayerOverlay"
        private static let backgroundDoubleClickMaximumDistance: CGFloat = 8

        @State var playerState: PlayerState
        let appModel: AppModel
        let pluginStore: PluginStore
        @Binding var isAlwaysOnTop: Bool
        let controlsVisibility: PlayerControlsVisibility_macOS
        let isPointerOverTitlebar: Bool
        let playerWindowReference: WindowReference_macOS
        var volumeFeedbackRequestID: UUID? = nil
        let onToggleFullscreen: () -> Void

        @Environment(\.openWindow) private var openWindow
        @Environment(\.colorSchemeContrast) private var contrast
        @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
        @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
        @Environment(\.accessibilitySwitchControlEnabled) private var switchControlEnabled
        @AppStorage(AppModel.playerCharacterShortcutsKey, store: AppEnvironment.defaults)
        private var characterShortcutsEnabled = true
        @FocusState private var controlsFocused: Bool
        @State private var lastBackgroundTap: BackgroundTap?
        @State private var activationTapSuppressionDeadline: TimeInterval?
        @State private var isPlayerFullscreen = false
        @State private var seekFeedbackText = ""
        @State private var isSeekFeedbackVisible = false
        @State private var seekFeedbackHideTask: DispatchWorkItem?
        @State private var volumeFeedbackText = ""
        @State private var isVolumeFeedbackVisible = false
        @State private var volumeFeedbackHideTask: DispatchWorkItem?
        @State private var captureFeedbackText = ""
        @State private var captureFeedbackSystemImage = ""
        @State private var isCaptureFeedbackVisible = false
        @State private var captureFeedbackHideTask: DispatchWorkItem?
        @State private var bmlKeyMonitor: BMLKeyMonitor?
        @State private var bmlRemotePanel: BMLRemotePanelController?

        private var playerWindow: NSWindow? {
            playerWindowReference.window
        }

        private var isControllerVisible: Bool {
            controlsVisibility.isVisible
                || (playerWindow?.isKeyWindow == true
                    && playerState.commercialSkipControl == .skipping)
        }

        private var displayDuration: Double { playerState.playbackTimelineDuration }
        private var displayProgress: Double {
            if let scrubPosition = playerState.scrubPosition { return Double(scrubPosition) }
            return playerState.playbackTimelineProgress
        }
        private var displayTime: Double {
            if let scrubPosition = playerState.scrubPosition, displayDuration > 0 {
                return displayDuration * Double(scrubPosition)
            }
            return playerState.playbackTimelineTime
        }

        var body: some View {
            GeometryReader { geometry in
                let overlayScale = controlScale(for: geometry.size)
                ZStack {
                    Color.black

                    GeometryReader { videoGeo in
                        let surface = CGRect(origin: .zero, size: videoGeo.size)
                        let session = playerState.dataBroadcastSession
                        let stage = session?.stageFrame(in: surface) ?? surface
                        let videoFrame =
                            playerState.bmlContentVisible
                            ? session?.videoFrame(in: stage) ?? stage : surface
                        ZStack {
                            if playerState.bmlContentVisible,
                                let rgb = session?.backgroundColorRGB
                            {
                                Color(
                                    .sRGB, red: Double((rgb >> 16) & 255) / 255,
                                    green: Double((rgb >> 8) & 255) / 255,
                                    blue: Double(rgb & 255) / 255
                                )
                                .frame(width: stage.width, height: stage.height)
                            }
                            if let session = playerState.kirinoEngine {
                                KirinoDisplayLayerView(session: session)
                                    .frame(width: videoFrame.width, height: videoFrame.height)
                                    .position(x: videoFrame.midX, y: videoFrame.midY)
                                    .transaction { $0.disablesAnimations = true }
                            } else if let player = playerState.player {
                                PlayerLayerView(
                                    player: player,
                                    isPipEnabled: playerState.isPipEnabled,
                                    isPlaying: playerState.isPlaying,
                                    onPipAvailableChanged: {
                                        [weak playbackState = playerState] available in
                                        if playbackState?.isPipAvailable != available {
                                            playbackState?.isPipAvailable = available
                                        }
                                    },
                                    onPipEnabledChanged: {
                                        [weak playbackState = playerState] enabled in
                                        if playbackState?.isPipEnabled != enabled {
                                            playbackState?.isPipEnabled = enabled
                                        }
                                    },
                                    onDrawableReady: {
                                        [weak playbackState = playerState] boundPlayer in
                                        playbackState?.playerDrawableDidBind(boundPlayer)
                                    }
                                )
                                .frame(width: videoFrame.width, height: videoFrame.height)
                                .position(x: videoFrame.midX, y: videoFrame.midY)
                            } else {
                                Color.black
                            }

                            if playerState.bmlContentVisible,
                                session?.hidesVideo == true
                            {
                                let rgb = session?.backgroundColorRGB ?? 0
                                Color(
                                    .sRGB, red: Double((rgb >> 16) & 255) / 255,
                                    green: Double((rgb >> 8) & 255) / 255,
                                    blue: Double(rgb & 255) / 255
                                )
                                .frame(width: stage.width, height: stage.height)
                            }

                            if let session {
                                // Visibility is content-driven (ARIB invisible state):
                                // the content shows itself on DataButton. Mouse input
                                // never reaches this layer anyway - the input surface
                                // sits above it in the ZStack; BML is keyboard-only.
                                BMLOverlayView_macOS(session: session)
                                    .id(ObjectIdentifier(session.webView))
                                    .onChange(of: surface.size, initial: true) { _, size in
                                        session.playerSize = size
                                    }
                                    .frame(width: stage.width, height: stage.height)
                                    .opacity(playerState.bmlContentVisible ? 1 : 0)
                                    .allowsHitTesting(false)
                            }

                            ForEach(playerState.availableOverlayPlugins) { plugin in
                                PluginOverlayView(
                                    pluginDefinition: plugin,
                                    appModel: appModel,
                                    reloadToken: playerState.pluginReloadToken
                                        + playerState.perPluginReloadTokens[
                                            plugin.id.uuidString, default: 0],
                                    displayArea: .overlay,
                                    playerID: playerState.id
                                )
                                .id(plugin.id)
                                .frame(width: videoGeo.size.width, height: videoGeo.size.height)
                                .position(x: videoGeo.size.width / 2, y: videoGeo.size.height / 2)
                                .opacity(playerState.showingPluginOverlay ? 1 : 0)
                                .allowsHitTesting(false)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                    }

                    if playerState.showsPlaybackLoadingIndicator {
                        playbackLoadingIndicator
                    }

                    bmlReceivingOverlay(scale: overlayScale)

                    PlayerWindowDragSurface_macOS(onClick: handleBackgroundTap) {
                        lastBackgroundTap = nil
                        activationTapSuppressionDeadline = nil
                    }
                    .contextMenu {
                        Toggle("最前面に固定", isOn: $isAlwaysOnTop)
                            .disabled(isPlayerFullscreen)
                            .selectionDisabled(isPlayerFullscreen)
                    }

                    controllerOverlay(scale: overlayScale)
                        .focused($controlsFocused)
                        .opacity(isControllerVisible ? 1 : 0)
                        .allowsHitTesting(isControllerVisible)

                    if let session = playerState.dataBroadcastSession,
                        let request = session.inputRequest
                    {
                        Color.black.opacity(0.35)
                            .ignoresSafeArea()
                        BMLTextInputView(
                            request: request,
                            onSubmit: { session.submitInput($0, requestId: request.id) },
                            onCancel: { session.cancelInput(requestId: request.id) }
                        )
                        .id(request.id)
                    }

                    seekFeedbackOverlay(scale: overlayScale)
                    volumeFeedbackOverlay(scale: overlayScale)
                    captureFeedbackOverlay(scale: overlayScale)
                    PlayerPlaybackErrorView(playerState: playerState)

                    if playerState.dataBroadcastSession?.inputRequest == nil {
                        keyboardShortcuts
                            .accessibilityHidden(true)
                            .focusable(false)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    PlayerCommercialBreakNoticeView(playerState: playerState)
                        .padding(.bottom, 56 * overlayScale)
                        .padding(.trailing, 16 * overlayScale)
                }
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .coordinateSpace(name: Self.overlayCoordinateSpaceName)
                .background {
                    PlayerPointerTrackingView_macOS(onHover: handleWindowHover)
                }
                .onChange(
                    of: controlsFocused || voiceOverEnabled || switchControlEnabled, initial: true
                ) { _, keepVisible in
                    playerState.keepsControlsVisible = keepVisible
                    controlsVisibility.setPersistentVisibility(keepVisible)
                }
                .onChange(of: isPointerOverTitlebar) { _, isHovered in
                    controlsVisibility.titlebarHoverChanged(isHovered)
                }
                .animation(
                    .easeInOut(duration: 0.18),
                    value: playerState.showsPlaybackLoadingIndicator
                )
                .onAppear {
                    isPlayerFullscreen = playerWindow?.styleMask.contains(.fullScreen) ?? false
                    controlsVisibility.appear()
                    if isPointerOverTitlebar { controlsVisibility.titlebarHoverChanged(true) }
                }
                .onDisappear {
                    controlsVisibility.disappear()
                    seekFeedbackHideTask?.cancel()
                    seekFeedbackHideTask = nil
                    volumeFeedbackHideTask?.cancel()
                    volumeFeedbackHideTask = nil
                    captureFeedbackHideTask?.cancel()
                    captureFeedbackHideTask = nil
                }
                .onReceive(CaptureService.shared.didAddCapture) { (playerID, item) in
                    guard playerID == playerState.id else { return }
                    if item.type == .image {
                        showCaptureFeedback(text: "キャプチャを撮影しました", systemImage: "camera.fill")
                    }
                }
                .onReceive(
                    NotificationCenter.default.publisher(
                        for: NSWindow.didEnterFullScreenNotification)
                ) { notification in
                    updateFullscreenState(true, from: notification)
                }
                .onReceive(
                    NotificationCenter.default.publisher(
                        for: NSWindow.didExitFullScreenNotification)
                ) { notification in
                    updateFullscreenState(false, from: notification)
                }
                .onReceive(
                    NotificationCenter.default.publisher(
                        for: NSWindow.didResignKeyNotification)
                ) { notification in
                    guard let window = notification.object as? NSWindow,
                        window === playerWindow
                    else {
                        return
                    }
                    lastBackgroundTap = nil
                    activationTapSuppressionDeadline = nil
                    controlsVisibility.focusLost()
                }
                .onReceive(
                    NotificationCenter.default.publisher(
                        for: NSApplication.didResignActiveNotification)
                ) { _ in
                    controlsVisibility.focusLost()
                }
                .onReceive(
                    NotificationCenter.default.publisher(
                        for: NSWindow.didBecomeKeyNotification)
                ) { notification in
                    guard notification.object as? NSWindow === playerWindow else { return }
                    if playerState.keepsControlsVisible { controlsVisibility.appear() }
                    recordWindowActivationTap(from: notification)
                }
                .modifier(PlayerOperationErrorAlert(playerState: playerState))
                .onChange(of: playerState.isRecording) { oldValue, newValue in
                    if newValue {
                        showCaptureFeedback(text: "録画開始", systemImage: "record.circle.fill")
                    } else if oldValue {
                        showCaptureFeedback(text: "録画終了", systemImage: "stop.circle.fill")
                    }
                }
                .onChange(of: volumeFeedbackRequestID) { _, requestID in
                    guard requestID != nil else { return }
                    showVolumeFeedback()
                }
                .onChange(of: playerState.seekFeedbackRequest?.id) {
                    guard let request = playerState.seekFeedbackRequest else { return }
                    showSeekFeedback(text: request.text, duration: request.duration)
                }
                .onAppear { syncBMLKeyMonitor() }
                .onChange(of: controlsFocused) { syncBMLKeyMonitor() }
                .onChange(of: characterShortcutsEnabled) { syncBMLKeyMonitor() }
                .onChange(of: playerState.dataBroadcastSession?.status) { _, _ in
                    syncBMLKeyMonitor()
                }
                .onChange(of: playerState.dataBroadcastSession?.inputRequest) { _, request in
                    syncBMLKeyMonitor()
                    controlsVisibility.interactionStateChanged(isPresented: request != nil)
                }
                .onChange(of: playerState.operationErrorMessage) { _, message in
                    controlsVisibility.interactionStateChanged(isPresented: message != nil)
                }
                .onChange(of: playerState.commercialSkipControl) { old, new in
                    if playerWindow?.isKeyWindow == true && (old == .skipping || new == .skipping) {
                        controlsVisibility.pointerMoved()
                    }
                }
                .onDisappear {
                    bmlKeyMonitor?.stop()
                    bmlKeyMonitor = nil
                    bmlRemotePanel?.close()
                    bmlRemotePanel = nil
                }

            }
            .buttonStyle(.plain)
        }

        private func controllerOverlay(scale: CGFloat) -> some View {
            VStack(spacing: 0) {
                Spacer()

                HStack(spacing: 12 * scale) {
                    if playerState.showsPlaybackRewindControl {
                        Button {
                            jump(seconds: -10)
                        } label: {
                            Image(systemName: "gobackward.10")
                                .frame(width: 20 * scale, height: 20 * scale)
                        }
                        .disabled(!playerState.canRewindPlayback)
                        .accessibilityLabel("10秒戻る")
                    }

                    Button {
                        playerState.togglePlayPause()
                    } label: {
                        Image(systemName: playerState.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 18 * scale, weight: .bold))
                            .frame(width: 24 * scale, height: 24 * scale)
                    }
                    .disabled(!playerState.canTogglePlayPause)
                    .opacity(playerState.canTogglePlayPause ? 1 : 0.4)

                    if playerState.showsPlaybackTimeline {
                        Button {
                            jump(seconds: 10)
                        } label: {
                            Image(systemName: "goforward.10")
                                .frame(width: 20 * scale, height: 20 * scale)
                        }
                        .disabled(!playerState.canSeekByTime)
                        .accessibilityLabel("10秒進む")
                    }

                    PlayerCommercialSkipButton(playerState: playerState) { symbol in
                        Image(systemName: symbol)
                            .frame(width: 20 * scale, height: 20 * scale)
                            .contentShape(Rectangle())
                    }

                    if playerState.showsPlaybackTimeline {
                        Text(displayTime.playerTimeString)
                            .font(.system(size: 12 * scale, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 56 * scale, alignment: .leading)
                            .lineLimit(1)

                        PlayerSlider(
                            value: Binding(
                                get: { displayProgress },
                                set: { newValue in
                                    playerState.updateScrubbing(to: Float(newValue))
                                }
                            ),
                            range: 0...1,
                            scale: scale,
                            onEditingChanged: { editing in
                                if editing {
                                    playerState.beginScrubbing(at: Float(displayProgress))
                                } else {
                                    finishSeek()
                                }
                            }
                        )
                        .frame(height: 24 * scale)
                        .playbackPositionAccessibility(playerState)

                        if displayDuration > 0 {
                            Text(displayDuration.playerTimeString)
                                .font(
                                    .system(size: 12 * scale, weight: .medium, design: .monospaced)
                                )
                                .foregroundStyle(.secondary)
                                .frame(width: 56 * scale, alignment: .trailing)
                                .lineLimit(1)
                        } else {
                            Spacer(minLength: 0)
                        }
                    } else {
                        Spacer(minLength: 0)
                    }

                    if playerState.showsReturnToLive {
                        PlayerDVRReturnMenu(playerState: playerState)
                    }

                    if playerState.supportsPlayerVolume {
                        Button {
                            playerState.toggleMute()
                            showVolumeFeedback()
                        } label: {
                            Image(
                                systemName: playerState.isMuted
                                    ? "speaker.slash.fill" : "speaker.wave.2.fill"
                            )
                            .frame(width: 20 * scale, height: 20 * scale)
                        }
                        .accessibilityLabel(playerState.isMuted ? "ミュート解除" : "ミュート")

                        let volume = Binding(
                            get: { Double(playerState.volume) },
                            set: {
                                playerState.setVolume(Float($0))
                                showVolumeFeedback()
                            }
                        )
                        PlayerSlider(
                            value: volume,
                            range: 0...200,
                            scale: scale,
                            snapsToMidpoint: true
                        )
                        .frame(width: 120 * scale, height: 24 * scale)
                        .opacity(playerState.isMuted ? 0.45 : 1)
                        .accessibilityRepresentation {
                            Slider(value: volume, in: 0...200, step: 10) { Text("音量") }
                                .accessibilityValue("\(Int(playerState.volume.rounded()))パーセント")
                        }
                    }
                    if playerState.isPipAvailable {
                        Button {
                            playerState.togglePip()
                        } label: {
                            Image(systemName: playerState.isPipEnabled ? "pip.exit" : "pip.enter")
                                .frame(width: 20 * scale, height: 20 * scale)
                        }
                    }

                    if playerState.dataBroadcastSession != nil {
                        Button {
                            playerState.pressBMLDataButton()
                        } label: {
                            Text("d")
                                .italic()
                                .bold()
                                .frame(width: 20 * scale, height: 20 * scale)
                        }
                        .disabled(!playerState.bmlAvailable)
                        .opacity(playerState.bmlAvailable ? 1 : 0.4)
                        .help("データ放送")

                        Button {
                            toggleBMLRemotePanel()
                        } label: {
                            Image(
                                systemName: bmlRemotePanel != nil
                                    ? "appletvremote.gen4.fill" : "appletvremote.gen4"
                            )
                            .frame(width: 20 * scale, height: 20 * scale)
                        }
                        .disabled(!playerState.bmlAvailable)
                        .opacity(playerState.bmlAvailable ? 1 : 0.4)
                        .help("リモコン")
                    }

                    Button {
                        playerState.setSubtitleEnabled(!playerState.isSubtitleEnabled)
                    } label: {
                        Image(
                            systemName: playerState.isSubtitleEnabled
                                ? "captions.bubble.fill" : "captions.bubble"
                        )
                        .frame(width: 20 * scale, height: 20 * scale)
                    }

                    Button {
                        playerState.takeCapture()
                    } label: {
                        Image(systemName: "camera.fill")
                            .frame(width: 20 * scale, height: 20 * scale)
                    }

                    if playerState.supportsRecording {
                        Button {
                            playerState.toggleRecording()
                        } label: {
                            Image(
                                systemName: playerState.isRecording
                                    ? "record.circle.fill" : "record.circle"
                            )
                            .foregroundStyle(playerState.isRecording ? .red : .primary)
                            .frame(width: 20 * scale, height: 20 * scale)
                        }
                        .disabled(!playerState.canToggleRecording)
                        .accessibilityLabel(playerState.isRecording ? "録画を停止" : "録画を開始")
                        .help(playerState.recordingActionHelp)
                    }

                    DetachedPlayerOptionsMenu(
                        playerState: playerState,
                        pluginStore: pluginStore,
                        scale: scale
                    )
                }
                .font(.system(size: 15 * scale, weight: .semibold))
                .padding(.horizontal, 12 * scale)
                .padding(.vertical, 8 * scale)
                .background(playerControlBackground(scale: scale))
                .onHover(perform: controlsVisibility.bottomControllerHoverChanged)
                .padding(8 * scale)
            }
            .contextMenu {
                Toggle("最前面に固定", isOn: $isAlwaysOnTop)
                    .disabled(isPlayerFullscreen)
                    .selectionDisabled(isPlayerFullscreen)
            }
            .ignoresSafeArea()
        }

        private func playerControlBackground(scale: CGFloat) -> some View {
            let material: Material =
                contrast == .increased || reduceTransparency ? .regular : .ultraThin
            return RoundedRectangle(cornerRadius: 8 * scale, style: .continuous)
                .fill(material)
        }

        private var playbackLoadingIndicator: some View {
            ProgressView()
                .tint(.white)
                .controlSize(.regular)
                .shadow(color: .black.opacity(0.65), radius: 2, y: 1)
                .padding(10)
                .background(MediaControlBackground.overVideo, in: Circle())
                .allowsHitTesting(false)
                .accessibilityLabel("動画を読み込み中")
                .transition(.opacity)
        }

        /// 実機の画面下に出る「データ取得中...」「通信中...」表示。待ちのモジュール
        /// 取得または通信コンテンツのHTTP通信があるあいだだけ、受信機風に右下へ出す。
        /// 表示条件はBMLReceivingIndicatorを参照。
        @ViewBuilder
        private func bmlReceivingOverlay(scale: CGFloat) -> some View {
            let indicator =
                appModel.showsDataBroadcastReceivingIndicator
                ? playerState.bmlReceivingIndicator : nil
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    if let indicator {
                        Text(indicator.displayText)
                            .font(.system(size: 21 * scale, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 15 * scale)
                            .padding(.vertical, 8 * scale)
                            .background(
                                RoundedRectangle(cornerRadius: 3 * scale)
                                    .fill(.black.opacity(0.7))
                            )
                            .padding(.trailing, 24 * scale)
                            .padding(.bottom, 24 * scale)
                            .transition(.opacity)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeInOut(duration: 0.15), value: indicator)
            .allowsHitTesting(false)
        }

        private func toggleBMLRemotePanel() {
            if let panel = bmlRemotePanel {
                bmlRemotePanel = nil
                panel.close()
            } else {
                let panel = BMLRemotePanelController(playerState: playerState) {
                    bmlRemotePanel = nil
                }
                panel.show(near: playerWindow)
                bmlRemotePanel = panel
            }
        }

        private func syncBMLKeyMonitor() {
            bmlKeyMonitor?.stop()
            bmlKeyMonitor = nil
            // Stays installed across ARIB visibility changes (the monitor checks
            // visibility per-event) so that a keyUp arriving after the content
            // hid itself is still delivered - web-bml wedges its key handling
            // otherwise. Torn down during text input so typing reaches the field.
            // The dボタン itself goes through the native button/shortcut
            // (pressBMLDataButton) and works regardless of this monitor.
            guard !controlsFocused, let session = playerState.dataBroadcastSession,
                session.status == .active,
                session.inputRequest == nil
            else { return }
            let monitor = BMLKeyMonitor(
                session: session, characterShortcutsEnabled: characterShortcutsEnabled,
                targetWindow: { playerWindow })
            monitor.start()
            bmlKeyMonitor = monitor
        }

        private func controlScale(for containerSize: CGSize) -> CGFloat {
            let baseScale = min(containerSize.width / 1920, containerSize.height / 1080)
            let clampedScale = min(max(baseScale, 1.0), 1.7)
            if isPlayerFullscreen {
                return clampedScale
            }
            return min(clampedScale, 1.15)
        }

        private func updateFullscreenState(_ isFullscreen: Bool, from notification: Notification) {
            guard let window = notification.object as? NSWindow, window === playerWindow else {
                return
            }
            isPlayerFullscreen = isFullscreen
            lastBackgroundTap = nil
            activationTapSuppressionDeadline = nil
        }

        private func characterShortcut(_ key: KeyEquivalent) -> KeyboardShortcut? {
            characterShortcutsEnabled ? KeyboardShortcut(key, modifiers: []) : nil
        }

        /// 全キーボードショートカットの置き場。コントロールバーのボタンには
        /// 付けない: controllerOverlayは自動非表示で.opacity(0)になり、SwiftUIは
        /// opacity 0のビューのkeyboardShortcutを無効化するため、コントロールが
        /// 隠れている間はキーが未処理になりbeepが鳴ってしまう(この置き場自体が
        /// 0.001なのも同じ理由)。
        private var keyboardShortcuts: some View {
            Group {
                Button("") { playerState.togglePlayPause() }
                    .disabled(!playerState.canTogglePlayPause)
                    .buttonStyle(.plain)
                    .keyboardShortcut(characterShortcut("p"))

                Button("") { playerState.togglePlayPause() }
                    .disabled(!playerState.canTogglePlayPause)
                    .buttonStyle(.plain)
                    .keyboardShortcut(playerState.playbackNavigationShortcut(.space))

                Button("") { jump(seconds: -10) }
                    .buttonStyle(.plain)
                    .keyboardShortcut(playerState.playbackNavigationShortcut(.leftArrow))
                    .disabled(!playerState.canRewindPlayback)

                Button("") { jump(seconds: 10) }
                    .buttonStyle(.plain)
                    .keyboardShortcut(playerState.playbackNavigationShortcut(.rightArrow))
                    .disabled(!playerState.canSeekByTime)

                if playerState.supportsPlayerVolume {
                    Button("") {
                        playerState.setVolume(playerState.volume + 5)
                        showVolumeFeedback()
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(playerState.playbackNavigationShortcut(.upArrow))

                    Button("") {
                        playerState.setVolume(playerState.volume - 5)
                        showVolumeFeedback()
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(playerState.playbackNavigationShortcut(.downArrow))

                    Button("") {
                        playerState.toggleMute()
                        showVolumeFeedback()
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(characterShortcut("m"))
                }

                Button("") {
                    playerState.setSubtitleEnabled(!playerState.isSubtitleEnabled)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(characterShortcut("t"))

                Button("") { playerState.pressBMLDataButton() }
                    .buttonStyle(.plain)
                    .keyboardShortcut(characterShortcut("d"))

                Button("") { playerState.takeCapture() }
                    .buttonStyle(.plain)
                    .keyboardShortcut("s", modifiers: .command)

                if playerState.supportsRecording {
                    Button("") { playerState.toggleRecording() }
                        .buttonStyle(.plain)
                        .keyboardShortcut("r", modifiers: .command)
                        .disabled(!playerState.canToggleRecording)
                }
            }
            .opacity(0.001)
            .allowsHitTesting(false)
        }

        private func jump(seconds: Double) {
            guard playerState.skip(by: seconds) else { return }
            showSeekFeedback(for: seconds)
        }

        private func handleWindowHover(_ phase: HoverPhase) {
            switch phase {
            case .active:
                controlsVisibility.pointerMoved()
            case .ended:
                controlsVisibility.pointerExited()
            }
        }

        private func handleBackgroundTap(at location: CGPoint) {
            let timestamp = ProcessInfo.processInfo.systemUptime
            if let activationTapSuppressionDeadline {
                self.activationTapSuppressionDeadline = nil
                guard timestamp > activationTapSuppressionDeadline else {
                    lastBackgroundTap = nil
                    return
                }
            }

            let tap = BackgroundTap(
                timestamp: timestamp,
                location: location
            )
            guard let lastBackgroundTap,
                isDoubleClick(tap, after: lastBackgroundTap)
            else {
                self.lastBackgroundTap = tap
                return
            }

            self.lastBackgroundTap = nil
            onToggleFullscreen()
        }

        private func isDoubleClick(_ tap: BackgroundTap, after previousTap: BackgroundTap) -> Bool {
            let interval = tap.timestamp - previousTap.timestamp
            guard interval >= 0, interval <= NSEvent.doubleClickInterval else { return false }

            let horizontalDistance = tap.location.x - previousTap.location.x
            let verticalDistance = tap.location.y - previousTap.location.y
            let distance = hypot(horizontalDistance, verticalDistance)
            return distance <= Self.backgroundDoubleClickMaximumDistance
        }

        private func recordWindowActivationTap(from notification: Notification) {
            guard let window = notification.object as? NSWindow,
                window === playerWindow,
                NSEvent.pressedMouseButtons & 1 != 0,
                !controlsVisibility.isPointerOverBottomController,
                playerState.dataBroadcastSession?.inputRequest == nil,
                !isPointerOverStandardWindowButton(in: window)
            else { return }

            lastBackgroundTap = nil
            activationTapSuppressionDeadline =
                ProcessInfo.processInfo.systemUptime + NSEvent.doubleClickInterval
        }

        private func isPointerOverStandardWindowButton(in window: NSWindow) -> Bool {
            let location = window.mouseLocationOutsideOfEventStream
            let buttonTypes: [NSWindow.ButtonType] = [
                .closeButton,
                .miniaturizeButton,
                .zoomButton,
            ]
            return buttonTypes.contains { buttonType in
                guard let button = window.standardWindowButton(buttonType) else { return false }
                return button.convert(button.bounds, to: nil).contains(location)
            }
        }

        private var volumeIconName: String {
            if playerState.isMuted {
                return "speaker.slash.fill"
            } else if playerState.volume == 0 {
                return "speaker.fill"
            } else if playerState.volume < 50 {
                return "speaker.wave.1.fill"
            } else {
                return "speaker.wave.2.fill"
            }
        }

        private var feedbackOverlayTransition: AnyTransition {
            .asymmetric(
                insertion: .move(edge: .top).combined(with: .opacity),
                removal: .move(edge: .top).combined(with: .opacity)
            )
        }

        @ViewBuilder
        private func feedbackOverlay<Content: View>(
            isVisible: Bool,
            scale: CGFloat,
            @ViewBuilder content: () -> Content
        ) -> some View {
            if isVisible {
                VStack {
                    content()
                        .padding(.top, 64 * scale)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(feedbackOverlayTransition)
                .allowsHitTesting(false)
            }
        }

        @ViewBuilder
        private func feedbackLabel(
            text: String,
            systemImage: String? = nil,
            iconTint: Color = .white.opacity(0.94),
            scale: CGFloat
        ) -> some View {
            let label = HStack(spacing: 8 * scale) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(iconTint)
                }

                Text(text)
                    .lineLimit(1)
            }
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 16 * scale)
            .padding(.vertical, 8 * scale)
            .frame(minHeight: 34 * scale)
            .background(MediaControlBackground.overVideo, in: Capsule())
            .shadow(color: .black.opacity(0.28), radius: 4, y: 1)

            if #available(macOS 26, *) {
                label
                    .glassEffect(.regular, in: .capsule)
            } else {
                label
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay {
                        Capsule()
                            .stroke(.white.opacity(0.16), lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(0.28), radius: 14, y: 6)
            }
        }

        @ViewBuilder
        private func seekFeedbackOverlay(scale: CGFloat) -> some View {
            feedbackOverlay(isVisible: isSeekFeedbackVisible, scale: scale) {
                feedbackLabel(text: seekFeedbackText, scale: scale)
            }
        }

        @ViewBuilder
        private func volumeFeedbackOverlay(scale: CGFloat) -> some View {
            feedbackOverlay(isVisible: isVolumeFeedbackVisible, scale: scale) {
                feedbackLabel(text: volumeFeedbackText, systemImage: volumeIconName, scale: scale)
            }
        }

        @ViewBuilder
        private func captureFeedbackOverlay(scale: CGFloat) -> some View {
            feedbackOverlay(isVisible: isCaptureFeedbackVisible, scale: scale) {
                feedbackLabel(
                    text: captureFeedbackText,
                    systemImage: captureFeedbackSystemImage,
                    iconTint: captureFeedbackText == "録画開始" ? .red : .white.opacity(0.94),
                    scale: scale
                )
            }
        }

        private func showSeekFeedback(for delta: Double) {
            guard abs(delta) >= 0.5 else { return }
            let sign = delta > 0 ? "+" : "−"
            showSeekFeedback(text: "\(sign)\(Int(abs(delta).rounded()))秒", duration: 0.8)
        }

        private func showSeekFeedback(text: String, duration: TimeInterval) {
            seekFeedbackText = text
            seekFeedbackHideTask?.cancel()
            withAnimation(.spring(response: 0.26, dampingFraction: 0.82)) {
                isSeekFeedbackVisible = true
            }
            let task = DispatchWorkItem {
                withAnimation(.easeIn(duration: 0.22)) {
                    isSeekFeedbackVisible = false
                }
            }
            seekFeedbackHideTask = task
            DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: task)
        }

        private func finishSeek() {
            if playerState.isScrubbing, let seekValue = playerState.scrubPosition {
                playerState.seek(to: seekValue)
            }
            _ = playerState.endScrubbing()
        }

        private func showVolumeFeedback() {
            if playerState.isMuted {
                volumeFeedbackText = "ミュート"
            } else {
                volumeFeedbackText = "音量\(Int(playerState.volume.rounded()))%"
            }
            volumeFeedbackHideTask?.cancel()
            withAnimation(.spring(response: 0.26, dampingFraction: 0.82)) {
                isVolumeFeedbackVisible = true
            }
            let task = DispatchWorkItem {
                withAnimation(.easeIn(duration: 0.22)) {
                    isVolumeFeedbackVisible = false
                }
            }
            volumeFeedbackHideTask = task
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: task)
        }

        private func showCaptureFeedback(text: String, systemImage: String) {
            AccessibilityNotification.Announcement(text).post()
            captureFeedbackText = text
            captureFeedbackSystemImage = systemImage
            captureFeedbackHideTask?.cancel()
            withAnimation(.spring(response: 0.26, dampingFraction: 0.82)) {
                isCaptureFeedbackVisible = true
            }
            let task = DispatchWorkItem {
                withAnimation(.easeIn(duration: 0.22)) {
                    isCaptureFeedbackVisible = false
                }
            }
            captureFeedbackHideTask = task
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: task)
        }

    }

    private struct BackgroundTap {
        let timestamp: TimeInterval
        let location: CGPoint
    }

    /// 再生オプションメニュー（macOS 分離プレイヤー用）。
    ///
    /// SwiftUI の `Menu` を使うと、再生中の状態更新（VLC から毎秒数回）でホスト側の再評価が走った
    /// 際に、macOS 26 では開いているメニューごと再構築されてサブメニューのマークが点滅し、
    /// クリックも受け付けなくなる。素の `NSMenu` をクリック時に一度だけ構築してポップアップする
    /// ことで、SwiftUI の更新サイクルから完全に切り離す（表示中の内容は開いた時点のスナップショット）。
    private struct DetachedPlayerOptionsMenu: View {
        let playerState: PlayerState
        let pluginStore: PluginStore
        let scale: CGFloat

        @Environment(\.openWindow) private var openWindow

        var body: some View {
            Button {
                presentMenu()
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 20 * scale, height: 20 * scale)
                    .contentShape(.rect)
            }
        }

        private func presentMenu() {
            let menu = NSMenu()
            menu.autoenablesItems = false

            let rates = playerState.playbackRateOptions
            if !rates.isEmpty {
                let rateMenu = NSMenu()
                let currentRate = playerState.playbackRate
                for rate in rates {
                    let item = ClosureMenuItem(
                        title: PlayerPlaybackOptionCatalog.rateLabel(rate)
                    ) { [playerState] in
                        playerState.setRate(rate)
                    }
                    item.state = currentRate == rate ? .on : .off
                    rateMenu.addItem(item)
                }
                menu.addItem(submenuItem(title: "再生速度", submenu: rateMenu))
            }

            let videoMenu = NSMenu()
            let noVideoItem = NSMenuItem(title: "トラックなし", action: nil, keyEquivalent: "")
            noVideoItem.isEnabled = false
            noVideoItem.state = playerState.selectedVideoTrack == nil ? .on : .off
            videoMenu.addItem(noVideoItem)
            for (index, track) in playerState.availableVideoTracks.enumerated() {
                let item = ClosureMenuItem(
                    title: PlayerPlaybackOptionCatalog.videoTrackLabel(index: index, track: track)
                ) { [playerState] in
                    playerState.selectVideoTrack(track)
                }
                item.state = playerState.selectedVideoTrack == track ? .on : .off
                videoMenu.addItem(item)
            }
            menu.addItem(submenuItem(title: "映像トラック", submenu: videoMenu))

            let audioMenu = NSMenu()
            let noAudioItem = NSMenuItem(title: "トラックなし", action: nil, keyEquivalent: "")
            noAudioItem.isEnabled = false
            noAudioItem.state = playerState.selectedAudioTrack == nil ? .on : .off
            audioMenu.addItem(noAudioItem)
            for (index, track) in playerState.availableAudioTracks.enumerated() {
                for selection in PlayerAudioTrackSelection.options(for: track) {
                    let item = ClosureMenuItem(
                        title: PlayerPlaybackOptionCatalog.audioTrackLabel(
                            index: index,
                            selection: selection
                        )
                    ) { [playerState] in
                        playerState.selectAudioTrack(selection)
                    }
                    item.state = playerState.selectedAudioTrackSelection == selection ? .on : .off
                    audioMenu.addItem(item)
                }
            }
            menu.addItem(submenuItem(title: "音声トラック", submenu: audioMenu))

            let audioOutputOptions = playerState.kirinoAudioOutputOptions
            if audioOutputOptions.count > 1 {
                let outputMenu = NSMenu()
                outputMenu.autoenablesItems = false
                for output in audioOutputOptions {
                    let item = ClosureMenuItem(title: output.displayName) { [playerState] in
                        playerState.selectKirinoAudioOutput(output)
                    }
                    item.state = playerState.selectedKirinoAudioOutput == output ? .on : .off
                    outputMenu.addItem(item)
                }
                let item = submenuItem(title: "音声出力", submenu: outputMenu)
                item.isEnabled = playerState.canChangeKirinoAudioOutput
                menu.addItem(item)
            }

            if playerState.supportsVLCPlaybackOptions {
                #if DEBUG
                    let stereoMenu = NSMenu()
                    for mode in PlayerAudioStereoMode.allCases {
                        let item = ClosureMenuItem(title: mode.displayName) { [playerState] in
                            playerState.selectAudioStereoMode(mode)
                        }
                        item.state = playerState.selectedAudioStereoMode == mode ? .on : .off
                        stereoMenu.addItem(item)
                    }
                    menu.addItem(submenuItem(title: "ステレオモード", submenu: stereoMenu))
                #endif

                let mixMenu = NSMenu()
                for mode in PlayerAudioMixMode.allCases {
                    let item = ClosureMenuItem(title: mode.displayName) { [playerState] in
                        playerState.selectAudioMixMode(mode)
                    }
                    item.state = playerState.selectedAudioMixMode == mode ? .on : .off
                    mixMenu.addItem(item)
                }
                menu.addItem(submenuItem(title: "音声ミックスモード", submenu: mixMenu))
            }

            if playerState.showsDVRReceptionRecovery {
                let item = ClosureMenuItem(title: "DVR受信を再開…") { [playerState] in
                    playerState.requestDVRReceptionRestart()
                }
                item.isEnabled = playerState.canRestartDVRReception
                item.toolTip = "過去バッファを消去して受信を再開します。DVR再生中はライブへ戻ってください。"
                menu.addItem(item)
            }

            menu.addItem(
                ClosureMenuItem(title: "再読み込み") { [playerState] in
                    playerState.reloadCurrentPlayable()
                }
            )

            if !playerState.availableOverlayPlugins.isEmpty {
                let toggleItem = ClosureMenuItem(title: "プラグインを表示") { [playerState] in
                    playerState.showingPluginOverlay.toggle()
                }
                toggleItem.state = playerState.showingPluginOverlay ? .on : .off
                menu.addItem(toggleItem)
            }

            let enabledPlugins = pluginStore.plugins.filter { $0.isEnabled }
            if !enabledPlugins.isEmpty {
                menu.addItem(.separator())
                menu.addItem(.sectionHeader(title: "プラグインウィンドウ"))
                for plugin in enabledPlugins {
                    let pluginID = plugin.id
                    menu.addItem(
                        ClosureMenuItem(title: plugin.name) { [openWindow] in
                            openWindow(id: AppWindowID.plugin.rawValue, value: pluginID)
                        }
                    )
                }
            }

            guard let event = NSApp.currentEvent,
                let contentView = event.window?.contentView
            else { return }
            NSMenu.popUpContextMenu(menu, with: event, for: contentView)
        }

        private func submenuItem(title: String, submenu: NSMenu) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = submenu
            return item
        }
    }

    /// クロージャを実行できる NSMenuItem。SwiftUI から NSMenu を組み立てるための補助。
    private final class ClosureMenuItem: NSMenuItem {
        private let handler: () -> Void

        init(title: String, handler: @escaping () -> Void) {
            self.handler = handler
            super.init(title: title, action: #selector(invoke), keyEquivalent: "")
            target = self
        }

        required init(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        @objc private func invoke() {
            handler()
        }
    }

    private struct PlayerSlider: View {
        @Binding var value: Double
        var range: ClosedRange<Double> = 0...1
        let scale: CGFloat
        var snapsToMidpoint = false
        var onEditingChanged: (Bool) -> Void = { _ in }
        @State private var alignmentFeedback = NSAlignmentFeedbackFilter()

        var body: some View {
            GeometryReader { geometry in
                let width = max(geometry.size.width, 0)
                let rawProgress = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
                let progress = CGFloat(rawProgress.isFinite ? min(max(rawProgress, 0), 1) : 0)
                let thumbWidth: CGFloat = 4 * scale
                let thumbHeight: CGFloat = 16 * scale
                let trackHeight: CGFloat = 4 * scale

                ZStack(alignment: .leading) {
                    // Track Background
                    Capsule()
                        .fill(Color.white.opacity(0.15))
                        .frame(height: trackHeight)

                    // Fill Track
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: progress * width, height: trackHeight)

                    // Thumb
                    Capsule()
                        .fill(Color.white)
                        .frame(width: thumbWidth, height: thumbHeight)
                        .offset(x: progress * (width - thumbWidth))
                        .shadow(color: .black.opacity(0.2), radius: 2 * scale)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { gesture in
                            guard width > 0 else { return }
                            onEditingChanged(true)
                            let rawProgress = gesture.location.x / width
                            let clampedProgress = min(max(rawProgress, 0), 1)
                            var snappedProgress = clampedProgress
                            if snapsToMidpoint, let event = NSApp.currentEvent,
                                event.type == .leftMouseDown || event.type == .leftMouseDragged
                            {
                                alignmentFeedback.update(with: event)
                                let midpointX =
                                    event.locationInWindow.x + width / 2 - gesture.location.x
                                let previousX = midpointX + (progress - 0.5) * width
                                let defaultX = midpointX + (clampedProgress - 0.5) * width
                                if let token =
                                    alignmentFeedback.alignmentFeedbackTokenForHorizontalMovement(
                                        in: nil,
                                        previousX: previousX,
                                        alignedX: midpointX,
                                        defaultX: defaultX
                                    )
                                {
                                    alignmentFeedback.performFeedback(
                                        [token], performanceTime: .now)
                                    snappedProgress = 0.5
                                }
                            }
                            value =
                                range.lowerBound + Double(snappedProgress)
                                * (range.upperBound - range.lowerBound)
                        }
                        .onEnded { _ in
                            onEditingChanged(false)
                        }
                )
            }
        }
    }

    #Preview("Detached Player Controls") {
        DetachedPlayerOverlayPreview()
            .frame(width: 1280, height: 720)
            .preferredColorScheme(.dark)
    }

    private struct DetachedPlayerOverlayPreview: View {
        @State private var playerState = Self.makePlayerState()
        @State private var isAlwaysOnTop = false
        @State private var controlsVisibility = PlayerControlsVisibility_macOS()
        private let appModel = AppModel.shared

        var body: some View {
            DetachedPlayerOverlayView_macOS(
                playerState: playerState,
                appModel: appModel,
                pluginStore: appModel.pluginStore,
                isAlwaysOnTop: $isAlwaysOnTop,
                controlsVisibility: controlsVisibility,
                isPointerOverTitlebar: false,
                playerWindowReference: WindowReference_macOS(),
                onToggleFullscreen: {}
            )
        }

        private static func makePlayerState() -> PlayerState {
            let state = PlayerState()
            state.isPlaying = true
            state.isSubtitleEnabled = true
            state.isPipAvailable = true
            state.volume = 80

            guard let streamURL = URL(string: "https://example.com/preview") else {
                return state
            }

            var playable = Playable(
                streamURL: streamURL,
                source: .liveService(serviceUniqueId: "preview"),
                program: mockProgram(),
                service: mockService()
            )
            playable.isSeekable = true
            playable.length = previewProgramDuration

            state.currentPlayable = playable
            state.nextProgram = mockNextProgram()
            state.playbackStatus = PlayerPlaybackStatus(
                playableID: playable.id,
                isPlaying: true,
                time: previewProgramDuration * 0.8,
                position: 0.8
            )
            state.player = DetachedPlayerOverlayPreviewVLCMediaPlayer(isSeekable: true)
            return state
        }

        private static let previewProgramDuration: TimeInterval = 30 * 60
        private static let previewProgramStartAt = previewDate(
            year: 2010,
            month: 10,
            day: 3,
            hour: 23,
            minute: 30
        )
        private static let previewProgramEndAt = previewProgramStartAt.addingTimeInterval(
            previewProgramDuration
        )

        private static var previewCalendar: Calendar {
            var calendar = Calendar(identifier: .gregorian)
            if let timeZone = TimeZone(identifier: "Asia/Tokyo") {
                calendar.timeZone = timeZone
            }
            return calendar
        }

        private static func previewDate(
            year: Int,
            month: Int,
            day: Int,
            hour: Int,
            minute: Int
        ) -> Date {
            var components = DateComponents()
            components.calendar = previewCalendar
            components.timeZone = previewCalendar.timeZone
            components.year = year
            components.month = month
            components.day = day
            components.hour = hour
            components.minute = minute
            guard let date = previewCalendar.date(from: components) else {
                return Date(timeIntervalSince1970: 0)
            }
            return date
        }

        private static func mockProgram() -> Program {
            return Program(
                id: "preview-program",
                serverId: "preview",
                eventId: 1,
                serviceId: 23609,
                networkId: 32391,
                startAt: previewProgramStartAt,
                endAt: previewProgramEndAt,
                duration: previewProgramDuration,
                name: "俺の妹がこんなに可愛いわけがない🈟",
                desc: "#1「俺が妹と恋をするわけがない」",
                extended: nil,
                genres: [],
                updatedAt: nil
            )
        }

        private static func mockNextProgram() -> Program {
            return Program(
                id: "preview-next-program",
                serverId: "preview",
                eventId: 2,
                serviceId: 23609,
                networkId: 32391,
                startAt: previewProgramEndAt,
                endAt: previewProgramEndAt.addingTimeInterval(previewProgramDuration),
                duration: previewProgramDuration,
                name: "閃光のナイトレイド🈟",
                desc: nil,
                extended: nil,
                genres: [],
                updatedAt: nil
            )
        }

        private static func mockService() -> TVService {
            TVService(
                id: "preview-service",
                providerIdentifier: nil,
                serviceId: 23609,
                networkId: 32391,
                transportStreamId: nil,
                name: "ＴＯＫＹＯ　ＭＸ１",
                type: .digitalTelevision,
                remoteControlKeyId: nil,
                hasLogoData: false,
                channel: nil,
                serverId: "preview"
            )
        }
    }

    private final class DetachedPlayerOverlayPreviewVLCMediaPlayer: VLCMediaPlayer {
        private let previewIsSeekable: Bool

        init(isSeekable: Bool) {
            previewIsSeekable = isSeekable
            super.init()
        }

        override var isSeekable: Bool { previewIsSeekable }
    }
#endif
