import Foundation
import KirinoPlayer
import SwiftUI

struct MediaInfoView: View {
    static let title = "メディア情報"
    static let icon = "info.circle"

    let playerState: PlayerState?

    var body: some View {
        if let playerState, let engine = playerState.kirinoEngine {
            MediaInfoPlaybackView(playerState: playerState, engine: engine)
                .id(ObjectIdentifier(engine))
        } else {
            ContentUnavailableView("メディア情報なし", systemImage: Self.icon)
        }
    }
}

#if os(iOS)
    struct MediaInfoSheet: View {
        let playerState: PlayerState
        @Environment(\.dismiss) private var dismiss

        var body: some View {
            NavigationStack {
                MediaInfoView(playerState: playerState)
                    .navigationTitle(MediaInfoView.title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            if #available(iOS 26, *) {
                                Button(role: .close) { dismiss() }
                            } else {
                                Button("閉じる") { dismiss() }
                            }
                        }
                    }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            .presentationContentInteraction(.scrolls)
        }
    }
#endif

extension Color {
    /// 小さい文字が並ぶため、`.secondary`より濃くして読みやすくする。
    fileprivate static let mediaInfoLabel = Color.primary.opacity(0.72)
}

private struct MediaInfoPlaybackView: View {
    private struct Request: Equatable {
        let scope: InformationScope
        let information: TrackInformationValue

        func matches(_ statistics: PlaybackStatistics) -> Bool {
            scope.sourceID == statistics.sourceID
                && scope.generation == statistics.generation
                && scope.epoch == statistics.epoch
        }
    }

    private struct RefreshTrigger: Equatable {
        let request: Request?
        let isInBackground: Bool
    }

    private struct FrameCounts: Equatable {
        let delivered: Int
        let dropped: Int
    }

    private struct Reading: Equatable {
        let request: Request
        let statistics: PlaybackStatistics
        let frames: FrameCounts?
        let transport: MediaInfoTransport?
    }

    let playerState: PlayerState
    let engine: PlaybackSession
    #if os(iOS)
        @Environment(\.scenePhase) private var scenePhase
    #endif
    @State private var reading: Reading?

    /// 音声のバックグラウンド再生中は、画面が見えていなくてもタスクが動き続ける。
    private var isInBackground: Bool {
        #if os(iOS)
            scenePhase == .background
        #else
            false
        #endif
    }

    private var request: Request? {
        guard let scope = playerState.kirinoInformationScope,
            scope.sourceID != nil,
            let information = playerState.kirinoTrackInformation
        else { return nil }
        return Request(scope: scope, information: information)
    }

    var body: some View {
        let request = request
        let isInBackground = isInBackground
        Group {
            if let request, !request.information.tracks.isEmpty {
                content(request)
            } else {
                ContentUnavailableView(
                    request == nil || request?.information.state == .unobserved
                        ? "トラック情報を取得中" : "トラック情報なし",
                    systemImage: MediaInfoView.icon)
            }
        }
        .task(id: RefreshTrigger(request: request, isInBackground: isInBackground)) {
            guard !Task.isCancelled, !isInBackground else { return }
            if reading?.request != request { reading = nil }
            guard let request, !request.information.tracks.isEmpty else { return }
            await refreshStatistics(for: request)
        }
    }

    private func content(_ request: Request) -> some View {
        let reading = reading?.request == request ? reading : nil
        let information = request.information
        let statistics = reading?.statistics
        let video = statistics?.decodedVideo
        let audio = statistics?.decodedAudio
        let kinds: [PlaybackTrack.Kind] = [.video, .audio, .caption, .unknown]

        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let inputFormat {
                    summaryRow("入力形式", inputFormat)
                }

                if let transport = reading?.transport {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("PSI/SI")
                            .font(.headline)
                        ForEach(transport.tables) { table in
                            summaryRow(table.id.rawValue, table.detail)
                        }
                    }
                }

