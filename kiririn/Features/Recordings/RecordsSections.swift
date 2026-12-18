import SwiftUI

struct ServerRecordsView: View {
    let manager: ServerManager
    @State var playerState: PlayerState
    let serverId: String
    let refreshTrigger: Int
    @Binding var searchText: String
    let showsNavigationTitle: Bool
    let showsSearch: Bool

    let viewModel: RecordsViewModel
    @State private var searchDebounceTask: Task<Void, Never>?
    // サーバーを選び直すとモデルは再利用されるが、一覧は再取得する。
    @State private var hasRequestedFirstPage = false
    // 表示中のIDの変更で一覧全体が更新されないようにする。
    private final class VisibleRows {
        var ids = Set<String>()
    }
    @State private var visibleRows = VisibleRows()
    @Environment(\.isTabActive) private var isTabActive

    private var hasLoadedCurrentSearch: Bool {
        hasRequestedFirstPage && viewModel.hasLoadedRecords(for: searchText)
    }

    var body: some View {
        let visibleRecords = manager.isServerEnabled(serverId) ? viewModel.records : []
        VStack(spacing: 0) {
            Group {
                if visibleRecords.isEmpty && viewModel.isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if visibleRecords.isEmpty {
                    if let errorTitle = viewModel.errorTitle,
                        let errorMessage = viewModel.errorMessage
                    {
                        ContentUnavailableView {
                            Label(errorTitle, systemImage: "exclamationmark.triangle")
                        } description: {
                            Text(errorMessage)
                        } actions: {
                            Button("再接続", action: reloadRecords)
                        }
                    } else {
                        ContentUnavailableView {
                            Label("録画番組がありません", systemImage: "film.stack")
                        } description: {
                            Text("録画番組がある場合はここに表示されます")
                        } actions: {
                            Button("再読み込み", action: reloadRecords)
                        }
                    }
                } else {
                    ScrollViewReader { proxy in
                        List {
                            ForEach(visibleRecords) { record in
                                ServerRecordRow(
                                    record: record,
                                    state: viewModel.rowState(for: record),
                                    manager: manager,
                                    playerState: playerState
                                )
                                .equatable()
                                .task(id: isTabActive) {
                                    guard isTabActive else { return }
                                    await viewModel.loadThumbnailIfNeeded(
                                        for: record, manager: manager)
                                }
                                .task(id: isTabActive) {
                                    guard isTabActive,
                                        record.id == viewModel.records.last?.id,
                                        hasLoadedCurrentSearch
                                    else { return }
                                    await viewModel.loadRecords(
                                        manager: manager, serverId: serverId)
                                }
                                .onAppear {
                                    visibleRows.ids.insert(record.id)
                                    updateScrollPosition()
                                }
                                .onDisappear {
                                    visibleRows.ids.remove(record.id)
                                    updateScrollPosition()
                                }
                            }
                        }
                        #if os(macOS)
                            // サムネイルと上下4ptずつの余白を含めて、未表示の行の高さを見積もる。
                            .environment(
                                \.defaultMinListRowHeight, RecordRowView.thumbnailSize.height + 8)
                        #endif
                        .overlay(alignment: .bottom) {
                            RecordsPageProgress(viewModel: viewModel)
                                .allowsHitTesting(false)
                        }
                        .refreshable {
                            await refreshRecords()
                        }
                        .task {
                            guard !viewModel.hasRestoredScroll else { return }
                            if let id = viewModel.scrolledRecordId {
                                proxy.scrollTo(id, anchor: .top)
                            }
                            viewModel.hasRestoredScroll = true
                        }
                    }
                }
            }
        }
        #if os(macOS)
            .isolatedScrollContent()
        #endif
        .modifier(
            RecordsSearchableModifier(
                isEnabled: showsSearch,
                searchText: $searchText
            )
        )
        .onChange(of: searchText) { _, _ in
            guard isTabActive else { return }
            scheduleSearch()
        }
        .onChange(of: refreshTrigger) { _, _ in
            Task {
                await refreshRecords()
            }
        }
        .task(id: isTabActive) {
            guard isTabActive else {
                searchDebounceTask?.cancel()
                searchDebounceTask = nil
                viewModel.cancelPendingThumbnailLoads()
                return
            }
            guard !hasLoadedCurrentSearch else { return }
            await loadFirstPage()
        }
        .background {
            RecordsPositionSync(
                viewModel: viewModel,
                cacheStore: AppModel.shared.cacheStore,
                isActive: isTabActive
            )
        }
        .onDisappear {
            searchDebounceTask?.cancel()
            searchDebounceTask = nil
        }
    }

    private func reloadRecords() {
        Task {
            await refreshRecords()
        }
    }

