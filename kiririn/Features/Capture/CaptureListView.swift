import QuickLook
import SwiftUI

struct CaptureListView: View {
    let showsNavigationTitle: Bool
    let showsSearch: Bool
    let playerState: PlayerState
    @StateObject private var service = CaptureService.shared
    @State private var items: [CaptureHistoryItem] = []
    @State private var searchText = ""
    @State private var isLoading = false
    @State private var hasMore = true
    @State private var offset = 0
    @State private var loadedSearchText: String?
    @State private var loadRequestID: UUID?
    @State private var historyRevision = 0
    @State private var needsHistoryRefresh = false
    @State private var pendingCaptureCount = 0
    @State private var searchDebounceTask: Task<Void, Never>?
    @State private var previewURL: URL?
    @State private var isSelectionMode = false
    @State private var selectedIDs: Set<String> = []
    @State private var showDeleteConfirmation = false
    @State private var captureScrollProxy: ScrollViewProxy?
    @State private var isAtScrollTop = true
    #if os(macOS)
        @Environment(\.openWindow) private var openWindow
    #endif
    @Environment(\.isTabActive) private var isTabActive
    @Environment(\.showsTabNavigation) private var showsTabNavigation

    private let limit = 20

    #if os(macOS)
        private let gridMinimumWidth: CGFloat = 280
    #else
        @ScaledMetric(relativeTo: .caption) private var scaledGridWidth: CGFloat = 160
        private var gridMinimumWidth: CGFloat { min(320, max(160, scaledGridWidth)) }
    #endif
    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: gridMinimumWidth, maximum: 320), spacing: 12, alignment: .top)]
    }

    private var emptyStateView: some View {
        ContentUnavailableView(
            searchText.isEmpty ? "キャプチャ履歴がありません" : "検索結果なし",
            systemImage: "photo.on.rectangle.angled",
            description: Text(
                searchText.isEmpty ? "キャプチャを撮影すると、ここに表示されます" : "キーワードに一致する項目が見つかりませんでした")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    var body: some View {
        Group {
            if items.isEmpty {
                if isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    emptyStateView
                }
            } else {
                GeometryReader { geometry in
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVGrid(columns: columns, spacing: 16) {
                                ForEach(items) { item in
                                    CaptureHistoryItemView(
                                        item: item,
                                        fileURLs: item.allFileURLs,
                                        previewURL: $previewURL,
                                        isSelectionMode: isSelectionMode,
                                        isSelected: selectedIDs.contains(item.id),
                                        onSelectionToggle: { toggleSelection(for: item.id) },
                                        onPlay: { playItem(item) },
                                        onDelete: {
                                            await service.deleteHistoryItem(item)
                                            historyRevision &+= 1
                                            if let index = items.firstIndex(where: {
                                                $0.id == item.id
                                            }) {
                                                items.remove(at: index)
                                                offset = max(0, offset - 1)
                                            }
                                        }
                                    )
                                    .id(item.id)
                                    .onAppear {
                                        if item.id == items.first?.id {
                                            isAtScrollTop = true
                                        }
                                        if item == items.last && hasMore && !isLoading {
                                            Task { await loadMore() }
                                        }
                                    }
                                    .onDisappear {
                                        if item.id == items.first?.id {
                                            isAtScrollTop = false
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal)
                            .padding(.top, 16)
                            if isLoading {
                                ProgressView()
                                    .padding()
                            }
                            Color.clear
                                .frame(height: geometry.safeAreaInsets.bottom + 16)
                        }
                        .ignoresSafeArea(.container, edges: .bottom)
                        #if os(macOS)
                            .onAppear { captureScrollProxy = proxy }
                        #endif
                    }
                }
                #if os(macOS)
                    .overlay(alignment: .bottomTrailing) {
                        if !items.isEmpty && !isAtScrollTop {
                            Button {
                                withAnimation {
                                    captureScrollProxy?.scrollTo(items.first?.id, anchor: .top)
                                }
                            } label: {
                                Image(systemName: "arrow.up")
                                .font(.title3.weight(.semibold))
                                .frame(width: 52, height: 52)
                                .background(.ultraThinMaterial, in: Circle())
                            }
                            .buttonStyle(.plain)
                            .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
                            .padding(.trailing, 20)
                            .padding(.bottom, 24)
                            .help("先頭に戻る")
                        }
                    }
                #endif
            }
        }
        .navigationTitle(showsNavigationTitle && showsTabNavigation ? "キャプチャ履歴" : "")
        .toolbar {
            if showsTabNavigation {
                if !items.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        if #available(iOS 26, macOS 26, *) {
                            if isSelectionMode {
                                Button(role: .cancel) {
                                    withAnimation {
                                        isSelectionMode = false
                                        selectedIDs.removeAll()
                                    }
                                }
                            } else {
                                Button("選択") {
                                    withAnimation {
                                        isSelectionMode = true
                                    }
                                }
                            }
                        } else {
                            Button(isSelectionMode ? "完了" : "選択") {
                                withAnimation {
                                    if isSelectionMode {
                                        isSelectionMode = false
                                        selectedIDs.removeAll()
                                    } else {
                                        isSelectionMode = true
                                    }
                                }
                            }
                        }
                    }
                }
                if isSelectionMode, !selectedIDs.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button(role: .destructive) {
                            showDeleteConfirmation = true
                        } label: {
                            Label("削除", systemImage: "trash")
                        }
                        .confirmationDialog(
                            "選択した項目を削除しますか？",
                            isPresented: $showDeleteConfirmation,
                            titleVisibility: .visible
                        ) {
                            Button("削除", role: .destructive) {
                                Task { await deleteSelectedItems() }
                            }
                            Button("キャンセル", role: .cancel) {}
                        } message: {
                            Text("\(selectedIDs.count)件の項目を削除します")
                        }
                    }
                }
            }
        }
        .modifier(CaptureSearchableModifier(isEnabled: showsSearch, searchText: $searchText))
        .onChange(of: searchText) {
            searchDebounceTask?.cancel()
            guard isTabActive else {
                searchDebounceTask = nil
                return
            }
            searchDebounceTask = Task {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                await loadInitial()
            }
        }
        .onReceive(service.didAddCapture) { (_, newItem) in
            historyRevision &+= 1
            guard let loadedSearchText else { return }
            if loadedSearchText == searchText, loadedSearchText.isEmpty {
                withAnimation {
                    items.insert(newItem, at: 0)
                    offset += 1
                }
            } else {
                pendingCaptureCount += 1
                needsHistoryRefresh = true
                guard isTabActive, loadedSearchText == searchText else { return }
                Task {
                    await loadHistory(reset: false)
                }
            }
        }
        .onReceive(service.didFinishClearingHistory) { result in
            historyRevision &+= 1
            switch result {
            case .cleared:
                withAnimation {
                    items.removeAll()
                    offset = 0
                    hasMore = false
                    selectedIDs.removeAll()
                    isSelectionMode = false
                    loadedSearchText = searchText
                    needsHistoryRefresh = false
                    pendingCaptureCount = 0
                }
            case .failed, .cancelled:
                needsHistoryRefresh = true
                guard isTabActive else { return }
                Task {
                    await loadHistory(reset: false)
                }
            }
        }
        .onReceive(service.didUpdateCapture) { updatedItem in
            historyRevision &+= 1
            let index = items.firstIndex(where: { $0.id == updatedItem.id })
            if let index {
                items[index] = updatedItem
            }
            guard let loadedSearchText, !loadedSearchText.isEmpty else { return }
            if index == nil { pendingCaptureCount += 1 }
            needsHistoryRefresh = true
            guard isTabActive, loadedSearchText == searchText else { return }
            Task {
                await loadHistory(reset: false)
            }
        }
        .onChange(of: items) {
            let ids = Set(items.map(\.id))
            selectedIDs = selectedIDs.intersection(ids)
        }
        .quickLookPreview($previewURL)
        .task(id: isTabActive) {
            guard isTabActive else {
                searchDebounceTask?.cancel()
                searchDebounceTask = nil
                return
            }
            if loadedSearchText != searchText {
                await loadInitial()
            } else if needsHistoryRefresh {
                await loadHistory(reset: false)
            }
        }
        .onDisappear {
            searchDebounceTask?.cancel()
            searchDebounceTask = nil
        }
    }

    private func playItem(_ item: CaptureHistoryItem) {
        let playable = Playable(
            streamURL: item.fileURL,
            source: .fileURL(item.fileURL, bookmarkData: nil),
            program: nil,
            service: nil
        )
        var updatedPlayable = playable
        if let programName = item.programName {
            updatedPlayable.overriddenProgram = PlayableProgramOverride(name: programName)
        }
        if let serviceName = item.serviceName {
            updatedPlayable.overriddenService = PlayableServiceOverride(name: serviceName)
        }
        startPlayback(updatedPlayable)
    }

    private func startPlayback(_ playable: Playable) {
        #if os(macOS)
            openWindow(id: AppWindowID.player.rawValue, value: playable)
        #else
            playerState.play(playable: playable)
        #endif
    }

    private func toggleSelection(for id: String) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }

    private func deleteSelectedItems() async {
        let targetIDs = selectedIDs
        guard !targetIDs.isEmpty else { return }

        let targets = items.filter { targetIDs.contains($0.id) }
        for item in targets {
            await service.deleteHistoryItem(item)
        }

        historyRevision &+= 1
        withAnimation {
            items.removeAll { targetIDs.contains($0.id) }
            selectedIDs.removeAll()
            isSelectionMode = false
            offset = max(0, offset - targets.count)
        }
    }

    private func loadInitial() async {
        await loadHistory(reset: true)
    }

    private func loadHistory(reset: Bool) async {
        guard isTabActive, !Task.isCancelled else { return }
        if !reset, loadedSearchText != searchText { return }
        let requestID = UUID()
        let query = searchText
        loadRequestID = requestID
        isLoading = true
        defer {
            if loadRequestID == requestID {
                isLoading = false
                loadRequestID = nil
            }
        }

        while !Task.isCancelled {
            let revision = historyRevision
            let fetchLimit = reset ? limit : max(offset + pendingCaptureCount, limit)
            let results = await service.loadHistory(searchText: query, limit: fetchLimit, offset: 0)
            guard !Task.isCancelled, isTabActive, loadRequestID == requestID,
                query == searchText
            else { return }
            guard revision == historyRevision else { continue }
            items = results
            hasMore = results.count == fetchLimit
            offset = results.count
            loadedSearchText = query
            needsHistoryRefresh = false
            pendingCaptureCount = 0
            if reset { isAtScrollTop = true }
            return
        }
    }

    private func loadMore() async {
        guard isTabActive, !Task.isCancelled, !isLoading, hasMore,
            loadedSearchText == searchText, !needsHistoryRefresh
        else { return }
        let requestID = UUID()
        let query = searchText
        loadRequestID = requestID
        isLoading = true
        defer {
            if loadRequestID == requestID {
                isLoading = false
                loadRequestID = nil
            }
        }

        while !Task.isCancelled && hasMore {
            let revision = historyRevision
            let results = await service.loadHistory(
                searchText: query, limit: limit, offset: offset)
            guard !Task.isCancelled, isTabActive, loadRequestID == requestID,
                loadedSearchText == query, query == searchText
            else { return }
            guard revision == historyRevision else { continue }
            items.append(contentsOf: results)
            hasMore = results.count == limit
            offset += results.count
            return
        }
    }
}

