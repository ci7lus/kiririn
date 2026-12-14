import OrderedCollections
import SwiftUI
import os.signpost

#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

private let serviceListPerformanceLog = OSLog(
    subsystem: "jp.pronama.kiririn",
    category: "PointsOfInterest"
)
private let serviceListRebuildDebounce: Duration = .milliseconds(250)

@Observable
class ServiceListViewModel {
    var searchText = ""
}

struct ServiceListView: View {
    let manager: ServerManager
    @State var playerState: PlayerState
    let showsNavigationTitle: Bool
    let showsSearch: Bool
    #if os(macOS)
        @Environment(AppModel.self) private var appModel
    #endif
    @State private var serviceSelectionForPlayback: TVService?
    @State private var serviceSelectionForReconnection: TVService?
    @State private var showingFavoriteOrderingSheet = false
    @State private var viewModel = ServiceListViewModel()
    @State private var groupedServices: [(String, [ServiceListItem])] = []
    @State private var refreshState = ServiceListRefreshState()
    @State private var isBuildingList = true
    @Environment(\.isTabActive) private var isTabActive

    private struct ServiceDisplayGroup {
        let id: String
        let primary: TVService
        let secondary: [TVService]
        let displayOrder: Int?

        var services: [TVService] {
            [primary] + secondary
        }
    }

    private enum RebuildSource {
        case fetch(at: Date)
        case snapshot(ProgramDisplaySnapshot)
    }

    private struct ServiceListItem: Identifiable {
        let id: String
        let service: TVService
        let currentProgram: Program?
        let nextProgram: Program?
        let hasDifferentChildProgram: Bool
        let children: [ServiceListItem]?
    }

    fileprivate struct FavoriteOrderingGroup: Identifiable, Equatable {
        let id: String
        let primary: TVService
        let services: [TVService]

        var serviceKeys: [String] {
            services.map(\.unifiedServiceKey)
        }

        var subtitle: String? {
            services.first?.channel?.type
        }
    }