    private func updateScrollPosition() {
        // タブが隠れたときのレイアウト変更で復帰位置を上書きしない。
        guard isTabActive else { return }
        viewModel.updateScrollPosition(visibleIDs: visibleRows.ids, serverId: serverId)
    }

    private func scheduleSearch() {
        searchDebounceTask?.cancel()
        searchDebounceTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                await loadFirstPage()
            } catch {}
        }
    }

    private func refreshRecords() async {
        searchDebounceTask?.cancel()
        searchDebounceTask = nil
        await loadFirstPage()
    }

    private func loadFirstPage() async {
        hasRequestedFirstPage = true
        viewModel.searchText = searchText
        await viewModel.loadRecords(
            manager: manager, serverId: serverId, reset: true, force: true)
    }
}

private struct RecordsPageProgress: View {
    let viewModel: RecordsViewModel
    @State private var isVisible = false

    var body: some View {
        ZStack {
            if isVisible {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("録画一覧を読み込み中")
                    .padding(10)
                    .background(.regularMaterial, in: Circle())
                    .padding(.bottom, 8)
            }
        }
        .task(id: viewModel.isLoadingNextPage) {
            isVisible = false
            guard viewModel.isLoadingNextPage else { return }
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, viewModel.isLoadingNextPage else { return }
            isVisible = true
        }
    }
}

private struct ServerRecordRow: View, Equatable {
    let record: Recorded
    let state: RecordRowState
    let manager: ServerManager
    let playerState: PlayerState
    private let recordDownloadManager = RecordDownloadManager.shared
    #if os(macOS)
        @Environment(\.openWindow) private var openWindow
    #endif

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.state === rhs.state && lhs.manager === rhs.manager
            && lhs.playerState === rhs.playerState && lhs.record == rhs.record
    }

    var body: some View {
        let downloadID = RecordDownloadManager.localRecordID(
            serverId: record.serverId, recordID: record.id)
        RecordRowView(
            record: record,
            thumbnail: .server(state),
            playbackPosition: state.playbackPosition,
            downloadProgress: recordDownloadManager.downloadProgressByItemId[downloadID],
            onCancelDownload: { recordDownloadManager.cancelDownload(id: downloadID) },
            manager: manager,
            onTap: playRecord
        )
    }

    private func playRecord() {
        guard let variant = record.variants.first,
            let provider = manager.recordingProvider(for: record.serverId)
        else { return }
        guard let playable = try? provider.buildRecordedPlayable(record: record, variant: variant)
        else {
            return
        }
        startPlayback(playable)
    }

    private func startPlayback(_ playable: Playable) {
        #if os(macOS)
            openWindow(id: AppWindowID.player.rawValue, value: playable)
        #else
            playerState.play(playable: playable)
        #endif
    }
}

private struct RecordsPositionSync: View {
    let viewModel: RecordsViewModel
    let cacheStore: CacheStore?
    let isActive: Bool

    private struct Query: Equatable {
        let cacheStoreID: ObjectIdentifier
        let saveToken: Int
        let recordsRevision: Int
    }

    private var query: Query? {
        guard isActive, let cacheStore else { return nil }
        return Query(
            cacheStoreID: ObjectIdentifier(cacheStore),
            saveToken: cacheStore.playbackPositionSaveToken,
            recordsRevision: viewModel.recordsRevision
        )
    }

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .task(id: query) {
                guard isActive, let cacheStore else { return }
                await viewModel.loadPlaybackPositionsIfNeeded(cacheStore: cacheStore)
            }
    }
}

private struct RecordsSearchableModifier: ViewModifier {
    let isEnabled: Bool
    @Binding var searchText: String
    @Environment(\.showsTabNavigation) private var showsTabNavigation

    func body(content: Content) -> some View {
        ZStack {
            if isEnabled && showsTabNavigation {
                Color.clear
                    .allowsHitTesting(false)
                    .searchable(text: $searchText, prompt: "検索")
            }
            content
        }
    }
}

struct RecordDownloadView: View {
    let manager: ServerManager
    @State var playerState: PlayerState
    let refreshTrigger: Int
    @Binding var searchText: String
    let showsNavigationTitle: Bool
    let showsSearch: Bool

    private let recordDownloadManager = RecordDownloadManager.shared
    @State private var playbackPositionById: [String: Float] = [:]
    @State private var positionLoadToken: Int?
    @State private var deletingRecordIDs: Set<String> = []
    #if os(macOS)
        @Environment(\.openWindow) private var openWindow
        @Environment(\.isTabActive) private var isTabActive
        @State private var positionCacheID: ObjectIdentifier?

        private struct PositionQuery: Equatable {
            let cacheID: ObjectIdentifier
            let saveToken: Int
        }

