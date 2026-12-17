import OrderedCollections
import SwiftUI

nonisolated enum ProgramGuideTimelineDateCalculator {
    static func anchorTime(for referenceDate: Date, calendar: Calendar) -> Date {
        var components = calendar.dateComponents([.year, .month, .day, .hour], from: referenceDate)
        if let hour = components.hour, hour < 4 {
            let yesterday =
                calendar.date(byAdding: .day, value: -1, to: referenceDate) ?? referenceDate
            components = calendar.dateComponents([.year, .month, .day], from: yesterday)
        }
        components.hour = 4
        components.minute = 0
        components.second = 0
        return calendar.date(from: components) ?? referenceDate
    }

    static func timelineBounds(
        anchorTime: Date,
        offsetHours: Int,
        timelineHours: Int,
        calendar: Calendar
    ) -> (start: Date, end: Date) {
        let start =
            calendar.date(byAdding: .hour, value: offsetHours, to: anchorTime) ?? anchorTime
        let end = calendar.date(byAdding: .hour, value: timelineHours, to: start) ?? start
        return (start, end)
    }
}

struct ProgramGuideView: View {
    nonisolated private struct ProgramReloadRequest: Equatable, Sendable {
        let isCacheReady: Bool
        let services: [TVService]
        let revision: ServerManager.ProgramRevision
        let start: Date
        let end: Date

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.isCacheReady == rhs.isCacheReady
                && lhs.services.map(\.contentSnapshot) == rhs.services.map(\.contentSnapshot)
                && lhs.revision == rhs.revision
                && lhs.start == rhs.start
                && lhs.end == rhs.end
        }
    }

    let manager: ServerManager
    @State var playerState: PlayerState
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.calendar) private var calendar
    @Environment(\.isTabActive) private var isTabActive
    @Environment(\.showsTabNavigation) private var showsTabNavigation
    @State private var selectedBroadcastType = "all"
    @State private var isSearchSheetPresented = false
    @State private var sheetSearchText = ""
    @State private var pendingProgramSelection: ProgramSelection? = nil
    @State private var shouldRestoreSearchSheetAfterProgramDismiss = false
    @State private var shouldRestoreSearchScrollOnNextPresentation = false
    @State private var searchScrollRestoreID: ProgramSearchResult.ID? = nil
    @State private var hasRestoredSearchScrollInCurrentPresentation = false
    @State private var searchQueryResults: [ProgramSearchResult] = []
    @State private var isLoading = false
    #if os(macOS)
        @State private var loadedRequest: ProgramReloadRequest?
    #endif
    @State private var reloadGeneration = 0
    @State private var hasAttemptedLoad = false
    @State private var hasConfiguredInitialAppearance = false
    @State private var hasScrolledToCurrentTimeOnInitialDisplay = false
    @State private var isInitialScrollReady = false
    @State private var channels: [GuideChannel] = []
    @State private var timelineOffsetHours = 0
    @State private var nowLineDate = Date()
    @State private var displayChannels: [GuideChannel] = []
    @State private var scrollPosition = ScrollPosition()
    @State private var viewportHeight: CGFloat = 600
    @State private var viewportWidth: CGFloat = 0
    @State private var viewportModel: ProgramGuideViewportModel
    @State private var minuteHeight: CGFloat
    @State private var anchorTimeValue: Date
    @State private var timelineStartValue: Date
    @State private var timelineEndValue: Date
    @State private var dateChipLabels: [Int: String]
    @State private var horizontalScrollResetToken = 0
    @State private var horizontalScrollController = ProgramGuideHorizontalScrollController()
    @State private var selectedProgram: ProgramSelection? = nil
    @State private var lastAnchorTime: Date? = nil
    @FocusState private var isSearchFieldFocused: Bool
    @Namespace private var glassNamespace

    private let channelColumnWidth: CGFloat = 220
    private let timeRulerWidth: CGFloat = 45
    private let sectionHeaderHeight: CGFloat = 52
    private let currentTimeTopPadding: CGFloat = 32
    private let minimumMinuteHeight: CGFloat = 2.5
    private let maximumMinuteHeight: CGFloat = 9
    private let defaultMinuteHeight: CGFloat = 2.5
    private let timelineHours = 24
    private let minimumPastDays = -1
    private let maximumFutureDays = 7
    private let favoriteBroadcastType = "favorites"
    private let horizontalScrollLeadingAnchorID = "programGuideHorizontalLeadingAnchor"

    private var anchorTime: Date {
        anchorTimeValue
    }

    private var timelineStart: Date {
        timelineStartValue
    }

    private var timelineEnd: Date {
        timelineEndValue
    }

    private var programReloadRequest: ProgramReloadRequest? {
        guard isTabActive else { return nil }
        return ProgramReloadRequest(
            isCacheReady: manager.isCacheReady,
            services: manager.services,
            revision: manager.programRevision,
            start: timelineStart,
            end: timelineEnd
        )
    }

    private var timelineHeight: CGFloat {
        CGFloat(timelineHours * 60) * minuteHeight
    }

    private var contentWidth: CGFloat {
        timeRulerWidth + CGFloat(displayChannels.count) * channelColumnWidth
    }

    private var nowLineYOffset: CGFloat {
        let deltaMinutes = nowLineDate.timeIntervalSince(anchorTime) / 60.0
        return CGFloat(deltaMinutes) * minuteHeight
    }

    private var dateOffsets: [Int] {
        Array(
            stride(from: minimumPastDays * 24, through: maximumFutureDays * 24, by: timelineHours))
    }

    init(manager: ServerManager, playerState: PlayerState) {
        self.manager = manager
        self._playerState = State(initialValue: playerState)
        self._minuteHeight = State(initialValue: defaultMinuteHeight)
        let initialAnchorTime =
            ProgramGuideTimelineDateCalculator.anchorTime(for: Date(), calendar: .current)
        self._anchorTimeValue = State(initialValue: initialAnchorTime)
        let initialBounds = ProgramGuideTimelineDateCalculator.timelineBounds(
            anchorTime: initialAnchorTime,
            offsetHours: 0,
            timelineHours: timelineHours,
            calendar: .current
        )
        let initialTimelineStart = initialBounds.start
        let initialTimelineEnd = initialBounds.end
        self._timelineStartValue = State(initialValue: initialTimelineStart)
        self._timelineEndValue = State(initialValue: initialTimelineEnd)
        self._dateChipLabels = State(
            initialValue: Self.makeDateChipLabels(
                anchorTime: initialAnchorTime,
                calendar: .current,
                offsets: Array(stride(from: -24, through: 7 * 24, by: 24))
            )
        )
        self._viewportModel = State(
            initialValue: ProgramGuideViewportModel(
                visibleRange: ProgramGuideVisibleRange.make(
                    timelineStart: initialTimelineStart,
                    timelineEnd: initialTimelineEnd,
                    minuteHeight: defaultMinuteHeight,
                    verticalScrollOffset: 0,
                    viewportHeight: 600,
                    sectionHeaderHeight: sectionHeaderHeight
                )
            )
        )
    }

    var body: some View {
        GeometryReader { geo in
            mainView()
                #if os(macOS)
                    .isolatedScrollContent()
                #endif
                .safeAreaInset(edge: .top, spacing: 0) {
                    controlsView()
                }
                .onAppear {
                    viewportWidth = geo.size.width
                }
                .onChange(of: geo.size.width) { _, newValue in
                    viewportWidth = newValue
                }
                .onAppear {
                    guard !hasConfiguredInitialAppearance else { return }
                    hasConfiguredInitialAppearance = true
                    let currentDate = Date()
                    nowLineDate = currentDate
                    updateTimelineDates(for: currentDate)
                    updateVisibleRange()
                    if manager.hasFavoriteServices {
                        selectedBroadcastType = favoriteBroadcastType
                    }
                    updateDisplayChannels()
                }
                .programGuideTitle()
                .task(id: programReloadRequest) {
                    #if os(macOS)
                        // タブ復帰でもタスクが再開される。手動更新は常に再取得する。
                        if let loadedRequest, loadedRequest == programReloadRequest { return }
                    #endif
                    await reloadPrograms()
                }
                .onChange(of: manager.services) { _, _ in
                    guard isTabActive else { return }
                    if selectedBroadcastType == favoriteBroadcastType
                        && !manager.hasFavoriteServices
                    {
                        selectedBroadcastType = "all"
                    }
                }
                .onChange(of: timelineOffsetHours) { _, _ in
                    updateTimelineDates()
                    updateVisibleRange()
                }
                .onChange(of: selectedBroadcastType) { _, _ in
                    updateDisplayChannels()
                    horizontalScrollResetToken &+= 1
                }
                .onChange(of: calendar) { _, _ in
                    updateTimelineDates(for: nowLineDate, refreshDateChipLabels: true)
                    updateVisibleRange()
                }
                .task(id: isTabActive) {
                    guard isTabActive else { return }
                    await runCurrentTimeUpdates()
                }
                .programGuideRefreshable {
                    await reloadPrograms()
                }
        }
        .programGuidePlatformActions(
            isSearchSheetPresented: $isSearchSheetPresented,
            timelineOffsetHours: $timelineOffsetHours,
            onScrollToNow: {
                scrollToNow(animated: true)
            },
            onResetZoom: {
                guard minuteHeight != defaultMinuteHeight else { return }
                let previousTimelineHeight = CGFloat(timelineHours * 60) * minuteHeight
                let visibleContentY =
                    viewportModel.verticalOffset
                    + (viewportHeight - sectionHeaderHeight) / 2
                let anchorY = min(max(visibleContentY / previousTimelineHeight, 0), 1)
                let factor = defaultMinuteHeight / minuteHeight
                scaleTimeline(by: factor, around: UnitPoint(x: 0.5, y: anchorY))
            },
            selectedBroadcastType: $selectedBroadcastType,
            broadcastFilterOptions: broadcastFilterOptions,
            glassNamespace: glassNamespace
        )
        .sheet(
            isPresented: $isSearchSheetPresented,
            onDismiss: {
                if let pending = pendingProgramSelection {
                    pendingProgramSelection = nil
                    selectedProgram = pending
                }
            },
            content: {
                searchSheetView
            }
        )
        .onChange(of: isSearchSheetPresented) { _, newValue in
            if newValue {
                hasRestoredSearchScrollInCurrentPresentation = false
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard isTabActive, newPhase == .active else { return }
            Task { @MainActor in
                await refreshCurrentTime()
            }
        }
        .sheet(
            item: $selectedProgram,
            onDismiss: {
                guard shouldRestoreSearchSheetAfterProgramDismiss else { return }
                shouldRestoreSearchSheetAfterProgramDismiss = false
                Task { @MainActor in
                    await programGuideRestoreSearchSheetPresentation {
                        isSearchSheetPresented = true
                    }
                }
            },
            content: { selection in
                ProgramGuideProgramDetailSheetView(
                    selection: selection,
                    onClose: { selectedProgram = nil }
                )
            }
        )
    }

    @ViewBuilder
    private func mainView() -> some View {
        if isLoading && channels.isEmpty {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if displayChannels.isEmpty {
            ContentUnavailableView(
                "番組情報がありません",
                systemImage: "calendar",
                description: Text("番組情報があると、ここに表示されます")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView([.horizontal, .vertical]) {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                        Section {
                            gridSectionContent
                                .programGuideVerticalScale(
                                    currentMinuteHeight: minuteHeight,
                                    minuteHeightRange:
                                        minimumMinuteHeight...maximumMinuteHeight
                                ) { factor, anchor in
                                    scaleTimeline(by: factor, around: anchor)
                                }
                        } header: {
                            headerSectionContent
                        }
                    }
                    .programGuideHorizontalScrollController(horizontalScrollController)
                }
                .coordinateSpace(name: "guideScroll")
                .scrollPosition($scrollPosition)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .onScrollGeometryChange(for: CGFloat.self) { geo in
                    geo.containerSize.height
                } action: { _, new in
                    viewportHeight = new
                    updateVisibleRange()
                }
                .onScrollGeometryChange(for: CGFloat.self) { geo in
                    geo.contentOffset.x
                } action: { _, new in
                    viewportModel.updateHorizontalOffset(new, columnWidth: channelColumnWidth)
                }
                .onScrollGeometryChange(for: CGFloat.self) { geo in
                    geo.contentOffset.y + geo.contentInsets.top
                } action: { _, new in
                    updateVerticalOffset(new)
                }
                .task {
                    await scrollToCurrentTimeOnInitialDisplay()
                }
                .onChange(of: horizontalScrollResetToken) { _, _ in
                    resetHorizontalScrollPosition(proxy: proxy)
                }
                .background(Color.kiririnSystemBackground)
                .opacity(isInitialScrollReady ? 1 : 0)
            }
        }
    }

    @ViewBuilder
    private var headerSectionContent: some View {
        HStack(spacing: 0) {
            // 左上角：「時刻」ラベル（水平方向のみ固定、垂直方向は Sticky）
            Rectangle()
                .fill(Color.kiririnSecondarySystemBackground)
                .frame(width: timeRulerWidth, height: sectionHeaderHeight)
                .overlay {
                    Text("時刻").font(.caption).foregroundStyle(.secondary)
                }
                .overlay(alignment: .trailing) {
                    Rectangle().fill(Color.kiririnSeparator.opacity(0.6)).frame(width: 1)
                }
                .visualEffect { content, geometryProxy in
                    // 左端オーバースクロール時にルーラーが飛ばないよう x を 0 以下にクランプ
                    let scrollX = min(0, geometryProxy.frame(in: .named("guideScroll")).minX)
                    return content.offset(x: -scrollX)
                }
                .zIndex(3000)

            ProgramGuideChannelStack(
                channels: displayChannels,
                columnWidth: channelColumnWidth,
                viewportWidth: max(1, viewportWidth - timeRulerWidth),
                viewportModel: viewportModel
            ) { channel in
                ProgramGuideServiceHeader(
                    service: channel.service, manager: manager, playerState: playerState
                )
                .equatable()
                .frame(width: channelColumnWidth, height: sectionHeaderHeight, alignment: .leading)
                .background(Color.kiririnSecondarySystemBackground)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(Color.kiririnSeparator.opacity(0.6))
                        .frame(width: 1)
                }
            }
            // チャンネル数がビューポートを埋めない場合の右側余白
            Color.kiririnSecondarySystemBackground
                .frame(width: max(0, viewportWidth - contentWidth), height: sectionHeaderHeight)
        }
        .background(Color.kiririnSecondarySystemBackground)
    }

    @ViewBuilder
    private var gridSectionContent: some View {
        HStack(alignment: .top, spacing: 0) {
            // 時刻ルーラー（水平方向のみ固定、垂直方向はスクロール）
            timeRuler
                .id(horizontalScrollLeadingAnchorID)
                .visualEffect { content, geometryProxy in
                    let scrollX = min(0, geometryProxy.frame(in: .named("guideScroll")).minX)
                    return content.offset(x: -scrollX)
                }
                .zIndex(1500)

            ProgramGuideChannelGridView(
                channels: displayChannels,
                timelineStart: timelineStart,
                timelineEnd: timelineEnd,
                minuteHeight: minuteHeight,
                channelColumnWidth: channelColumnWidth,
                timelineHeight: timelineHeight,
                nowLineYOffset: nowLineYOffset,
                nowLineOpacity: timelineOffsetHours == 0 ? 1.0 : 0.5,
                nowLineWidth: max(viewportWidth, contentWidth) - timeRulerWidth,
                viewportModel: viewportModel,
                viewport: {
                    CGRect(
                        x: max(0, viewportModel.horizontalOffset),
                        y: max(0, viewportModel.verticalOffset),
                        width: max(1, viewportWidth - timeRulerWidth),
                        height: max(1, viewportHeight - sectionHeaderHeight))
                },
                scrollTo: { point in
                    scrollPosition.scrollTo(x: point.x, y: point.y)
                },
                selectedProgram: $selectedProgram
            )
        }
    }

    @ViewBuilder
    private func controlsView() -> some View {
        HStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(dateOffsets, id: \.self) { offset in
                            dateChipButton(for: offset)
                                .id(offset)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
                .frame(maxWidth: .infinity)
                .onChange(of: timelineOffsetHours) { _, new in
                    withAnimation { proxy.scrollTo(new, anchor: .center) }
                }
                .onAppear {
                    proxy.scrollTo(timelineOffsetHours, anchor: .center)
                }
            }

            #if os(iOS)
                Divider()
                    .padding(.vertical, 10)

                Picker("絞り込み", selection: $selectedBroadcastType) {
                    ForEach(broadcastFilterOptions, id: \.id) { option in
                        Text(option.name).tag(option.id)
                    }
                }
                .labelsHidden()
                .fixedSize()
                .padding(.horizontal, 8)
                .help("放送種別を絞り込む")

                programGuideCurrentTimeControl(timelineOffsetHours: timelineOffsetHours) {
                    if timelineOffsetHours != 0 {
                        timelineOffsetHours = 0
                    }
                    scrollToNow(animated: true)
                }
            #endif
        }
        .frame(height: sectionHeaderHeight)
        .background {
            if showsTabNavigation {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    #if os(iOS)
                        .ignoresSafeArea(.container, edges: .horizontal)
                    #endif
            } else {
                Color.clear
            }
        }
    }

    @ViewBuilder
    private func dateChipButton(for offset: Int) -> some View {
        let label = dateChipLabel(for: offset)
        let isSelected = timelineOffsetHours == offset

        Button {
            timelineOffsetHours = offset
        } label: {
            Text(label)
                .font(.subheadline)
                .fontWeight(isSelected ? .semibold : .regular)
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(
                    isSelected ? Color.primaryFill : Color.kiririnSecondarySystemBackground,
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help(label)
    }

    private func dateChipLabel(for offset: Int) -> String {
        dateChipLabels[offset] ?? ""
    }

    @MainActor
    private func runCurrentTimeUpdates() async {
        guard !Task.isCancelled else { return }
        await refreshCurrentTime()

        while !Task.isCancelled {
            let now = Date()
            let nextUpdate = nextMinuteBoundary(after: now)
            let sleepInterval = max(nextUpdate.timeIntervalSince(now), 0.001)
            let sleepNanoseconds = UInt64((sleepInterval * 1_000_000_000).rounded(.up))

            do {
                try await Task.sleep(nanoseconds: sleepNanoseconds)
            } catch {
                return
            }

            await refreshCurrentTime()
        }
    }

    @MainActor
    private func refreshCurrentTime(at date: Date = Date()) async {
        guard isTabActive, !Task.isCancelled else { return }
        nowLineDate = date

        let currentAnchorTime =
            ProgramGuideTimelineDateCalculator.anchorTime(for: date, calendar: calendar)
        if let lastAnchorTime, currentAnchorTime != lastAnchorTime {
            anchorTimeValue = currentAnchorTime
            self.lastAnchorTime = currentAnchorTime
            updateTimelineDates(refreshDateChipLabels: true)
            updateVisibleRange()
        } else if lastAnchorTime == nil {
            anchorTimeValue = currentAnchorTime
            lastAnchorTime = currentAnchorTime
        }
    }

    private func updateTimelineDates(
        for referenceDate: Date? = nil,
        refreshDateChipLabels: Bool = false
    ) {
        if let referenceDate {
            anchorTimeValue =
                ProgramGuideTimelineDateCalculator.anchorTime(
                    for: referenceDate,
                    calendar: calendar
                )
        }
        let bounds = ProgramGuideTimelineDateCalculator.timelineBounds(
            anchorTime: anchorTimeValue,
            offsetHours: timelineOffsetHours,
            timelineHours: timelineHours,
            calendar: calendar
        )
        let start = bounds.start
        timelineStartValue = start
        timelineEndValue = bounds.end
        if referenceDate != nil || refreshDateChipLabels {
            dateChipLabels = Self.makeDateChipLabels(
                anchorTime: anchorTimeValue,
                calendar: calendar,
                offsets: dateOffsets
            )
        }
        lastAnchorTime = anchorTimeValue
    }

    private static func makeDateChipLabels(
        anchorTime: Date,
        calendar: Calendar,
        offsets: [Int]
    ) -> [Int: String] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "M/d (EEE)"
        return Dictionary(
            uniqueKeysWithValues: offsets.map { offset in
                let date =
                    calendar.date(byAdding: .hour, value: offset, to: anchorTime) ?? anchorTime
                let dateText = formatter.string(from: date)
                let label: String
                switch offset / 24 {
                case -1: label = "昨日 \(dateText)"
                case 0: label = "今日 \(dateText)"
                case 1: label = "明日 \(dateText)"
                default: label = dateText
                }
                return (offset, label)
            })
    }

    private func nextMinuteBoundary(after date: Date) -> Date {
        calendar.dateInterval(of: .minute, for: date)?.end ?? date.addingTimeInterval(60)
    }

    private func scrollToNow(animated: Bool) {
        let now = Date()
        let hourStart = calendar.dateInterval(of: .hour, for: now)?.start ?? now

        if hourStart >= timelineStart && hourStart < timelineEnd {
            let requestedY = yOffset(for: hourStart) - sectionHeaderHeight - 12
            let maximumY = max(
                0, sectionHeaderHeight + timelineHeight - viewportHeight)
            let targetY = min(max(0, requestedY), maximumY)
            scrollToVerticalOffset(targetY, animated: animated)
        } else {
            scrollToVerticalOffset(0, animated: animated)
        }
    }

    private func scrollToVerticalOffset(_ offset: CGFloat, animated: Bool) {
        #if os(macOS)
            let nativeOffset = max(offset - sectionHeaderHeight, 0)
            updateVerticalOffset(nativeOffset)
            horizontalScrollController.scrollTo(
                verticalOffset: nativeOffset,
                animated: animated
            )
        #else
            updateVerticalOffset(offset)
            let maximumHorizontalOffset = max(contentWidth - viewportWidth, 0)
            let horizontalOffset = min(
                max(viewportModel.horizontalOffset, 0),
                maximumHorizontalOffset
            )
            let updateScrollPosition = {
                if maximumHorizontalOffset > 0 {
                    scrollPosition.scrollTo(x: horizontalOffset, y: offset)
                } else {
                    scrollPosition.scrollTo(y: offset)
                }
            }
            if animated {
                withAnimation { updateScrollPosition() }
            } else {
                updateScrollPosition()
            }
        #endif
    }

    @MainActor
    private func scrollToCurrentTimeOnInitialDisplay() async {
        guard !hasScrolledToCurrentTimeOnInitialDisplay else {
            isInitialScrollReady = true
            return
        }

        do {
            try await Task.sleep(for: .milliseconds(100))
        } catch {
            return
        }

        guard !Task.isCancelled, !hasScrolledToCurrentTimeOnInitialDisplay else { return }
        hasScrolledToCurrentTimeOnInitialDisplay = true
        scrollToNow(animated: false)
        await Task.yield()
        isInitialScrollReady = true
    }

    private func resetHorizontalScrollPosition(proxy: ScrollViewProxy) {
        #if os(iOS)
            // 先頭の描画範囲を超える距離をアニメーションすると、途中の列が空白になる。
            horizontalScrollController.scrollToLeading(
                animated: abs(viewportModel.horizontalOffset) <= channelColumnWidth
            )
        #else
            viewportModel.updateHorizontalOffset(0, columnWidth: channelColumnWidth)
            withAnimation {
                proxy.scrollTo(horizontalScrollLeadingAnchorID)
            }
        #endif
    }

    private func scaleTimeline(by factor: CGFloat, around anchor: UnitPoint) {
        let previousMinuteHeight = minuteHeight
        let updatedMinuteHeight = min(
            max(previousMinuteHeight * factor, minimumMinuteHeight), maximumMinuteHeight)
        guard updatedMinuteHeight != previousMinuteHeight else { return }

        let previousTimelineHeight = CGFloat(timelineHours * 60) * previousMinuteHeight
        let anchoredTimelineY = min(
            max(previousTimelineHeight * anchor.y, 0),
            previousTimelineHeight
        )
        let anchorViewportY = min(
            max(
                sectionHeaderHeight + anchoredTimelineY
                    - viewportModel.verticalOffset,
                sectionHeaderHeight
            ),
            viewportHeight
        )
        let scale = updatedMinuteHeight / previousMinuteHeight
        let updatedTimelineHeight = CGFloat(timelineHours * 60) * updatedMinuteHeight
        let maximumVerticalOffset = max(
            sectionHeaderHeight + updatedTimelineHeight - viewportHeight,
            0
        )
        let updatedVerticalOffset = min(
            max(sectionHeaderHeight + anchoredTimelineY * scale - anchorViewportY, 0),
            maximumVerticalOffset
        )

        minuteHeight = updatedMinuteHeight
        updateVerticalOffset(updatedVerticalOffset)
        updateVisibleRange()

        let maximumHorizontalOffset = max(contentWidth - viewportWidth, 0)
        let horizontalOffset = min(
            max(viewportModel.horizontalOffset, 0),
            maximumHorizontalOffset
        )
        if maximumHorizontalOffset > 0 {
            scrollPosition = ScrollPosition(x: horizontalOffset, y: updatedVerticalOffset)
        } else {
            scrollPosition = ScrollPosition(y: updatedVerticalOffset)
        }
    }

    private func updateVerticalOffset(_ offset: CGFloat) {
        viewportModel.updateVerticalOffset(
            offset,
            timelineStart: timelineStart,
            timelineEnd: timelineEnd,
            minuteHeight: minuteHeight,
            viewportHeight: viewportHeight,
            sectionHeaderHeight: sectionHeaderHeight
        )
    }

    private func updateVisibleRange() {
        viewportModel.updateVisibleRange(
            timelineStart: timelineStart,
            timelineEnd: timelineEnd,
            minuteHeight: minuteHeight,
            viewportHeight: viewportHeight,
            sectionHeaderHeight: sectionHeaderHeight
        )
    }

    private func updateDisplayChannels() {
        var updatedChannels: [GuideChannel]
        switch selectedBroadcastType {
        case "all":
            updatedChannels = channels
        case favoriteBroadcastType:
            updatedChannels = channels.filter { manager.isFavorite($0.service) }
        default:
            updatedChannels = channels.filter {
                ($0.service.channel?.type ?? "その他") == selectedBroadcastType
            }
        }

        // サーバー切断等でお気に入りチャンネルの番組が取得できない場合は「すべて」にフォールバック
        if updatedChannels.isEmpty && selectedBroadcastType == favoriteBroadcastType
            && hasAttemptedLoad
        {
            selectedBroadcastType = "all"
            updatedChannels = channels
        }
        if displayChannels != updatedChannels {
            displayChannels = updatedChannels
        }
    }

    @ViewBuilder
    private var searchSheetView: some View {
        ProgramGuideSearchSheetView(
            manager: manager,
            sheetSearchText: $sheetSearchText,
            searchQueryResults: $searchQueryResults,
            searchScrollRestoreID: $searchScrollRestoreID,
            shouldRestoreSearchScrollOnNextPresentation:
                $shouldRestoreSearchScrollOnNextPresentation,
            hasRestoredSearchScrollInCurrentPresentation:
                $hasRestoredSearchScrollInCurrentPresentation,
            searchFieldFocused: $isSearchFieldFocused,
            onSelectResult: { result in
                searchScrollRestoreID = result.id
                closeSearchSheet(
                    selecting: ProgramSelection(program: result.program, service: result.service)
                )
            },
            onClose: {
                closeSearchSheet()
            }
        )
    }

    private func closeSearchSheet(selecting selection: ProgramSelection? = nil) {
        pendingProgramSelection = selection
        shouldRestoreSearchSheetAfterProgramDismiss = (selection != nil)
        shouldRestoreSearchScrollOnNextPresentation = (selection != nil)
        isSearchFieldFocused = false
        Task { @MainActor in
            #if os(iOS)
                try? await Task.sleep(nanoseconds: 120_000_000)
            #endif
            isSearchSheetPresented = false
        }
    }

    private var timeRuler: some View {
        let markers = timeMarkers()

        // 48行だけなので、拡大縮小後に古い行高を保持するLazy Stackを使わない。
        return VStack(spacing: 0) {
            ForEach(markers, id: \.self) { mark in
                let isHour = calendar.component(.minute, from: mark) == 0

                ZStack(alignment: .topLeading) {
                    Rectangle()
                        .fill(Color.kiririnSeparator.opacity(isHour ? 0.65 : 0.3))
                        .frame(height: 1)

                    if isHour {
                        VStack(alignment: .center, spacing: 0) {
                            Text(Self.hourFormatter.string(from: mark))
                                .font(.title3)
                                .fontWeight(.bold)
                                .monospacedDigit()
                            Text("時")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.leading, 8)
                        .padding(.top, 4)
                    }
                }
                .frame(width: timeRulerWidth, height: 30 * minuteHeight, alignment: .topLeading)
                .background(Color.kiririnSecondarySystemBackground)
            }
        }
    }

    private var broadcastFilterOptions: [(id: String, name: String)] {
        let types = Set(channels.map { $0.service.channel?.type ?? "その他" })
        let ordered = ["GR", "BS", "CS", "SKY", "CATV"]
        let sortedTypes = types.sorted { lhs, rhs in
            let li = ordered.firstIndex(of: lhs) ?? ordered.count
            let ri = ordered.firstIndex(of: rhs) ?? ordered.count
            if li != ri { return li < ri }
            return lhs < rhs
        }

        var options: [(id: String, name: String)] = []
        if manager.hasFavoriteServices || selectedBroadcastType == favoriteBroadcastType {
            options.append((favoriteBroadcastType, "お気に入り"))
        }
        options.append(("all", "すべて"))
        options.append(contentsOf: sortedTypes.map { ($0, broadcastTypeDisplayName($0)) })
        return options
    }

    private func reloadPrograms() async {
        guard !Task.isCancelled else { return }
        reloadGeneration &+= 1
        let generation = reloadGeneration
        guard let request = programReloadRequest else {
            isLoading = false
            return
        }
        #if os(macOS)
            loadedRequest = nil
        #endif
        guard request.isCacheReady else {
            isLoading = false
            if !channels.isEmpty { channels = [] }
            updateDisplayChannels()
            return
        }

        isLoading = true
        defer {
            if generation == reloadGeneration { isLoading = false }
        }

        // GRDB の async read: バックグラウンドスレッドで実行され主アクターは解放される
        let fetchedPrograms = await manager.fetchCachedPrograms(
            from: request.start, until: request.end
        )
        guard !Task.isCancelled, generation == reloadGeneration,
            request == programReloadRequest
        else { return }

        // ソート・辞書構築・重複除去は CPU を消費するため主アクターから切り離して実行
        let buildTask = Task.detached(priority: .userInitiated) {
            Self.buildChannels(
                services: request.services,
                programs: fetchedPrograms,
                timelineStart: request.start,
                timelineEnd: request.end
            )
        }
        let result = await withTaskCancellationHandler {
            await buildTask.value
        } onCancel: {
            buildTask.cancel()
        }
        guard !Task.isCancelled, generation == reloadGeneration,
            request == programReloadRequest
        else { return }

        #if os(macOS)
            if !fetchedPrograms.isEmpty, !result.isEmpty { loadedRequest = request }
        #endif
        hasAttemptedLoad = true
        if channels != result { channels = result }
        updateDisplayChannels()
    }

    /// ソート・グルーピング・重複除去をメインアクター外で行うための純粋な変換関数。
    /// 引数はすべて Sendable な値型のため Task.detached から安全に呼び出せる。
    private nonisolated static func buildChannels(
        services: [TVService],
        programs: [Program],
        timelineStart: Date,
        timelineEnd: Date
    ) -> [GuideChannel] {
        guard !Task.isCancelled else { return [] }
        let typeOrder = ["GR", "BS", "CS", "SKY"]
        guard
            let sorted = try? services.sorted(by: { lhs, rhs in
                try Task.checkCancellation()
                let lhsFavorite = lhs.favoritedAt != nil
                let rhsFavorite = rhs.favoritedAt != nil
                if lhsFavorite != rhsFavorite { return lhsFavorite }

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
            })
        else { return [] }

        guard
            let servicePairs = try? sorted.map({ service in
                try Task.checkCancellation()
                return ("\(service.networkId)-\(service.serviceId)", service)
            })
        else { return [] }
        let serviceByKey = Dictionary(uniqueKeysWithValues: servicePairs)
        var groupedPrograms: [String: [Program]] = [:]

        for program in programs {
            guard !Task.isCancelled else { return [] }
            let trimmedName = program.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedName.isEmpty { continue }
            let key = "\(program.networkId)-\(program.serviceId)"
            guard serviceByKey[key] != nil else { continue }
            // タイムライン重複チェック（インライン展開）
            let clipStart = max(program.startAt, timelineStart)
            let clipEnd = min(
                program.endAt > program.startAt ? program.endAt : timelineEnd, timelineEnd)
            guard clipEnd > clipStart else { continue }
            groupedPrograms[key, default: []].append(program)
        }

        struct MainServiceGroupKey: Hashable {
            let networkId: Int
            let remoteControlKeyId: Int?
        }

        struct BroadcasterKey: Hashable {
            let networkId: Int
            let broadcasterId: Int
        }

        struct ProgramOverlapKey: Hashable {
            let startAt: Date
            let endAt: Date
            let name: String
        }

        var mainServiceIDByGroup: [MainServiceGroupKey: Int] = [:]
        for service in sorted {
            guard !Task.isCancelled else { return [] }
            let groupKey = MainServiceGroupKey(
                networkId: service.networkId,
                remoteControlKeyId: service.remoteControlKeyId
            )
            if let currentMainServiceID = mainServiceIDByGroup[groupKey] {
                mainServiceIDByGroup[groupKey] = min(
                    currentMainServiceID, service.serviceId)
            } else {
                mainServiceIDByGroup[groupKey] = service.serviceId
            }
        }

        // 各物理放送局のメインサービス番組を収集（サブチャンネル重複フィルタ用）
        var mainProgramKeysByBroadcaster: [BroadcasterKey: Set<ProgramOverlapKey>] = [:]
        for service in sorted {
            guard !Task.isCancelled else { return [] }
            let groupKey = MainServiceGroupKey(
                networkId: service.networkId,
                remoteControlKeyId: service.remoteControlKeyId
            )
            guard mainServiceIDByGroup[groupKey] == service.serviceId else {
                continue
            }

            let broadcasterKey = BroadcasterKey(
                networkId: service.networkId,
                broadcasterId: service.remoteControlKeyId ?? service.serviceId
            )
            let serviceKey = "\(service.networkId)-\(service.serviceId)"
            var keys: Set<ProgramOverlapKey> = []
            for program in groupedPrograms[serviceKey, default: []] {
                guard !Task.isCancelled else { return [] }
                keys.insert(
                    ProgramOverlapKey(
                        startAt: program.startAt, endAt: program.endAt, name: program.name))
            }
            mainProgramKeysByBroadcaster[broadcasterKey] = keys
        }

        var result: [GuideChannel] = []
        for service in sorted {
            guard !Task.isCancelled else { return [] }
            let key = "\(service.networkId)-\(service.serviceId)"
            let groupKey = MainServiceGroupKey(
                networkId: service.networkId,
                remoteControlKeyId: service.remoteControlKeyId
            )
            let broadcasterKey = BroadcasterKey(
                networkId: service.networkId,
                broadcasterId: service.remoteControlKeyId ?? service.serviceId
            )
            let isMain = mainServiceIDByGroup[groupKey] == service.serviceId

            guard
                var grouped = try? groupedPrograms[key, default: []].sorted(by: {
                    try Task.checkCancellation()
                    return $0.startAt != $1.startAt ? $0.startAt < $1.startAt : $0.name < $1.name
                })
            else { return [] }

            if !isMain, let mainProgramKeys = mainProgramKeysByBroadcaster[broadcasterKey] {
                var uniquePrograms: [Program] = []
                for sub in grouped {
                    guard !Task.isCancelled else { return [] }
                    if !mainProgramKeys.contains(
                        ProgramOverlapKey(startAt: sub.startAt, endAt: sub.endAt, name: sub.name))
                    {
                        uniquePrograms.append(sub)
                    }
                }
                grouped = uniquePrograms
            }

            guard !grouped.isEmpty else { continue }
            result.append(GuideChannel(id: key, service: service, programs: grouped))
        }
        guard !Task.isCancelled else { return [] }
        return result
    }

    private func yOffset(for date: Date) -> CGFloat {
        CGFloat(date.timeIntervalSince(timelineStart) / 60.0) * minuteHeight
    }

    private func timeMarkers() -> [Date] {
        var markers: [Date] = []
        let calendar = Calendar(identifier: .gregorian)
        var cursor = timelineStart
        while cursor < timelineEnd {
            markers.append(cursor)
            cursor =
                calendar.date(byAdding: .minute, value: 30, to: cursor)
                ?? timelineEnd.addingTimeInterval(1)
        }
        return markers
    }

    private func broadcastTypeDisplayName(_ type: String) -> String {
        switch type {
        case "all": return "すべて"
        case favoriteBroadcastType: return "お気に入り"
        case "GR": return "地デジ"
        case "BS": return "BS"
        case "CS": return "CS"
        case "SKY": return "SKY"
        case "CATV": return "CATV"
        default: return type
        }
    }

    private static let hourFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = "HH"
        return formatter
    }()

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = "M/d(EEE)"
        return formatter
    }()

}

