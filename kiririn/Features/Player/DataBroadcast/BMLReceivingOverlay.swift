import SwiftUI

/// 映像の右下に重ねるデータ放送の取得状況。短い取得では表示しない。
struct BMLReceivingOverlay: View {
    let indicator: BMLReceivingIndicator
    let isWaiting: Bool
    let scale: CGFloat
    @State private var isVisible = false

    var body: some View {
        Text(indicator.displayText)
            .font(.system(size: 21 * scale, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 15 * scale)
            .padding(.vertical, 8 * scale)
            .background(.black.opacity(0.7), in: .rect(cornerRadius: 3 * scale))
            .padding([.bottom, .trailing], 24 * scale)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .allowsHitTesting(false)
            .opacity(isVisible ? 1 : 0)
            .task(id: isWaiting) {
                guard isWaiting, !isVisible else { return }
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.15)) { isVisible = true }
            }
    }
}
