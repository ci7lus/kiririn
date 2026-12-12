#if os(iOS)
    import SwiftUI

    struct RemoteControlRow<Content: View>: View {
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize
        let spacing: CGFloat
        @ViewBuilder let content: Content

        var body: some View {
            let layout =
                dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: spacing))
                : AnyLayout(HStackLayout(spacing: spacing))
            layout { content }
        }
    }

    struct RemoteControlCardModifier: ViewModifier {
        func body(content: Content) -> some View {
            content
                .padding(14)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 16))
        }
    }

    extension View {
        func remoteControlCard() -> some View {
            modifier(RemoteControlCardModifier())
        }
    }
#endif
