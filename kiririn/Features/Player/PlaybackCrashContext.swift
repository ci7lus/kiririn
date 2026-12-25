import Foundation
import KirinoPlayer
import Sentry

/// クラッシュ情報に付ける再生状況。
/// URLや番組名などが混ざらないよう、列挙値、数値、真偽値だけを持たせる。
struct PlaybackCrashContext: Equatable {
    enum Engine: String {
        case vlc, kirino
    }

    enum Source: String {
        case live, recording, file, url

        init(_ source: PlayableSource) {
            switch source {
            case .liveService: self = .live
            case .recordedFile: self = .recording
            case .fileURL: self = .file
            case .directURL: self = .url
            }
        }
    }

    struct Video: Equatable {
        var codec: PlaybackTrack.Codec
        var width: Int?
        var height: Int?
        var framesPerSecond: Double?
        var transferCharacteristics: Int?
        var bitDepth: Int?
        var fieldOrder: VideoFieldOrder?
        var decodeMode: VideoDecodeMode?

        init(codec: PlaybackTrack.Codec, metadata: TrackVideoMetadata?) {
            self.codec = codec
            width = metadata?.width.map { Int($0) }
            height = metadata?.height.map { Int($0) }
            framesPerSecond = metadata?.nominalFrameRate?.framesPerSecond
            transferCharacteristics = metadata?.transferCharacteristics.map { Int($0) }
        }

        mutating func apply(_ statistics: DecodedVideoStatistics) {
            codec = statistics.codec
            framesPerSecond = statistics.nominalFrameRate?.framesPerSecond ?? framesPerSecond
            bitDepth = statistics.bitDepth.map { Int($0) }
            fieldOrder = statistics.fieldOrder
            decodeMode = statistics.decodeMode
        }

        var dictionary: [String: Any] {
            var result: [String: Any] = ["video_codec": String(describing: codec)]
            result["video_width"] = width
            result["video_height"] = height
            result["video_fps"] = framesPerSecond
            result["video_transfer"] = transferCharacteristics
            result["video_bit_depth"] = bitDepth
            result["video_field_order"] = fieldOrder.map { String(describing: $0) }
            result["video_decode_mode"] = decodeMode.map { String(describing: $0) }
            return result
        }
    }

    struct Resources: Equatable {
        let pendingBytes: Int
        let pendingBytesLimit: Int
        let retainedOutputBytes: Int
        let retainedOutputBytesLimit: Int
        let peakSharedVideoBytes: Int?
        let sharedVideoBytesLimit: Int
        let diagnostics: Int
        let limitsReached: Int
        let invalidData: UInt64
        let videoOverflows: UInt64
        let droppedVideoFrames: Int

        init(_ observation: PlaybackObservation) {
            pendingBytes = observation.pendingMediaBytes
            pendingBytesLimit = observation.storage.pendingBytesLimit
            retainedOutputBytes = observation.retainedOutputBytes
            retainedOutputBytesLimit = observation.storage.retainedOutputBytesLimit
            peakSharedVideoBytes = observation.storage.peakSharedVideoBytes
            sharedVideoBytesLimit = observation.storage.sharedVideoBytesLimit
            diagnostics = observation.diagnostics
            limitsReached = observation.limitsReached
            invalidData = observation.nativeInvalidData
            videoOverflows = observation.nativeVideoOverflows
            droppedVideoFrames = observation.droppedVideoFrames
        }

        var dictionary: [String: Any] {
            var result: [String: Any] = [
                "pending_bytes": pendingBytes,
                "pending_bytes_limit": pendingBytesLimit,
                "retained_output_bytes": retainedOutputBytes,
                "retained_output_bytes_limit": retainedOutputBytesLimit,
                "shared_video_bytes_limit": sharedVideoBytesLimit,
                "diagnostics": diagnostics,
                "limits_reached": limitsReached,
                "invalid_data": invalidData,
                "video_overflows": videoOverflows,
                "dropped_video_frames": droppedVideoFrames,
            ]
            result["peak_shared_video_bytes"] = peakSharedVideoBytes
            return result
        }
    }

    let engine: Engine
    let source: Source
    var deinterlace: DeinterlaceMode?
    var state: PlaybackState = .preparing
    var isDVRPlayback = false
    var isPictureInPicture = false
    var video: Video?
    var resources: Resources?

