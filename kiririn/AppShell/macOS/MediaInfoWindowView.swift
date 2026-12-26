#if os(macOS)
    import SwiftUI

    struct MediaInfoWindowView_macOS: View {
        @Environment(AppModel.self) private var appModel

        var body: some View {
            MediaInfoView(playerState: appModel.focusedPlayerState)
                .frame(minWidth: 380, minHeight: 260)
        }
    }
#endif
