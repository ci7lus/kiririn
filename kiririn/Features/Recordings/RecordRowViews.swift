import SwiftUI

struct RecordRowView: View {
    static let thumbnailSize = CGSize(width: 100, height: 56)

    let record: Recorded
    let thumbnail: RecordThumbnailSource
    let playbackPosition: Float?
    let downloadProgress: Double?
    let onCancelDownload: (() -> Void)?
    let manager: ServerManager
    let onTap: () -> Void

    private var isLocalSaveInProgress: Bool {
        downloadProgress != nil
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                RecordThumbnailView(
                    source: thumbnail, hasThumbnail: record.hasThumbnail,
                    playbackPosition: playbackPosition)

                VStack(alignment: .leading, spacing: 4) {
                    BroadcastLabel(record.name, .subheadline, weight: .medium)
                        .foregroundStyle(.primary)

                    if let channelName = record.serviceName?.trimmingCharacters(
                        in: .whitespacesAndNewlines),
                        !channelName.isEmpty
                    {
                        BroadcastLabel(channelName, .caption)
                            .foregroundStyle(.secondary)
                    }

                    RecordTimeLabel(date: record.displayDate, duration: record.duration)

                    if record.isRecording {
                        HStack(spacing: 4) {
                            Circle().fill(.red).frame(width: 6, height: 6)
                            Text("録画中")
                                .font(.caption2)
                        }
                    }

                    if let progress = downloadProgress {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.down.circle.fill")
                                .foregroundStyle(.tint)
                            Text("ダウンロード中")
                            Text("(\(Int(progress * 100))%)")
                                .monospacedDigit()
                            if let onCancelDownload {
                                Button(role: .destructive, action: onCancelDownload) {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("ダウンロードをキャンセル")
                            }
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                }

                Spacer()
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if playbackPosition != nil, let playableID = record.playableID {
                ResetPlaybackPositionMenuItem(playableID: playableID)
            }
            if isLocalSaveInProgress, let onCancelDownload {
                Button(role: .destructive, action: onCancelDownload) {
                    Label("ダウンロードをキャンセル", systemImage: "xmark.circle")
                }
            } else {
                Button {
                    RecordDownloadManager.shared.downloadRecord(record, manager: manager)
                } label: {
                    Label("ダウンロード", systemImage: "arrow.down.circle")
                }
            }
        }
    }
}

enum RecordThumbnailSource {
    case server(RecordRowState)
    case local(Data?)

    var data: Data? {
        switch self {
        case .server(let state): state.thumbnailData
        case .local(let data): data
        }
    }

    var failed: Bool {
        if case .server(let state) = self { return state.isThumbnailFailed }
        return false
    }
}

private struct RecordThumbnailView: View {
    let source: RecordThumbnailSource
    let hasThumbnail: Bool
    let playbackPosition: Float?

    @State private var decodedThumbnail: Image?
    private let size = RecordRowView.thumbnailSize