    private var sortedServices: [TVService] {
        let typeOrder = ["GR", "BS", "CS", "SKY"]
        return manager.serviceListServices
            .sorted { lhs, rhs in
                let lt = lhs.channel?.type ?? "その他"
                let rt = rhs.channel?.type ?? "その他"
                let li = typeOrder.firstIndex(of: lt) ?? typeOrder.count
                let ri = typeOrder.firstIndex(of: rt) ?? typeOrder.count
                if li != ri { return li < ri }
                if (lhs.remoteControlKeyId ?? Int.max) != (rhs.remoteControlKeyId ?? Int.max) {
                    return (lhs.remoteControlKeyId ?? Int.max) < (rhs.remoteControlKeyId ?? Int.max)
                }
                if lhs.serviceId != rhs.serviceId { return lhs.serviceId < rhs.serviceId }
                return lhs.name < rhs.name
            }
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if manager.isCacheReady && manager.serviceListServices.isEmpty {
                    emptyStateView
                } else if groupedServices.isEmpty {
                    if isBuildingList {
                        ProgressView()
                    } else {
                        emptyStateView
                    }
                } else {
                    listView
                }
            }
        }
        .modifier(ServiceListTitleModifier(isEnabled: showsNavigationTitle))
        .modifier(
            ServiceListSearchableModifier(
                isEnabled: showsSearch,
                searchText: Bindable(viewModel).searchText
            )
        )
        .task(id: isTabActive) {
            guard isTabActive else {
                refreshState.rebuildTask?.cancel()
                refreshState.rebuildTask = nil
                return
            }
            triggerRebuild()
            await startMinuteAlignedRefreshLoop()
        }
        .onDisappear {
            refreshState.rebuildTask?.cancel()
            refreshState.rebuildTask = nil
        }
        .onChange(of: viewModel.searchText) {
            guard isTabActive else { return }
            triggerRebuild()
        }
        .onChange(of: manager.isCacheReady) { _, isReady in
            guard isTabActive, isReady else { return }
            triggerRebuild()
        }
        .onChange(of: manager.serviceListServices) {
            guard isTabActive else { return }
            triggerRebuild(after: serviceListRebuildDebounce)
        }
        .sheet(isPresented: $showingFavoriteOrderingSheet) {
            FavoriteServiceOrderingSheet(
                groups: favoriteOrderingGroups,
                onReorder: { groups in
                    Task {
                        await manager.setFavoriteDisplayOrders(groups.map(\.serviceKeys))
                    }
                },
                onRemoveGroup: { group, remainingGroups in
                    Task {
                        for service in group.services {
                            await manager.setFavorite(service, isFavorite: false)
                        }
                        if !remainingGroups.isEmpty {
                            await manager.setFavoriteDisplayOrders(
                                remainingGroups.map(\.serviceKeys)
                            )
                        }
                    }
                }
            )
        }
    }

    init(
        manager: ServerManager,
        playerState: PlayerState,
        showsNavigationTitle: Bool = true,
        showsSearch: Bool = true
    ) {
        self.manager = manager
        self._playerState = State(initialValue: playerState)
        self.showsNavigationTitle = showsNavigationTitle
        self.showsSearch = showsSearch
    }

    @ViewBuilder
    private var emptyStateView: some View {
        if viewModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ContentUnavailableView(
                "チャンネルがありません",
                systemImage: "tv",
                description: Text("サーバーに接続すると、チャンネルが表示されます")
            )
        } else {
            ContentUnavailableView(
                "検索結果なし",
                systemImage: "magnifyingglass",
                description: Text("別のキーワードで試してください")
            )
        }
    }

    @ViewBuilder
    private var listView: some View {
        #if os(iOS)
            if #available(iOS 26, *) {
                serviceListContent
            } else {
                serviceListWithJumpMenu
            }
        #else
            serviceListWithJumpMenu
        #endif
    }

    private var sectionChannelTypes: [String] {
        groupedServices.map(\.0)
    }

    @ViewBuilder
    private var serviceListContent: some View {
        List {
            ForEach(groupedServices, id: \.0) { channelType, serviceItems in
                Section {
                    OutlineGroup(serviceItems, children: \.children) { item in
                        serviceRow(for: item)
                    }
                } header: {
                    sectionHeader(for: channelType)
                }
                .id(channelType)
                .modifier(ServiceSectionIndexLabelModifier(channelType: channelType))
            }
        }
        .modifier(ServiceListSectionIndexVisibilityModifier())
    }

    @ViewBuilder
    private var serviceListWithJumpMenu: some View {
        ScrollViewReader { proxy in
            serviceListContent
                .modifier(
                    ServiceSectionJumpToolbarModifier(channelTypes: sectionChannelTypes) {
                        channelType in
                        proxy.scrollTo(channelType, anchor: .top)
                    }
                )
        }
    }

    @ViewBuilder
    private func serviceRow(for item: ServiceListItem) -> some View {
        let reconnectionState = manager.playbackReconnectionState(for: item.service)

        ServiceRowView(
            service: item.service,
            currentProgram: item.currentProgram,
            nextProgram: item.nextProgram,
            hasDifferentChildProgram: item.hasDifferentChildProgram,
            isFavorite: manager.isFavorite(item.service),
            needsReconnection: reconnectionState.isAwaitingReconnection,
            logoImage: manager.logoImage(for: item.service)
        ) {
            if reconnectionState.needsReconnection {
                serviceSelectionForReconnection = item.service
            } else {
                Task { await playService(item.service) }
            }
        } onToggleFavorite: {
            Task { await manager.toggleFavorite(item.service) }
        }
        .playbackServerSelectionDialog(
            service: item.service,
            selectedService: $serviceSelectionForPlayback,
            manager: manager,
            showsOnlyConnectedCandidates: true
        ) { candidate in
            Task { await playCandidate(candidate) }
        }
        .reconnectionServerSelectionDialog(
            service: item.service,
            selectedService: $serviceSelectionForReconnection,
            manager: manager
        ) { serverId in
            Task { await manager.connect(serverId: serverId) }
        }
    }

    @ViewBuilder
    private func sectionHeader(for channelType: String) -> some View {
        if channelType == "お気に入り" {
            HStack(spacing: 12) {
                Text(channelType)

                Spacer(minLength: 0)

                Button {
                    showingFavoriteOrderingSheet = true
                } label: {
                    Label("並び替え", systemImage: "arrow.up.arrow.down")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .disabled(favoriteOrderingGroups.count < 2)
                .help("お気に入りサービスの並び順を変更")
            }
            .textCase(nil)
        } else {
            Text(channelType)
        }
    }

    private func playService(_ service: TVService) async {
        let candidates = manager.connectedPlaybackCandidates(for: service)
        guard !candidates.isEmpty else {
            serviceSelectionForReconnection = service
            return
        }
        if candidates.count > 1 {
            serviceSelectionForPlayback = service
            return
        }
        guard let candidate = candidates.first else { return }
        await playCandidate(candidate)
    }

    private func playCandidate(_ service: TVService) async {
        guard let provider = manager.liveProvider(for: service.serverId) else { return }
        let currentProgram = await manager.currentProgram(for: service)
        guard
            let playable = try? provider.buildLiveStreamPlayable(
                service: service, currentProgram: currentProgram)
        else {
            return
        }
        #if os(macOS)
            appModel.openRequestCoordinator.openPlayable(playable)
        #else
            playerState.play(playable: playable)
            playerState.startPeriodicRefresh()
        #endif
        serviceSelectionForPlayback = nil
    }

    private var favoriteOrderingGroups: [FavoriteOrderingGroup] {
        buildServiceDisplayGroups(
            from: sortedServices.filter { manager.isFavorite($0) },
            usesFavoriteDisplayOrder: true
        )
        .map { group in
            FavoriteOrderingGroup(
                id: group.id,
                primary: group.primary,
                services: group.services
            )
        }
    }

    private func buildServiceDisplayGroups(
        from services: [TVService],
        usesFavoriteDisplayOrder: Bool = false
    ) -> [ServiceDisplayGroup] {
        let grouped = Dictionary(grouping: services, by: displayGroupKey(for:))
        return grouped.compactMap { groupKey, groupedServices in
            let sorted = groupedServices.sorted { lhs, rhs in
                if lhs.serviceId != rhs.serviceId {
                    return lhs.serviceId < rhs.serviceId
                }
                return lhs.name < rhs.name
            }
            guard let primary = sorted.first else { return nil }
            return ServiceDisplayGroup(
                id: groupKey,
                primary: primary,
                secondary: Array(sorted.dropFirst()),
                displayOrder: usesFavoriteDisplayOrder
                    ? groupedServices.compactMap { manager.favoriteDisplayOrder(for: $0) }.min()
                    : nil
            )
        }
        .sorted { lhs, rhs in
            switch (lhs.displayOrder, rhs.displayOrder) {
            case (let lhsOrder?, let rhsOrder?) where lhsOrder != rhsOrder:
                return lhsOrder < rhsOrder
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                break
            }
            if (lhs.primary.remoteControlKeyId ?? Int.max)
                != (rhs.primary.remoteControlKeyId ?? Int.max)
            {
                return (lhs.primary.remoteControlKeyId ?? Int.max)
                    < (rhs.primary.remoteControlKeyId ?? Int.max)
            }
            if lhs.primary.serviceId != rhs.primary.serviceId {
                return lhs.primary.serviceId < rhs.primary.serviceId
            }
            return lhs.primary.name < rhs.primary.name
        }
    }

    private func displayGroupKey(for service: TVService) -> String {
        if service.channel?.type == "GR" || service.isTerrestrialNetwork {
            // 区域外再放送などで別な放送局が同じリモコンキー ID を使う可能性があるので、ネットワーク ID とリモコンキー ID で纏める
            return String("\(service.networkId)\(service.remoteControlKeyId ?? -1)")
        }
        if service.channel?.type == "BS" || service.networkId == 4 {
            return
                "\(service.channel?.id ?? "\(service.serviceId)")\(service.transportStreamId ?? -1)"
        }
        return "\(service.serviceId)"
    }

    private func matchesSearch(
        service: TVService, program: Program?, nextProgram: Program?, keyword: String
    ) -> Bool {
        guard !keyword.isEmpty else { return true }

        if service.name.normalizedForJapaneseSearch().contains(keyword) {
            return true
        }

        for candidate in [program, nextProgram] {
            guard let candidate else { continue }
            if candidate.name.normalizedForJapaneseSearch().contains(keyword) {
                return true
            }
            if let desc = candidate.desc, desc.normalizedForJapaneseSearch().contains(keyword) {
                return true
            }
            if let extended = candidate.extended {
                for value in extended.values
                where value.normalizedForJapaneseSearch().contains(keyword) {
                    return true
                }
            }
        }
        return false
    }

    private func isKnownProgram(_ program: Program?) -> Bool {
        guard let name = program?.name.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return false
        }
        return !name.isEmpty
    }

    private func isSameProgram(_ lhs: Program, _ rhs: Program) -> Bool {
        if let lhsEvent = lhs.eventId, let rhsEvent = rhs.eventId, lhsEvent == rhsEvent {
            return true
        }

        let lhsName = lhs.name.normalizedForJapaneseSearch()
        let rhsName = rhs.name.normalizedForJapaneseSearch()
        guard !lhsName.isEmpty, lhsName == rhsName else { return false }

        let startDiff = abs(lhs.startAt.timeIntervalSince(rhs.startAt))
        let endDiff = abs(lhs.endAt.timeIntervalSince(rhs.endAt))
        return startDiff <= 60 && endDiff <= 60
    }

    @MainActor
    @discardableResult
    private func triggerRebuild(after delay: Duration? = nil) -> Task<Void, Never> {
        triggerRebuild(source: .fetch(at: Date()), after: delay)
    }

    @MainActor
    @discardableResult
    private func triggerRebuild(
        source: RebuildSource,
        after delay: Duration? = nil
    ) -> Task<Void, Never> {
        refreshState.rebuildTask?.cancel()
        refreshState.rebuildGeneration += 1
        let generation = refreshState.rebuildGeneration
        if groupedServices.isEmpty {
            isBuildingList = true
        }
        let task = Task { @MainActor in
            if let delay {
                do {
                    try await Task.sleep(for: delay)
                } catch {
                    return
                }
            }
            guard !Task.isCancelled else { return }
            await buildGroupedServices(
                generation: generation,
                source: source
            )
        }
        refreshState.rebuildTask = task
        return task
    }

    @MainActor
    private func buildGroupedServices(
        generation: Int,
        source: RebuildSource
    ) async {
        if !manager.isCacheReady {
            return
        }

        let signpostID = OSSignpostID(log: serviceListPerformanceLog)
        os_signpost(
            .begin,
            log: serviceListPerformanceLog,
            name: "Service List Rebuild",
            signpostID: signpostID
        )
        defer {
            os_signpost(
                .end,
                log: serviceListPerformanceLog,
                name: "Service List Rebuild",
                signpostID: signpostID
            )
        }

        let keyword = viewModel.searchText.normalizedForJapaneseSearch()
        let currentServices = sortedServices
        let favoriteServices = currentServices.filter { $0.favoritedAt != nil }
        let grouped = Dictionary(grouping: currentServices) { $0.channel?.type ?? "その他" }
        let order = ["お気に入り", "GR", "BS", "CS", "SKY"]

        var newGroups: [(String, [ServiceListItem])] = []

        let displaySnapshot: ProgramDisplaySnapshot
        switch source {
        case .fetch(let date):
            displaySnapshot = await manager.fetchProgramDisplaySnapshot(
                for: currentServices,
                at: date
            )
        case .snapshot(let snapshot):
            displaySnapshot = snapshot
        }
        guard !Task.isCancelled, generation == refreshState.rebuildGeneration else { return }

        func buildItems(
            from services: [TVService],
            usesFavoriteDisplayOrder: Bool = false
        ) -> [ServiceListItem] {
            let displayGroups = buildServiceDisplayGroups(
                from: services,
                usesFavoriteDisplayOrder: usesFavoriteDisplayOrder
            )

            var items: [ServiceListItem] = []
            for group in displayGroups {
                if Task.isCancelled { return [] }

                var children: [ServiceListItem] = []
                for secondary in group.secondary {
                    guard !Task.isCancelled else { return [] }
                    let key = serviceKey(for: secondary)
                    children.append(
                        ServiceListItem(
                            id: "\(group.id)-\(secondary.id)",
                            service: secondary,
                            currentProgram: displaySnapshot.currentPrograms[key],
                            nextProgram: displaySnapshot.nextPrograms[key],
                            hasDifferentChildProgram: false,
                            children: nil
                        ))
                }

                let primaryKey = serviceKey(for: group.primary)
                let primaryProgram = displaySnapshot.currentPrograms[primaryKey]
                let hasDifferentChildProgram: Bool = {
                    guard let primaryProgram, isKnownProgram(primaryProgram) else { return false }
                    for child in children {
                        guard let childProgram = child.currentProgram, isKnownProgram(childProgram)
                        else { continue }
                        if !isSameProgram(primaryProgram, childProgram) {
                            return true
                        }
                    }
                    return false
                }()
                let filteredChildren: [ServiceListItem] =
                    keyword.isEmpty
                    ? children
                    : children.filter {
                        matchesSearch(
                            service: $0.service, program: $0.currentProgram,
                            nextProgram: $0.nextProgram, keyword: keyword)
                    }
                let primaryMatches = matchesSearch(
                    service: group.primary,
                    program: primaryProgram,
                    nextProgram: displaySnapshot.nextPrograms[primaryKey],
                    keyword: keyword
                )
                guard keyword.isEmpty || primaryMatches || !filteredChildren.isEmpty else {
                    continue
                }
                items.append(
                    ServiceListItem(
                        id: group.id,
                        service: group.primary,
                        currentProgram: primaryProgram,
                        nextProgram: displaySnapshot.nextPrograms[primaryKey],
                        hasDifferentChildProgram: hasDifferentChildProgram,
                        children: filteredChildren.isEmpty ? nil : filteredChildren
                    ))
            }

            return items
        }

        if !favoriteServices.isEmpty {
            let favoriteItems = buildItems(from: favoriteServices, usesFavoriteDisplayOrder: true)
            if !favoriteItems.isEmpty {
                newGroups.append(("お気に入り", favoriteItems))
            }
        }

        for channelType in grouped.keys.sorted() {
            guard let servicesInType = grouped[channelType] else { continue }
            let items = buildItems(from: servicesInType)
            newGroups.append((channelType, items))
        }

        guard !Task.isCancelled, generation == refreshState.rebuildGeneration else { return }

        refreshState.latestSnapshot = displaySnapshot
        self.groupedServices =
            newGroups
            .filter { !$0.1.isEmpty }
            .sorted { a, b in
                let ai = order.firstIndex(of: a.0) ?? order.count
                let bi = order.firstIndex(of: b.0) ?? order.count
                return ai < bi
            }

        if isBuildingList {
            isBuildingList = false
        }
        refreshState.rebuildTask = nil
    }

    @MainActor
    private func startMinuteAlignedRefreshLoop() async {
        while !Task.isCancelled {
            guard
                let nextMinute = Calendar.current.nextDate(
                    after: Date(),
                    matching: DateComponents(second: 0),
                    matchingPolicy: .nextTime
                )
            else {
                try? await Task.sleep(for: .seconds(1))
                continue
            }

            let wait = max(nextMinute.timeIntervalSinceNow, 0.1)
            try? await Task.sleep(for: .seconds(wait))
            if Task.isCancelled { break }

            await performMinuteRefresh(at: Date())
        }
    }

    @MainActor
    private func performMinuteRefresh(at date: Date) async {
        let refreshID = OSSignpostID(log: serviceListPerformanceLog)
        os_signpost(
            .begin,
            log: serviceListPerformanceLog,
            name: "Service List Minute Refresh",
            signpostID: refreshID
        )
        defer {
            os_signpost(
                .end,
                log: serviceListPerformanceLog,
                name: "Service List Minute Refresh",
                signpostID: refreshID
            )
        }

        let expectedPlayableID = playerState.currentPlayable?.id
        let snapshotServices = servicesForProgramSnapshot()
        let snapshotServiceKeys = Set(snapshotServices.map { serviceKey(for: $0) })
        let snapshot = await manager.fetchProgramDisplaySnapshot(
            for: snapshotServices,
            at: date
        )
        guard !Task.isCancelled else { return }
        guard playerState.currentPlayable?.id == expectedPlayableID,
            Set(servicesForProgramSnapshot().map { serviceKey(for: $0) }) == snapshotServiceKeys
        else {
            await triggerRebuild().value
            return
        }

        if let expectedPlayableID {
            await playerState.refreshProgramInfo(
                using: snapshot,
                expectedPlayableID: expectedPlayableID
            )
        }
        guard refreshState.latestSnapshot != snapshot else { return }
        await triggerRebuild(source: .snapshot(snapshot)).value
    }

    private func serviceKey(for service: TVService) -> ProgramServiceKey {
        ProgramServiceKey(serviceId: service.serviceId, networkId: service.networkId)
    }

    private func servicesForProgramSnapshot() -> [TVService] {
        var services = manager.serviceListServices
        guard let playable = playerState.currentPlayable,
            case .liveService(let serviceUniqueId) = playable.source,
            let playerService = playable.displayService
                ?? manager.service(serviceUniqueId: serviceUniqueId)
        else {
            return services
        }

        let playerKey = ProgramServiceKey(
            serviceId: playerService.serviceId,
            networkId: playerService.networkId
        )
        if !services.contains(where: {
            ProgramServiceKey(serviceId: $0.serviceId, networkId: $0.networkId) == playerKey
        }) {
            services.append(playerService)
        }
        return services
    }
}

private struct FavoriteServiceOrderingSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onReorder: ([ServiceListView.FavoriteOrderingGroup]) -> Void
    let onRemoveGroup:
        (ServiceListView.FavoriteOrderingGroup, [ServiceListView.FavoriteOrderingGroup]) -> Void
    @State private var draftGroups: [ServiceListView.FavoriteOrderingGroup]
    @State private var selectedGroupID: ServiceListView.FavoriteOrderingGroup.ID?

    init(
        groups: [ServiceListView.FavoriteOrderingGroup],
        onReorder: @escaping ([ServiceListView.FavoriteOrderingGroup]) -> Void,
        onRemoveGroup:
            @escaping (
                ServiceListView.FavoriteOrderingGroup,
                [ServiceListView.FavoriteOrderingGroup]
            ) -> Void
    ) {
        self.onReorder = onReorder
        self.onRemoveGroup = onRemoveGroup
        _draftGroups = State(initialValue: groups)
        _selectedGroupID = State(initialValue: groups.first?.id)
    }

    var body: some View {
        NavigationStack {
            groupList
                .navigationTitle("お気に入り")
                .toolbar {
                    ToolbarItem(placement: closeButtonPlacement) {
                        if #available(iOS 26, macOS 26, *) {
                            Button(role: .close) {
                                dismiss()
                            }
                        } else {
                            Button("閉じる") {
                                dismiss()
                            }
                        }
                    }

                    #if os(macOS)
                        ToolbarItem(placement: .primaryAction) {
                            Button(role: .destructive) {
                                if let selectedGroupID,
                                    let group = draftGroups.first(where: {
                                        $0.id == selectedGroupID
                                    })
                                {
                                    remove(group)
                                }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .help("選択したお気に入りを解除")
                            .disabled(selectedGroupID == nil)
                        }
                    #endif
                }
        }
        #if os(macOS)
            .frame(minWidth: 420, minHeight: 320)
        #endif
    }

    @ViewBuilder
    private var groupList: some View {
        #if os(macOS)
            List(selection: $selectedGroupID) {
                groupRows
            }
        #else
            List {
                groupRows
            }
            .environment(\.editMode, .constant(.active))
        #endif
    }

    @ViewBuilder
    private var groupRows: some View {
        ForEach(draftGroups) { group in
            FavoriteServiceOrderingRow(group: group)
                #if os(macOS)
                    .tag(group.id)
                #endif
                .contextMenu {
                    Button("上へ移動") {
                        move(group.id, delta: -1)
                    }
                    .disabled(!canMove(group.id, delta: -1))

                    Button("下へ移動") {
                        move(group.id, delta: 1)
                    }
                    .disabled(!canMove(group.id, delta: 1))

                    Divider()

                    Button("お気に入り解除", role: .destructive) {
                        remove(group)
                    }
                }
        }
        .onDelete(perform: remove)
        .onMove(perform: move)
    }

    private var closeButtonPlacement: ToolbarItemPlacement {
        #if os(macOS)
            .cancellationAction
        #else
            .topBarLeading
        #endif
    }

    private func canMove(_ id: String, delta: Int) -> Bool {
        guard let index = draftGroups.firstIndex(where: { $0.id == id }) else { return false }
        let destination = index + delta
        return draftGroups.indices.contains(destination)
    }

    private func move(from offsets: IndexSet, to destination: Int) {
        guard draftGroups.count > 1 else { return }
        draftGroups.move(fromOffsets: offsets, toOffset: destination)
        if let firstMovedIndex = offsets.first {
            let adjustedDestination = destination > firstMovedIndex ? destination - 1 : destination
            if draftGroups.indices.contains(adjustedDestination) {
                selectedGroupID = draftGroups[adjustedDestination].id
            }
        }
        onReorder(draftGroups)
    }

    private func move(_ id: String, delta: Int) {
        guard let index = draftGroups.firstIndex(where: { $0.id == id }) else { return }
        let destination = index + delta
        guard draftGroups.indices.contains(destination) else { return }

        let group = draftGroups.remove(at: index)
        draftGroups.insert(group, at: destination)
        selectedGroupID = group.id
        onReorder(draftGroups)
    }

    private func remove(at offsets: IndexSet) {
        let groupsToRemove = offsets.compactMap { index in
            draftGroups.indices.contains(index) ? draftGroups[index] : nil
        }
        draftGroups.remove(atOffsets: offsets)

        for group in groupsToRemove {
            onRemoveGroup(group, draftGroups)
        }

        selectedGroupID = draftGroups.first?.id
        if draftGroups.isEmpty {
            dismiss()
        }
    }

    private func remove(_ group: ServiceListView.FavoriteOrderingGroup) {
        guard let index = draftGroups.firstIndex(where: { $0.id == group.id }) else { return }

        draftGroups.remove(at: index)
        if selectedGroupID == group.id {
            if draftGroups.indices.contains(index) {
                selectedGroupID = draftGroups[index].id
            } else {
                selectedGroupID = draftGroups.last?.id
            }
        }

        onRemoveGroup(group, draftGroups)

        if draftGroups.isEmpty {
            dismiss()
        }
    }
}

