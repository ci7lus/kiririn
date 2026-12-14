import Foundation
import Logging

/// 接続先は再生IDやエラー文にも含まれるため、標準出力に書く直前に認証情報を伏せる。
nonisolated struct CredentialRedactingLogHandler: LogHandler {
    private var output: StreamLogHandler

    init(label: String) {
        output = .standardOutput(label: label)
    }

    var logLevel: Logger.Level {
        get { output.logLevel }
        set { output.logLevel = newValue }
    }

    var metadata: Logger.Metadata = [:] {
        didSet { output.metadata = Self.redact(metadata) }
    }

    subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }

    func log(
        level: Logger.Level, message: Logger.Message, metadata: Logger.Metadata?, source: String,
        file: String, function: String, line: UInt
    ) {
        output.log(
            level: level, message: "\(Self.redact(message.description))",
            metadata: metadata.map(Self.redact), source: source, file: file, function: function,
            line: line)
    }

    static func redact(_ text: String) -> String {
        var result = text
        if result.contains("\"") && result.contains(":") {
            // JSONの断片は値の途中で切れている場合もある。
            result = result.replacing(
                #/("(?:\\.|[^"\\])*"(?:\s|\\[nrt])*:(?:\s|\\[nrt])*)(?:"(?:\\.|[^"\\])*(?:"|$)|[-+0-9.eE]+|true|false|null)/#
            ) { "\($0.1)\"***\"" }
        }
        if result.contains("@") && result.contains("://") {
            result = result.replacing(#/:\/\/[^\s/?#"]*@/#, with: "://")
        }
        if result.contains("=") {
            // 値がURLでも展開せず、クエリとフラグメントにはキー名だけを残す。
            result = result.replacing(#/[?#][^\s"<>]*/#) { match in
                let suffix = match.0.reversed().prefix { "),;]".contains($0) }
                let parameters = match.0.dropLast(suffix.count)
                return parameters.replacing(#/=[^&#]*/#, with: "") + suffix.reversed()
            }
            // パスの各区間に付く「;key=value」は次の区間より手前で区切る。
            result = result.replacing(#/(;[^;/?#=\s"]+)=[^;/?#\s"]*/#) { $0.1 }
        }
        if result.contains(":") {
            result = result.replacing(
                #/(?i)(^|\s)((?:proxy-)?authorization|(?:set-)?cookie|x-[\w-]+):[^\r\n]*/#
            ) { "\($0.1)\($0.2): ***" }
        }
        return result
    }

    static func redact(_ metadata: Logger.Metadata) -> Logger.Metadata {
        var result: Logger.Metadata = [:]
        for (key, value) in metadata {
            switch value {
            case .dictionary(let fields):
                result[key] = .dictionary(redact(fields))
            case .string, .stringConvertible, .array:
                if key.hasPrefix("vlc.") || key == "url" {
                    result[key] = .string(redact(value.description))
                } else {
                    result[key] = "***"
                }
            }
        }
        return result
    }
}
