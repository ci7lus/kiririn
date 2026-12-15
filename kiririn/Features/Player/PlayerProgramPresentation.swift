nonisolated struct PlayerProgramPresentation<Content> {
    var presented: Content? {
        didSet { if let presented { lastPresented = presented } }
    }
    var received: Content?
    /// 同じサービスの再生中に提示中の番組が一時的に不明になっても、直前に確定した番組を表示し続ける。
    private(set) var lastPresented: Content?

    func selected(allowsReceived: Bool) -> Content? {
        presented ?? (allowsReceived ? received : nil) ?? lastPresented
    }

    mutating func resetPresented() {
        presented = nil
    }
}