private struct FavoriteServiceOrderingRow: View {
    let group: ServiceListView.FavoriteOrderingGroup

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(group.primary.name)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if group.services.count > 1 {
                    Text("\(group.services.count)サービス")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.16), in: Capsule())
                }
            }

            if let subtitle = group.subtitle {
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }
}

private struct ServiceListTitleModifier: ViewModifier {
    let isEnabled: Bool
    @Environment(\.showsTabNavigation) private var showsTabNavigation

    func body(content: Content) -> some View {
        content.navigationTitle(isEnabled && showsTabNavigation ? "放送中" : "")
    }
}

private struct ServiceListSearchableModifier: ViewModifier {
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

private struct ServiceSectionIndexLabelModifier: ViewModifier {
    let channelType: String

    func body(content: Content) -> some View {
        if #available(iOS 26, macOS 26, *) {
            content.sectionIndexLabel(label)
        } else {
            content
        }
    }

    private var label: Text {
        if channelType == "お気に入り" {
            Text("★")
        } else if channelType == "その他" {
            Text("…")
        } else {
            Text(shortenedLabel(for: channelType))
        }
    }

    private func shortenedLabel(for channelType: String) -> String {
        guard channelType.count > 2,
            let first = channelType.first,
            let last = channelType.last
        else {
            return channelType
        }
        return "\(first)\(last)"
    }
}

