import SwiftUI

extension View {
    /// タブを保持したまま、大きな一覧のレイアウト更新を他の画面から分ける。
    func isolatedScrollContent() -> some View {
        ScrollContentHost(content: self)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ScrollContentHost<Content: View>: NSViewControllerRepresentable {
    let content: Content

    struct Root: View {
        let content: Content
        let environment: EnvironmentValues

        var body: some View {
            content.environment(\.self, environment)
        }
    }

    func makeNSViewController(context: Context) -> NSHostingController<Root> {
        let host = NSHostingController(
            rootView: Root(content: content, environment: context.environment))
        // サイズとツールバーは外側の画面が管理する。
        host.sizingOptions = []
        host.sceneBridgingOptions = []
        return host
    }

    func updateNSViewController(_ host: NSHostingController<Root>, context: Context) {
        host.rootView = Root(content: content, environment: context.environment)
    }
}
