#if os(iOS)
    import SwiftUI

    struct RemotePlayerHeaderView: View, Equatable {
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize
        let player: RemotePlayerSnapshot

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.player.id == rhs.player.id
                && lhs.player.title == rhs.player.title
                && lhs.player.serviceName == rhs.player.serviceName
                && lhs.player.isRecording == rhs.player.isRecording
        }

        var body: some View {
            HStack(spacing: 12) {
                Image(systemName: "tv")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 36, minHeight: 36)

                VStack(alignment: .leading, spacing: 2) {
                    Text(player.title)
                        .broadcastFont(.headline, weight: .semibold)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    if let serviceName = player.serviceName {
                        Text(serviceName)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    }
                }

                Spacer(minLength: 8)

                if player.isRecording {
                    Label("録画中", systemImage: "record.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .labelStyle(.iconOnly)
                        .accessibilityLabel("録画中")
                }
            }
            .remoteControlCard()
        }
    }
#endif