                ForEach(kinds.indices, id: \.self) { kindIndex in
                    let tracks = information.tracks.filter { $0.kind == kinds[kindIndex] }
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                        let usage = trackUsage(track, transport: reading?.transport)
                        Divider()
                        MediaInfoTrackView(
                            title: trackTitle(
                                track, usage: usage, index: index, total: tracks.count),
                            track: track,
                            usage: usage,
                            selectionLabel: selectionLabel(for: track, in: information),
                            video: video?.trackID == track.id ? video : nil,
                            videoProcessing: video?.trackID == track.id
                                ? statistics?.videoProcessing : nil,
                            audio: audio?.trackID == track.id ? audio : nil,
                            bitrate: statistics?.trackBitrates.first { $0.trackID == track.id })
                    }
                }

                if let frames = reading?.frames,
                    information.tracks.contains(where: { $0.kind == .video })
                {
                    Divider()
                    summaryRow(
                        "映像フレーム",
                        "投入\(frames.delivered.formatted())／破棄\(frames.dropped.formatted())")
                }
            }
            .font(.callout)
            .padding(12)
            .textSelection(.enabled)
        }
    }

    private func summaryRow(_ label: String, _ value: String) -> some View {
        LabeledContent {
            Text(value)
                .monospacedDigit()
                .foregroundStyle(Color.primary)
        } label: {
            Text(label)
                .foregroundStyle(Color.mediaInfoLabel)
        }
    }

    private var inputFormat: String? {
        guard let format = playerState.kirinoInputFormat else { return nil }
        switch format.outer {
        case .ts188: return "MPEG-TS（188バイト）"
        case .ts192: return "MPEG-TS（192バイト）"
        case .ts204: return "MPEG-TS（204バイト）"
        case .tlv: return format.inner == .mmt ? "TLV/MMT" : "TLV"
        case .unknown: return nil
        }
    }

    private func trackUsage(_ track: TrackContent, transport: MediaInfoTransport?)
        -> MediaInfoTrackUsage?
    {
        guard track.kind == .unknown, let ts = track.transport.tsInformation else { return nil }
        return MediaInfoTrackUsage(
            streamType: ts.streamType,
            hasCarouselInfo: transport?.carouselPIDs.contains(ts.pid) == true)
    }

    private func trackTitle(
        _ track: TrackContent, usage: MediaInfoTrackUsage?, index: Int, total: Int
    ) -> String {
        let kind =
            switch track.kind {
            case .video: "映像"
            case .audio: "音声"
            case .caption: track.captionPlane == .superimpose ? "文字スーパー" : "字幕"
            case .unknown: usage?.rawValue ?? "トラック"
            }
        return total > 1 ? "\(kind)\(index + 1)" : kind
    }

    private func selectionLabel(
        for track: TrackContent, in information: TrackInformationValue
    ) -> String? {
        let selection =
            track.kind == .audio ? information.audioSelection : information.videoSelection
        guard selection.availability == .available, selection.appliedTrack == track.id else {
            return nil
        }
        if track.audio?.layout == .dualMono || track.audio?.declaredLayout == .dualMono {
            switch selection.dualMono {
            case .main: return "主音声"
            case .sub: return "副音声"
            default: break
            }
        }
        return "選択中"
    }

    private func refreshStatistics(for request: Request) async {
        while !Task.isCancelled {
            let transport = await readTransport(for: request)
            let observation = await engine.observation()
            let statistics = await engine.playbackStatistics()
            guard !Task.isCancelled, playerState.kirinoEngine === engine,
                self.request == request
            else { return }

            if request.matches(statistics) {
                let frames =
                    observation.generation == statistics.generation
                        && observation.epoch == statistics.epoch
                        && observation.nativeEpoch == statistics.nativeEpoch
                    ? FrameCounts(
                        delivered: observation.videoFrames,
                        dropped: observation.droppedVideoFrames)
                    : nil
                let next = Reading(
                    request: request, statistics: statistics, frames: frames,
                    transport: transport)
                if reading != next { reading = next }
            } else {
                reading = nil
            }

            do {
                try await Task.sleep(for: .seconds(1))
            } catch {
                return
            }
        }
    }

    private func readTransport(for request: Request) async -> MediaInfoTransport? {
        guard
            let service = request.information.tracks.compactMap(\.transport.tsInformation).first
        else {
            return nil
        }
        let services = await engine.serviceInformation()
        let broadcast = try? await engine.broadcastSnapshot()
        return MediaInfoTransport(
            service: service, scope: request.scope, services: services, broadcast: broadcast)
    }
}

