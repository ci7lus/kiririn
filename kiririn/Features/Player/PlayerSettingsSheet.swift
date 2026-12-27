import SwiftUI

enum PlayerPlaybackOptionCatalog {
    static let rateOptions: [Float] = [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]
    static let kirinoRateOptions = rateOptions.filter { (0.5...2).contains($0) }

    static func rateLabel(_ rate: Float) -> String {
        return "\(String(format: "%g", rate))x"
    }

    static func audioTrackLabel(
        index: Int,
        selection: PlayerAudioTrackSelection
    ) -> String {
        let track = selection.track
        let base = "トラック\(index + 1)"
        let channelLabel = track.channels > 0 ? "\(base)（\(track.channels)ch）" : base
        guard let role = selection.dualMonoRole else { return channelLabel }
        return "\(channelLabel)\(role.displayName)"
    }

    static func videoTrackLabel(index: Int, track: PlayerVideoTrack) -> String {
        "トラック\(index + 1)"
    }
}

/// 再生オプションメニューの中身。
///
/// メニュー内容を独立した `View` として切り出すことで、`@Observable` の追跡対象を
/// 再生速度・トラック・モード・プラグインに限定する。
/// これをインラインの `@ViewBuilder func` にすると、`PlayerOverlayView` が再評価されるたびに
/// 開いているメニューが作り直されてチェックマークが点滅し、クリックも受け付けなくなる。
struct PlayerPlaybackOptionMenuEntries: View {
    let playerState: PlayerState

    var body: some View {
        content
    }

    @ViewBuilder
    private var content: some View {
        let rates = playerState.playbackRateOptions
        if !rates.isEmpty {
            Menu {
                Picker(
                    "再生速度",
                    selection: Binding(
                        get: { playerState.playbackRate },
                        set: { playerState.setRate($0) }
                    )
                ) {
                    ForEach(rates, id: \.self) { rate in
                        Text(PlayerPlaybackOptionCatalog.rateLabel(rate)).tag(rate)
                    }
                }
                .labelsHidden()
            } label: {
                Label("再生速度", systemImage: "gauge")
            }
        }

        Menu {
            Picker(
                "映像トラック",
                selection: Binding(
                    get: { playerState.selectedVideoTrack },
                    set: { if let track = $0 { playerState.selectVideoTrack(track) } }
                )
            ) {
                Text("トラックなし").tag(PlayerVideoTrack?.none).disabled(true).selectionDisabled()
                ForEach(Array(playerState.availableVideoTracks.enumerated()), id: \.element.id) {
                    index, track in
                    Text(PlayerPlaybackOptionCatalog.videoTrackLabel(index: index, track: track))
                        .tag(PlayerVideoTrack?.some(track))
                }
            }
            .labelsHidden()
        } label: {
            Label("映像トラック", systemImage: "video")
        }

        Menu {
            Picker(
                "音声トラック",
                selection: Binding<PlayerAudioTrackSelection?>(
                    get: { playerState.selectedAudioTrackSelection },
                    set: { playerState.selectAudioTrack($0) }
                )
            ) {
                Text("トラックなし")
                    .tag(PlayerAudioTrackSelection?.none)
                    .disabled(true)
                    .selectionDisabled()
                ForEach(Array(playerState.availableAudioTracks.enumerated()), id: \.element.id) {
                    index, track in
                    ForEach(PlayerAudioTrackSelection.options(for: track), id: \.self) {
                        selection in
                        Text(
                            PlayerPlaybackOptionCatalog.audioTrackLabel(
                                index: index,
                                selection: selection
                            )
                        )
                        .tag(PlayerAudioTrackSelection?.some(selection))
                    }
                }
            }
            .labelsHidden()
        } label: {
            Label("音声トラック", systemImage: "speaker.wave.2")
        }

        let audioOutputOptions = playerState.kirinoAudioOutputOptions
        if audioOutputOptions.count > 1 {
            Menu {
                Picker(
                    "音声出力",
                    selection: Binding(
                        get: { playerState.selectedKirinoAudioOutput },
                        set: { playerState.selectKirinoAudioOutput($0) }
                    )
                ) {
                    ForEach(audioOutputOptions, id: \.self) { output in
                        Text(output.displayName).tag(output)
                    }
                }
                .labelsHidden()
            } label: {
                Label("音声出力", systemImage: "speaker")
            }
            .disabled(!playerState.canChangeKirinoAudioOutput)
            .accessibilityIdentifier("playback.audioOutput")
        }

        if playerState.supportsVLCPlaybackOptions {
            #if DEBUG
                Menu {
                    Picker(
                        "ステレオモード",
                        selection: Binding(
                            get: { playerState.selectedAudioStereoMode },
                            set: { playerState.selectAudioStereoMode($0) }
                        )
                    ) {
                        ForEach(PlayerAudioStereoMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                } label: {
                    Label("ステレオモード", systemImage: "headphones")
                }
            #endif
        }

        if playerState.supportsVLCPlaybackOptions {
            Menu {
                Picker(
                    "音声ミックスモード",
                    selection: Binding(
                        get: { playerState.selectedAudioMixMode },
                        set: { playerState.selectAudioMixMode($0) }
                    )
                ) {
                    ForEach(PlayerAudioMixMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .labelsHidden()
            } label: {
                Label("音声モード", systemImage: "headphones")
            }
        }

        if playerState.showsDVRReceptionRecovery {
            Button("DVR受信を再開…", systemImage: "arrow.clockwise") {
                playerState.requestDVRReceptionRestart()
            }
            .disabled(!playerState.canRestartDVRReception)
            .help("過去バッファを消去して受信を再開します。DVR再生中はライブへ戻ってください。")
        }

        Button {
            playerState.reloadCurrentPlayable()
        } label: {
            Label("再読み込み", systemImage: "arrow.clockwise")
        }

        #if os(iOS)
            if playerState.kirinoEngine != nil {
                Button {
                    playerState.showingMediaInfo = true
                } label: {
                    Label(MediaInfoView.title, systemImage: MediaInfoView.icon)
                }
            }
        #endif

        if !playerState.availableOverlayPlugins.isEmpty {
            Button {
                playerState.showingPluginOverlay.toggle()
            } label: {
                Label(
                    playerState.showingPluginOverlay ? "プラグイン非表示" : "プラグイン表示",
                    systemImage: playerState.showingPluginOverlay
                        ? "puzzlepiece.extension.fill" : "puzzlepiece.extension"
                )
            }
        }
    }
}