private struct CaptureHistoryItemView: View {
    let item: CaptureHistoryItem
    let fileURLs: [URL]
    @Binding var previewURL: URL?
    let isSelectionMode: Bool
    let isSelected: Bool
    let onSelectionToggle: () -> Void
    let onPlay: () -> Void
    let onDelete: () async -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var selectedVariantIndex = 0

    private var selectedURL: URL {
        fileURLs[fileURLs.indices.contains(selectedVariantIndex) ? selectedVariantIndex : 0]
    }

    private var variantCount: Int {
        fileURLs.count
    }

    private var thumbnailLabel: String {
        let type = item.type == .video ? "動画" : "画像"
        return [type, item.programName ?? "名称未設定", item.serviceName, item.displayDate]
            .compactMap { $0 }.joined(separator: "、")
    }

    private var thumbnailHint: String {
        if isSelectionMode { return isSelected ? "選択を解除します" : "選択します" }
        return item.type == .video ? "再生します" : "プレビューを開きます"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                if isSelectionMode {
                    onSelectionToggle()
                } else if item.type == .video {
                    onPlay()
                } else {
                    previewURL = selectedURL
                }
            } label: {
                thumbnailArea
                    .frame(minHeight: 100, maxHeight: 150)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(thumbnailLabel)
            .accessibilityHint(thumbnailHint)
            .accessibilityValue(
                variantCount > 1 ? "\(variantCount)枚中\(selectedVariantIndex + 1)枚目" : ""
            )
            .accessibilityAddTraits(isSelectionMode && isSelected ? .isSelected : [])
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay { overlayArea }
            .overlay(alignment: .bottomLeading) {
                if isSelectionMode {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                        .background(MediaControlBackground(), in: Circle())
                        .padding(6)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .highPriorityGesture(
                variantCount > 1
                    ? DragGesture(minimumDistance: 30)
                        .onEnded { value in
                            let delta = value.translation
                            guard abs(delta.width) > abs(delta.height) else { return }
                            let next = selectedVariantIndex + (delta.width < 0 ? 1 : -1)
                            if fileURLs.indices.contains(next) { selectedVariantIndex = next }
                        }
                    : nil
            )
            .frame(maxWidth: .infinity)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.programName ?? "名称未設定")
                    .broadcastFont(.caption, weight: .semibold)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .multilineTextAlignment(.leading)

                Text(item.displayDate)
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                if let serviceName = item.serviceName {
                    Text(serviceName)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                }
            }
            .padding(.horizontal, 2)
            .accessibilityHidden(true)
        }
        .contextMenu {
            Button {
                copyCurrentVariantToClipboard()
            } label: {
                Label("コピー", systemImage: "doc.on.doc")
            }

            Button {
                revealCaptureItemInSystemFiles(selectedURL)
            } label: {
                Label(captureRevealButtonTitle, systemImage: "folder")
            }

            Button(role: .destructive) {
                Task { await onDelete() }
            } label: {
                Label("削除", systemImage: "trash")
            }
        }
        .onChange(of: item.variantPaths) {
            selectedVariantIndex = min(selectedVariantIndex, item.variantPaths.count)
        }
    }

    @ViewBuilder
    private var thumbnailArea: some View {
        if item.type == .image {
            CaptureImageThumbnailView(url: selectedURL)
        } else {
            VideoThumbnailView(url: fileURLs[0])
        }
    }

    private func thumbnailControl(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 30, height: 30)
            .background(MediaControlBackground(), in: Circle())
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private var overlayArea: some View {
        VStack(spacing: 0) {
            if variantCount > 1 {
                HStack(spacing: 0) {
                    Button {
                        selectedVariantIndex -= 1
                    } label: {
                        thumbnailControl("chevron.left")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("前の画像")
                    .disabled(selectedVariantIndex == 0)

                    Spacer()

                    Text("\(selectedVariantIndex + 1) / \(variantCount)")
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(MediaControlBackground(), in: Capsule())
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)

                    Spacer()

                    Button {
                        selectedVariantIndex += 1
                    } label: {
                        thumbnailControl("chevron.right")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("次の画像")
                    .disabled(selectedVariantIndex >= variantCount - 1)
                }
            }

            Spacer(minLength: 0)

            HStack(alignment: .bottom, spacing: 4) {
                if item.type == .video && !isSelectionMode {
                    Image(systemName: "video.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(4)
                        .background(MediaControlBackground(), in: RoundedRectangle(cornerRadius: 4))
                        .padding(6)
                        .accessibilityHidden(true)
                }
                Spacer()
                ShareLink(item: selectedURL) {
                    thumbnailControl("square.and.arrow.up")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("共有")
            }
        }
    }

    private func copyCurrentVariantToClipboard() {
        let url = selectedURL
        let isImage = item.type == .image
        Task(priority: .userInitiated) {
            await copyCaptureItemToClipboard(url: url, isImage: isImage)
        }
    }
}

private struct CaptureImageThumbnailView: View {
    let url: URL
    @State private var image: PlatformImage?

    var body: some View {
        Group {
            if let image {
                captureImage(image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .background(.gray)
            } else {
                Rectangle()
                    .fill(Color.kiririnSecondarySystemFill)
                    .overlay {
                        Image(systemName: "photo")
                            .foregroundStyle(.tertiary)
                    }
            }
        }
        .task(id: url) {
            image = await loadCapturePlatformImage(from: url)
        }
    }
}

private struct VideoThumbnailView: View {
    let url: URL
    @State private var image: PlatformImage?
    @State private var isLoading = false
    private var isBroadcastStream: Bool {
        ["ts", "mmts"].contains(url.pathExtension.lowercased())
    }

    var body: some View {
        ZStack {
            if let image {
                captureImage(image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .background(.black)
            } else if isLoading {
                Rectangle()
                    .fill(Color.kiririnSecondarySystemFill)
                ProgressView()
            } else {
                Rectangle()
                    .fill(Color.kiririnTertiarySystemFill)
            }

            Image(systemName: "play.circle.fill")
                .font(.system(size: 32))
                .foregroundStyle(.white.opacity(0.8))
        }
        .task(id: url) {
            guard !isBroadcastStream else { return }
            isLoading = true
            defer { isLoading = false }
            let loadedImage = await CaptureService.shared.generateVideoThumbnail(from: url)
            guard !Task.isCancelled else { return }
            image = loadedImage
        }
    }
}

private struct CaptureSearchableModifier: ViewModifier {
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
