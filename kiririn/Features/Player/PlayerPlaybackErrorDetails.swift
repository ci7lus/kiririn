import Foundation
import KirinoPlayer

struct PlayerPlaybackErrorDetails {
    let id = UUID()
    let rawError: String
    let operation: String
    var diagnostic: PlaybackDiagnostic?
    var failure: PlaybackFailureReport?
    var observation: PlaybackObservation?

    var summary: String {
        var lines = ["元のエラー：\(rawError)"]
        if let diagnostic = failure?.diagnostic ?? diagnostic {
            lines.append("診断コード：\(diagnostic.code)")
            lines.append("発生元：\(diagnostic.origin)")
        }
        return lines.joined(separator: "\n")
    }

    var diagnosticText: String {
        guard let failure else { return formatted }
        return formatted + "\n\n" + Self.failureLogMessage(failure)
    }

    static func failureLogMessage(_ report: PlaybackFailureReport) -> String {
        "Kirino failure: \(String(reflecting: report))"
    }

    var formatted: String {
        var lines = ["元のエラー：\(rawError)", "操作：\(operation)"]
        if let diagnostic = failure?.diagnostic ?? diagnostic {
            lines.append("診断コード：\(diagnostic.code)")
            lines.append("原因：\(Self.describe(diagnostic.cause))")
            lines.append("発生元：\(diagnostic.origin)")
            lines.append("回復可能：\(diagnostic.recoverable)")
            if let context = diagnostic.context {
                lines.append("再生世代：\(context.generation)")
                if let status = context.nativeStatus {
                    lines.append("ネイティブ状態：\(status)")
                }
                if let status = context.metadataStatus {
                    lines.append("メタデータ状態：\(status)")
                }
                if let error = context.platformError {
                    lines.append("プラットフォームエラー：\(String(reflecting: error))")
                }
            }
            if let context = diagnostic.dvrContext {
                lines.append(PlayerDVRErrorPresentation.details(for: context))
            }
        }
        if let failure {
            if !failure.budgets.isEmpty {
                lines.append("予算：")
                lines += failure.budgets.map { "  \(Self.describe($0))" }
            }
            if let worker = failure.worker {
                lines.append("worker：")
                lines += Self.describe(worker).map { "  \($0)" }
            }
            if let last = failure.recent.last {
                lines.append("直近の診断：")
                lines += failure.recent.map { "  \(Self.describe($0, before: last.lastAt))" }
            }
        }
        if let observation {
            lines.append("再生状態：\(observation.state)")
            lines.append("再生位置：\(Self.describe(observation.position))")
            lines.append("描画失敗：\(observation.rendererFailed)")
            lines.append("描画速度：\(observation.rendererRate)")
            if failure == nil {
                lines.append("処理待ちメディア：\(observation.pendingMediaBytes)バイト")
                lines.append("処理待ち最大：\(observation.peakPendingBytes)バイト")
                lines.append("保持出力：\(observation.retainedOutputBytes)バイト")
                lines.append("保持出力最大：\(observation.peakRetainedOutputBytes)バイト")
            }
            lines.append("診断件数：\(observation.diagnostics)")
            lines.append("制限到達件数：\(observation.limitsReached)")
            lines.append("不正データ件数：\(observation.nativeInvalidData)")
            lines.append("映像オーバーフロー件数：\(observation.nativeVideoOverflows)")
            lines.append("破棄映像フレーム数：\(observation.droppedVideoFrames)")
        }
        return lines.joined(separator: "\n")
    }

    static func describe(_ cause: PlaybackDiagnosticCause?) -> String {
        guard let cause else { return "不明" }
        switch cause {
        case .budget(let exceeded):
            var parts = [describe(exceeded.budget)]
            if let kind = exceeded.kind { parts.append("\(kind)") }
            if let used = exceeded.used { parts.append("使用 \(used)") }
            if let requested = exceeded.requested { parts.append("要求 \(requested)") }
            if let limit = exceeded.limit { parts.append("上限 \(limit)") }
            return parts.joined(separator: " ")
        case .unnamedLimit: return "上限超過（箇所不明）"
        case .invalidData: return "不正データ"
        case .videoOverflow: return "映像オーバーフロー"
        case .videoRecoveryLimit: return "映像回復上限"
        case .audioTemporarilyMissing(let bound, let limit, let used):
            return "音声一時欠落 \(bound) 使用 \(used) 上限 \(limit)"
        case .captionRejected(let status): return "字幕拒否 状態 \(status)"
        case .ultraHDSoftwareDecode(let width, let height):
            return "高解像度映像のソフトウェアデコード（\(width)×\(height)）"
        }
    }

