import SwiftUI

struct PlayerSettingsView: View {
    @Bindable var appModel: AppModel
    @AppStorage(PlayerDVRSettings.pastMiBKey, store: AppEnvironment.defaults) private var pastMiB =
        0
    @AppStorage(PlayerDVRSettings.futureMiBKey, store: AppEnvironment.defaults) private
        var futureMiB = 0
    @AppStorage(PlayerDeinterlaceSettings.algorithmKey, store: AppEnvironment.defaults)
    private var deinterlaceAlgorithm = PlayerDeinterlaceSettings.algorithm().rawValue
    @AppStorage(PlayerDeinterlaceSettings.inverseTelecineKey, store: AppEnvironment.defaults)
    private var inverseTelecineEnabled = false
    @AppStorage(PlayerDeinterlaceSettings.outputKey, store: AppEnvironment.defaults)
    private var deinterlaceOutput = PlayerDeinterlaceSettings.output().rawValue
    #if os(macOS)
        @AppStorage(AppModel.playerCharacterShortcutsKey, store: AppEnvironment.defaults)
        private var characterShortcutsEnabled = true
    #endif
    @State private var pastText = "0"
    @State private var futureText = "0"

    private var capacityError: String? {
        guard let past = Int(pastText), let future = Int(futureText),
            (try? PlayerDVRSettings(pastMiB: past, futureMiB: future)) != nil
        else {
            return "容量は0以上の整数で、扱える範囲内の値を入力してください。"
        }
        return nil
    }

    var body: some View {
        Form {
            Section {
                Picker("プレイヤー", selection: $appModel.playbackEngine) {
                    Text("旧プレイヤー").tag(PlayerPlaybackEngine.vlc)
                    Text("新プレイヤー").tag(PlayerPlaybackEngine.kirino)
                }
            }
            #if os(macOS)
                Section {
                    Toggle("英数字の単独キーで操作", isOn: $characterShortcutsEnabled)
                } header: {
                    Text("キーボード")
                }
            #endif
            Section {
                TextField("過去バッファ（MiB）", text: $pastText)
                    .accessibilityIdentifier("dvr.pastMiB")
                TextField("未来バッファ（MiB）", text: $futureText)
                    .accessibilityIdentifier("dvr.futureMiB")
                if let capacityError {
                    Label(capacityError, systemImage: "exclamationmark.circle")
                }
            } header: {
                Text("DVR")
            } footer: {
                Text("過去バッファは巻き戻しに、未来バッファは巻き戻し後の復帰に使います。")
            }
            .disabled(appModel.playbackEngine != .kirino)
            Section {
                Picker("デインタレース方式", selection: $deinterlaceAlgorithm) {
                    Text("YADIF").tag(PlayerDeinterlaceSettings.Algorithm.yadif.rawValue)
                    Text("BWDIF").tag(PlayerDeinterlaceSettings.Algorithm.bwdif.rawValue)
                }
                .accessibilityIdentifier("deinterlace.algorithm")
                Picker("デインタレース出力", selection: $deinterlaceOutput) {
                    Text("60fps（フィールドごと）").tag(PlayerDeinterlaceSettings.Output.perField.rawValue)
                    Text("30fps（フレームごと）").tag(PlayerDeinterlaceSettings.Output.perFrame.rawValue)
                }
                .accessibilityIdentifier("deinterlace.output")
                Toggle("逆テレシネ", isOn: $inverseTelecineEnabled)
                    .accessibilityIdentifier("deinterlace.inverseTelecine")
            } header: {
                Text("映像表示")
            }
            .disabled(appModel.playbackEngine != .kirino)
            Section {
                Toggle("有効", isOn: $appModel.isCommercialSkipEnabled)
                    .accessibilityIdentifier("playback.commercialSkip")
            } header: {
                Text("CMスキップ")
            } footer: {
                Text("CMを検知し、スキップボタンを表示する機能です。誤検知されたり、検知されなかったりすることがあります。")
            }
            .disabled(appModel.playbackEngine != .kirino)
        }
        .onAppear {
            pastText = String(pastMiB)
            futureText = String(futureMiB)
        }
        .onChange(of: pastText) { saveCapacity() }
        .onChange(of: futureText) { saveCapacity() }
        .formStyle(.grouped)
        .navigationTitle("プレイヤー設定")
    }

    private func saveCapacity() {
        guard capacityError == nil, let past = Int(pastText), let future = Int(futureText) else {
            return
        }
        pastMiB = past
        futureMiB = future
    }
}
