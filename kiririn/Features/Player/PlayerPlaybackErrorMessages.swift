import Foundation

nonisolated enum PlayerPlaybackErrorMessages {
    static let fallback = "メディアを再生できませんでした。再読み込みしてください"

    private static let messages: [String: String] = [
        "limit": "再生に必要なリソースが上限に達しました",
        "unsupported": "このメディアまたは再生操作には対応していません",
        "unavailableService": "再生するサービスを利用できません",
        "invalidState": "再生を続けられない状態になりました。再読み込みしてください",
        "invalidValue": "再生設定または操作の値が正しくありません",
        "sourceChanged": "再生元の内容が変更されました。再読み込みしてください",
        "cancelled": "メディアの読み込みが中断されました",
        "failed": "メディアの読み込みまたは再生に失敗しました",
        "dvr": "タイムシフト再生を続けられませんでした",
        "invalidConfiguration": "再生設定が正しくありません",
        "invalidOperation": "この再生操作は実行できません",
        "unavailable": "再生に必要な機能を利用できません",
        "inputFailed": "再生データの読み込みに失敗しました",
        "メディアの読み込みに失敗しました": "メディアの読み込みに失敗しました",
    ]

    static func message(for raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        return translated(value) ?? fallback
    }

    private static func translated(_ value: String) -> String? {
        let code = String(value.prefix { $0 != "(" })
        if code == "dvr", value.hasSuffix(")") {
            let reason = String(value.dropFirst(4).dropLast())
            return translated(reason) ?? messages[code]
        }
        return messages[code]
    }
}
