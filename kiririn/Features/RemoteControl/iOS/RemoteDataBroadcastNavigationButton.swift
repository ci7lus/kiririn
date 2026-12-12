#if os(iOS)
    import SwiftUI

    struct RemoteDataBroadcastNavigationButton: View {
        let service: RemoteControlService
        let playerID: String
        let isAvailable: Bool

        var body: some View {
            NavigationLink {
                RemoteDataBroadcastControlView(
                    service: service,
                    playerID: playerID
                )
            } label: {
                VStack(spacing: 5) {
                    Text("d")
                        .italic()
                        .bold()
                        .font(.title3)
                        .frame(minHeight: 22)
                    Text("データ")
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, minHeight: 58)
                .contentShape(Rectangle())
            }
            .buttonStyle(.bordered)
            .disabled(!isAvailable)
            .accessibilityLabel("データ放送リモコン")
        }
    }
#endif