    var body: some View {
        let thumbnailData = source.data
        ZStack(alignment: .bottomLeading) {
            if let decodedThumbnail {
                Color.kiririnSecondarySystemBackground
                    .overlay {
                        decodedThumbnail
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .allowsHitTesting(false)
                    }
            } else if hasThumbnail && !source.failed {
                Color.kiririnSecondarySystemBackground
                    #if os(iOS)
                        .overlay { ProgressView().controlSize(.small) }
                    #endif
            } else {
                Color.kiririnTertiarySystemFill
                    .overlay {
                        Image(systemName: "film")
                            .font(.title3)
                            .foregroundStyle(.tertiary)
                    }
            }
            if let position = playbackPosition, position > 0.02, position < 0.98 {
                Rectangle()
                    .fill(.tint.opacity(0.8))
                    .frame(width: size.width * CGFloat(position), height: 3)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(.rect(cornerRadius: 8))
        .task(id: thumbnailData) {
            guard let data = thumbnailData else {
                decodedThumbnail = nil
                return
            }
            let image = await RecordRowCache.shared.thumbnail(from: data)
            guard !Task.isCancelled else { return }
            decodedThumbnail = image.map { Image(decorative: $0, scale: 1) }
        }
    }
}

private struct RecordTimeLabel: View {
    let date: Date?
    let duration: TimeInterval?

    @State private var formattedDate: String?
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone

    private var dateFormatKey: RecordDateFormatKey {
        RecordDateFormatKey(
            date: date, locale: locale, calendar: calendar, timeZone: timeZone)
    }

    private var formattedDuration: String? {
        guard let duration, duration > 0 else { return nil }
        return "\(Int(duration / 60))分"
    }

    var body: some View {
        if date != nil || formattedDuration != nil {
            HStack(spacing: 4) {
                if let formattedDate { Text(formattedDate) }
                if let formattedDuration {
                    Text("·")
                    Text(formattedDuration)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .task(id: dateFormatKey) {
                let value = await RecordRowCache.shared.formattedDate(for: dateFormatKey)
                guard !Task.isCancelled else { return }
                formattedDate = value
            }
        }
    }
}

struct RecordDownloadRowView: View {
    let item: LocalRecordItem
    let record: Recorded
    let playbackPosition: Float?
    let downloadProgress: Double?
    let isDeleting: Bool
    let manager: ServerManager
    let onTap: () -> Void
    let onCancel: () -> Void
    let onDelete: () -> Void

    private var isActiveDownload: Bool { downloadProgress != nil }

    var body: some View {
        Group {
            if isActiveDownload {
                downloadingRow
                    .contextMenu {
                        Button(role: .destructive, action: onCancel) {
                            Label("キャンセル", systemImage: "xmark.circle")
                        }
                    }
            } else if item.downloadState == .downloaded {
                RecordRowView(
                    record: record,
                    thumbnail: .local(item.thumbnailData),
                    playbackPosition: playbackPosition,
                    downloadProgress: nil,
                    onCancelDownload: nil,
                    manager: manager,
                    onTap: onTap
                )
                .contextMenu { contextMenuItems }
            } else if item.downloadState == .failed || item.downloadState == .downloading {
                failedRow
                    .contextMenu { contextMenuItems }
            } else {
                RecordRowView(
                    record: record,
                    thumbnail: .local(item.thumbnailData),
                    playbackPosition: nil,
                    downloadProgress: nil,
                    onCancelDownload: nil,
                    manager: manager,
                    onTap: onTap
                )
                .contextMenu { contextMenuItems }
            }
        }
        .opacity(isDeleting ? 0.45 : 1)
        .allowsHitTesting(!isDeleting)
        .overlay(alignment: .trailing) {
            if isDeleting {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("削除中")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.thinMaterial, in: Capsule())
                .padding(.trailing, 8)
            }
        }
    }

    @ViewBuilder
    private var downloadingRow: some View {
        HStack(spacing: 12) {
            ZStack {
                Color.kiririnSecondarySystemBackground
                if let progress = downloadProgress {
                    VStack(spacing: 6) {
                        ProgressView(value: progress)
                            .progressViewStyle(.linear)
                            .frame(width: 72)
                        Text("\(Int(progress * 100))%")
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .frame(width: 100, height: 56)
            .clipShape(.rect(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 4) {
                BroadcastLabel(record.name, .subheadline, weight: .medium)
                    .foregroundStyle(.primary)

                if let channelName = record.serviceName?.trimmingCharacters(
                    in: .whitespacesAndNewlines),
                    !channelName.isEmpty
                {
                    BroadcastLabel(channelName, .caption)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 4) {
                    ProgressView().controlSize(.mini)
                    Text("ダウンロード中")
                    if let progress = downloadProgress {
                        Text("(\(Int(progress * 100))%)")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer()

            Button(action: onCancel) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .contentShape(.rect)
    }

    @ViewBuilder
    private var failedRow: some View {
        HStack(spacing: 12) {
            Color.kiririnTertiarySystemFill
                .frame(width: 100, height: 56)
                .overlay {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title3)
                        .foregroundStyle(.red.opacity(0.7))
                }
                .clipShape(.rect(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 4) {
                BroadcastLabel(record.name, .subheadline, weight: .medium)
                    .foregroundStyle(.primary)

                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                    Text(item.downloadState == .downloading ? "ダウンロード中断" : "ダウンロード失敗")
                }
                .font(.caption)

                if let msg = item.downloadErrorMessage {
                    Text(msg)
                        .font(.caption2)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer()
        }
        .contentShape(.rect)
    }

    @ViewBuilder
    private var contextMenuItems: some View {
        if playbackPosition != nil {
            ResetPlaybackPositionMenuItem(playableID: item.playableID)
        }

        localRecordRevealContextMenuItem(for: item)

        Button(role: .destructive, action: onDelete) {
            Label("削除", systemImage: "trash")
        }
    }
}

private struct ResetPlaybackPositionMenuItem: View {
    let playableID: String

    var body: some View {
        Button {
            let app = AppModel.shared
            guard let cacheStore = app.cacheStore else { return }
            for player in app.activePlayerStates {
                player.discardPendingPlaybackPosition(for: playableID)
            }
            cacheStore.setPlaybackPosition(nil, for: playableID)
        } label: {
            Label("視聴位置をリセットする", systemImage: "arrow.counterclockwise")
        }
    }
}
