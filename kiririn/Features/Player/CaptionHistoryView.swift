import SwiftUI

struct CaptionHistoryView: View {
    @State var playerState: PlayerState

    var body: some View {
        let history = playerState.captionHistory.reversed()
        Group {
            if history.isEmpty {
                ContentUnavailableView(
                    "字幕履歴がありません",
                    systemImage: "captions.bubble",
                    description: Text("再生中に字幕が表示されると、ここに履歴が表示されます")
                )
            } else {
                List(history) { item in
                    captionRow(item)
                }
                .listStyle(.plain)
            }
        }
        #if !os(macOS)
            .background(Color.kiririnSystemBackground.ignoresSafeArea())
        #endif
        .navigationTitle("")
    }

    private func captionRow(_ item: CaptionHistoryItem) -> some View {
        let time =
            item.broadcastTime.map { Self.broadcastTimeFormatter.string(from: $0) }
            ?? item.time.playerTimeString
        let canSeek = playerState.canSeekCaption(item)

        return HStack(alignment: .center, spacing: 12) {
            Button {
                playerState.seekCaption(item)
            } label: {
                Text(time)
                    .font(.body.monospacedDigit())
                    .foregroundStyle(canSeek ? Color.accentText : .secondary)
                    .frame(minWidth: 52, alignment: .leading)
            }
            .buttonStyle(.plain)
            .disabled(!canSeek)

            Text(item.text)
                .broadcastFont()
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
    }

    private static let broadcastTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}
