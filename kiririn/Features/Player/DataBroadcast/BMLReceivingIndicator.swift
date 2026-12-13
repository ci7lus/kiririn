/// 実機の画面下に出る「データ取得中...」「通信中...」表示。
nonisolated enum BMLReceivingIndicator: Equatable {
    case receiving
    case networking

    var displayText: String {
        switch self {
        case .receiving: "データ取得中..."
        case .networking: "通信中..."
        }
    }

    /// 選局直後の透明な待機文書も表示中と判定されるため、裏での取得は表示しない。
    /// dボタンを受け付けた後は、遷移先の文書がまだ見えない間も取得状況を示す。
    static func current(
        request: DataBroadcastPresentationControl.PresentationRequest,
        isContentVisible: Bool,
        isReceiving: Bool,
        isNetworking: Bool
    ) -> BMLReceivingIndicator? {
        guard request == .pending || (request == .presented && isContentVisible) else { return nil }
        if isNetworking { return .networking }
        if isReceiving { return .receiving }
        return nil
    }
}
