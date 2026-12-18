import SwiftUI

struct RecordsListView: View {
    let manager: ServerManager
    @Binding var searchText: String
    let showsNavigationTitle: Bool
    let showsSearch: Bool
    @State var playerState: PlayerState
    @AppStorage("records.lastSelectedServerId", store: AppEnvironment.defaults) private
        var selectedServerId = ""
    @State private var showingURLInput = false
    @State private var showingFilePicker = false
    @State private var urlInputText = ""
    @State private var refreshTrigger = 0
    #if os(macOS)
        @Environment(\.openWindow) private var openWindow
        let keepToolbarItems: Bool
    #else
        @State private var serverLabelWidth: CGFloat?
    #endif
    @Environment(\.showsTabNavigation) private var showsTabNavigation

    private var recordingServerIds: [String] {
        let _ = manager.serverSyncCount
        var ids = ["download"]
        ids.append(
            contentsOf: manager.recordingServerIds.filter {
                manager.isServerEnabled($0) && manager.recordingProvider(for: $0) != nil
            })
        return ids
    }

    private var currentServerId: String? {
        if !selectedServerId.isEmpty, recordingServerIds.contains(selectedServerId) {
            return selectedServerId
        }
        return recordingServerIds.first
    }

    var body: some View {
        recordsPane
            #if os(iOS)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width in
                    // 中央のラベルが追加ボタンに重ならないよう左右に同じ幅を確保する。
                    serverLabelWidth = max(120, width - 2 * 72)
                }
            #endif
            .navigationTitle(showsNavigationTitle && showsTabNavigation ? "録画" : "")
            .task {
                ensureSelectedServer()
            }
            .onChange(of: recordingServerIds) { _, _ in
                ensureSelectedServer()
            }
            #if os(iOS)
                .toolbar {
                    if let serverId = currentServerId {
                        ToolbarItem(placement: .principal) {
                            serverSelector(for: serverId)
                            .padding(.horizontal, 2)
                        }
                    }
                    ToolbarItem(placement: addMenuPlacement) { addMenu }
                }
            #endif
            .fileImporter(
                isPresented: $showingFilePicker,
                allowedContentTypes: PlayableMediaUTTypes.allowedContentTypes,
                allowsMultipleSelection: false
            ) { result in
                handleFileImport(result)
            }
            .alert("URLから再生", isPresented: $showingURLInput) {
                TextField("https://...", text: $urlInputText)
                    .urlTextInputModifiers()
                    .autocorrectionDisabled()
                Button("再生") {
                    playFromURL(urlInputText)
                }
                Button("キャンセル", role: .cancel) {}
            } message: {
                Text("動画のURLを入力してください")
            }
    }

    @ViewBuilder
    private var recordsPane: some View {
        #if os(macOS)
            recordsContent
                .toolbar {
                    if let serverId = currentServerId {
                        recordingItem(.principal) {
                            serverSelector(for: serverId)
                                .padding(.horizontal, 4)
                        }
                    }
                    recordingItem(.automatic) {
                        Button {
                            refreshTrigger += 1
                        } label: {
                            Label("再読込", systemImage: "arrow.clockwise")
                        }
                        .help("録画一覧を再読込")
                    }
                    recordingItem(addMenuPlacement) {
                        addMenu
                            .help("ファイルまたはURLから再生")
                    }
                }
        #else
            recordsContent
        #endif
    }

    #if os(macOS)
        @ToolbarContentBuilder
        private func recordingItem<Content: View>(
            _ placement: ToolbarItemPlacement, @ViewBuilder content: () -> Content
        ) -> some ToolbarContent {
            if #available(macOS 26, *), showsTabNavigation || keepToolbarItems {
                // 設定のトップ画面では項目を残し、往復のたびにツールバーが再配置されるのを防ぐ。
                // 他の画面では、その画面の操作に必要な幅を空ける。
                let active = showsTabNavigation
                let control = content()
                ToolbarItem(placement: placement) {
                    control
                        .fixedSize()
                        .frame(minWidth: 36, minHeight: 36)
                        .glassEffect(.regular.interactive())
                        .padding(.horizontal, 3)
                        .disabled(!active)
                        .allowsHitTesting(active)
                        .accessibilityHidden(!active)
                        .opacity(active ? 1 : 0)
                        // 幅がゼロだとAppKitが項目のサイズを決められない。
                        .frame(width: active ? nil : 1)
                }
                .sharedBackgroundVisibility(.hidden)
            } else if showsTabNavigation {
                let control = content()
                ToolbarItem(placement: placement) { control }
            }
        }
    #endif

    private var addMenu: some View {
        Menu {
            Button {
                showingFilePicker = true
            } label: {
                Label("ファイルから再生", systemImage: "doc")
            }
            Button {
                urlInputText = ""
                showingURLInput = true
            } label: {
                Label("URLから再生", systemImage: "link")
            }
        } label: {
            Image(systemName: "plus")
        }
        .accessibilityLabel("ファイルまたはURLから再生")
    }

    @ViewBuilder
    private var recordsContent: some View {
        if let serverId = currentServerId {
            if serverId == "download" {
                RecordDownloadView(
                    manager: manager,
                    playerState: playerState,
                    refreshTrigger: refreshTrigger,
                    searchText: $searchText,
                    showsNavigationTitle: showsNavigationTitle,
                    showsSearch: showsSearch
                )
                .id("download")
            } else {
                ServerRecordsView(
                    manager: manager,
                    playerState: playerState,
                    serverId: serverId,
                    refreshTrigger: refreshTrigger,
                    searchText: $searchText,
                    showsNavigationTitle: showsNavigationTitle,
                    showsSearch: showsSearch,
                    viewModel: AppModel.shared.recordingsViewModel(for: serverId)
                )
                .id(serverId)
                .refreshable {
                    refreshTrigger += 1
                }
            }
        } else {
            ContentUnavailableView("録画サーバーがありません", systemImage: "internaldrive")
        }
    }

    private var addMenuPlacement: ToolbarItemPlacement {
        recordingsAddMenuPlacement
    }

    private var serverPicker: some View {
        Picker("サーバー", selection: selectedServerBinding) {
            ForEach(recordingServerIds, id: \.self) { serverId in
                Text(serverName(serverId)).tag(serverId)
            }
        }
    }

    private func serverName(_ id: String) -> String {
        id == "download" ? "ダウンロード" : manager.serverName(id)
    }

    @ViewBuilder
    private func serverSelector(for id: String) -> some View {
        let type = manager.serverType(id)
        #if os(iOS)
            let name = serverName(id)
            Menu {
                serverPicker.pickerStyle(.inline)
            } label: {
                if let type {
                    ViewThatFits(in: .horizontal) {
                        serverLabel(name, badge: type.displayName)
                        serverLabel(name, badge: type.shortDisplayName)
                    }
                    .frame(maxWidth: serverLabelWidth)
                } else {
                    Text(name).lineLimit(1)
                }
            }
            .foregroundStyle(Color.accentText)
            .accessibilityLabel("サーバー")
            .accessibilityValue(type.map { "\(name)、\($0.displayName)" } ?? name)
        #else
            HStack(spacing: 2) {
                serverPicker.pickerStyle(.menu)
                if let type {
                    ServerBadge(typeName: type.displayName)
                }
            }
        #endif
    }

    #if os(iOS)
        private func serverLabel(_ name: String, badge: String) -> some View {
            HStack(spacing: 6) {
                Text(name).lineLimit(1)
                ServerBadge(typeName: badge).fixedSize()
            }
        }
    #endif

    private var selectedServerBinding: Binding<String> {
        Binding(
            get: { currentServerId ?? "" },
            set: { selectedServerId = $0 }
        )
    }

    private func ensureSelectedServer() {
        guard let first = recordingServerIds.first else { return }
        if !selectedServerId.isEmpty, recordingServerIds.contains(selectedServerId) { return }
        selectedServerId = first
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result,
            let fileURL = urls.first
        else { return }

        let bookmarkData = try? fileURL.bookmarkData(
            options: .securityScoped, includingResourceValuesForKeys: nil, relativeTo: nil)

        let playable = Playable(
            streamURL: fileURL,
            source: .fileURL(fileURL, bookmarkData: bookmarkData)
        )
        startPlayback(playable)
    }

    private func playFromURL(_ urlString: String) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else { return }
        let playable = Playable(
            streamURL: url,
            source: .directURL(url)
        )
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
