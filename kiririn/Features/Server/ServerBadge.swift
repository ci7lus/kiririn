import SwiftUI

struct ServerBadge: View {
    @Environment(\.backgroundProminence) private var backgroundProminence
    let typeName: String

    var body: some View {
        let highlighted = backgroundProminence == .increased
        let background = Color.kiririnSystemBackground.mix(with: .accentText, by: 0.15, in: .device)

        Text(typeName)
            .foregroundStyle(highlighted ? Color.white : .accentText)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(highlighted ? Color.black.opacity(0.28) : background, in: Capsule())
            .lineLimit(1)
    }
}