private struct ProgramGuideServiceHeader: View, Equatable {
    let service: TVService
    let manager: ServerManager
    let playerState: PlayerState
    @State private var serviceSelectionForPlayback: TVService?
    #if os(macOS)
        @Environment(AppModel.self) private var appModel
    #endif

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.service.contentSnapshot == rhs.service.contentSnapshot
            && lhs.manager === rhs.manager && lhs.playerState === rhs.playerState
    }

    private var programGuideOpenWindowAction: ((Playable) -> Void)? {
        #if os(macOS)
            { playable in appModel.openRequestCoordinator.openPlayable(playable) }
        #else
            nil
        #endif
    }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                Task { await playService() }
            } label: {
                HStack(spacing: 8) {
                    programGuideServiceLogo(for: service, manager: manager)
                    Text(service.name)
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                        .serviceOpenLinkContextMenu(for: service)

                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .playbackServerSelectionDialog(
                service: service,
                selectedService: $serviceSelectionForPlayback,
                manager: manager,
                onSelect: { candidate in
                    Task { await playCandidate(candidate) }
                }
            )

            favoriteButton
        }
        .padding(.leading, 10)
        #if os(macOS)
            .padding(.trailing, 10)
        #endif
    }

    @ViewBuilder
    private var favoriteButton: some View {
        let isFavorite = manager.isFavorite(service)

        Button {
            Task { await manager.toggleFavorite(service) }
        } label: {
            Image(systemName: isFavorite ? "star.fill" : "star")
                .imageScale(.medium)
                .foregroundStyle(isFavorite ? Color.favorite : .secondary)
                #if os(iOS)
                    .frame(width: 44, height: 44)
                #else
                    .frame(width: 24, height: 24)
                #endif
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isFavorite ? "お気に入り解除" : "お気に入り追加")
        .help(isFavorite ? "お気に入り解除" : "お気に入り追加")
    }

    private func playService() async {
        let candidates = manager.playbackCandidates(for: service)
        if candidates.count > 1 {
            serviceSelectionForPlayback = service
            return
        }
        await playCandidate(candidates.first ?? service)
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
        programGuideStartPlayback(
            playable,
            playerState: playerState,
            openWindow: programGuideOpenWindowAction
        )
    }
}