    var dictionary: [String: Any] {
        var result: [String: Any] = [
            "engine": engine.rawValue,
            "source": source.rawValue,
            "state": String(describing: state),
            "dvr": isDVRPlayback,
            "picture_in_picture": isPictureInPicture,
        ]
        if let deinterlace {
            result["deinterlace"] = String(describing: deinterlace.algorithm)
            result["deinterlace_output"] = String(describing: deinterlace.output)
            result["inverse_telecine"] = deinterlace.inverseTelecine
        }
        result.merge(video?.dictionary ?? [:]) { current, _ in current }
        result.merge(resources?.dictionary ?? [:]) { current, _ in current }
        return result
    }
}

/// 再生状況と直前の操作をSentryのスコープに反映する。Sentryを起動していなければ何も送らない。
final class PlaybackCrashReporter {
    private static let contextKey = "playback"
    private static let engineTag = "playback.engine"
    private static let sourceTag = "playback.source"
    /// 再生中のものを始めた順に並べる。複数のウィンドウで再生できるため、
    /// 最後のものが終わったら、残っている中で最も新しいものに戻す。
    private static var active: [WeakReference] = []

    private struct WeakReference {
        weak var reporter: PlaybackCrashReporter?
    }

    static var latest: PlaybackCrashReporter? {
        active.last { $0.reporter != nil }?.reporter
    }

    private(set) var context: PlaybackCrashContext?

    func begin(
        engine: PlaybackCrashContext.Engine, source: PlayableSource,
        deinterlace: DeinterlaceMode? = nil
    ) {
        context = PlaybackCrashContext(
            engine: engine, source: .init(source), deinterlace: deinterlace)
        removeFromActive()
        Self.active.append(WeakReference(reporter: self))
        publish()
        record("begin", data: ["engine": engine.rawValue])
    }

    func end() {
        guard context != nil else { return }
        context = nil
        record("end")
        removeFromActive()
        publish()
    }

    private func removeFromActive() {
        Self.active.removeAll { $0.reporter == nil || $0.reporter === self }
    }

    func update(_ body: (inout PlaybackCrashContext) -> Void) {
        guard let previous = context else { return }
        var next = previous
        body(&next)
        guard next != previous else { return }
        context = next
        if next.state != previous.state {
            record("state", data: ["state": String(describing: next.state)])
        }
        if let video = next.video, video != previous.video {
            record("video format", data: video.dictionary)
        }
        if Self.latest === self { publish() }
    }

    /// 操作名は実行時の値を渡せないよう、ソースコード上の文字列に限る。
    func recordOperation(_ operation: StaticString) {
        record("operation", data: ["operation": String(describing: operation)])
    }

    func recordDiagnostic(_ diagnostic: PlaybackDiagnostic, failed: Bool = false) {
        record(
            failed ? "failure" : "diagnostic",
            data: [
                "code": Int(diagnostic.code),
                "origin": String(describing: diagnostic.origin),
                "cause": PlayerPlaybackErrorDetails.describe(diagnostic.cause),
                "recoverable": diagnostic.recoverable,
            ],
            level: failed ? .error : .warning)
    }

    /// エラーの説明文にはURLが入ることがあるため、型名とコードだけを残す。
    func recordError(_ error: any Error, operation: StaticString) {
        record(
            "error",
            data: [
                "operation": String(describing: operation),
                "type": String(describing: type(of: error)),
                "code": (error as NSError).code,
            ],
            level: .error)
    }

    private func record(
        _ message: StaticString, data: [String: Any] = [:], level: SentryLevel = .info
    ) {
        guard SentrySDK.isEnabled else { return }
        let breadcrumb = Breadcrumb(level: level, category: CrashPrivacyFilter.playbackCategory)
        breadcrumb.message = String(describing: message)
        for (key, value) in data { breadcrumb.setData(value: value, key: key) }
        SentrySDK.addBreadcrumb(breadcrumb)
    }

    private func publish() {
        guard SentrySDK.isEnabled else { return }
        let context = Self.latest?.context
        SentrySDK.configureScope { scope in
            guard let context else {
                scope.removeContext(key: Self.contextKey)
                scope.removeTag(key: Self.engineTag)
                scope.removeTag(key: Self.sourceTag)
                return
            }
            scope.setContext(value: context.dictionary, key: Self.contextKey)
            scope.setTag(value: context.engine.rawValue, key: Self.engineTag)
            scope.setTag(value: context.source.rawValue, key: Self.sourceTag)
        }
    }
}
