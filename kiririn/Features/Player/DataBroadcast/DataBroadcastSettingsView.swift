import SwiftUI

struct DataBroadcastSettingsView: View {
    @Bindable var appModel: AppModel
    @AppStorage(DataBroadcastSettings.enabledKey, store: AppEnvironment.defaults) private
        var isDataBroadcastEnabled = DataBroadcastSettings.enabledDefault
    @AppStorage(DataBroadcastSettings.internetAccessKey, store: AppEnvironment.defaults) private
        var isInternetAccessEnabled = false
    @State private var postalCode = ""

    private var isPostalCodeValid: Bool {
        postalCode.isEmpty || DataBroadcastSettings.validatedPostalCode(postalCode) != nil
    }

    var body: some View {
        Form {
            Section {
                Toggle("データ放送を有効にする", isOn: $isDataBroadcastEnabled)
            } footer: {
                Text(
                    "利用には新プレイヤーの有効化または[Mahiron](https://github.com/rokoucha/Mahiron)のデータ放送用拡張APIが必要です。"
                )
            }
            Section {
                Toggle("データ取得中の表示", isOn: $appModel.showsDataBroadcastReceivingIndicator)
            } header: {
                Text("表示")
            } footer: {
                Text(
                    "モジュールの取得中や通信中に、受信機と同じ「データ取得中...」「通信中...」を画面右下へ表示します。"
                )
            }
            Section {
                Toggle("インターネット接続を許可", isOn: $isInternetAccessEnabled)
            } header: {
                Text("通信")
            } footer: {
                Text(
                    "データ放送やHybridcastが放送局などのサーバーと通信します。視聴中の番組や設定した郵便番号などの情報が外部へ送信されることがあります。変更は次の選局から反映されます。"
                )
            }
            Section {
                TextField("郵便番号（7桁）", text: $postalCode)
                    .onChange(of: postalCode) { _, newValue in
                        guard
                            newValue.isEmpty
                                || DataBroadcastSettings.validatedPostalCode(newValue) != nil
                        else { return }
                        DataBroadcastSettings.setPostalCode(newValue)
                    }
            } header: {
                Text("受信機情報")
            } footer: {
                if isPostalCodeValid {
                    Text("天気など地域情報を利用するデータ放送へ提供します。")
                } else {
                    Label("郵便番号は半角数字7桁で入力してください。", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.primary)
                }
            }
        }
        .onAppear {
            postalCode = DataBroadcastSettings.postalCode() ?? ""
        }
        .navigationTitle("データ放送設定")
        #if os(macOS)
            .formStyle(.grouped)
        #endif
    }
}