private struct ServiceListSectionIndexVisibilityModifier: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        #if os(iOS)
            if #available(iOS 26, *) {
                content.listSectionIndexVisibility(.visible)
            } else {
                content
            }
        #else
            content
        #endif
    }
}

private struct ServiceSectionJumpToolbarModifier: ViewModifier {
    let channelTypes: [String]
    let onSelect: (String) -> Void
    @Environment(\.showsTabNavigation) private var showsTabNavigation

    func body(content: Content) -> some View {
        content.toolbar {
            if showsTabNavigation && !channelTypes.isEmpty {
                ToolbarItem(placement: toolbarPlacement) {
                    Menu {
                        ForEach(channelTypes, id: \.self) { channelType in
                            Button(channelType) {
                                onSelect(channelType)
                            }
                        }
                    } label: {
                        Label("移動", systemImage: "arrow.up.arrow.down")
                    }
                    .help("セクションへ移動")
                }
            }
        }
    }

    private var toolbarPlacement: ToolbarItemPlacement {
        #if os(iOS)
            .topBarTrailing
        #else
            .automatic
        #endif
    }
}

struct ServiceRowView: View {
    let service: TVService
    let currentProgram: Program?
    let nextProgram: Program?
    let hasDifferentChildProgram: Bool
    let isFavorite: Bool
    let needsReconnection: Bool
    let logoImage: PlatformImage?
    let onTap: () -> Void
    let onToggleFavorite: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onTap) {
                rowContent
            }
            .buttonStyle(.plain)

            Button(action: onToggleFavorite) {
                Image(systemName: isFavorite ? "star.fill" : "star")
                    .imageScale(.medium)
                    .foregroundStyle(isFavorite ? Color.favorite : .secondary)
                    #if os(iOS)
                        .frame(width: 44, height: 44)
                    #else
                        .frame(width: 28, height: 28)
                    #endif
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isFavorite ? "お気に入り解除" : "お気に入り追加")
            .help(isFavorite ? "お気に入り解除" : "お気に入り追加")
        }
    }

    @ViewBuilder
    private var rowContent: some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    if let program = currentProgram,
                        !program.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    {
                        Text(program.name)
                            .broadcastFont(.headline, weight: .semibold)
                            .foregroundStyle(.primary)
                        if let programDescriptionText = programDescriptionText {
                            Text(programDescriptionText)
                                .broadcastFont(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    } else {
                        Text("番組情報がありません")
                            .font(.headline)
                            .fontWeight(.semibold)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    if let timeRangeText {
                        Text(timeRangeText)
                            .font(.footnote)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    if let nextProgramText {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.right")
                            Text(nextProgramText)
                                .broadcastFont(.footnote)
                                .lineLimit(1)
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }

                    HStack(alignment: .center, spacing: 8) {
                        serviceLogoView
                        if needsReconnection {
                            Image(systemName: "wifi.slash")
                                .accessibilityLabel("再接続が必要です")
                        }

                        Text(service.name)
                            .font(.footnote)
                            .fontWeight(.medium)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .serviceOpenLinkContextMenu(for: service)

                        if hasDifferentChildProgram {
                            HStack(spacing: 2) {
                                Image(systemName: "rectangle.split.2x1.fill")
                                    .imageScale(.small)
                                Text("サブチャンネル放送中")
                            }
                            .font(.caption2)
                            .fontWeight(.semibold)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.16), in: Capsule())
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            Spacer(minLength: 0)
        }
    }

    private func swiftUIImage(from image: PlatformImage) -> Image {
        #if canImport(UIKit)
            return Image(uiImage: image)
        #elseif canImport(AppKit)
            return Image(nsImage: image)
        #else
            return Image(systemName: "tv")
        #endif
    }

    private var timeRangeText: String? {
        guard let program = currentProgram else { return nil }
        let start = Self.timeFormatter.string(from: program.startAt)
        if isUnknownEndTime(program) {
            return "\(start) - (終了時刻未定)"
        }
        let end = Self.timeFormatter.string(from: program.endAt)
        return "\(start) - \(end)"
    }

    private var nextProgramText: String? {
        guard let program = nextProgram else { return nil }
        let name = program.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !isUnknownEndTime(program) else { return nil }
        let start = Self.timeFormatter.string(from: program.startAt)
        let end = Self.timeFormatter.string(from: program.endAt)
        return "\(start)-\(end) \(name)"
    }

    private func isUnknownEndTime(_ program: Program) -> Bool {
        program.duration <= 0 || program.duration == 604_065 || program.endAt <= program.startAt
    }

    @ViewBuilder
    private var serviceLogoView: some View {
        if let logoImage {
            Color.kiririnSecondarySystemBackground
                .frame(width: 32, height: 24)
                .overlay {
                    swiftUIImage(from: logoImage)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                }
                .allowsHitTesting(false)
                .clipShape(.rect(cornerRadius: 8, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.kiririnTertiarySystemFill)
                .frame(width: 32, height: 24)
                .overlay {
                    Text(service.remoteControlKeyId.map { "\($0)" } ?? "")
                        .font(.caption2)
                        .fontWeight(.bold)
                        .foregroundStyle(.secondary)
                }
        }
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private var programDescriptionText: String? {
        guard
            let description = currentProgram?.desc?.trimmingCharacters(in: .whitespacesAndNewlines),
            !description.isEmpty
        else { return nil }
        return description.compactedLines
    }
}