    private static func describe(_ budget: PlaybackBudget) -> String {
        switch budget {
        case .packetBytes: "packetBytes"
        case .packetCount: "packetCount"
        case .queuedRuns: "queuedRuns"
        case .replayPacket: "replayPacket"
        case .recoveryTarget: "recoveryTarget"
        case .frameBytes: "frameBytes"
        case .imageBound: "imageBound"
        case .deinterlace: "deinterlace"
        case .codecRecovery(let bound): "codecRecovery(\(bound))"
        case .input(let bound): "input(\(bound))"
        case .demux: "demux"
        case .decoder(let reason): "decoder(\(reason))"
        case .counter(let counter): "counter(\(counter))"
        }
    }

    private static func describe(_ usage: PlaybackBudgetUsage) -> String {
        let name: String
        switch usage.budget {
        case .stagedBytes(let kind): name = "stagedBytes(\(kind))"
        case .stagedCount(let kind): name = "stagedCount(\(kind))"
        case .retainedBytes(let kind): name = "retainedBytes(\(kind))"
        case .retainedFrames(let kind): name = "retainedFrames(\(kind))"
        case .packetBytes(let kind): name = "packetBytes(\(kind))"
        case .packetCount(let kind): name = "packetCount(\(kind))"
        case .sharedVideoBytes: name = "sharedVideoBytes"
        case .sharedVideoImages: name = "sharedVideoImages"
        case .audioSearchBytes: name = "audioSearchBytes"
        case .audioSearchMilliseconds: name = "audioSearchMilliseconds"
        }
        let peak = usage.peak.map { " 最大 \($0)" } ?? ""
        return "\(name)：\(usage.used) / \(usage.limit)\(peak)"
    }

    private static func describe(_ worker: PlaybackWorkerFailureState) -> [String] {
        func packets(_ queue: PlaybackWorkerFailureState.PacketQueue) -> String {
            "\(queue.bytes)バイト（最大 \(queue.peakBytes)） \(queue.count)件（最大 \(queue.peakCount)）"
        }
        return [
            "入力：\(worker.inputBytes)バイト",
            "生成：音声 \(worker.producedAudioBuffers) 映像 \(worker.producedVideoFrames)",
            "破棄映像：\(worker.discardedVideoOffers)",
            "不正データ：\(worker.invalidData)",
            "映像オーバーフロー：\(worker.videoOverflows) 回復上限：\(worker.videoRecoveryLimits)",
            "音声パケット：\(packets(worker.audioPackets))",
            "映像パケット：\(packets(worker.videoPackets))",
            "映像入力待ち：\(worker.pendingVideoInput) デインターレース区間：\(worker.deinterlaceIntervals)",
        ]
    }

    private static func describe(_ record: PlaybackDiagnosticRecord, before end: UInt64) -> String {
        let ago = Double(end - min(end, record.firstAt)) / 1_000_000_000
        let position = record.position.map { " 位置 \(describe($0))" } ?? ""
        let repeats = record.repeats > 0 ? " ×\(UInt64(record.repeats) + 1)" : ""
        let diagnostic = record.diagnostic
        return String(format: "%.3f秒前", ago)
            + "\(position) \(describe(diagnostic.cause))\(repeats)"
            + "（\(diagnostic.origin) コード \(diagnostic.code)）"
    }

    private static func describe(_ position: PlaybackTime) -> String {
        guard position.valid, position.timescale > 0 else { return "未取得" }
        return String(format: "%.3f秒", Double(position.value) / Double(position.timescale))
    }
}