private struct MediaInfoTrackView: View {
    let title: String
    let track: TrackContent
    let usage: MediaInfoTrackUsage?
    let selectionLabel: String?
    let video: DecodedVideoStatistics?
    let videoProcessing: VideoProcessing?
    let audio: DecodedAudioStatistics?
    let bitrate: TrackBitrate?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.headline)
                if let selectionLabel {
                    Label(selectionLabel, systemImage: "checkmark")
                        .foregroundStyle(Color.mediaInfoLabel)
                }
            }

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                if usage == nil {
                    row("コーデック", codecDescription)
                }
                if track.kind == .video {
                    videoRows
                }
                if track.kind == .audio {
                    row("チャンネル", channelLayout)
                    row("サンプルレート", track.audio?.sampleRate.map { "\($0.formatted())Hz" })
                }
                row("言語", track.languages.compactMap(\.code).joined(separator: "・"))
                if track.kind == .video || track.kind == .audio {
                    row("圧縮ビットレート", bitrateText ?? "—")
                }
                switch track.transport {
                case .ts(let information):
                    row("PID", String(format: "0x%04X", information.pid))
                    if track.kind == .unknown {
                        row("stream_type", String(format: "0x%02X", information.streamType))
                        row(
                            "data_component_id",
                            track.dataComponentID.map { String(format: "0x%04X", $0) })
                    }
                case .mmt(let information):
                    row("パケットID", String(format: "0x%04X", information.packetID))
                case .unknown:
                    EmptyView()
                }
                row("コンポーネントタグ", track.componentTag.map { String(format: "0x%02X", $0) })
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var videoRows: some View {
        if let width = track.video?.width, let height = track.video?.height {
            row("解像度", "\(width)×\(height)")
        }
        if let numerator = track.video?.sarNumerator,
            let denominator = track.video?.sarDenominator
        {
            row("SAR", "\(numerator):\(denominator)")
        }
        if let rate = video?.nominalFrameRate ?? track.video?.nominalFrameRate {
            row(
                "公称FPS",
                rate.framesPerSecond.formatted(.number.precision(.fractionLength(0...3))))
        }
        row("色特性", colorDescription)
        row("ビット深度", video?.bitDepth.map { "\($0)bit" })
        switch video?.fieldOrder {
        case .progressive: row("走査方式", "プログレッシブ")
        case .topFieldFirst: row("走査方式", "インターレース（TFF）")
        case .bottomFieldFirst: row("走査方式", "インターレース（BFF）")
        default: EmptyView()
        }
        row("デインタレース", videoProcessing?.label)
        switch video?.decodeMode {
        case .hardware: row("デコード方式", "ハードウェア")
        case .software: row("デコード方式", "ソフトウェア")
        default: EmptyView()
        }
    }

    @ViewBuilder
    private func row(_ label: LocalizedStringKey, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            GridRow(alignment: .firstTextBaseline) {
                Text(label)
                    .foregroundStyle(Color.mediaInfoLabel)
                    .fixedSize()
                    .frame(minWidth: 112, alignment: .leading)
                Text(value)
                    .monospacedDigit()
            }
        }
    }

    private var codecDescription: String {
        let decodedCodec = video?.codec ?? audio?.codec
        let codec = decodedCodec.flatMap { $0 == .unknown ? nil : $0 } ?? track.codec
        let name: String
        switch codec {
        case .mpeg2: name = "MPEG-2 Video"
        case .h264: name = "H.264"
        case .hevc: name = "HEVC"
        case .aac: name = "AAC"
        case .aacLatm: name = "AAC LATM"
        case .b24: name = "ARIB STD-B24"
        case .b62: name = "ARIB STD-B62"
        case .unknown:
            switch track.captionFormat {
            case .b24: name = "ARIB STD-B24"
            case .b62: name = "ARIB STD-B62"
            case .unknown: name = "不明"
            }
        }

        let decoded =
            decodedCodec == codec ? (video?.codecMetadata ?? audio?.codecMetadata) : nil
        let catalog = track.codec == codec ? track.codecMetadata : nil
        let profile = decoded?.profileName ?? catalog?.profileName
        let level = decoded?.levelName ?? catalog?.levelName
        let captionProfile: String? =
            switch track.captionProfile {
            case .profileA: "プロファイルA"
            case .profileC: "プロファイルC"
            case .unknown: nil
            }
        return [name, profile ?? captionProfile, level.map { "Level \($0)" }]
            .compactMap { $0 }
            .joined(separator: "・")
    }

    private var colorDescription: String? {
        guard let format = track.video else { return nil }
        let primaries = format.colorPrimaries.map {
            "原色" + ([1: "BT.709", 9: "BT.2020"][$0] ?? String($0))
        }
        let transfer = format.transferCharacteristics.map {
            "伝達" + ([1: "BT.709", 13: "sRGB", 16: "PQ", 18: "HLG"][$0] ?? String($0))
        }
        let matrix = format.matrixCoefficients.map {
            "行列"
                + ([1: "BT.709", 5: "BT.601", 6: "BT.601", 9: "BT.2020 NCL", 10: "BT.2020 CL"][
                    $0]
                    ?? String($0))
        }
        let range = format.colorRange.flatMap { [1: "リミテッド", 2: "フル"][$0] }
        return [primaries, transfer, matrix, range].compactMap { $0 }.joined(separator: "／")
    }

    private var channelLayout: String? {
        guard let format = track.audio else { return nil }
        let layout = format.layout == .unknown ? format.declaredLayout : format.layout
        return switch layout {
        case .mono: "モノラル"
        case .stereo: "ステレオ"
        case .dualMono: "二重音声"
        case .surround51: "5.1ch"
        case .unknown, .other: format.channels.map { "\($0)ch" }
        }
    }

    private var bitrateText: String? {
        guard let rate = bitrate?.bitsPerSecond, rate.isFinite, rate > 0 else { return nil }
        let precision = FloatingPointFormatStyle<Double>.number.precision(
            .fractionLength(0...2))
        if rate >= 1_000_000 {
            return "\((rate / 1_000_000).formatted(precision))Mbps"
        }
        return "\((rate / 1_000).formatted(precision))kbps"
    }
}
