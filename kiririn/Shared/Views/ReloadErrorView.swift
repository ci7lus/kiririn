import SwiftUI

struct ReloadErrorView: View {
    let title: String
    let message: String
    var details: String? = nil
    var detailsTitle: String = "詳細を表示"
    var prefersCompactLayout = false
    var onShowDiagnostics: (() -> Void)? = nil
    let onReload: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isDetailsExpanded = false

    var body: some View {
        GeometryReader { geometry in
            let isCompact =
                !dynamicTypeSize.isAccessibilitySize
                && (prefersCompactLayout || geometry.size.height < 260)
            let inset: CGFloat = isCompact ? 8 : 20
            let cardWidth = min(440, max(0, geometry.size.width - inset * 2))
            let cardHeight = max(0, geometry.size.height - inset * 2)

            ErrorCardLayout(maximumHeight: cardHeight) {
                ViewThatFits(in: .vertical) {
                    cardContent(isCompact: isCompact)
                        .fixedSize(horizontal: false, vertical: true)

                    ScrollView {
                        cardContent(isCompact: isCompact)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
            }
            .frame(width: cardWidth)
            .foregroundStyle(Color.primary)
            .background(
                Color.kiririnSystemBackground,
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08))
                    .allowsHitTesting(false)
            }
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 16, y: 8)
            .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }
        .onChange(of: message) { _, _ in
            isDetailsExpanded = false
        }
        .onChange(of: title) { _, _ in
            isDetailsExpanded = false
        }
    }

    private func cardContent(isCompact: Bool) -> some View {
        VStack(spacing: isCompact ? 8 : 16) {
            if isCompact {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(.yellow)
                    Text(title)
                        .font(.headline)
                    Spacer(minLength: 0)
                    reloadButton
                }
            } else {
                Image(systemName: "exclamationmark.triangle")
                    .font(.largeTitle)
                    .foregroundStyle(.yellow)
                Text(title)
                    .font(.headline)
            }

            Text(message)
                .font(.subheadline)
                .foregroundStyle(Color.primary)
                .multilineTextAlignment(.center)

            if let details {
                DisclosureGroup(detailsTitle, isExpanded: $isDetailsExpanded) {
                    detailContent(details, isCompact: isCompact)
                }
                .font(.subheadline)
                .foregroundStyle(Color.primary)
            }

            if !isCompact {
                reloadButton
            }
        }
        .padding(.horizontal, isCompact ? 12 : 20)
        .padding(.vertical, isCompact ? 12 : 24)
    }

    @ViewBuilder
    private func detailContent(_ details: String, isCompact: Bool) -> some View {
        if let onShowDiagnostics {
            VStack(alignment: .leading, spacing: 8) {
                Text(details)
                    .font(.caption.monospaced())
                    .fixedSize(horizontal: false, vertical: true)
                Button("診断情報を開く", action: onShowDiagnostics)
                    .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
        } else {
            ScrollView {
                Text(details)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .frame(height: isCompact ? 100 : 200)
            .background(Color.black.opacity(0.1))
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }

    private var reloadButton: some View {
        Button("再読み込み", action: onReload)
            .buttonStyle(.borderedProminent)
            .tint(.primaryFill)
            .foregroundStyle(.white)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct ErrorCardLayout: Layout {
    let maximumHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let width = proposal.width ?? 440
        let ideal = content.sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(width: width, height: min(ideal.height, maximumHeight))
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
        subviews.first?.place(
            at: bounds.origin, anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

#Preview {
    ReloadErrorView(
        title: "再生エラー",
        message: "再生処理の上限に達しました。再読み込みしてください。",
        details: "Playback limit exceeded",
        onReload: {}
    )
    .frame(width: 480, height: 360)
}

#Preview("ミニプレイヤー") {
    ReloadErrorView(
        title: "再生エラー",
        message: "再生処理の上限に達しました。再読み込みしてください。",
        details: "Playback limit exceeded",
        onReload: {}
    )
    .frame(width: 320, height: 180)
}
