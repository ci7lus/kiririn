import Foundation
import KirinoPlayer

nonisolated enum PlayerDVRError: Error {
    case positionUnavailable
}

nonisolated enum PlayerDVRErrorPresentation {
    struct Failure: Identifiable {
        let id = UUID()
        let message: String
        let diagnosticText: String

        init(error: Error) {
            message = PlayerDVRErrorPresentation.message(for: error)
            diagnosticText = "DVR operation failed: \(String(reflecting: error))"
        }
    }

    enum Alert {
        case restartConfirmation
        case failure(Failure)

        var message: String {
            switch self {
            case .restartConfirmation:
                "受信を再開すると、これまでの過去バッファと字幕のシーク位置は消去されます。受信を再開しますか？"
            case .failure(let failure):
                failure.message
            }
        }
    }

    static func message(for error: Error) -> String {
        let failure: DVRFailure
        if let value = error as? DVRFailure {
            failure = value
        } else if case .dvr(let value) = error as? PlaybackFailure {
            failure = value
        } else if error is PlayerDVRError {
            return "DVRの位置を取得できませんでした。保持範囲を確認して再操作してください。"
        } else {
            return "DVRの操作に失敗しました。\n\n元のエラー：\(String(reflecting: error))"
        }

        let context = failure.context
        var explanation = summary(for: failure.kind)
        switch context.cause {
        case .precondition(let reason): explanation = summary(for: reason)
        case .native(_, .some(.futureLimit)):
            explanation = "保持できる上限に達したため、倍速でライブに戻れません。即時復帰を選んでください。"
        case .native(_, .some(.insufficientBootstrap)):
            explanation = "再生に必要な情報がまだ蓄積されていません。少し待ってから再操作してください。"
        default: break
        }
        return explanation + "\n\n" + details(for: context)
    }

    static func details(for context: DVRFailureContext) -> String {
        var details = [
            "操作：\(context.operation)",
            "失敗箇所：\(context.stage)",
            "原因：\(String(reflecting: context.cause))",
        ]
        if let resource = context.resource {
            details.append(resourceDetails(resource))
        }
        if let status = context.status {
            details.append(statusDetails(status))
        }
        if let restoration = context.restorationFailure {
            details.append(
                "再生状態の復元失敗：\(restoration.stage)、\(String(reflecting: restoration.cause))")
            if let status = restoration.status {
                details.append("復元時の状態：\n\(statusDetails(status))")
            }
        }
        if let termination = context.inputTermination {
            details.append("入力終了：\(String(reflecting: termination))")
        }
        return details.joined(separator: "\n")
    }

    static func message(for availability: DVRRecordingAvailability) -> String? {
        let explanation: String
        switch availability {
        case .canAttempt: return nil
        case .requiresRecovery(let reason), .blocked(let reason):
            explanation = summary(for: reason)
        }
        return explanation
    }

    static func summary(for kind: DVRFailureKind) -> String {
        switch kind {
        case .limit:
            return "DVRのリソース上限に達しました。バッファ設定と下の診断情報を確認してください。"
        case .noMemory:
            return "DVRに必要なメモリを確保できませんでした。バッファサイズを小さくして再読み込みしてください。"
        case .inputFailed:
            return "ライブの受信に失敗しました。受信を再開するか、再読み込みしてください。"
        case .invalidConfiguration:
            return "DVRの設定が正しくありません。バッファサイズを確認してください。"
        case .invalidOperation:
            return "現在の受信状態では、この操作を実行できません。"
        case .cancelled:
            return "DVRの操作を中止しました。"
        case .unavailable, .rejected:
            return "DVRの操作を実行できませんでした。保持範囲と受信状態を確認してください。"
        }
    }

    private static func summary(for reason: DVRPreconditionFailure) -> String {
        switch reason {
        case .recoveryRequired:
            return "録画を開始するには受信の再開が必要です。受信を再開すると過去バッファは消去されます。"
        case .historyInUse:
            return "DVRを再生中です。ライブに戻ってから受信を再開してください。"
        case .recordingsDraining, .notRecording:
            return "録画の終了処理を待ってから再操作してください。"
        case .inputRecreationRequired:
            return "ライブの入力が終了しています。再読み込みしてください。"
        case .operationInProgress:
            return "別の操作を処理しています。完了してから再操作してください。"
        case .notReceiving, .missingInput:
            return "録画に必要なライブ受信が開始されていません。再読み込みしてください。"
        case .terminalState:
            return "ライブの受信は終了しています。再読み込みしてください。"
        case .invalidConfiguration:
            return summary(for: DVRFailureKind.invalidConfiguration)
        case .invalidDestination:
            return "録画ファイルの保存先を使用できません。"
        case .invalidRangeIndex, .unavailable:
            return "指定したDVRの保持範囲を使用できません。位置を選び直してください。"
        case .notIdle:
            return "ライブの受信はすでに開始されています。"
        }
    }

    private static func resourceDetails(_ resource: DVRResourceFailure) -> String {
        let unit = resource.unit == .bytes ? "バイト" : "件"
        return
            "制限対象：\(resourceName(resource.kind))\n要求量：\(resource.requested)\(unit)\n使用量：\(resource.used)\(unit)\n上限：\(resource.limit)\(unit)"
    }

    private static func resourceName(_ kind: DVRResourceKind) -> String {
        switch kind {
        case .total: return "DVR全体"
        case .history: return "DVR履歴"
        case .snapshot: return "保持範囲の情報"
        case .index: return "シーク索引"
        case .readerCount: return "再生リーダー数"
        case .readerBytes: return "再生リーダー"
        case .jobCount: return "保存処理数"
        case .exportPin: return "書き出し用の保持データ"
        case .writerQueue: return "録画書き込み待ちデータ"
        case .inputTotal: return "ライブ入力全体"
        case .captureQueue: return "DVR受信待ちデータ"
        case .systemAllocation: return "システムのメモリ確保"
        default: return "不明（\(kind.rawValue)）"
        }
    }

    private static func statusDetails(_ status: DVRStatus) -> String {
        var lines = [
            "受信状態：\(status.lifecycle)",
            "録画可否：\(String(reflecting: status.recordingAvailability))",
            "受信中：\(status.captureActive)",
            "保持状態：\(status.window)、理由：\(status.reason.rawValue)",
            "DVR識別子：\(status.dvrID.map(String.init) ?? "なし")",
            "受信識別子：\(status.receptionID.map(String.init) ?? "なし")、接続世代：\(status.connectionRevision.map(String.init) ?? "なし")",
            "メモリ使用量：\(status.memory.usedBytes)バイト、予約量：\(status.memory.reservedBytes)バイト、最大：\(status.memory.peakBytes)バイト",
            "再生リーダー数：\(status.readerCount)、保存処理数：\(status.jobCount)",
        ]
        if let end = status.lastReceiveEnd {
            lines.append("直前の受信終了：\(String(reflecting: end))")
        }
        if let end = status.lastHistoryEnd {
            lines.append("直前の履歴終了：\(String(reflecting: end))")
        }
        return lines.joined(separator: "\n")
    }
}