        private var positionQuery: PositionQuery? {
            guard isTabActive, let cache = AppModel.shared.cacheStore else { return nil }
            return PositionQuery(
                cacheID: ObjectIdentifier(cache), saveToken: cache.playbackPositionSaveToken)
        }
    #else
        private var positionQuery: Int? { AppModel.shared.cacheStore?.playbackPositionSaveToken }
    #endif

    var visibleRecords: [LocalRecordItem] {
        if searchText.isEmpty {
            return recordDownloadManager.localRecords
        }
        return recordDownloadManager.localRecords.filter {
            $0.name.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if recordDownloadManager.isLoadingLocalRecords
                    && recordDownloadManager.localRecords.isEmpty
                {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if visibleRecords.isEmpty {
                    ContentUnavailableView(
                        "録画番組がありません",
                        systemImage: "folder",
                        description: Text("録画番組をダウンロードすると、ここに表示されます")
                    )
                } else {
                    List {
                        ForEach(visibleRecords) { item in
                            if let record = item.recorded {
                                RecordDownloadRowView(
                                    item: item,
                                    record: record,
                                    playbackPosition: playbackPositionById[item.id],
                                    downloadProgress:
                                        recordDownloadManager.downloadProgressByItemId[
                                            item.id],
                                    isDeleting: deletingRecordIDs.contains(item.id),
                                    manager: manager,
                                    onTap: { playDownloadRecord(item) },
                                    onCancel: { recordDownloadManager.cancelDownload(id: item.id) },
                                    onDelete: { deleteDownloadRecord(item) }
                                )
                            }
                        }
                    }
                    .refreshable {
                        await recordDownloadManager.reloadLocalRecords()
                        await loadPlaybackPositions()
                    }
                }
            }
        }
        #if os(macOS)
            .isolatedScrollContent()
        #endif
        .modifier(
            RecordsSearchableModifier(
                isEnabled: showsSearch,
                searchText: $searchText
            )
        )
        .onChange(of: refreshTrigger) { _, _ in
            Task {
                await recordDownloadManager.reloadLocalRecords()
                await loadPlaybackPositions()
            }
        }
        .task(id: positionQuery) {
            #if os(macOS)
                guard let positionQuery else { return }
                if positionCacheID != positionQuery.cacheID {
                    positionLoadToken = nil
                    positionCacheID = positionQuery.cacheID
                } else if positionLoadToken == positionQuery.saveToken {
                    return
                }
            #endif
            if recordDownloadManager.localRecords.isEmpty {
                await recordDownloadManager.reloadLocalRecords()
            }
            if let cache = AppModel.shared.cacheStore, let positionLoadToken,
                positionLoadToken &+ 1 == cache.playbackPositionSaveToken,
                let entry = cache.lastSavedPlaybackPosition
            {
                for item in recordDownloadManager.localRecords
                where item.playableID == entry.playableID {
                    playbackPositionById[item.id] = entry.position
                }
                self.positionLoadToken = cache.playbackPositionSaveToken
                return
            }
            await loadPlaybackPositions()
        }
    }

    private func playDownloadRecord(_ item: LocalRecordItem) {
        guard let url = RecordDownloadManager.shared.localVideoURL(for: item) else { return }
        let recorded = item.recorded
        var playable = Playable(
            streamURL: url,
            source: .fileURL(url, bookmarkData: nil),
            program: recorded?.toProgram(),
            service: recorded?.synthesizedService()
        )
        playable.normalizeIdentity()
        #if os(macOS)
            openWindow(id: AppWindowID.player.rawValue, value: playable)
        #else
            playerState.play(playable: playable)
        #endif
    }

    private func deleteDownloadRecord(_ item: LocalRecordItem) {
        guard !deletingRecordIDs.contains(item.id) else { return }
        deletingRecordIDs.insert(item.id)
        Task { @MainActor in
            defer { deletingRecordIDs.remove(item.id) }
            await recordDownloadManager.deleteLocalRecord(item)
        }
    }

    private func loadPlaybackPositions() async {
        guard !Task.isCancelled, let cacheStore = AppModel.shared.cacheStore else { return }
        let token = cacheStore.playbackPositionSaveToken
        positionLoadToken = nil
        let downloadedItems = recordDownloadManager.localRecords.filter {
            $0.downloadState == .downloaded
        }
        await withTaskGroup(of: (String, Float?).self) { group in
            for item in downloadedItems {
                let playableId = item.playableID
                let itemId = item.id
                group.addTask {
                    let position = await cacheStore.loadPlaybackPosition(playableID: playableId)
                    return (itemId, position)
                }
            }
            for await (itemId, position) in group {
                guard !Task.isCancelled, cacheStore.playbackPositionSaveToken == token else {
                    group.cancelAll()
                    return
                }
                playbackPositionById[itemId] = position
            }
            positionLoadToken = token
        }
    }
}
