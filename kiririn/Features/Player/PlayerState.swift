import Accessibility
import Foundation
import ImageIO
import KirinoPlayer
import KppxKit
import Logging
import OrderedCollections
import SwiftUI
import VLCKit
import VLCKitAssets

#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

nonisolated enum PlayerMode: Sendable {
    case expanded
    case mini
    case fullscreen
}

nonisolated struct PlayerAudioTrack: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let channels: Int
    let isDualMono: Bool
}

nonisolated struct PlayerVideoTrack: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
}

// VLCAudioStereoMode libvlc_audio_output_stereomode_t
nonisolated enum PlayerAudioStereoMode: Int, CaseIterable, Identifiable, Hashable, Sendable {
    case unset = 0
    case stereo = 1
    case reverseStereo = 2
    case left = 3
    case right = 4
    case dolbySurround = 5
    case mono = 7

    var id: Int { rawValue }

    var displayName: String {
        switch self {
        case .unset: return "自動"
        case .stereo: return "ステレオ"
        case .reverseStereo: return "反転ステレオ"
        case .left: return "左チャンネルのみ"
        case .right: return "右チャンネルのみ"
        case .dolbySurround: return "ドルビーサラウンド"
        case .mono: return "モノラル"
        }
    }

    init(vlcMode: VLCMediaPlayer.AudioStereoMode) {
        if let mapped = Self(rawValue: Int(vlcMode.rawValue)) {
            self = mapped
        } else {
            self = .unset
        }
    }

    var vlcMode: VLCMediaPlayer.AudioStereoMode {
        VLCMediaPlayer.AudioStereoMode(rawValue: .init(rawValue)) ?? .unset
    }
}

// VLCAudioMixMode libvlc_audio_output_mixmode_t
nonisolated enum PlayerAudioMixMode: Int, CaseIterable, Identifiable, Hashable, Sendable {
    case unset = 0
    case stereo = 1
    case binaural = 2
    case surround4Point0 = 3
    case surround5Point1 = 4
    case surround7Point1 = 5

    var id: Int { rawValue }

    var displayName: String {
        switch self {
        case .unset: return "自動"
        case .stereo: return "ステレオ"
        case .binaural: return "仮想サラウンド"
        case .surround4Point0: return "4.0サラウンド"
        case .surround5Point1: return "5.1サラウンド"
        case .surround7Point1: return "7.1サラウンド"
        }
    }

    init(vlcMode: VLCMediaPlayer.AudioMixMode) {
        if let mapped = Self(rawValue: Int(vlcMode.rawValue)) {
            self = mapped
        } else {
            self = .unset
        }
    }

    var vlcMode: VLCMediaPlayer.AudioMixMode {
        VLCMediaPlayer.AudioMixMode(rawValue: .init(rawValue)) ?? .modeUnset
    }
}

nonisolated struct PlayerPlaybackStatus: Sendable, Codable, Equatable {
    var playerID: String?
    var playableID: String?
    var isPlaying: Bool
    var time: Double
    var position: Float
    var bytePosition: Float = 0
    var rate: Float = 1.0
}

nonisolated private enum ArtworkPayload: Sendable {
    case fileURL(String)
    case data(Data, description: String)

    var logDescription: String {
        switch self {
        case .fileURL(let value):
            return value
        case .data(_, let description):
            return description
        }
    }
}

private final class VLCLogForwarder: NSObject, VLCLogging {
    var level: VLCLogLevel = .debug

    private let logger: Logger

    override init() {
        self.logger = Logger(label: "PlayerState.VLC")
        super.init()
    }

    func handleMessage(
        _ message: String,
        logLevel: VLCLogLevel,
        context: VLCLogContext?
    ) {
        let trimmedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedMessage.isEmpty else { return }

        let metadata = metadata(context: context)
        let fullMessage = formattedMessage(message: trimmedMessage, context: context)

        logToSwiftLog(message: fullMessage, level: logLevel, metadata: metadata)
    }

    private func logToSwiftLog(message: String, level: VLCLogLevel, metadata: Logger.Metadata) {
        switch level {
        case .error:
            logger.error("\(message)", metadata: metadata)
        case .warning:
            logger.warning("\(message)", metadata: metadata)
        case .info:
            logger.info("\(message)", metadata: metadata)
        default:
            #if false
                logger.debug("\(message)", metadata: metadata)
            #endif
        }
    }

    private func formattedMessage(message: String, context: VLCLogContext?) -> String {
        guard let context else { return message }

        var components: [String] = []
        if !context.module.isEmpty {
            components.append(context.module)
        }
        if !context.objectType.isEmpty {
            components.append(context.objectType)
        }

        if components.isEmpty {
            return message
        }
        return "[\(components.joined(separator: "/"))] \(message)"
    }

    private func metadata(context: VLCLogContext?) -> Logger.Metadata {
        guard let context else { return [:] }

        var metadata: Logger.Metadata = [
            "vlc.object_id": .stringConvertible(context.objectId),
            "vlc.thread_id": .stringConvertible(context.threadId),
        ]
        if !context.module.isEmpty {
            metadata["vlc.module"] = .string(context.module)
        }
        if !context.objectType.isEmpty {
            metadata["vlc.object_type"] = .string(context.objectType)
        }
        if let header = context.header, !header.isEmpty {
            metadata["vlc.header"] = .string(header)
        }
        if let file = context.file, !file.isEmpty {
            metadata["vlc.file"] = .string(file)
        }
        if context.line >= 0 {
            metadata["vlc.line"] = .stringConvertible(context.line)
        }
        if let function = context.function, !function.isEmpty {
            metadata["vlc.function"] = .string(function)
        }
        return metadata
    }
}

private actor VLCMediaPlayerTeardown {
    private var player: VLCMediaPlayer?

    init(player: VLCMediaPlayer) {
        self.player = player
    }

    func stopAndRelease(wasRecording: Bool) {
        player?.stop()
        if wasRecording {
            player?.stopRecording()
        }
        player?.delegate = nil
        player = nil
    }
}

private actor SecurityScopedResourceAccess {
    private var activeURL: URL?

    func startAccessing(_ url: URL) -> Bool {
        if activeURL == url {
            return true
        }
        if let activeURL {
            self.activeURL = nil
            activeURL.stopAccessingSecurityScopedResource()
        }

        guard url.startAccessingSecurityScopedResource() else { return false }
        activeURL = url
        return true
    }

    func stopAccessing() {
        guard let activeURL else { return }
        self.activeURL = nil
        activeURL.stopAccessingSecurityScopedResource()
    }
}

@MainActor
@Observable
final class PlayerState: NSObject, VLCMediaPlayerDelegate, VLCMediaDelegate {
    let id: String = UUID().uuidString
    weak var manager: ServerManager?
    var cacheStore: CacheStore?
    var currentPlayable: Playable?
    var nextProgram: Program?
    var mode: PlayerMode = .expanded {
        didSet {
            dataBroadcastSession?.isTextInputEnabled = allowsDataBroadcastPresentation
        }
    }
    var player: VLCMediaPlayer?
    @ObservationIgnored private var vlcAudioOutputUpdater: VLCAudioOutputUpdater?
    @ObservationIgnored private let crashReporter = PlaybackCrashReporter()
    @ObservationIgnored private var crashContextTask: Task<Void, Never>?
    private(set) var kirinoEngine: PlaybackSession? {
        didSet {
            guard oldValue !== kirinoEngine else { return }
            crashContextTask?.cancel()
            crashContextTask = nil
            if kirinoEngine == nil { crashReporter.end() }
            kirinoInputIsFinite = false
            resetCommercialBreakNotice()
            kirinoCommercialSkipAvailable = false
            kirinoCommercialSkipConfigurationTask = nil
            commercialSkipOperation = nil
            kirinoAudioSelectionAvailable = false
            submittedKirinoAudioOutput = .direct
        }
    }
    var hasActivePlaybackEngine: Bool {
        player != nil || kirinoEngine != nil || (selectedKirinoForSession && currentPlayable != nil)
    }
    var canTogglePlayPause: Bool {
        kirinoPlaybackState != .failed && !(kirinoDVR?.isTransitioning ?? false)
    }
    var isPlaybackSeekable: Bool {
        (kirinoDVR?.canSeek ?? false)
            || (kirinoIsPrepared ? kirinoCanSeek : player?.isSeekable == true)
    }
    var canSeekByTime: Bool {
        if isDVRMode { return kirinoDVR?.canSeek == true }
        if selectedKirinoForSession {
            return kirinoIsPrepared && canTogglePlayPause
                && kirinoPositionTraits.canSeekByTime
        }
        return player?.isSeekable == true
    }
    var canRewindPlayback: Bool { canSeekByTime || kirinoDVR?.canEnter == true }
    enum CommercialSkipControl {
        case skip, skipping, undo, undoing
    }

    var commercialSkipControl: CommercialSkipControl? {
        guard supportsCommercialSkip else { return nil }
        switch commercialSkipOperation {
        case .skip: return .skipping
        case .undo: return .undoing
        case nil: return hasCommercialSkipUndo ? .undo : .skip
        }
    }

    var isSkippingRecommendedCommercial: Bool {
        supportsCommercialSkip
            && commercialSkipOperation == .skip(recommendationRevision: commercialSkipSeekRevision)
    }

    var isUndoingCommercialSkipInNotice: Bool {
        commercialSkipOperation == .undo(noticeRevision: commercialSkipSeekRevision)
    }

    private var supportsCommercialSkip: Bool {
        isCommercialSkipEnabled && kirinoCommercialSkipAvailable && !usesBufferedPlayback
    }
    private var canRunCommercialSkipOperation: Bool {
        supportsCommercialSkip && commercialSkipOperation == nil && canTogglePlayPause
            && !isScrubbing
    }
    var canSkipCommercial: Bool {
        guard canRunCommercialSkipOperation else { return false }
        switch kirinoPlaybackState {
        case .ready, .playing, .buffering, .paused:
            return true
        default:
            return false
        }
    }
    var canSkipRecommendedCommercial: Bool {
        canSkipCommercial && commercialBreakNotice.canSkip(at: .now)
            && dataBroadcastSession?.inputRequest == nil
    }
    var canUndoCommercialSkip: Bool {
        hasCommercialSkipUndo
            && (canSkipCommercial
                || (canRunCommercialSkipOperation && kirinoPlaybackState == .ended))
    }
    var canUndoCommercialSkipFromNotice: Bool {
        canUndoCommercialSkip && commercialBreakNotice.undoInNotice != nil
            && dataBroadcastSession?.inputRequest == nil
    }
    var showsPlaybackRewindControl: Bool {
        showsPlaybackTimeline
            || (kirinoIsPrepared && kirinoDVRSettings?.isEnabled == true
                && kirinoLiveSession != nil)
    }
    var isDVRMode: Bool { kirinoDVR?.isDVRMode == true }
    var usesBufferedPlayback: Bool { kirinoDVR?.usesBufferedPlayback == true }
    var showsReturnToLive: Bool { kirinoDVR?.showsReturnToLive == true }
    var canPreservePlaybackDelay: Bool { canCatchUpToLive }
    var canCatchUpToLive: Bool { kirinoDVR?.canCatchUp == true && canTogglePlayPause }
    var canReturnToLive: Bool { showsReturnToLive && !(kirinoDVR?.isTransitioning ?? true) }
    var isCatchingUpToLive: Bool { kirinoDVR?.mode == .catchingUp }
    var playbackTimelineTime: Double { isDVRMode ? kirinoDVR?.time ?? 0 : playbackStatus.time }
    var playbackTimelineDuration: Double {
        isDVRMode ? kirinoDVR?.duration ?? 0 : currentPlayable?.length ?? 0
    }
    var hasPlaybackTimelineDuration: Bool {
        isDVRMode ? kirinoDVR?.hasDuration == true : (currentPlayable?.length ?? 0) > 0
    }
    var playbackTimelineProgress: Double {
        isDVRMode ? kirinoDVR?.progress ?? 0 : Double(playbackStatus.position)
    }
    var dvrErrorAlert: PlayerDVRErrorPresentation.Alert? { kirinoDVR?.errorAlert }
    var operationErrorMessage: String? {
        let messages = [recordingErrorMessage, dvrErrorAlert?.message].compactMap { $0 }
        return messages.isEmpty ? nil : messages.joined(separator: "\n")
    }
    var operationErrorTitle: String { dvrErrorAlert == nil ? "録画エラー" : "DVRエラー" }
    func clearOperationError() {
        recordingErrorMessage = nil
        kirinoDVR?.errorAlert = nil
    }
    private var kirinoDVR: PlayerDVRController?
    var showsPlaybackTimeline: Bool {
        isDVRMode || isPlaybackSeekable
            || (kirinoPositionTraits.isPreparing && currentPlayable?.isSeekable == true)
    }
    var supportsPlayerVolume: Bool { true }
    var supportsVLCPlaybackOptions: Bool { !selectedKirinoForSession }
    var supportsRecording: Bool {
        !selectedKirinoForSession || kirinoRecordingAvailable || nativeRecordingTask != nil
    }
    var canToggleRecording: Bool {
        guard supportsRecording, !isRecordingTransitioning else { return false }
        if isRecording { return true }
        return isPlaying
            && (!selectedKirinoForSession
                || (kirinoDVR?.canRecord == true && kirinoDVR?.isTransitioning == false))
    }
    var showsDVRReceptionRecovery: Bool {
        guard let availability = kirinoDVR?.recordingAvailability else { return false }
        if case .requiresRecovery = availability { return true }
        return false
    }
    var canRestartDVRReception: Bool {
        nativeRecordingTask == nil && !isRecordingTransitioning
            && kirinoDVR?.canRestartReception == true
    }
    var requiresDVRInputReload: Bool {
        kirinoDVR?.recordingAvailability == .blocked(.inputRecreationRequired)
    }
    var recordingActionHelp: String {
        if isRecording { return "録画を停止" }
        if let availability = kirinoDVR?.recordingAvailability,
            let message = PlayerDVRErrorPresentation.message(for: availability)
        {
            return message
        }
        return "録画を開始"
    }
    func requestDVRReceptionRestart() {
        guard canRestartDVRReception else { return }
        recordingErrorMessage = nil
        kirinoDVR?.requestReceptionRestart()
    }
    func restartDVRReception() {
        guard canRestartDVRReception else { return }
        clearOperationError()
        kirinoDVR?.restartReception()
    }
    var recordingErrorMessage: String?
    private var kirinoLiveSession: KirinoLiveSession?
    private var kirinoDVRSettings: PlayerDVRSettings?
    private var kirinoRecordingAvailable = false
    private var isRecordingTransitioning = false
    private var nativeRecordingStartTask: Task<TSWriteJob?, Never>?
    private var nativeRecordingTask: Task<Void, Never>?
    private var nativeRecordingFinishTask: Task<Void, Never>?
    private var nativeRecordingID: UUID?
    private var kirinoEventTask: Task<Void, Never>?
    private var kirinoInformationTask: Task<Void, Never>?
    private var kirinoCommandTask: Task<Void, Never>?
    private var selectedKirinoForSession = false
    private var kirinoPlaybackState: PlaybackState?
    private var kirinoIsPrepared = false
    private var kirinoInputIsFinite = false
    private var kirinoPosition: PlaybackPositionSnapshot? {
        didSet { setIfChanged(\.kirinoPositionTraits, KirinoPositionTraits(kirinoPosition)) }
    }
    private var kirinoPositionTraits = KirinoPositionTraits(nil)
    private var kirinoCanSeek: Bool { kirinoPositionTraits.canSeekByFraction }
    private var kirinoCanRestorePosition: Bool { canTogglePlayPause && kirinoCanSeek }

    /// `kirinoPosition`は再生中に毎秒変わる。操作の可否を決める値だけを取り出し、
    /// 画面にはこちらを読ませる。
    private struct KirinoPositionTraits: Equatable {
        let isPreparing: Bool
        let canSeekByTime: Bool
        let canSeekByFraction: Bool

        init(_ position: PlaybackPositionSnapshot?) {
            isPreparing = position?.state == .preparing
            canSeekByTime = position?.seekCapabilities.elapsed == .available
            canSeekByFraction = position?.seekCapabilities.byteFraction == .available
        }
    }
    private struct KirinoProgramContent {
        let present: PlayableProgramOverride
        let following: Program?
    }
    private var kirinoProgramPresentation = PlayerProgramPresentation<KirinoProgramContent>()
    private var kirinoProgramService: KirinoSIMapper.Service?
    private var kirinoFollowingProgram: Program?
    private var hasKirinoFollowingInformation = false
    private(set) var kirinoTrackInformation: TrackInformationValue?
    private(set) var kirinoInputFormat: InputFormatInformation?
    private(set) var kirinoInformationScope: InformationScope?
    private var kirinoTracks: [TrackContent] { kirinoTrackInformation?.tracks ?? [] }
    private var kirinoLastCaption: CaptionContentSnapshot?
    private var kirinoServiceID: PlaybackServiceID?
    private var kirinoAACProgram: DualMonoSelection = .main
    private var preferredKirinoAudioOutput: PlayerKirinoAudioOutput = .direct
    private var submittedKirinoAudioOutput: PlayerKirinoAudioOutput = .direct
    private var kirinoAudioSelectionAvailable = false
    private var isCommercialSkipEnabled = PlayerCommercialSkipSettings.isEnabled()
    private var kirinoCommercialSkipAvailable = false
    @ObservationIgnored
    private var kirinoCommercialSkipConfigurationTask: Task<Void, Error>?
    private enum CommercialSkipOperation: Equatable {
        case skip(recommendationRevision: UInt64?)
        case undo(noticeRevision: UInt64?)
    }
    private var commercialSkipOperation: CommercialSkipOperation?
    private var commercialSkipSeekRevision: UInt64 = 0
    private(set) var commercialBreakNotice = PlayerCommercialBreakNotice()
    private var commercialBreakRecommendationExpiryTask: Task<Void, Never>?
    private var commercialSkipUndoExpiryTask: Task<Void, Never>?
    private var commercialBreakContextID = UUID()
    struct SeekFeedbackRequest {
        let id = UUID()
        let text: String
        let duration: TimeInterval
    }
    private(set) var seekFeedbackRequest: SeekFeedbackRequest?

    private var hasCommercialSkipUndo: Bool {
        commercialBreakNotice.canUndo(at: .now)
    }

    func dismissCommercialBreakRecommendation() {
        commercialBreakContextID = UUID()
        commercialBreakRecommendationExpiryTask?.cancel()
        commercialBreakRecommendationExpiryTask = nil
        guard commercialBreakNotice.recommendation != nil else { return }
        commercialBreakNotice.dismissRecommendation()
    }

    func resetCommercialBreakNotice() {
        dismissCommercialBreakRecommendation()
        dismissCommercialSkipUndo()
    }

    private func dismissCommercialSkipUndo() {
        commercialSkipUndoExpiryTask?.cancel()
        commercialSkipUndoExpiryTask = nil
        guard commercialBreakNotice.hasUndo else { return }
        commercialBreakNotice.dismissUndo()
    }

    private func showCommercialBreakRecommendation(at now: ContinuousClock.Instant) {
        let countdown = commercialBreakNotice.recommendSkip(at: now)
        commercialBreakRecommendationExpiryTask?.cancel()
        commercialBreakRecommendationExpiryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(until: countdown.deadline, clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.commercialBreakNotice.dismissRecommendation()
            self?.commercialBreakRecommendationExpiryTask = nil
        }
    }

    private func offerCommercialSkipUndo(
        _ presentation: PlayerCommercialBreakNotice.UndoPresentation
    ) {
        let countdown = commercialBreakNotice.offerUndo(
            presentation, at: .now, extended: keepsControlsVisible)
        AccessibilityNotification.Announcement("CMスキップを取り消せます").post()
        commercialSkipUndoExpiryTask?.cancel()
        commercialSkipUndoExpiryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(until: countdown.deadline, clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.commercialBreakNotice.dismissUndo()
            self?.commercialSkipUndoExpiryTask = nil
        }
    }

    private func applyCommercialSkipEvent(
        _ event: CommercialSkipEvent, engine: PlaybackSession
    ) async {
        switch event {
        case .breakSuspected(let suspected):
            let receivedAt = ContinuousClock.now
            let contextID = commercialBreakContextID
            await kirinoCommandTask?.value
            let position = await engine.position()
            guard !Task.isCancelled, kirinoEngine === engine,
                commercialBreakContextID == contextID,
                supportsCommercialSkip, canTogglePlayPause, !isScrubbing,
                commercialSkipOperation == nil,
                isPlaying, requestedPlayingState != false, playbackRate == 1,
                position.state == .playing,
                position.sourceID == kirinoInformationScope?.sourceID,
                position.generation == kirinoInformationScope?.generation,
                position.epoch == kirinoInformationScope?.epoch,
                position.mediaTime.valid, suspected.decision.valid
            else { return }
            let age =
                Self.kirinoSeconds(position.mediaTime) - Self.kirinoSeconds(suspected.decision)
            guard age >= 0, age < 8,
                ContinuousClock.now < receivedAt.advanced(by: PlayerCommercialBreakNotice.duration)
            else { return }
            showCommercialBreakRecommendation(at: receivedAt)
        case .started:
            dismissCommercialBreakRecommendation()
        case .finished:
            break
        }
    }

    @discardableResult
    private func enqueueKirinoCommand(
        operation: StaticString,
        resetsInformation: Bool = false,
        allowsDuringDVRTransition: Bool = false,
        recordsOperation: Bool = true,
        _ command: @escaping @Sendable (PlaybackSession) async throws -> Void,
        onSuccess: (@MainActor @Sendable () -> Void)? = nil
    ) -> Task<Void, Never>? {
        guard let engine = kirinoEngine else { return nil }
        if resetsInformation { dismissCommercialBreakRecommendation() }
        let previous = kirinoCommandTask
        let task = Task { @MainActor [weak self, weak engine] in
            await previous?.value
            guard !Task.isCancelled, let self, let engine,
                self.kirinoEngine === engine, self.kirinoPlaybackState != .failed,
                allowsDuringDVRTransition || self.kirinoDVR?.isTransitioning != true
            else { return }
            let expectedPlayableID = self.currentPlayable?.id
            if resetsInformation {
                let informationTask = self.kirinoInformationTask
                informationTask?.cancel()
                self.kirinoInformationTask = nil
                await informationTask?.value
                guard !Task.isCancelled, self.kirinoEngine === engine else { return }
            }
            defer {
                if resetsInformation, !Task.isCancelled, self.kirinoEngine === engine,
                    let expectedPlayableID, self.currentPlayable?.id == expectedPlayableID
                {
                    self.startKirinoInformationMonitoring(
                        engine: engine, expectedPlayableID: expectedPlayableID)
                }
            }
            if recordsOperation { self.crashReporter.recordOperation(operation) }
            do {
                try await command(engine)
                guard !Task.isCancelled, self.kirinoEngine === engine else { return }
                onSuccess?()
            } catch {
                let state = await engine.state
                guard !Task.isCancelled, self.kirinoEngine === engine else { return }
                if state == .failed {
                    self.applyKirinoState(state)
                }
                self.crashReporter.recordError(error, operation: operation)
                self.recordKirinoError(
                    String(describing: error), operation: String(describing: operation),
                    engine: engine)
            }
        }
        kirinoCommandTask = task
        return task
    }
    var isPlaying = false
    var isPlaybackLoading = false
    private var isKirinoBuffering = false
    var isPlaybackSeeking = false
    var showControls = true
    var keepsControlsVisible = false
    private(set) var playbackRate: Float = 1.0
    var playbackRateOptions: [Float] {
        if selectedKirinoForSession {
            guard kirinoIsPrepared, kirinoInputIsFinite, kirinoPlaybackState != .failed else {
                return []
            }
            return PlayerPlaybackOptionCatalog.kirinoRateOptions
        }
        return player?.isSeekable == true ? PlayerPlaybackOptionCatalog.rateOptions : []
    }
    var volume: Float = 100
    var isMuted = false
    var isSubtitleEnabled = true
    var isPipEnabled = false {
        didSet { crashReporter.update { $0.isPictureInPicture = isPipEnabled } }
    }
    var isPipAvailable = false
    struct PipRequest {
        let id = UUID()
        let enabled: Bool
    }
    private(set) var pipRequest: PipRequest?
    var availableAudioTracks: [PlayerAudioTrack] = []
    var selectedAudioTrack: PlayerAudioTrack?
    var selectedAudioTrackSelection: PlayerAudioTrackSelection? {
        guard let selectedAudioTrack else { return nil }
        if selectedKirinoForSession {
            return .current(
                track: selectedAudioTrack,
                dualMonoRole: kirinoAACProgram == .sub ? .sub : .main)
        }
        return .current(
            track: selectedAudioTrack,
            stereoMode: selectedAudioStereoMode
        )
    }
    private var selectedKirinoAudioMetadata: TrackAudioMetadata? {
        guard kirinoEngine != nil, let selectedAudioTrackID else { return nil }
        return kirinoTracks.first {
            $0.kind == .audio && String($0.id.value) == selectedAudioTrackID
        }?.audio
    }
    var kirinoAudioOutputOptions: [PlayerKirinoAudioOutput] {
        PlayerKirinoAudioOutput.options(for: selectedKirinoAudioMetadata)
    }
    var selectedKirinoAudioOutput: PlayerKirinoAudioOutput {
        submittedKirinoAudioOutput.resolved(for: selectedKirinoAudioMetadata)
    }
    var canChangeKirinoAudioOutput: Bool {
        kirinoAudioSelectionAvailable && canTogglePlayPause && commercialSkipOperation == nil
    }
    var availableVideoTracks: [PlayerVideoTrack] = []
    var selectedVideoTrack: PlayerVideoTrack?
    var selectedAudioStereoMode: PlayerAudioStereoMode = .unset
    var selectedAudioMixMode: PlayerAudioMixMode = .unset
    private var requestedPlayingState: Bool?
    private var playbackTransitionID: UUID?
    var showingPluginOverlay = true
    var showingMediaInfo = false
    var plugins: [PluginDefinition] = []
    var dataBroadcastSession: DataBroadcastSession? {
        didSet {
            dataBroadcastSession?.isTextInputEnabled = allowsDataBroadcastPresentation
        }
    }
    var bmlAvailable: Bool {
        dataBroadcastSession?.canPressDataButton ?? false
    }
    var allowsDataBroadcastPresentation: Bool {
        mode != .mini
    }
    var showsBMLContentInPlayer: Bool {
        allowsDataBroadcastPresentation && bmlContentVisible
    }
    var bmlContentVisible: Bool {
        guard let session = dataBroadcastSession else { return false }
        if session.isHybridcastActive { return true }
        switch session.status {
        case .connecting, .active:
            return session.isContentVisible
        case .idle, .unsupported, .failed:
            return false
        }
    }
    var isRecording = false
    var caption: String = ""
    var captionHistory: [CaptionHistoryItem] = []
    var playbackStatus: PlayerPlaybackStatus = .init(
        playableID: nil, isPlaying: false, time: 0, position: 0)
    var pluginReloadToken = 0
    var perPluginReloadTokens: [String: Int] = [:]
    private(set) var playbackErrorContext: PlayerPlaybackErrorDetails?
    var playbackErrorMessage: String?
    var playbackErrorDisplayMessage: String? {
        playbackErrorMessage.flatMap(PlayerPlaybackErrorMessages.message(for:))
    }
    var isScrubbing = false {
        didSet {
            if !isScrubbing && showControls {
                startControlsAutoHide()
            }
        }
    }
    /// シークバーをドラッグ中の表示位置。ドラッグ中以外は`nil`です。
    var scrubPosition: Float?

    struct ScrubStart {
        let position: Float
        let time: Double
        let duration: Double
    }
    /// ドラッグを始めたときの再生位置。ドラッグ中以外は`nil`です。
    /// ビューの`@State`に置くと、最初のドラッグで古い値のまま表示されることがある。
    private(set) var scrubStart: ScrubStart?

    var displayedTimelineTime: Double {
        guard let scrubPosition, let scrubStart, scrubStart.duration > 0 else {
            return playbackTimelineTime
        }
        let delta = Double(scrubPosition - scrubStart.position) * scrubStart.duration
        return min(max(0, scrubStart.time + delta), scrubStart.duration)
    }
    var displayedTimelineDuration: Double { scrubStart?.duration ?? playbackTimelineDuration }
    var hasDisplayedTimelineDuration: Bool {
        scrubStart.map { $0.duration > 0 } ?? hasPlaybackTimelineDuration
    }

    func beginScrubbing(at position: Float) {
        guard position.isFinite else { return }
        if scrubStart == nil {
            scrubStart = ScrubStart(
                position: position, time: playbackTimelineTime, duration: playbackTimelineDuration)
        }
        isScrubbing = true
        updateScrubbing(to: position)
    }

    func updateScrubbing(to position: Float) {
        guard isScrubbing, position.isFinite else { return }
        scrubPosition = min(max(position, 0), 1)
    }

    func endScrubbing() -> Float? {
        guard isScrubbing || scrubPosition != nil else { return nil }
        let position = scrubPosition
        scrubPosition = nil
        scrubStart = nil
        isScrubbing = false
        return position
    }

    func reloadPlugins() {
        pluginReloadToken += 1
    }

    func reloadPlugin(id: String) {
        perPluginReloadTokens[id, default: 0] += 1
    }

    private var refreshTimer: Timer?
    private var controlsTimer: Timer?
    private var selectedAudioTrackID: String?
    private var selectedVideoTrackID: String?
    private var aribSubtitleTrackID: String?
    private var selectedTextTrackID: String?
    private let securityScopedResourceAccess = SecurityScopedResourceAccess()
    private var securityScopeTask: Task<Bool, Never>?
    private var playbackPositionBuffers: (Float, Float) = (-1, -1)
    private var playbackPositionLastRotationTime: Double?
    private var playbackPositionActiveBuffer: Int = 0
    private var didStartPlayback = false
    private var didApplyInitialPlaybackRestore = false
    private var didObservePlayingForRestore = false
    private var didObservePlaybackProgressForRestore = false
    private var playbackStartTask: Task<Void, Never>?
    @ObservationIgnored private var drawableReadyContinuation: CheckedContinuation<Void, Never>?
    private var playbackStartID: UUID?
    private var playbackTransitionTask: Task<Void, Never>?
    private var trackLoadingTask: Task<Void, Never>?
    private var playbackMetadataTask: Task<Void, Never>?
    private var playbackMetadataTaskID: UUID?
    private var bmlTuneTask: Task<Void, Never>?
    private var restoreAfterPlayingTask: Task<Void, Never>?
    private var restoreAfterPlayingTaskID: UUID?
    private var periodicProgramRefreshTask: Task<Void, Never>?
    private var periodicProgramRefreshTaskID: UUID?
    private var programBootstrapRefreshTask: Task<Void, Never>?
    private var captionUpdateTask: Task<Void, Never>?
    private var captionUpdateTaskID: UUID?

    private struct PendingCaptionUpdate {
        let text: String
        let time: Double
        let position: Float
        let broadcastTime: Date?
        let deliveryDate: Date
    }

    private enum ProgramInfoRefreshResult {
        case clear
        case update(current: Program?, next: Program?)
    }

    private var pendingCaptionUpdates: [PendingCaptionUpdate] = []
    private var recordingStartBroadcastTime: Date?
    private let logger = Logger(label: "PlayerState")
    private let fallbackPlaybackErrorMessage = "メディアの読み込みに失敗しました"

    private static let captionFontFamilies = [
        "Hiragino Maru Gothic ProN",
        "Source Han Sans VF",
        "Rounded M+ 1m WadaLab comp ARIB",
        "Apple Symbols",
    ]

    private static let mediaPlayerOptions: [String] = {
        var options = [
            "--hw-dec",
            "--no-sub-autodetect-file",
            "--no-save-recentplay",
            "--no-keyboard-events",
            "--no-mouse-events",
            "--ts-standard=arib",
            "--no-snapshot-preview",
            "--snapshot-format=jpg",
            "--aribcaption-font=\(captionFontFamilies.joined(separator: ","))",
            "--prefetch-buffer-size=2048",
            "--verbose=1",
        ]
        #if os(macOS)
            options.append("--vout=samplebufferdisplay")
        #endif
        return options
    }()

    override init() {
        self.player = nil
        super.init()
    }

    var isActive: Bool { currentPlayable != nil }

    var showsPlaybackLoadingIndicator: Bool {
        !hasActivePlaybackEngine || isPlaybackLoading || isPlaybackSeeking || isKirinoBuffering
            || (kirinoIsPrepared && kirinoPlaybackState == .preparing)
    }

    private var pendingCapturePath: URL?
    private var pendingDataBroadcastCapture = false
    private var pendingOverlayManifestIDs: [String] = []
    private let vlcLogForwarder = VLCLogForwarder()
    private var playerTeardownTask: Task<Void, Never>?

    var displayProgram: Program? {
        currentPlayable?.displayProgram
    }

    func play(playable: Playable) {
        // VLCはURLProtocolを経由せず、ローカルのプレイリストからも通信できる。
        guard !AppEnvironment.isTesting else { return }
        let previousPlayableID = currentPlayable?.id
        cleanup(releasePlayer: true)
        recordingErrorMessage = nil
        let previousPlayerTeardownTask = playerTeardownTask
        let previousSecurityScopeTask = securityScopeTask
        clearPlaybackError()
        isPlaybackLoading = true
        var playableForPlayback = playable
        playableForPlayback.normalizeIdentity()
        selectedKirinoForSession = PlayerPlaybackEngine.selected == .kirino
        hasKirinoFollowingInformation = selectedKirinoForSession
        playableForPlayback.programAvailability = selectedKirinoForSession ? .unavailable : nil
        if selectedKirinoForSession {
            playableForPlayback.overriddenProgram = nil
        }
        if let previousPlayableID, previousPlayableID != playableForPlayback.id {
            resetPlaybackRateToDefault()
        }
        var securityScopeStartTask: Task<Bool, Never>?
        switch playableForPlayback.source {
        case .fileURL(let url, let bookmarkData):
            var actualURL = url
            var isStale = false
            if let bookmarkData,
                let resolvedURL = try? URL(
                    resolvingBookmarkData: bookmarkData, options: .securityScoped,
                    relativeTo: nil, bookmarkDataIsStale: &isStale)
            {
                actualURL = resolvedURL
            }
            let securityScopeAccess = securityScopedResourceAccess
            let startTask = Task<Bool, Never> {
                _ = await previousSecurityScopeTask?.value
                guard !Task.isCancelled else { return false }
                return await securityScopeAccess.startAccessing(actualURL)
            }
            securityScopeTask = startTask
            securityScopeStartTask = startTask
            playableForPlayback.streamURL = actualURL
        case .liveService, .recordedFile, .directURL:
            break
        }
        if case .liveService = playableForPlayback.source {
            // 復元時に保持されている古い番組情報を信用せず、再取得を前提に初期化する
            playableForPlayback.program = nil
            playableForPlayback.overriddenProgram = nil
        }
        currentPlayable = playableForPlayback
        let expectedPlayableID = playableForPlayback.id
        captionHistory = []
        nextProgram = nil
        setupDataBroadcastSessionIfNeeded()
        startPeriodicRefresh()
        startProgramBootstrapRefreshLoop()
        playbackStatus.playableID = playableForPlayback.id
        playbackStatus.rate = playbackRate
        clearPlaybackPositionBuffers()
        kirinoEventTask?.cancel()
        kirinoEventTask = nil
        kirinoInformationTask?.cancel()
        kirinoInformationTask = nil
        didApplyInitialPlaybackRestore = false
        didStartPlayback = false
        didObservePlayingForRestore = false
        didObservePlaybackProgressForRestore = false
        restoreAfterPlayingTask?.cancel()
        restoreAfterPlayingTask = nil
        restoreAfterPlayingTaskID = nil
        mode = .expanded

        let playbackStartID = UUID()
        self.playbackStartID = playbackStartID
        playbackStartTask = Task {
            @MainActor [weak self, previousPlayerTeardownTask, securityScopeStartTask] in
            if let securityScopeStartTask {
                _ = await securityScopeStartTask.value
                guard !Task.isCancelled else { return }
            }
            if let previousPlayerTeardownTask {
                await previousPlayerTeardownTask.value
                guard !Task.isCancelled else { return }
            }

            guard let self, let playable = currentPlayable,
                playable.id == expectedPlayableID, self.playbackStartID == playbackStartID
            else { return }
            if selectedKirinoForSession {
                await startKirinoPlayback(
                    playable, expectedPlayableID: expectedPlayableID, startID: playbackStartID)
                return
            }
            defer {
                if self.playbackStartID == playbackStartID {
                    self.playbackStartID = nil
                    self.playbackStartTask = nil
                }
            }
            if player == nil { player = makePlayer() }
            guard await refreshVLCPlaybackHeaders(for: playable), !Task.isCancelled,
                self.playbackStartID == playbackStartID,
                let activePlayable = currentPlayable, activePlayable.id == expectedPlayableID,
                let player
            else { return }
            #if os(macOS)
                // SwiftUI binds the drawable after the player becomes visible.
                if player.drawable == nil {
                    await withCheckedContinuation { continuation in
                        self.drawableReadyContinuation = continuation
                    }
                }
                guard !Task.isCancelled,
                    self.playbackStartID == playbackStartID,
                    self.player === player
                else { return }
            #endif
            self.logger.debug("play(playable: \(activePlayable.streamURL))")
            guard let media = VLCMedia(url: activePlayable.streamURL) else {
                self.logger.error("failed to create playback media")
                self.isPlaying = false
                self.isPlaybackLoading = false
                return
            }

            for (key, value) in activePlayable.headers {
                media.addHTTPHeader(withName: key, value: value)
            }

            media.addOption(
                ":http-user-agent=Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) VLC/4.0.0-dev LibVLC/4.0.0-dev kiririn/0.1.0"
            )

            crashReporter.begin(engine: .vlc, source: activePlayable.source)
            player.media = media
            player.media?.delegate = self
            player.rate = self.playbackRate
            self.applyAudioOutput()
            player.play()
            self.isPlaying = true
            self.selectedAudioTrackID = nil
            self.selectedVideoTrackID = nil
            self.aribSubtitleTrackID = nil
            self.selectedTextTrackID = nil

            self.startControlsAutoHide()

            self.scheduleTrackLoading(
                for: player,
                expectedPlayableID: expectedPlayableID
            )

            // Refresh server metadata (record info etc.) asynchronously after playback starts.
            let metadataManager = self.manager
            let metadataPlayable = activePlayable
            let metadataLogger = self.logger
            let metadataTaskID = UUID()
            self.playbackMetadataTaskID = metadataTaskID
            self.playbackMetadataTask = Task { @MainActor [weak self] in
                defer {
                    self?.finishPlaybackMetadataTask(id: metadataTaskID)
                }

                let refreshedPlayable = await Self.refreshedPlayableForPlaybackIfReady(
                    manager: metadataManager,
                    playable: metadataPlayable,
                    logger: metadataLogger
                )
                guard !Task.isCancelled,
                    self?.currentPlayable?.id == expectedPlayableID
                else { return }
                if let refreshedPlayable {
                    self?.applyRefreshedPlayable(
                        refreshedPlayable,
                        expectedPlayableID: expectedPlayableID
                    )
                }

                guard let metadataManager,
                    let programInfo = await Self.loadProgramInfo(
                        manager: metadataManager,
                        playable: refreshedPlayable ?? metadataPlayable
                    ),
                    !Task.isCancelled,
                    self?.currentPlayable?.id == expectedPlayableID
                else { return }
                self?.applyProgramInfo(
                    programInfo,
                    expectedPlayableID: expectedPlayableID
                )
            }
        }
    }

    private func startKirinoPlayback(
        _ playable: Playable, expectedPlayableID: String, startID: UUID
    ) async {
        defer {
            if playbackStartID == startID {
                playbackStartID = nil
                playbackStartTask = nil
            }
        }
        guard currentPlayable?.id == expectedPlayableID, playbackStartID == startID else { return }
        player?.stop()
        if let player { Self.releasePlaybackAudioSession(owner: player) }
        player?.delegate = nil
        player?.media?.delegate = nil
        player = nil
        let deinterlace = PlayerDeinterlaceSettings.mode()
        let engine = await PlaybackSession(
            connectionTimeout: .seconds(30), deinterlace: deinterlace)
        guard !Task.isCancelled, currentPlayable?.id == expectedPlayableID,
            playbackStartID == startID
        else { return }
        kirinoEngine = engine
        crashReporter.begin(engine: .kirino, source: playable.source, deinterlace: deinterlace)
        startCrashContextMonitoring(engine: engine)
        do {
            await engine.setBroadcastRequest(.playbackDefault)
            await engine.setSDRDisplayMapping(.fixedCurve)
            try await engine.setCaptionResolution(.display)
            try await enqueueCommercialSkipConfiguration(for: engine).value
            let source: PlaybackSource
            if playable.streamURL.isFileURL {
                source = .file(playable.streamURL)
            } else {
                let headerManager = manager
                let serverId = playable.serverId
                let streamURL = playable.streamURL
                let initialHeaders = playable.headers
                let headers = PlaybackHTTPHeaders { [weak headerManager] in
                    guard let serverId else { return initialHeaders }
                    guard let headerManager else {
                        throw ServerManagerError.recordingServerUnavailable
                    }
                    return try await headerManager.playbackHeaders(
                        serverID: serverId, streamURL: streamURL)
                }
                let kind: HTTPRequest.Kind
                if case .liveService = playable.source { kind = .live } else { kind = .recording }
                source = .http(
                    HTTPRequest(url: streamURL, kind: kind) {
                        try await headers.latest()
                    })
            }
            var catalog: PlaybackCatalog
            if case .http(let request) = source, request.kind == .live {
                catalog = try await prepareKirinoLive(source, engine: engine)
            } else if case .recordedFile = playable.source, case .http = source {
                let configuration = try PlayerDVRSettings().recordingConfiguration
                catalog = try await engine.prepare(
                    PlaybackSourceContext(source), buffering: configuration.buffers,
                    resourceLimits: configuration.resourceLimits)
            } else {
                catalog = try await engine.prepare(PlaybackSourceContext(source))
            }
            if case .directURL = playable.source, case .http(let request) = source,
                catalog.byteLength == nil, !catalog.seekable
            {
                catalog = try await prepareKirinoLive(
                    .http(
                        HTTPRequest(
                            url: request.url, kind: .live, headers: request.headers)),
                    engine: engine)
            }
            let recordingAvailable = kirinoLiveSession != nil
            guard !Task.isCancelled, kirinoEngine === engine,
                currentPlayable?.id == expectedPlayableID
            else {
                await Self.stopKirinoPlaybackEngine(engine)
                return
            }
            if let track = catalog.tracks.first(where: { $0.kind == .video }) {
                crashReporter.update { $0.video = .init(codec: track.codec, metadata: track.video) }
            }
            kirinoRecordingAvailable = recordingAvailable
            kirinoInputIsFinite = catalog.finite
            kirinoIsPrepared = true
            if !playbackRateOptions.contains(playbackRate) { resetPlaybackRateToDefault() }
            updateKirinoServiceID(catalog.serviceID)
            applyKirinoCapabilities(catalog.capabilities)
            let defaultAudioTrackID = await engine.audioSelectionSnapshot.appliedTrack
            let defaultAudio = catalog.tracks.first { $0.id == defaultAudioTrackID }?.audio
            let output = preferredKirinoAudioOutput.resolved(for: defaultAudio)
            try Task.checkCancellation()
            try await engine.selectAudio(.automatic, dualMono: .main, output: output.mode)
            storeSubmittedKirinoAudioOutput(output, engine: engine)
            let fonts = CaptionFontSettings(families: Self.captionFontFamilies)
            try await engine.setCaptionSettings(
                CaptionSettings(visible: isSubtitleEnabled, fonts: fonts), for: .caption)
            try await engine.setCaptionSettings(CaptionSettings(fonts: fonts), for: .superimpose)
            if playbackRate != 1 {
                try await engine.setRate(Double(playbackRate))
            }
            try await engine.setVolume(volume / 100)
            await engine.setMuted(isMuted)
            guard !Task.isCancelled, kirinoEngine === engine,
                currentPlayable?.id == expectedPlayableID
            else { return }
            try PlaybackAudioSessionCoordinator.shared.activate(owner: engine)
            try await engine.play()
            guard !Task.isCancelled, kirinoEngine === engine,
                currentPlayable?.id == expectedPlayableID
            else { return }
            isPlaying = true
            isPlaybackLoading = false
            playbackStatus = .init(
                playerID: id, playableID: expectedPlayableID, isPlaying: true, time: 0, position: 0,
                rate: playbackRate)
            startControlsAutoHide()
            dataBroadcastSession?.startKirino(engine)
            startKirinoInformationMonitoring(engine: engine, expectedPlayableID: expectedPlayableID)
            startKirinoDVR(engine: engine, expectedPlayableID: expectedPlayableID)
            kirinoEventTask?.cancel()
            kirinoEventTask = Task { @MainActor [weak self, weak engine] in
                guard let engine else { return }
                for await event in await engine.events() {
                    guard !Task.isCancelled, let self, self.kirinoEngine === engine,
                        self.currentPlayable?.id == expectedPlayableID
                    else { break }
                    switch event {
                    case .state(let state):
                        self.applyKirinoState(state)
                    case .catalog(let catalog):
                        self.updateKirinoServiceID(catalog.serviceID)
                    case .capabilities(let capabilities):
                        self.setIfChanged(
                            \.kirinoCommercialSkipAvailable,
                            capabilities.commercialSkip == .available)
                        if !self.supportsCommercialSkip { self.resetCommercialBreakNotice() }
                    case .commercialSkip(let event):
                        await self.applyCommercialSkipEvent(event, engine: engine)
                    case .audioSelection:
                        break
                    case .videoSelection:
                        break
                    case .diagnostic(let diagnostic):
                        self.crashReporter.recordDiagnostic(diagnostic)
                        self.logger.warning(
                            "Kirino diagnostic: \(diagnostic.code) \(PlayerPlaybackErrorDetails.describe(diagnostic.cause))"
                        )
                    case .failure(let report):
                        self.crashReporter.recordDiagnostic(report.diagnostic, failed: true)
                        if self.kirinoPlaybackState == .failed,
                            self.playbackErrorContext?.failure == nil
                        {
                            self.playbackErrorContext?.diagnostic = report.diagnostic
                            self.playbackErrorContext?.failure = report
                        }
                        self.logger.error("\(PlayerPlaybackErrorDetails.failureLogMessage(report))")
                    }
                }
            }

        } catch {
            guard kirinoEngine === engine else { return }
            crashReporter.recordError(error, operation: "再生開始")
            recordKirinoError(
                String(describing: error), operation: "再生開始", engine: engine,
                captureObservation: false)
            let errorID = playbackErrorContext?.id
            let observation = await engine.observation()
            let report = await engine.failureReport
            guard kirinoEngine === engine, playbackStartID == startID else { return }
            if playbackErrorContext?.id == errorID {
                playbackErrorContext?.observation = observation
                if let report {
                    playbackErrorContext?.diagnostic = report.diagnostic
                    playbackErrorContext?.failure = report
                }
            }
            kirinoEngine = nil
            kirinoIsPrepared = false
            isKirinoBuffering = false
            kirinoPosition = nil
            isPlaying = false
            isPlaybackLoading = false
            kirinoPlaybackState = .failed
            playbackErrorMessage = String(describing: error)
            logger.error("Kirino playback start failed: \(error)")
            let liveToRelease = kirinoLiveSession
            kirinoLiveSession = nil
            kirinoRecordingAvailable = false
            playerTeardownTask = Task {
                await liveToRelease?.close()
                await Self.stopKirinoPlaybackEngine(engine)
            }
        }
    }

    private func prepareKirinoLive(_ source: PlaybackSource, engine: PlaybackSession) async throws
        -> PlaybackCatalog
    {
        guard case .http(let request) = source else { throw PlaybackFailure.unsupported }
        let settings = try PlayerDVRSettings()
        let live = try KirinoLiveSession(request: request, settings: settings)
        kirinoLiveSession = live
        kirinoDVRSettings = settings
        do {
            return try await live.prepare(engine: engine)
        } catch {
            if kirinoLiveSession === live { kirinoLiveSession = nil }
            await live.close()
            throw error
        }
    }

    /// クラッシュ直前の値に近づけるため、再生中は映像形式と資源使用量を定期的に写し取る。
    private func startCrashContextMonitoring(engine: PlaybackSession) {
        crashContextTask = Task { @MainActor [weak self, weak engine] in
            var interval = Duration.seconds(1)
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard let engine else { return }
                let observation = await engine.observation()
                let statistics = await engine.playbackStatistics()
                guard !Task.isCancelled, let self, self.kirinoEngine === engine else { return }
                self.crashReporter.update {
                    $0.isDVRPlayback = self.isDVRMode
                    $0.resources = .init(observation)
                    if let video = statistics.decodedVideo { $0.video?.apply(video) }
                }
                interval = .seconds(10)
            }
        }
    }

    private func startKirinoDVR(engine: PlaybackSession, expectedPlayableID: String) {
        guard let live = kirinoLiveSession, let settings = kirinoDVRSettings
        else { return }
        let controller = PlayerDVRController(
            engine: engine, session: live.dvr, settings: settings,
            beforeTransition: { [weak self, weak engine] in
                guard let self, let engine, self.kirinoEngine === engine else { return }
                self.dataBroadcastSession?.setDVRPlayback(true, access: engine)
                self.invalidateCommercialSkipUndoForSeek()
                let pending = self.kirinoCommandTask
                pending?.cancel()
                self.kirinoCommandTask = nil
                await pending?.value
                let information = self.kirinoInformationTask
                information?.cancel()
                self.kirinoInformationTask = nil
                await information?.value
            },
            afterTransition: { [weak self, weak engine] resetsInformation in
                guard let self, let engine, self.kirinoEngine === engine,
                    self.currentPlayable?.id == expectedPlayableID
                else { return }
                if resetsInformation {
                    self.requestedPlayingState = nil
                    // 遷移開始時にキャンセルされた音量・ミュート操作も最新値で復元する。
                    self.applyKirinoAudioOutput()
                    self.startKirinoInformationMonitoring(
                        engine: engine, expectedPlayableID: expectedPlayableID)
                }
                if self.kirinoDVR?.mode == .delayedLive {
                    self.resetPlaybackRateToDefault()
                }
                if !self.usesBufferedPlayback {
                    self.dataBroadcastSession?.setDVRPlayback(false, access: engine)
                }
            })
        kirinoDVR = controller
        controller.start()
    }

    func returnToLive(mode: DVRReturnMode) { kirinoDVR?.returnToLive(mode: mode) }

    func canSeekCaption(_ item: CaptionHistoryItem) -> Bool {
        if let kirinoDVR { return kirinoDVR.canSeekCaption(item.id) }
        return item.broadcastTime == nil && isPlaybackSeekable
    }

    func seekCaption(_ item: CaptionHistoryItem) {
        if let kirinoDVR {
            kirinoDVR.seekCaption(item.id)
        } else if canSeekCaption(item) {
            seek(to: item.position)
        }
    }

    private func startKirinoInformationMonitoring(
        engine: PlaybackSession, expectedPlayableID: String
    ) {
        kirinoInformationTask?.cancel()
        dismissCommercialBreakRecommendation()
        kirinoInformationScope = nil
        kirinoLastCaption = nil
        kirinoInformationTask = Task { @MainActor [weak self, weak engine] in
            guard let engine else { return }
            do {
                let observation = try await engine.observeInformation([
                    .input, .tracks, .services, .presentedProgram, .captionContent, .progress,
                ])
                do {
                    for try await delivery in observation {
                        guard !Task.isCancelled, let self, self.kirinoEngine === engine,
                            self.currentPlayable?.id == expectedPlayableID
                        else { break }
                        self.applyKirinoInformation(
                            delivery, expectedPlayableID: expectedPlayableID)
                    }
                } catch {
                    if !Task.isCancelled { self?.logger.warning("Kirino information: \(error)") }
                }
                await observation.cancel()
            } catch {
                if !Task.isCancelled {
                    self?.logger.warning("Kirino information observation: \(error)")
                }
            }
        }
    }

    private func applyKirinoInformation(
        _ delivery: InformationDelivery, expectedPlayableID: String
    ) {
        let scope = delivery.scope
        guard scope.sourceID == kirinoServiceID?.sourceID,
            currentPlayable?.id == expectedPlayableID
        else { return }
        if let current = kirinoInformationScope {
            guard scope.generation >= current.generation,
                scope.generation > current.generation || scope.epoch >= current.epoch,
                scope.generation > current.generation || scope.epoch > current.epoch
                    || scope.acquisitionEpoch >= current.acquisitionEpoch
            else { return }
        }
        if kirinoInformationScope?.sourceID != scope.sourceID
            || kirinoInformationScope?.generation != scope.generation
            || kirinoInformationScope?.epoch != scope.epoch
        {
            dismissCommercialBreakRecommendation()
            kirinoLastCaption = nil
            caption = ""
            kirinoProgramPresentation.resetPresented()
        }
        if kirinoInformationScope != scope { kirinoInformationScope = scope }
        for value in delivery.values {
            if case .progress(let position) = value {
                guard position.generation == scope.generation, position.epoch == scope.epoch else {
                    continue
                }
                applyKirinoPosition(position)
            }
        }
        guard var playable = currentPlayable, playable.id == expectedPlayableID else { return }
        for value in delivery.values {
            switch value {
            case .input(let input):
                if kirinoInputFormat != input.format { kirinoInputFormat = input.format }
                if let duration = input.recordingTime?.duration, duration.valid {
                    playable.length = Self.kirinoSeconds(duration)
                }
            case .tracks(let tracks):
                updateKirinoTracks(tracks)
                applyKirinoAudioSelection(tracks.audioSelection)
                applyKirinoVideoSelection(tracks.videoSelection)
            case .services(let services):
                applyKirinoServiceInformation(services, playable: &playable)
            case .presentedProgram(let program):
                applyKirinoPresentFollowing(program, expectedPlayableID: expectedPlayableID)
            case .captionContent(let value):
                applyKirinoCaption(value)
            case .caption, .progress, .acquisitionDetails:
                break
            }
        }
        publishKirinoProgram(on: playable)
    }

    private func applyKirinoCaption(_ value: CaptionContentSnapshot) {
        let previous = kirinoLastCaption
        let plane = value.caption
        guard plane.state == .available,
            let provenance = value.provenance,
            provenance.sourceID == kirinoInformationScope?.sourceID,
            value.frozen
                || (provenance.generation == kirinoInformationScope?.generation
                    && provenance.epoch == kirinoInformationScope?.epoch),
            let text = plane.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            caption = ""
            return
        }
        caption = text
        guard !value.frozen else { return }
        let sameCue =
            previous.map {
                $0.provenance?.observation == provenance.observation
                    && $0.caption.documentSerial == plane.documentSerial
                    && $0.caption.nativeEpoch == plane.nativeEpoch
                    && $0.caption.start == plane.start
                    && $0.caption.component == plane.component
                    && $0.caption.languageTag == plane.languageTag
                    && $0.caption.language == plane.language
            } ?? false
        if sameCue, previous?.caption.text == plane.text { return }
        let original = sameCue ? captionHistory.popLast() : nil
        kirinoLastCaption = value
        captionHistory.append(
            CaptionHistoryItem(
                text: text, time: original?.time ?? playbackStatus.time,
                position: original?.position ?? playbackStatus.bytePosition,
                broadcastTime: original?.broadcastTime ?? (kirinoLiveSession != nil ? Date() : nil))
        )
        if captionHistory.count > 100 { captionHistory.removeFirst(captionHistory.count - 100) }
        if let latest = captionHistory.last {
            kirinoDVR?.rememberCaption(
                latest.id, retaining: Set(captionHistory.map(\.id)),
                scope: PlayerDVRPresentationScope(
                    sourceID: provenance.sourceID, generation: provenance.generation,
                    epoch: provenance.epoch))
        }
    }

    func applyKirinoPosition(_ position: PlaybackPositionSnapshot) {
        guard position.sourceID == kirinoServiceID?.sourceID else { return }
        kirinoPosition = position
        let preservesTimeline = position.state == .preparing
        updateCurrentPlayable { playable in
            if !preservesTimeline { playable.isSeekable = kirinoCanSeek }
            if let duration = position.recordingTime?.duration, duration.valid {
                playable.length = Self.kirinoSeconds(duration)
            }
            if let date = position.recordingStart.estimatedDate {
                playable.initialNetworkTime = date
            }
        }
        if let elapsed = position.elapsed {
            playbackStatus.time = Self.kirinoSeconds(elapsed)
        } else if !preservesTimeline {
            playbackStatus.time = 0
        }
        if let fraction = position.bytePosition?.fraction {
            playbackStatus.position = Float(fraction)
            playbackStatus.bytePosition = Float(fraction)
        } else if !preservesTimeline {
            playbackStatus.position = 0
            playbackStatus.bytePosition = 0
        }
        if playbackStatus.time > 0 { didObservePlaybackProgressForRestore = true }
        applyKirinoState(position.state)
        requestPlaybackRestoreIfPossible(trigger: "kirino-position")
        if position.bytePosition?.fraction != nil {
            savePlaybackPositionIfNeeded()
        }
    }

    private func applyKirinoState(_ state: PlaybackState) {
        guard kirinoPlaybackState != .failed else { return }
        setIfChanged(\.kirinoPlaybackState, state)
        crashReporter.update { $0.state = state }
        if state != .playing && state != .buffering { dismissCommercialBreakRecommendation() }
        setIfChanged(\.isKirinoBuffering, state == .buffering)
        let playing =
            state != .failed && state != .ended
            && (requestedPlayingState
                ?? (state == .preparing ? isPlaying : state == .playing || state == .buffering))
        setIfChanged(\.isPlaying, playing)
        setIfChanged(\.playbackStatus.isPlaying, playing)
        if state == .failed {
            resetCommercialBreakNotice()
            _ = finishNativeRecording()
            isPlaybackLoading = false
            requestedPlayingState = nil
            if let engine = kirinoEngine {
                playbackErrorContext = nil
                recordKirinoError(fallbackPlaybackErrorMessage, operation: "再生中", engine: engine)
            }
        }
        if state == .playing {
            didObservePlayingForRestore = true
            requestPlaybackRestoreIfPossible(trigger: "kirino-playing")
        }
    }

    private func applyKirinoCapabilities(_ capabilities: InputCapabilitySnapshot) {
        setIfChanged(
            \.kirinoCommercialSkipAvailable, capabilities.commercialSkip == .available)
        if let duration = capabilities.recordingTime?.duration, duration.valid {
            updateCurrentPlayable { $0.length = Self.kirinoSeconds(duration) }
        }
    }

    /// プロパティへ直接書き込むと同じ値でも変更が通知され、画面が作り直される。
    /// 再生中に毎秒書き込む値は、変わったときだけ書き込む。
    private func setIfChanged<Value: Equatable>(
        _ keyPath: ReferenceWritableKeyPath<PlayerState, Value>, _ value: Value
    ) {
        if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
    }

    func updateCurrentPlayable(_ update: (inout Playable) -> Void) {
        guard var playable = currentPlayable else { return }
        update(&playable)
        setIfChanged(\.currentPlayable, playable)
    }

    nonisolated private static func kirinoSeconds(_ time: PlaybackTime) -> Double {
        guard time.valid, time.timescale > 0 else { return 0 }
        return Double(time.value) / Double(time.timescale)
    }

    private func finishPlaybackMetadataTask(id: UUID) {
        guard playbackMetadataTaskID == id else { return }
        playbackMetadataTaskID = nil
        playbackMetadataTask = nil
    }

    private func applyRefreshedPlayable(
        _ refreshedPlayable: Playable,
        expectedPlayableID: String
    ) {
        guard var activePlayable = currentPlayable,
            activePlayable.id == expectedPlayableID,
            activePlayable.streamURL == refreshedPlayable.streamURL
        else { return }

        if case .recordedFile = activePlayable.source {
            activePlayable.serverId = refreshedPlayable.serverId
            activePlayable.source = refreshedPlayable.source
            activePlayable.program = refreshedPlayable.program
            activePlayable.service = refreshedPlayable.service
        }
        currentPlayable = activePlayable
    }

    private func scheduleTrackLoading(
        for player: VLCMediaPlayer,
        expectedPlayableID: String
    ) {
        trackLoadingTask?.cancel()
        trackLoadingTask = Task { @MainActor [weak self, weak player] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self, let player,
                currentPlayable?.id == expectedPlayableID,
                self.player === player
            else { return }
            loadAudioTracks()
            loadVideoTracks()
            refreshSubtitleTrack()
            applySubtitleSelection()
        }
    }

    func reloadCurrentPlayable() {
        guard let playable = currentPlayable else { return }
        let currentMode = mode
        play(playable: playable)
        mode = currentMode
    }

    func togglePlayPause() {
        setPlaying(!(requestedPlayingState ?? isPlaying))
    }

    func setPlaying(_ enabled: Bool) {
        guard canTogglePlayPause else { return }
        if !enabled {
            dismissCommercialBreakRecommendation()
            dataBroadcastSession?.invalidateHybridcastPlayback()
        }
        if selectedKirinoForSession, playbackStartTask != nil {
            guard !enabled else { return }
            cancelPlaybackStartTask()
            if let kirinoEngine {
                self.kirinoEngine = nil
                kirinoIsPrepared = false
                isKirinoBuffering = false
                kirinoPosition = nil
                let live = kirinoLiveSession
                kirinoLiveSession = nil
                kirinoRecordingAvailable = false
                playerTeardownTask = Task {
                    await live?.close()
                    await Self.stopKirinoPlaybackEngine(kirinoEngine)
                }
            }
            isPlaying = false
            isPlaybackLoading = false
            playbackStatus.isPlaying = false
            requestedPlayingState = nil
            return
        }
        if selectedKirinoForSession {
            guard let kirinoEngine else {
                if enabled, currentPlayable != nil { reloadCurrentPlayable() }
                return
            }
            if enabled, usesBufferedPlayback, !isPlaying {
                kirinoDVR?.resume()
                return
            }
            requestedPlayingState = enabled
            let previous = kirinoCommandTask
            let task = Task { @MainActor [weak self, weak kirinoEngine] in
                await previous?.value
                guard !Task.isCancelled, let self, let kirinoEngine,
                    self.kirinoEngine === kirinoEngine,
                    self.requestedPlayingState == enabled, self.canTogglePlayPause
                else { return }
                if !enabled { await self.kirinoDVR?.prepareToPause() }
                let capabilities = await kirinoEngine.inputCapabilities
                let state = await kirinoEngine.state
                guard !Task.isCancelled, self.kirinoEngine === kirinoEngine,
                    self.requestedPlayingState == enabled, self.canTogglePlayPause
                else { return }
                self.applyKirinoState(state)
                guard self.canTogglePlayPause else { return }
                if enabled && (state == .playing || state == .buffering) {
                    self.requestedPlayingState = nil
                    return
                }
                do {
                    if enabled {
                        if state == .ended, capabilities?.finite == true {
                            self.invalidateCommercialSkipUndoForSeek()
                            _ = try await kirinoEngine.seek(toByteFraction: 0)
                            guard !Task.isCancelled, self.kirinoEngine === kirinoEngine,
                                self.requestedPlayingState == enabled, self.canTogglePlayPause
                            else { return }
                        }
                        try PlaybackAudioSessionCoordinator.shared.activate(owner: kirinoEngine)
                        try await kirinoEngine.play()
                    } else {
                        await kirinoEngine.pause()
                    }
                    guard !Task.isCancelled, self.kirinoEngine === kirinoEngine,
                        self.requestedPlayingState == enabled, self.canTogglePlayPause
                    else { return }
                    self.isPlaying = enabled
                    self.playbackStatus.isPlaying = enabled
                    self.requestedPlayingState = nil
                } catch {
                    let state = await kirinoEngine.state
                    guard !Task.isCancelled, self.kirinoEngine === kirinoEngine else { return }
                    self.applyKirinoState(state)
                    self.requestedPlayingState = nil
                    self.recordKirinoError(
                        String(describing: error), operation: enabled ? "再生" : "一時停止",
                        engine: kirinoEngine)
                    self.logger.error("Kirino playback transition failed: \(error)")
                }
            }
            kirinoCommandTask = task
            return
        }
        guard let player else { return }
        if playbackStartTask != nil {
            guard !enabled else { return }
            cancelPlaybackStartTask()
            player.pause()
            isPlaying = false
            isPlaybackLoading = false
            playbackStatus.isPlaying = false
            requestedPlayingState = nil
            return
        }
        if enabled, player.media == nil, currentPlayable != nil {
            reloadCurrentPlayable()
            return
        }
        playbackTransitionTask?.cancel()
        playbackTransitionTask = nil
        requestedPlayingState = enabled
        playbackTransitionID = nil

        if !enabled {
            player.pause()
            isPlaying = false
            playbackStatus.isPlaying = false
            requestedPlayingState = nil
            return
        }

        guard !isPlaying else {
            requestedPlayingState = nil
            return
        }
        guard let playable = currentPlayable else {
            requestedPlayingState = nil
            return
        }

        let transitionID = UUID()
        playbackTransitionID = transitionID
        playbackTransitionTask = Task { @MainActor [weak self, weak player] in
            guard let self, let player else { return }
            defer {
                if playbackTransitionID == transitionID {
                    requestedPlayingState = nil
                    playbackTransitionID = nil
                    playbackTransitionTask = nil
                }
            }
            guard await refreshVLCPlaybackHeaders(for: playable), !Task.isCancelled,
                playbackTransitionID == transitionID, requestedPlayingState == true,
                self.player === player, currentPlayable?.id == playable.id
            else { return }
            if let media = player.media, let headers = currentPlayable?.headers {
                media.removeAllHTTPHeaders()
                for (key, value) in headers {
                    media.addHTTPHeader(withName: key, value: value)
                }
            }

            player.rate = playbackRate
            PlaybackAudioSessionCoordinator.shared.retain(owner: player)
            if player.isSeekable {
                player.play()
            } else {
                player.stop()
                player.play()
            }
            isPlaying = true
            playbackStatus.isPlaying = true
            playbackStatus.rate = playbackRate
            scheduleTrackLoading(for: player, expectedPlayableID: playable.id)
        }
    }

    private func refreshVLCPlaybackHeaders(for playable: Playable) async -> Bool {
        guard let serverID = playable.serverId, let manager else { return true }
        do {
            let headers = try await manager.playbackHeaders(
                serverID: serverID, streamURL: playable.streamURL)
            guard !Task.isCancelled, currentPlayable?.streamURL == playable.streamURL else {
                return false
            }
            currentPlayable?.headers = headers
        } catch let error as ServerManagerError {
            guard !Task.isCancelled else { return false }
            playbackErrorMessage = error.localizedDescription
            isPlaybackLoading = false
            return false
        } catch {
            guard !Task.isCancelled else { return false }
            logger.warning("VLC header refresh failed, proceeding with existing headers: \(error)")
        }
        return true
    }

    private static func refreshedPlayableForPlaybackIfReady(
        manager: ServerManager?,
        playable: Playable,
        logger: Logger
    ) async -> Playable? {
        guard let manager, manager.isCacheReady else {
            logger.debug("skip server refresh before playback: cache not ready")
            return nil
        }
        return await refreshedPlayableForPlayback(
            manager: manager,
            playable: playable,
            logger: logger
        )
    }

    private static func refreshedPlayableForPlayback(
        manager: ServerManager,
        playable initialPlayable: Playable,
        logger: Logger
    ) async -> Playable? {
        guard manager.isCacheReady else { return nil }
        var playable = initialPlayable

        if case .recordedFile(let recordId, let variantId, let sourceServerId) = playable.source {
            let serverId = playable.serverId ?? sourceServerId
            if let provider = manager.recordingProvider(for: serverId) {
                do {
                    let record = try await provider.fetchRecord(id: recordId)
                    guard !Task.isCancelled else { return nil }
                    let variant =
                        record.variants.first(where: { $0.id == variantId })
                        ?? record.variants.first
                    if let variant {
                        var refreshed = try provider.buildRecordedPlayable(
                            record: record, variant: variant)
                        // Keep stable identity so window restore / resume key does not change.
                        refreshed.id = playable.id
                        refreshed.overriddenProgram = playable.overriddenProgram
                        refreshed.overriddenService = playable.overriddenService
                        refreshed.initialNetworkTime = playable.initialNetworkTime
                        refreshed.isSeekable = playable.isSeekable
                        refreshed.length = playable.length
                        playable = refreshed
                    }
                } catch {
                    guard !Task.isCancelled else { return nil }
                    logger.warning("Failed to refresh recorded playable before playback: \(error)")
                }
            } else {
                logger.debug(
                    "Recording provider unavailable for server=\(serverId); skipping recorded metadata refresh"
                )
            }
        }

        guard !Task.isCancelled else { return nil }
        return playable
    }

    private func resetPlaybackRateToDefault() {
        playbackRate = 1.0
        playbackStatus.rate = 1.0
    }

    func setRate(_ rate: Float) {
        guard playbackRateOptions.contains(rate) else { return }
        if kirinoEngine != nil {
            enqueueKirinoCommand(operation: "再生速度変更") {
                try await $0.setRate(Double(rate))
            } onSuccess: { [weak self] in
                self?.applyPlaybackRate(rate)
            }
        } else {
            if isPlaying { player?.rate = rate }
            applyPlaybackRate(rate)
        }
    }

    private func applyPlaybackRate(_ rate: Float) {
        if rate != 1 { dismissCommercialBreakRecommendation() }
        playbackRate = rate
        playbackStatus.rate = rate
    }

    func seek(to position: Float) {
        if isDVRMode {
            dataBroadcastSession?.invalidateHybridcastPlayback()
            crashReporter.recordOperation("DVRシーク")
            kirinoDVR?.seek(to: Double(position))
            return
        }
        if kirinoEngine != nil {
            guard kirinoCanSeek, position.isFinite else { return }
            dataBroadcastSession?.invalidateHybridcastPlayback()
            invalidateCommercialSkipUndoForSeek()
            let fraction = min(max(0, Double(position)), 1)
            enqueueKirinoCommand(operation: "シーク（バイト位置）", resetsInformation: true) {
                _ = try await $0.seek(toByteFraction: fraction)
            }
            return
        }
        guard let player, player.isSeekable else { return }
        player.position = Double(position)
        playbackStatus.position = position
    }

    func seek(toTime time: Double) {
        guard canSeekByTime, time.isFinite else { return }
        if isDVRMode {
            dataBroadcastSession?.invalidateHybridcastPlayback()
            crashReporter.recordOperation("DVRシーク")
            kirinoDVR?.seek(to: time / playbackTimelineDuration)
            return
        }
        if kirinoEngine != nil {
            dataBroadcastSession?.invalidateHybridcastPlayback()
            let maximumSafeTime = Double(Int64.max / 1_000_000)
            let declaredDuration = currentPlayable?.length ?? maximumSafeTime
            let maximumTime =
                declaredDuration.isFinite && declaredDuration > 0
                ? min(declaredDuration.nextDown, maximumSafeTime) : maximumSafeTime
            let target = min(max(0, time), maximumTime)
            invalidateCommercialSkipUndoForSeek()
            enqueueKirinoCommand(operation: "シーク（経過時間）", resetsInformation: true) {
                _ = try await $0.seek(
                    toElapsed: PlaybackTime(value: Int64(target * 1_000_000), timescale: 1_000_000))
            }
            return
        }
        guard let player else { return }
        let duration = currentPlayable?.length ?? 0
        let clampedTime =
            duration.isFinite && duration > 0
            ? min(max(0, time), duration)
            : max(0, time)
        let milliseconds = min((clampedTime * 1000).rounded(), Double(Int32.max))
        let appliedTime = milliseconds / 1000
        player.time = VLCTime(int: Int32(milliseconds))
        playbackStatus.time = appliedTime
        if duration.isFinite && duration > 0 {
            playbackStatus.position = Float(min(max(0, appliedTime / duration), 1))
        }
    }

    func setVolume(_ value: Float) {
        guard value.isFinite else { return }
        guard supportsPlayerVolume else { return }
        volume = min(max(0, value), 200)
        applyAudioOutput()
    }

    func setMuted(_ enabled: Bool) {
        guard enabled != isMuted else { return }
        toggleMute()
    }

    func toggleMute() {
        guard supportsPlayerVolume else { return }
        isMuted.toggle()
        applyAudioOutput()
    }

    func selectAudioTrack(_ selection: PlayerAudioTrackSelection?) {
        if kirinoEngine != nil {
            if let selection {
                selectKirinoAudioTrack(
                    selection.track,
                    program: selection.dualMonoRole == .sub ? .sub : .main)
            } else {
                enqueueKirinoCommand(
                    operation: "音声選択",
                    { try await $0.selectAudio(.disabled) },
                    onSuccess: { [weak self] in
                        self?.selectedAudioTrack = nil
                        self?.selectedAudioTrackID = nil
                        self?.submittedKirinoAudioOutput = .direct
                    })
            }
            return
        }
        guard let player else { return }

        if let selection {
            let track = selection.track
            if selectedAudioTrackID != track.id {
                guard let index = player.audioTracks.firstIndex(where: { $0.trackId == track.id })
                else { return }
                player.selectTrack(at: index, type: .audio)
            }
            selectedAudioTrack = track
            selectedAudioTrackID = track.id
            if let stereoMode = selection.stereoMode {
                selectAudioStereoMode(stereoMode)
            }
            return
        }

        player.deselectAllAudioTracks()
        selectedAudioTrack = nil
        selectedAudioTrackID = nil
    }

    private func selectKirinoAudioTrack(
        _ requestedTrack: PlayerAudioTrack, program: DualMonoSelection
    ) {
        guard
            let track = kirinoTracks.first(where: {
                $0.kind == .audio && String($0.id.value) == requestedTrack.id
            })
        else { return }
        enqueueKirinoCommand(operation: "音声選択") { [weak self] engine in
            guard let self else { return }
            let preference = await self.preferredKirinoAudioOutput
            let output: PlayerKirinoAudioOutput
            if preference == .direct {
                output = .direct
            } else {
                let information = await engine.trackInformation()
                let audio = information.tracks.first { $0.id == track.id }?.audio
                output = preference.resolved(for: audio)
            }
            try Task.checkCancellation()
            try await engine.selectAudio(
                .specified(track.id), dualMono: program, output: output.mode)
            await self.storeSubmittedKirinoAudioOutput(output, engine: engine)
        }
    }

    func selectKirinoAudioOutput(_ output: PlayerKirinoAudioOutput) {
        guard canChangeKirinoAudioOutput, kirinoAudioOutputOptions.contains(output) else {
            return
        }
        enqueueKirinoCommand(operation: "音声出力") { [weak self] engine in
            guard let self else { return }
            let information = await engine.trackInformation()
            let selection = information.audioSelection
            guard selection.availability == .available || selection.availability == .pending else {
                return
            }
            let targetID: PlaybackTrackID?
            switch selection.requested {
            case .automatic:
                targetID = selection.appliedTrack
            case .specified(let requested):
                targetID = selection.availability == .pending ? requested : selection.appliedTrack
            case .disabled:
                return
            }
            guard let id = targetID,
                let audio = information.tracks.first(where: { $0.id == id })?.audio,
                output.resolved(for: audio) == output
            else { return }

            let submittedOutput = await self.submittedKirinoAudioOutput
            try Task.checkCancellation()
            if submittedOutput != output {
                let track: TrackSelection =
                    selection.requested == .automatic ? .automatic : .specified(id)
                try await engine.selectAudio(
                    track, dualMono: selection.dualMono ?? .main, output: output.mode)
            }
            await self.storeSubmittedKirinoAudioOutput(
                output, engine: engine, rememberPreference: true)
        }
    }

    private func storeSubmittedKirinoAudioOutput(
        _ output: PlayerKirinoAudioOutput, engine: PlaybackSession, rememberPreference: Bool = false
    ) {
        guard kirinoEngine === engine else { return }
        submittedKirinoAudioOutput = output
        if rememberPreference { preferredKirinoAudioOutput = output }
    }

    private func applyKirinoAudioSelection(_ selection: TrackSelectionValue) {
        kirinoAudioSelectionAvailable = selection.availability == .available
        guard selection.availability != .pending else { return }
        selectedAudioTrackID = selection.appliedTrack.map { String($0.value) }
        selectedAudioTrack = availableAudioTracks.first { $0.id == selectedAudioTrackID }
        kirinoAACProgram = selection.dualMono ?? .main
    }

    private func applyKirinoVideoSelection(_ selection: TrackSelectionValue) {
        guard selection.availability != .pending else { return }
        selectedVideoTrackID = selection.appliedTrack.map { String($0.value) }
        selectedVideoTrack = availableVideoTracks.first { $0.id == selectedVideoTrackID }
    }

    func selectVideoTrack(_ option: PlayerVideoTrack?) {
        if kirinoEngine != nil {
            if let option,
                let track = kirinoTracks.first(where: {
                    $0.kind == .video && String($0.id.value) == option.id
                })
            {
                enqueueKirinoCommand(operation: "映像選択") {
                    try await $0.selectVideo(.specified(track.id))
                }
            } else if option == nil {
                enqueueKirinoCommand(operation: "映像選択") { try await $0.selectVideo(.disabled) }
            }
            return
        }
        guard let player,
            let option,
            let index = player.videoTracks.firstIndex(where: { $0.trackId == option.id })
        else {
            return
        }

        player.selectTrack(at: index, type: .video)
        selectedVideoTrack = option
        selectedVideoTrackID = option.id
    }

    func selectAudioStereoMode(_ mode: PlayerAudioStereoMode) {
        guard supportsVLCPlaybackOptions else { return }
        selectedAudioStereoMode = mode
        applyAudioStereoMode()
    }

    func selectAudioMixMode(_ mode: PlayerAudioMixMode) {
        guard supportsVLCPlaybackOptions else { return }
        selectedAudioMixMode = mode
        applyAudioMixMode()
    }

    func setSubtitleEnabled(_ enabled: Bool) {
        isSubtitleEnabled = enabled
        if kirinoEngine != nil {
            enqueueKirinoCommand(operation: "字幕設定") {
                try await $0.setCaptionSettings(
                    CaptionSettings(
                        visible: enabled, fonts: .init(families: Self.captionFontFamilies)),
                    for: .caption)
            }
            return
        }
        applySubtitleSelection()
    }

    func togglePip() {
        guard isPipAvailable else { return }
        isPipEnabled.toggle()
        pipRequest = PipRequest(enabled: isPipEnabled)
    }

    func setPipEnabled(_ enabled: Bool) {
        guard enabled != isPipEnabled else { return }
        togglePip()
    }

    func setCommercialSkipEnabled(_ enabled: Bool) {
        guard enabled != isCommercialSkipEnabled else { return }
        isCommercialSkipEnabled = enabled
        if !enabled {
            invalidateCommercialSkipUndoForSeek()
        }
        if let engine = kirinoEngine {
            enqueueCommercialSkipConfiguration(for: engine)
        }
    }

    @discardableResult
    private func enqueueCommercialSkipConfiguration(for engine: PlaybackSession)
        -> Task<Void, Error>
    {
        let previous = kirinoCommercialSkipConfigurationTask
        let task = Task { @MainActor [weak self, weak engine] in
            _ = await previous?.result
            guard let self, let engine, self.kirinoEngine === engine else { return }
            do {
                try await engine.setCommercialSkip(
                    .init(
                        searchEffort: .automatic, probeWindowSeconds: 2,
                        notifyBreakStarts: self.isCommercialSkipEnabled))
            } catch {
                self.logger.warning("Commercial skip configuration failed: \(error)")
                throw error
            }
        }
        kirinoCommercialSkipConfigurationTask = task
        return task
    }

    private func invalidateCommercialSkipUndoForSeek() {
        commercialSkipSeekRevision &+= 1
        resetCommercialBreakNotice()
    }

    /// シークや一時停止でスキップを中断できるよう、`enqueueKirinoCommand` の直列キューには載せない。
    func skipCommercial(fromRecommendation: Bool = false) {
        guard fromRecommendation ? canSkipRecommendedCommercial : canSkipCommercial,
            let engine = kirinoEngine
        else { return }
        let seekRevision = commercialSkipSeekRevision
        dismissCommercialBreakRecommendation()
        commercialSkipOperation = .skip(
            recommendationRevision: fromRecommendation ? seekRevision : nil)
        setControlsVisible(true)
        let pending = kirinoCommandTask
        Task { @MainActor [weak self] in
            await pending?.value
            guard let self, self.kirinoEngine === engine else { return }
            defer {
                if self.kirinoEngine === engine {
                    self.commercialSkipOperation = nil
                    if self.showControls { self.startControlsAutoHide() }
                }
            }
            guard self.commercialSkipSeekRevision == seekRevision else { return }
            do {
                let result = try await engine.skipCommercial()
                guard self.kirinoEngine === engine,
                    self.commercialSkipSeekRevision == seekRevision
                else { return }
                self.logger.info("Commercial skip: \(String(describing: result.outcome))")
                if result.outcome == .noBreakFound {
                    self.seekFeedbackRequest = .init(text: "CMスキップ先が見つかりませんでした", duration: 2)
                }
                if result.target != nil, self.supportsCommercialSkip {
                    if result.canUndo {
                        self.offerCommercialSkipUndo(
                            fromRecommendation ? .transportAndNotice : .transport)
                    } else {
                        self.dismissCommercialSkipUndo()
                    }
                }
            } catch PlaybackFailure.cancelled {
                self.logger.debug("Commercial skip cancelled before starting")
            } catch {
                guard self.kirinoEngine === engine else { return }
                self.recordKirinoError(
                    String(describing: error), operation: "CMスキップ", engine: engine)
            }
        }
    }

    func undoCommercialSkip(fromNotice: Bool = false) {
        guard fromNotice ? canUndoCommercialSkipFromNotice : canUndoCommercialSkip,
            let engine = kirinoEngine
        else { return }
        let showsNotice =
            commercialBreakNotice.undoInNotice != nil
            || commercialBreakNotice.recommendation != nil
        commercialSkipOperation = .undo(
            noticeRevision: showsNotice ? commercialSkipSeekRevision : nil)
        let undo = enqueueKirinoCommand(operation: "CMスキップの取り消し", resetsInformation: true) {
            try await $0.undoCommercialSkip()
        } onSuccess: { [weak self] in
            self?.resetCommercialBreakNotice()
        }
        Task { @MainActor [weak self, weak engine] in
            await undo?.value
            guard let self, let engine, self.kirinoEngine === engine else { return }
            self.commercialSkipOperation = nil
        }
    }

    @discardableResult
    func skip(by seconds: Double) -> Bool {
        guard
            PlayerDVRPolicy.canSkip(
                seconds: seconds, seekable: canSeekByTime, canRewind: canRewindPlayback)
        else { return false }
        if isDVRMode || (seconds < 0 && kirinoDVR?.canEnter == true) {
            dataBroadcastSession?.invalidateHybridcastPlayback()
            kirinoDVR?.skip(seconds: seconds)
            return true
        }
        if kirinoEngine != nil {
            guard kirinoPosition?.elapsed != nil else { return false }
            let safeSeconds = min(
                max(seconds, -Double(Int64.max / 1_000_000)),
                Double(Int64.max / 1_000_000))
            invalidateCommercialSkipUndoForSeek()
            enqueueKirinoCommand(operation: "スキップ", resetsInformation: true) {
                let position = await $0.position()
                guard let elapsed = position.elapsed,
                    position.seekCapabilities.elapsed == .available
                else { throw PlaybackFailure.unsupported }
                let duration = position.recordingTime?.duration.map(Self.kirinoSeconds)
                let maximum = min(
                    duration?.nextDown ?? Double(Int64.max / 1_000_000),
                    Double(Int64.max / 1_000_000))
                let target = min(max(0, Self.kirinoSeconds(elapsed) + safeSeconds), maximum)
                _ = try await $0.seek(
                    toElapsed: PlaybackTime(
                        value: Int64(target * 1_000_000), timescale: 1_000_000))
            }
            return true
        }
        let milliseconds = seconds * 1_000
        guard milliseconds >= Double(Int32.min),
            milliseconds <= Double(Int32.max),
            let player
        else {
            return false
        }
        player.jump(withOffset: Int32(milliseconds.rounded()))
        return true
    }

    private func loadAudioTracks() {
        guard let player else {
            if !availableAudioTracks.isEmpty { availableAudioTracks = [] }
            if selectedAudioTrack != nil { selectedAudioTrack = nil }
            return
        }

        let tracks = player.audioTracks
            .filter { !$0.trackId.isEmpty }
            .map(makeAudioTrack)
        // トラック更新イベントは高頻度で発火するため、変化時のみ書き込む
        // （@Observable は同値でも代入のたびに通知し、メニュー等の UI を作り直してしまう）
        if availableAudioTracks != tracks {
            availableAudioTracks = tracks
        }

        let selected = tracks.first(where: { $0.id == selectedAudioTrackID })
        if selectedAudioTrack != selected {
            selectedAudioTrack = selected
        }
    }

    private func makeAudioTrack(_ track: VLCMediaPlayer.Track) -> PlayerAudioTrack {
        let audio = track.audio
        return PlayerAudioTrack(
            id: track.trackId,
            name: track.trackName,
            channels: audio.map { Int($0.channelsNumber) } ?? 0,
            isDualMono: audio?.isDualMono ?? false
        )
    }

    private func updateAudioTrack(withID trackID: String) {
        guard let player,
            let track = player.audioTracks.first(where: { $0.trackId == trackID }),
            let index = availableAudioTracks.firstIndex(where: { $0.id == trackID })
        else {
            loadAudioTracks()
            return
        }

        let updatedTrack = makeAudioTrack(track)
        if availableAudioTracks[index] != updatedTrack {
            availableAudioTracks[index] = updatedTrack
        }
        if selectedAudioTrackID == trackID, selectedAudioTrack != updatedTrack {
            selectedAudioTrack = updatedTrack
        }
    }

    private func refreshAudioTrackState(updatedTrackID: String? = nil) {
        if let updatedTrackID {
            updateAudioTrack(withID: updatedTrackID)
        } else {
            loadAudioTracks()
        }
        syncAudioModesFromVLC()
        applyAudioOutput()
    }

    private func loadVideoTracks() {
        guard let player else {
            if !availableVideoTracks.isEmpty { availableVideoTracks = [] }
            if selectedVideoTrack != nil { selectedVideoTrack = nil }
            return
        }

        let tracks = player.videoTracks
            .filter { !$0.trackId.isEmpty }
            .map { PlayerVideoTrack(id: $0.trackId, name: $0.trackName) }
        if availableVideoTracks != tracks {
            availableVideoTracks = tracks
        }
        let selected = tracks.first(where: { $0.id == selectedVideoTrackID })
        if selectedVideoTrack != selected {
            selectedVideoTrack = selected
        }
    }

    private func refreshSubtitleTrack() {
        guard let player else {
            aribSubtitleTrackID = nil
            return
        }

        aribSubtitleTrackID =
            player.textTracks.first(where: {
                $0.trackName.localizedCaseInsensitiveContains("ARIB subtitles")
            })?.trackId
    }

    private func applySubtitleSelection() {
        guard let player else { return }

        if isSubtitleEnabled,
            let trackId = aribSubtitleTrackID,
            let track = player.textTracks.first(where: { $0.trackId == trackId }),
            selectedTextTrackID != trackId
        {
            player.selectTextTracks([track])
            return
        }

        if !isSubtitleEnabled, selectedTextTrackID != nil {
            player.deselectAllTextTracks()
            selectedTextTrackID = nil
        }
    }

    private func updateOverriddenProgram(from metadata: [String: String]) {
        guard currentPlayable != nil else { return }
        let presentEventItemsPrefix = "PresentEventItems:"

        let serviceId = Int(metadata["ServiceId"] ?? "")
        let networkId = Int(metadata["ServiceNetworkId"] ?? "")
        let presentEventName = metadata["PresentEventName"]?.trimmingCharacters(
            in: .whitespacesAndNewlines)
        let presentEventDesc = metadata["PresentEventDesc"]?.trimmingCharacters(
            in: .whitespacesAndNewlines)
        var presentEventExtended = OrderedDictionary<String, String>()
        let sortedPresentEventExtendedItems =
            metadata
            .filter { $0.key.hasPrefix(presentEventItemsPrefix) }
            .compactMap { item -> (order: String, title: String, value: String)? in
                let rawKey = String(item.key.dropFirst(presentEventItemsPrefix.count))
                guard !rawKey.isEmpty else { return nil }
                let segments = rawKey.split(
                    separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                if segments.count == 2,
                    segments[0].allSatisfy(\.isNumber)
                {
                    let title = String(segments[1]).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !title.isEmpty else { return nil }
                    return (order: String(segments[0]), title: title, value: item.value)
                }
                return (order: "99", title: rawKey, value: item.value)
            }
            .sorted { $0.order < $1.order || ($0.order == $1.order && $0.title < $1.title) }

        for item in sortedPresentEventExtendedItems {
            presentEventExtended[item.title] = item.value
        }

        let startAt: Date? = {
            guard let raw = metadata["PresentEventStartAt"], let value = Double(raw) else {
                return nil
            }
            return Date(timeIntervalSince1970: value)
        }()

        let duration: TimeInterval? = {
            guard let raw = metadata["PresentEventDuration"], let value = TimeInterval(raw) else {
                return nil
            }
            return max(0, value)
        }()

        let hasMetadataProgram =
            (presentEventName?.isEmpty == false)
            || (presentEventDesc?.isEmpty == false)
            || !presentEventExtended.isEmpty
            || startAt != nil
            || duration != nil

        guard hasMetadataProgram else { return }

        let nextProgramOverride = PlayableProgramOverride(
            eventId: nil,
            serviceId: serviceId,
            networkId: networkId,
            startAt: startAt,
            endAt: {
                guard let startAt, let duration else { return nil }
                return startAt.addingTimeInterval(duration)
            }(),
            duration: duration,
            name: presentEventName,
            desc: presentEventDesc,
            extended: presentEventExtended,
            genres: nil
        )
        currentPlayable?.overriddenProgram = nextProgramOverride
    }

    private func updateOverriddenService(from metadata: [String: String]) {
        guard currentPlayable != nil else { return }

        let candidateKeys = [
            "ServiceName",
            "Service",
            "ChannelName",
            "ServiceTitle",
        ]
        let serviceName =
            candidateKeys
            .compactMap { metadata[$0]?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })

        let serviceId = Int(metadata["ServiceId"] ?? "")
        let networkId = Int(metadata["ServiceNetworkId"] ?? metadata["NetworkId"] ?? "")
        guard serviceName != nil || serviceId != nil || networkId != nil else { return }

        currentPlayable?.overriddenService = PlayableServiceOverride(
            serviceId: serviceId,
            networkId: networkId,
            name: serviceName
        )
    }

    private func updateInitialNetworkTime(from metadata: [String: String]) {
        guard currentPlayable != nil else { return }
        if let initialNetworkTimeStr = metadata["InitialNetworkTime"],
            let initialNetworkTime = Double(initialNetworkTimeStr)
        {
            currentPlayable?.initialNetworkTime = Date(timeIntervalSince1970: initialNetworkTime)
        }
    }

    private func updateArtworkLogoIfNeeded(
        artwork: ArtworkPayload?,
        metadata: [String: String],
        media: VLCMedia
    ) {
        guard let artwork else { return }
        guard let expectedPlayableID = currentPlayable?.id else { return }
        guard let targetService = resolvedArtworkLogoTargetService(from: metadata) else { return }

        Task { @MainActor [weak self] in
            guard let self, !self.selectedKirinoForSession else { return }

            let data: Data
            do {
                switch artwork {
                case .fileURL(let artworkURL):
                    data = try await Task.detached(priority: .utility) {
                        try Self.loadArtworkData(from: artworkURL)
                    }.value
                case .data(let artworkData, _):
                    data = artworkData
                }
            } catch {
                self.logger.error(
                    "Failed to load service logo artwork: service=\(targetService.networkId)-\(targetService.serviceId), artwork=\(artwork.logDescription), error=\(error)"
                )
                return
            }

            guard self.currentPlayable?.id == expectedPlayableID,
                let currentMedia = self.player?.media,
                currentMedia === media
            else {
                self.logger.debug("ignored artwork update for stale media")
                return
            }

            guard
                let updatedLogo = await self.cacheStore?.cacheLogo(
                    serviceId: targetService.serviceId,
                    networkId: targetService.networkId,
                    data: data,
                    preferredID: targetService.preferredLogoID
                )
            else {
                return
            }

            self.logger.info(
                "Updated service logo from artwork: service=\(targetService.networkId)-\(targetService.serviceId)"
            )

            guard self.currentPlayable?.id == expectedPlayableID,
                let currentMedia = self.player?.media,
                currentMedia === media
            else {
                self.logger.debug("skipped live logo refresh for stale media after cache update")
                return
            }

            self.manager?.updateLogo(updatedLogo)
        }
    }

    private func resolvedArtworkLogoTargetService(from metadata: [String: String]) -> (
        serviceId: Int,
        networkId: Int,
        preferredLogoID: String?
    )? {
        if let displayService = currentPlayable?.displayService {
            return (
                serviceId: displayService.serviceId,
                networkId: displayService.networkId,
                preferredLogoID: currentPlayable?.service?.id
            )
        }

        guard let serviceId = Int(metadata["ServiceId"] ?? ""),
            let networkId = Int(metadata["ServiceNetworkId"] ?? metadata["NetworkId"] ?? "")
        else {
            return nil
        }

        return (
            serviceId: serviceId,
            networkId: networkId,
            preferredLogoID: currentPlayable?.service?.id
        )
    }

    nonisolated private static func loadArtworkData(from artwork: String) throws -> Data {
        guard let url = URL(string: artwork), url.isFileURL else {
            throw URLError(.badURL)
        }
        return try Data(contentsOf: url)
    }

    @MainActor
    private static func resolvedArtworkPayload(from rawArtwork: Any?) -> ArtworkPayload? {
        guard let rawArtwork else { return nil }

        if let artworkURL = rawArtwork as? URL {
            let absoluteString = artworkURL.absoluteString.trimmingCharacters(
                in: .whitespacesAndNewlines)
            guard !absoluteString.isEmpty else { return nil }
            return .fileURL(absoluteString)
        }

        if let artworkString = rawArtwork as? String {
            let trimmed = artworkString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return .fileURL(trimmed)
        }

        if let artworkData = rawArtwork as? Data, !artworkData.isEmpty {
            return .data(artworkData, description: "Data(\(artworkData.count) bytes)")
        }

        #if canImport(UIKit)
            if let artworkImage = rawArtwork as? UIImage,
                let artworkData = artworkImage.pngData(),
                !artworkData.isEmpty
            {
                return .data(artworkData, description: "UIImage")
            }
        #elseif canImport(AppKit)
            if let artworkImage = rawArtwork as? NSImage,
                let artworkData = pngData(from: artworkImage),
                !artworkData.isEmpty
            {
                return .data(artworkData, description: "NSImage")
            }
        #endif

        return nil
    }

    #if canImport(AppKit)
        nonisolated private static func pngData(from image: NSImage) -> Data? {
            var proposedRect = CGRect(origin: .zero, size: image.size)
            if let cgImage = image.cgImage(forProposedRect: &proposedRect, context: nil, hints: nil)
            {
                return NSBitmapImageRep(cgImage: cgImage).representation(
                    using: .png, properties: [:])
            }

            guard let tiffData = image.tiffRepresentation,
                let bitmap = NSBitmapImageRep(data: tiffData)
            else {
                return nil
            }
            return bitmap.representation(using: .png, properties: [:])
        }
    #endif

    func startPeriodicRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        cancelPeriodicProgramRefreshTask()
        guard let playable = currentPlayable,
            case .liveService = playable.source
        else {
            nextProgram = nil
            return
        }

        refreshTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.schedulePeriodicProgramRefresh()
            }
        }
    }

    private func schedulePeriodicProgramRefresh() {
        guard periodicProgramRefreshTask == nil,
            let manager,
            let playable = currentPlayable
        else { return }

        let expectedPlayableID = playable.id
        let taskID = UUID()
        periodicProgramRefreshTaskID = taskID
        periodicProgramRefreshTask = Task { @MainActor [weak self] in
            defer {
                self?.finishPeriodicProgramRefreshTask(id: taskID)
            }
            guard
                let result = await Self.loadProgramInfo(
                    manager: manager,
                    playable: playable
                ),
                !Task.isCancelled,
                self?.currentPlayable?.id == expectedPlayableID
            else { return }
            self?.applyProgramInfo(
                result,
                expectedPlayableID: expectedPlayableID
            )
        }
    }

    private func finishPeriodicProgramRefreshTask(id: UUID) {
        guard periodicProgramRefreshTaskID == id else { return }
        periodicProgramRefreshTaskID = nil
        periodicProgramRefreshTask = nil
    }

    private func cancelPeriodicProgramRefreshTask() {
        periodicProgramRefreshTask?.cancel()
        periodicProgramRefreshTask = nil
        periodicProgramRefreshTaskID = nil
    }

    private static func loadProgramInfo(
        manager: ServerManager,
        playable: Playable
    ) async -> ProgramInfoRefreshResult? {
        switch playable.source {
        case .liveService(let serviceUniqueId):
            let resolvedService =
                playable.displayService ?? manager.service(serviceUniqueId: serviceUniqueId)
            guard let resolvedService else { return .clear }
            let current = await manager.currentProgram(for: resolvedService)
            guard !Task.isCancelled else { return nil }
            let next = await manager.nextProgram(
                for: resolvedService,
                currentProgram: current
            )
            guard !Task.isCancelled else { return nil }
            return .update(current: current, next: next)
        default:
            return .clear
        }
    }

    func refreshProgramInfo() async {
        guard let manager = manager, let playable = currentPlayable else { return }
        let expectedPlayableID = playable.id
        guard let result = await Self.loadProgramInfo(manager: manager, playable: playable),
            !Task.isCancelled,
            currentPlayable?.id == expectedPlayableID
        else { return }
        applyProgramInfo(result, expectedPlayableID: expectedPlayableID)
    }

    private func applyProgramInfo(
        _ result: ProgramInfoRefreshResult,
        expectedPlayableID: String
    ) {
        switch result {
        case .clear:
            guard currentPlayable?.id == expectedPlayableID else { return }
            guard !selectedKirinoForSession || !hasKirinoFollowingInformation else { return }
            if nextProgram != nil {
                nextProgram = nil
            }
        case .update(let current, let next):
            applyProgramInfo(
                current: current,
                next: next,
                expectedPlayableID: expectedPlayableID
            )
        }
    }

    func refreshProgramInfo(
        using snapshot: ProgramDisplaySnapshot,
        expectedPlayableID: String
    ) async {
        guard let manager, let playable = currentPlayable,
            playable.id == expectedPlayableID
        else { return }
        switch playable.source {
        case .liveService(let serviceUniqueId):
            let resolvedService =
                playable.displayService ?? manager.service(serviceUniqueId: serviceUniqueId)
            guard let resolvedService else {
                guard currentPlayable?.id == expectedPlayableID else { return }
                guard !selectedKirinoForSession || !hasKirinoFollowingInformation else { return }
                if nextProgram != nil {
                    nextProgram = nil
                }
                return
            }

            let key = ProgramServiceKey(
                serviceId: resolvedService.serviceId,
                networkId: resolvedService.networkId
            )
            guard currentPlayable?.id == expectedPlayableID else { return }
            let current = snapshot.currentPrograms[key]
            let next = await manager.nextProgram(for: resolvedService, currentProgram: current)
            applyProgramInfo(
                current: current,
                next: next,
                expectedPlayableID: expectedPlayableID
            )
        default:
            guard currentPlayable?.id == expectedPlayableID else { return }
            guard !selectedKirinoForSession || !hasKirinoFollowingInformation else { return }
            if nextProgram != nil {
                nextProgram = nil
            }
        }
    }

    private func applyProgramInfo(
        current: Program?,
        next: Program?,
        expectedPlayableID: String
    ) {
        guard currentPlayable?.id == expectedPlayableID else { return }
        let resolvedNext =
            selectedKirinoForSession && hasKirinoFollowingInformation
            ? kirinoFollowingProgram : next
        let didChange = currentPlayable?.program != current || nextProgram != resolvedNext
        if currentPlayable?.program != current { currentPlayable?.program = current }
        if nextProgram != resolvedNext { nextProgram = resolvedNext }
        if didChange { dataBroadcastSession?.refreshProgramInfo() }
    }

    private func updateKirinoServiceID(_ serviceID: PlaybackServiceID?) {
        guard kirinoServiceID != serviceID else { return }
        resetCommercialBreakNotice()
        kirinoServiceID = serviceID
        kirinoProgramService = nil
        kirinoProgramPresentation = .init()
        kirinoInformationScope = nil
        if let playable = currentPlayable {
            publishKirinoProgram(on: playable)
        }
    }

    private func applyKirinoServiceInformation(
        _ information: ServiceContentValue,
        playable: inout Playable
    ) {
        guard let selectedService = kirinoServiceID else { return }
        if let service = KirinoSIMapper.service(
            in: information.services, selected: selectedService)
        {
            kirinoProgramService = service
            playable.overriddenService = service.originalNetworkID.map { networkID in
                PlayableServiceOverride(
                    serviceId: Int(service.serviceID), networkId: Int(networkID),
                    transportStreamId: Int(service.streamID), name: service.name)
            }
        } else if information.services.contains(where: { $0.id == selectedService })
            || information.state == .available || information.state == .absent
            || information.state == .unsupported
        {
            kirinoProgramService = nil
            playable.overriddenService = nil
            kirinoProgramPresentation.resetPresented()
            kirinoProgramPresentation.received = nil
            return
        }
        guard let service = kirinoProgramService else { return }
        switch information.programState {
        case .absent:
            kirinoProgramPresentation.received = nil
        case .available, .partial, .limited:
            let programs = information.programs.compactMap {
                KirinoSIMapper.program($0, service: service)
            }
            let present = programs.filter { !$0.content.following }
            if present.count == 1, let present = present.first {
                let following = programs.filter {
                    $0.content.following && $0.sharesSignalling(with: present)
                }
                kirinoProgramPresentation.received = kirinoProgramContent(
                    present: present, following: following.count == 1 ? following.first : nil,
                    expectedPlayableID: playable.id)
            } else if information.programState == .available {
                kirinoProgramPresentation.received = nil
            }
        case .unobserved, .stale, .unsupported:
            break
        }
    }

    private func applyKirinoPresentFollowing(
        _ snapshot: PresentedProgramValue, expectedPlayableID: String
    ) {
        guard currentPlayable?.id == expectedPlayableID else { return }
        guard snapshot.state == .known, let content = snapshot.present,
            !content.following, let service = kirinoProgramService,
            let present = KirinoSIMapper.program(content, service: service)
        else {
            kirinoProgramPresentation.presented = nil
            return
        }
        kirinoProgramPresentation.presented = kirinoProgramContent(
            present: present,
            following: snapshot.following.flatMap {
                KirinoSIMapper.program($0, service: service)
            },
            expectedPlayableID: expectedPlayableID)
    }

    private func kirinoProgramContent(
        present: KirinoSIMapper.Program, following: KirinoSIMapper.Program?,
        expectedPlayableID: String
    ) -> KirinoProgramContent {
        let matchingFollowing = following.flatMap { event in
            event.content.following && event.sharesSignalling(with: present) ? event : nil
        }
        return KirinoProgramContent(
            present: KirinoSIMapper.programOverride(present),
            following: kirinoProgram(matchingFollowing, expectedPlayableID: expectedPlayableID))
    }

    private func publishKirinoProgram(on original: Playable) {
        let selected = kirinoProgramPresentation.selected(
            allowsReceived: kirinoLiveSession != nil && !usesBufferedPlayback)
        var playable = original
        playable.programAvailability = selected == nil ? .unavailable : .available
        playable.overriddenProgram = selected?.present
        hasKirinoFollowingInformation = true
        kirinoFollowingProgram = selected?.following
        let didChange = currentPlayable != playable || nextProgram != selected?.following
        if currentPlayable != playable { currentPlayable = playable }
        if nextProgram != selected?.following { nextProgram = selected?.following }
        if didChange { dataBroadcastSession?.refreshProgramInfo() }
    }

    private func updateKirinoTracks(_ information: TrackInformationValue) {
        if kirinoTrackInformation != information { kirinoTrackInformation = information }
        let tracks = information.tracks
        if let track = tracks.first(where: {
            $0.kind == .video && $0.id == information.videoSelection.appliedTrack
        }) {
            crashReporter.update { context in
                let previous = context.video
                var video = PlaybackCrashContext.Video(codec: track.codec, metadata: track.video)
                video.bitDepth = previous?.bitDepth
                video.fieldOrder = previous?.fieldOrder
                video.decodeMode = previous?.decodeMode
                video.framesPerSecond = video.framesPerSecond ?? previous?.framesPerSecond
                context.video = video
            }
        }
        let audioTracks = tracks.compactMap { track -> PlayerAudioTrack? in
            guard track.kind == .audio else { return nil }
            return PlayerAudioTrack(
                id: String(track.id.value), name: track.languages.first?.code ?? "音声",
                channels: Int(track.audio?.channels ?? 0),
                isDualMono: track.audio?.layout == .dualMono
                    || track.audio?.declaredLayout == .dualMono)
        }
        if availableAudioTracks != audioTracks { availableAudioTracks = audioTracks }
        let videoTracks = tracks.compactMap { track -> PlayerVideoTrack? in
            guard track.kind == .video else { return nil }
            return PlayerVideoTrack(
                id: String(track.id.value), name: String(describing: track.codec))
        }
        if availableVideoTracks != videoTracks { availableVideoTracks = videoTracks }
        selectedAudioTrack = availableAudioTracks.first { $0.id == selectedAudioTrackID }
        selectedVideoTrack = availableVideoTracks.first { $0.id == selectedVideoTrackID }
    }

    private func kirinoProgram(
        _ event: KirinoSIMapper.Program?, expectedPlayableID: String
    ) -> Program? {
        guard let event, currentPlayable?.id == expectedPlayableID else { return nil }
        var program = KirinoSIMapper.programOverride(event).toProgramOrNil()
        program?.id =
            "kirino-\(event.originalNetworkID)-\(event.streamID)-\(event.serviceID)-\(event.content.eventID)"
        program?.serverId = currentPlayable?.serverId ?? ""
        return program
    }

    func collapse() {
        mode = .mini
    }

    func expand() {
        mode = .expanded
    }

    func enterFullscreen() {
        mode = .fullscreen
    }

    func exitFullscreen() {
        mode = .expanded
    }

    func tapControls() {
        setControlsVisible(!showControls)
    }

    func setControlsVisible(_ visible: Bool) {
        withAnimation(.easeInOut(duration: 0.2)) {
            showControls = visible
        }
        if visible {
            startControlsAutoHide()
        } else {
            controlsTimer?.invalidate()
            controlsTimer = nil
        }
    }

    private func startControlsAutoHide() {
        controlsTimer?.invalidate()
        guard !keepsControlsVisible else { return }
        controlsTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                guard !self.keepsControlsVisible else { return }
                if self.isScrubbing || self.commercialSkipControl == .skipping {
                    self.startControlsAutoHide()
                    return
                }
                withAnimation(.easeInOut(duration: 0.2)) {
                    self.showControls = false
                }
            }
        }
    }

    func close() {
        savePlaybackPositionIfNeeded()
        cleanup(releasePlayer: true)
        currentPlayable = nil
        nextProgram = nil
        didApplyInitialPlaybackRestore = false
        playbackStatus = .init(
            playerID: nil, playableID: nil, isPlaying: false, time: 0, position: 0,
            rate: playbackRate)
    }

    func stop() {
        if selectedKirinoForSession {
            dataBroadcastSession?.stop()
            dataBroadcastSession = nil
        }
        _ = endScrubbing()
        savePlaybackPositionIfNeeded()
        cancelPlaybackOperationTasks()
        player?.stop()
        if let player { Self.releasePlaybackAudioSession(owner: player) }
        kirinoEventTask?.cancel()
        kirinoEventTask = nil
        kirinoInformationTask?.cancel()
        kirinoInformationTask = nil
        let recordingToFinish = finishNativeRecording()
        let dvrToRelease = kirinoDVR
        kirinoDVR = nil
        let liveToRelease = kirinoLiveSession
        kirinoLiveSession = nil
        kirinoDVRSettings = nil
        kirinoRecordingAvailable = false
        let engineToRelease = kirinoEngine
        kirinoCommandTask?.cancel()
        let pendingCommands = kirinoCommandTask
        kirinoCommandTask = nil
        kirinoEngine = nil
        kirinoPlaybackState = nil
        kirinoIsPrepared = false
        isKirinoBuffering = false
        kirinoPosition = nil
        if let engineToRelease {
            playerTeardownTask = Task {
                await pendingCommands?.value
                await dvrToRelease?.close()
                await recordingToFinish?.value
                await liveToRelease?.close()
                await Self.stopKirinoPlaybackEngine(engineToRelease)
            }
        }
        if isRecording {
            player?.stopRecording()
            isRecording = false
        }
        isPlaying = false
        isPlaybackLoading = false
        isPlaybackSeeking = false
        playbackStatus = .init(
            playerID: self.id, playableID: currentPlayable?.id, isPlaying: false, time: 0,
            position: 0,
            rate: playbackRate)
    }

    private func cancelPlaybackStartTask() {
        playbackStartTask?.cancel()
        if let continuation = drawableReadyContinuation {
            drawableReadyContinuation = nil
            continuation.resume()
        }
        playbackStartTask = nil
        playbackStartID = nil
    }

    func playerDrawableDidBind(_ boundPlayer: VLCMediaPlayer) {
        guard player === boundPlayer,
            let continuation = drawableReadyContinuation
        else { return }
        drawableReadyContinuation = nil
        continuation.resume()
    }

    private func cancelPlaybackOperationTasks() {
        crashReporter.end()
        resetCommercialBreakNotice()
        kirinoCaptureTask?.cancel()
        cancelPlaybackStartTask()
        playbackTransitionTask?.cancel()
        playbackTransitionTask = nil
        trackLoadingTask?.cancel()
        trackLoadingTask = nil
        playbackMetadataTask?.cancel()
        playbackMetadataTask = nil
        playbackMetadataTaskID = nil
        bmlTuneTask?.cancel()
        bmlTuneTask = nil
        requestedPlayingState = nil
        playbackTransitionID = nil
        restoreAfterPlayingTask?.cancel()
        restoreAfterPlayingTask = nil
        restoreAfterPlayingTaskID = nil
        didObservePlayingForRestore = false
        didStartPlayback = false
        didObservePlaybackProgressForRestore = false
        clearPlaybackPositionBuffers()
    }

    func cleanup(releasePlayer: Bool = false) {
        _ = endScrubbing()
        dataBroadcastSession?.stop()
        dataBroadcastSession = nil
        savePlaybackPositionIfNeeded()
        cancelPlaybackOperationTasks()
        kirinoEventTask?.cancel()
        kirinoEventTask = nil
        kirinoInformationTask?.cancel()
        kirinoInformationTask = nil
        let recordingToFinish = finishNativeRecording()
        let dvrToRelease = kirinoDVR
        kirinoDVR = nil
        let liveToRelease = kirinoLiveSession
        kirinoLiveSession = nil
        kirinoDVRSettings = nil
        kirinoRecordingAvailable = false
        let engineToRelease = kirinoEngine
        kirinoCommandTask?.cancel()
        let pendingCommands = kirinoCommandTask
        kirinoCommandTask = nil
        kirinoEngine = nil
        kirinoPlaybackState = nil
        kirinoIsPrepared = false
        isKirinoBuffering = false
        kirinoPosition = nil
        kirinoFollowingProgram = nil
        hasKirinoFollowingInformation = false
        kirinoProgramPresentation = .init()
        kirinoProgramService = nil
        kirinoInformationScope = nil
        kirinoTrackInformation = nil
        kirinoInputFormat = nil
        kirinoServiceID = nil
        kirinoAACProgram = .main
        captionUpdateTask?.cancel()
        captionUpdateTask = nil
        captionUpdateTaskID = nil
        pendingCaptionUpdates.removeAll(keepingCapacity: false)
        refreshTimer?.invalidate()
        refreshTimer = nil
        cancelPeriodicProgramRefreshTask()
        programBootstrapRefreshTask?.cancel()
        programBootstrapRefreshTask = nil
        controlsTimer?.invalidate()
        controlsTimer = nil

        if releasePlayer {
            let playerToRelease = player
            let wasRecording = isRecording
            player?.media?.delegate = nil
            player?.delegate = nil
            player?.drawable = nil
            player = nil
            isRecording = false

            if let playerToRelease {
                let teardown = VLCMediaPlayerTeardown(player: playerToRelease)
                playerTeardownTask = Task {
                    await teardown.stopAndRelease(wasRecording: wasRecording)
                    Self.releasePlaybackAudioSession(owner: playerToRelease)
                    await pendingCommands?.value
                    if let engineToRelease {
                        await dvrToRelease?.close()
                        await recordingToFinish?.value
                        await liveToRelease?.close()
                        await Self.stopKirinoPlaybackEngine(engineToRelease)
                    }
                }
            } else if let engineToRelease {
                playerTeardownTask = Task {
                    await pendingCommands?.value
                    await dvrToRelease?.close()
                    await recordingToFinish?.value
                    await liveToRelease?.close()
                    await Self.stopKirinoPlaybackEngine(engineToRelease)
                }
            }
        } else {
            player?.stop()
            if let player { Self.releasePlaybackAudioSession(owner: player) }
            if isRecording {
                player?.stopRecording()
                isRecording = false
            }
            if let engineToRelease {
                playerTeardownTask = Task {
                    await pendingCommands?.value
                    await dvrToRelease?.close()
                    await recordingToFinish?.value
                    await liveToRelease?.close()
                    await Self.stopKirinoPlaybackEngine(engineToRelease)
                }
            }
        }

        isPlaying = false
        isPlaybackLoading = false
        isPlaybackSeeking = false
        isPipEnabled = false
        isPipAvailable = false
        pipRequest = nil
        availableAudioTracks = []
        selectedAudioTrack = nil
        selectedAudioTrackID = nil
        availableVideoTracks = []
        selectedVideoTrack = nil
        selectedVideoTrackID = nil
        aribSubtitleTrackID = nil
        selectedTextTrackID = nil

        releaseSecurityScopedPlaybackURL()
    }

    private func setupDataBroadcastSessionIfNeeded() {
        dataBroadcastSession?.stop()
        dataBroadcastSession = nil

        guard DataBroadcastSettings.isEnabled() else { return }
        let endpoint: DataBroadcastEndpoint?
        if case .liveService = currentPlayable?.source,
            let serverId = currentPlayable?.serverId,
            let provider = manager?.providers[serverId] as? (any DataBroadcastProviding),
            let service = currentPlayable?.displayService,
            let serverEndpoint = provider.dataBroadcastEndpoint(for: service)
        {
            endpoint = serverEndpoint
        } else {
            guard selectedKirinoForSession else { return }
            endpoint = nil
        }

        let session = DataBroadcastSession(
            endpoint: endpoint,
            canUseHybridcast: { [weak self] in
                guard let self, case .liveService = self.currentPlayable?.source else {
                    return false
                }
                return self.selectedKirinoForSession
                    && self.currentPlayable?.displayService?.isTerrestrialNetwork == true
                    && self.requestedPlayingState != false
                    && (self.kirinoDVR?.mode ?? .live) == .live
            },
            programInfoProvider: { [weak self] in
                self?.makeBMLProgramInfoPayload()
            },
            tuneHandler: { [weak self] request in
                self?.handleBMLTuneRequest(request)
            },
            audioStreamHandler: { [weak self] request in
                self?.handleBMLAudioStreamRequest(request)
            }
        )
        session.setAudioOutput(volume: volume, isMuted: isMuted)
        dataBroadcastSession = session
    }

    private func handleBMLTuneRequest(_ request: BMLTuneRequest) {
        let expectedPlayableID = currentPlayable?.id
        bmlTuneTask?.cancel()
        bmlTuneTask = nil
        guard let expectedPlayableID,
            currentPlayable?.id == expectedPlayableID
        else { return }
        if let currentService = currentPlayable?.displayService,
            request.matches(currentService)
        {
            return
        }
        guard let manager,
            let service = manager.bmlTuneService(
                for: request,
                preferredServerId: currentPlayable?.serverId
            )
        else {
            logger.warning("BML tune target is unavailable")
            return
        }
        guard let provider = manager.liveProvider(for: service.serverId) else { return }
        let taskLogger = logger

        bmlTuneTask = Task { @MainActor [weak self] in
            let currentProgram = await manager.currentProgram(for: service)
            guard !Task.isCancelled,
                self?.currentPlayable?.id == expectedPlayableID
            else { return }

            do {
                let playable = try provider.buildLiveStreamPlayable(
                    service: service, currentProgram: currentProgram)
                self?.play(playable: playable)
            } catch {
                taskLogger.warning("BML tune failed: \(error)")
            }
        }
    }

    /// BMLの音声ES切替をPIDまたは序数で解決する。デュアルモノの主/副は、
    /// VLCでは左右チャンネル、KirinoPlayerではAACプログラムを選択する。
    private func handleBMLAudioStreamRequest(_ request: BMLAudioStreamRequest) {
        if selectedKirinoForSession {
            guard request.channelId != 3 else {
                logger.warning("BML main+sub audio is unsupported by KirinoPlayer")
                return
            }
            guard
                let index = Self.bmlTrackIndex(
                    trackIds: availableAudioTracks.map(\.id), pid: request.pid,
                    ordinal: request.audioIndex)
            else {
                logger.warning("BML audio track is unavailable in KirinoPlayer")
                return
            }
            let track = availableAudioTracks[index]
            selectKirinoAudioTrack(track, program: request.channelId == 2 ? .sub : .main)
            return
        }
        guard let player else { return }
        let tracks = player.audioTracks
        guard
            let index = Self.bmlTrackIndex(
                trackIds: tracks.map { $0.trackId },
                pid: request.pid, ordinal: request.audioIndex)
        else {
            logger.warning(
                "BML setMainAudioStream: no matching audio track (componentId=\(request.componentId) pid=\(String(describing: request.pid)) trackIds=\(tracks.map { $0.trackId }))"
            )
            return
        }
        logger.info(
            "BML setMainAudioStream: selecting audio track \(index) (trackId=\(tracks[index].trackId) channelId=\(String(describing: request.channelId)))"
        )
        player.selectTrack(at: index, type: .audio)
        selectedAudioTrackID = tracks[index].trackId
        selectedAudioTrack = availableAudioTracks.first(where: { $0.id == tracks[index].trackId })

        // TR-B14の音声チャンネルID: 1=主(デュアルモノ左), 2=副(右), 3=主+副
        switch request.channelId {
        case 1:
            selectAudioStereoMode(.left)
        case 2:
            selectAudioStereoMode(.right)
        case 3:
            selectAudioStereoMode(.stereo)
        default:
            // チャンネル指定なし: 以前のBML切替で左右に振っていた場合のみ戻す
            // (ユーザーが選んだその他のモードには触らない)。
            if selectedAudioStereoMode == .left || selectedAudioStereoMode == .right {
                selectAudioStereoMode(.unset)
            }
        }
    }

    /// VLC 4のTrackIdはTS demuxではESのID(=PID)由来の安定ID ("audio/362"の
    /// ような形式)。まずPIDの一致で照合し、TrackIdの形式が想定と違った場合は
    /// PMT内の同種ES序数で照合する。テスト容易性のためnonisolated static。
    nonisolated static func bmlTrackIndex(trackIds: [String], pid: Int?, ordinal: Int?) -> Int? {
        if let pid {
            let pidString = String(pid)
            if let index = trackIds.firstIndex(where: { trackId in
                trackId == pidString
                    || trackId.split(separator: "/").last.map(String.init) == pidString
            }) {
                return index
            }
        }
        if let ordinal, trackIds.indices.contains(ordinal) {
            return ordinal
        }
        return nil
    }

    private func makeBMLProgramInfoPayload() -> BMLProgramInfoPayload? {
        guard let service = currentPlayable?.displayService else { return nil }
        let program = currentPlayable?.displayProgram
        let following = nextProgram.flatMap { next in
            next.serviceId == service.serviceId && next.networkId == service.networkId ? next : nil
        }
        return BMLProgramInfoPayload(
            originalNetworkId: service.networkId,
            transportStreamId: service.transportStreamId,
            serviceId: service.serviceId,
            eventId: program?.eventId,
            eventName: program?.name,
            startTimeUnixMillis: program.map { $0.startAt.timeIntervalSince1970 * 1000 },
            durationSeconds: program?.duration,
            indefiniteDuration: false,
            networkId: service.networkId,
            eventDescription: program?.desc,
            eventExtendedText: program?.extended?.map { "\($0.key)\n\($0.value)" }.joined(
                separator: "\n"),
            following: following.map { next in
                BMLFollowingProgramInfoPayload(
                    eventId: next.eventId, name: next.name,
                    startTimeUnixMillis: next.startAt.timeIntervalSince1970 * 1000,
                    durationSeconds: next.duration, description: next.desc)
            }
        )
    }

    func pressBMLDataButton() {
        _ = pressBMLKey(.data)
    }

    @discardableResult
    func pressBMLKey(_ key: ARIBRemoteKey) -> Bool {
        guard let session = dataBroadcastSession else { return false }
        if key == .data {
            guard session.canPressDataButton else { return false }
            session.pressDataButton()
            return true
        }

        guard session.isInputActive, session.acceptsKey(key) else { return false }
        if let requiredGroup = key.requiredGroup {
            guard bmlContentVisible,
                session.usedKeyGroups.contains(requiredGroup.rawValue)
            else {
                return false
            }
        }

        session.sendKey(down: true, aribKeyCode: key.rawValue)
        session.sendKey(down: false, aribKeyCode: key.rawValue)
        return true
    }

    private func clearPlaybackPositionBuffers() {
        playbackPositionBuffers = (-1, -1)
        playbackPositionLastRotationTime = nil
        playbackPositionActiveBuffer = 0
    }

    func discardPendingPlaybackPosition(for playableID: String) {
        guard currentPlayable?.id == playableID else { return }
        restoreAfterPlayingTask?.cancel()
        restoreAfterPlayingTask = nil
        restoreAfterPlayingTaskID = nil
        didApplyInitialPlaybackRestore = true
        clearPlaybackPositionBuffers()
    }

    private func savePlaybackPositionIfNeeded() {
        guard let playable = currentPlayable,
            playable.source.isRestorablePositionSource
        else { return }
        guard didApplyInitialPlaybackRestore else {
            return
        }
        let basePosition: Float
        let time: Double
        if selectedKirinoForSession {
            guard canTogglePlayPause, let snapshot = kirinoPosition,
                snapshot.state != .preparing, snapshot.mediaTime.valid,
                let fraction = snapshot.bytePosition?.fraction, fraction.isFinite
            else { return }
            basePosition = Float(fraction)
            time = Self.kirinoSeconds(snapshot.mediaTime)
        } else {
            let liveBytePosition = player.map { Float($0.bytePosition) } ?? 0
            // 採用順
            // player.bytePosition > 0 (MPEG-TS のみ)
            // playbackStatus.bytePosition > 0 (MPEG-TS のみ)
            // player.position > 0
            // playbackStatus.position > 0
            basePosition = {
                if liveBytePosition > 0 { return liveBytePosition }
                if playbackStatus.bytePosition > 0 { return playbackStatus.bytePosition }
                let livePosition = player.map { Float($0.position) } ?? 0
                if livePosition > 0 { return livePosition }
                return playbackStatus.position
            }()
            time = playbackStatus.time
            guard time > 0 else { return }
        }
        let position = min(max(basePosition, 0), 1)
        guard position > 0 else { return }

        // 現在posをアクティブバッファに記録する
        if playbackPositionActiveBuffer == 0 {
            playbackPositionBuffers.0 = position
        } else {
            playbackPositionBuffers.1 = position
        }

        // 初回はtimeを記録して終了
        guard let lastRotationTime = playbackPositionLastRotationTime else {
            playbackPositionLastRotationTime = time
            return
        }

        // 前回timeから10秒以上変化していればローテーション
        guard abs(time - lastRotationTime) >= 10 else { return }

        // 古いposを復元位置として記録する
        let staleBuffer = playbackPositionActiveBuffer == 0 ? 1 : 0
        let stalePosition =
            staleBuffer == 0 ? playbackPositionBuffers.0 : playbackPositionBuffers.1
        if stalePosition > 0 {
            cacheStore?.setPlaybackPosition(stalePosition, for: playable.id)
        }

        // バッファをローテーション
        playbackPositionActiveBuffer = staleBuffer
        playbackPositionLastRotationTime = time
    }

    private func startProgramBootstrapRefreshLoop() {
        programBootstrapRefreshTask?.cancel()
        programBootstrapRefreshTask = nil
        guard let manager, let playable = currentPlayable,
            case .liveService = playable.source
        else { return }
        let expectedPlayableID = playable.id

        programBootstrapRefreshTask = Task { @MainActor [weak self] in
            let deadline = Date().addingTimeInterval(30)
            while !Task.isCancelled {
                guard
                    let result = await Self.loadProgramInfo(
                        manager: manager,
                        playable: playable
                    ),
                    !Task.isCancelled,
                    self?.currentPlayable?.id == expectedPlayableID
                else { break }
                self?.applyProgramInfo(
                    result,
                    expectedPlayableID: expectedPlayableID
                )

                if self?.currentPlayable?.program != nil {
                    break
                }
                if Date() >= deadline {
                    break
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func requestPlaybackRestoreIfPossible(trigger: String) {
        guard !didApplyInitialPlaybackRestore else { return }
        if selectedKirinoForSession, !kirinoCanRestorePosition { return }
        guard restoreAfterPlayingTask == nil else { return }
        guard didObservePlayingForRestore else { return }
        guard let playable = currentPlayable,
            playable.source.isRestorablePositionSource
        else { return }

        let hasKnownDuration =
            (playable.length ?? 0) > 0
            || (player?.media?.length.intValue ?? 0) > 0
        let hasLoadCompletedSignal = didObservePlaybackProgressForRestore
        guard selectedKirinoForSession || hasKnownDuration || hasLoadCompletedSignal else {
            logger.debug(
                "restore waiting for duration/progress: id=\(playable.id), trigger=\(trigger), length=\(playable.length ?? 0), progress=\(didObservePlaybackProgressForRestore)"
            )
            return
        }

        let expectedID = playable.id
        let taskID = UUID()
        restoreAfterPlayingTaskID = taskID
        restoreAfterPlayingTask = Task { @MainActor [weak self] in
            defer {
                if self?.restoreAfterPlayingTaskID == taskID {
                    self?.restoreAfterPlayingTask = nil
                    self?.restoreAfterPlayingTaskID = nil
                    self?.logger.debug(
                        "restore task finished: id=\(expectedID), trigger=\(trigger), didApply=\(self?.didApplyInitialPlaybackRestore == true)"
                    )
                }
            }

            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled,
                self?.didApplyInitialPlaybackRestore == false,
                self?.currentPlayable?.id == expectedID
            else { return }

            guard let cacheStore = self?.cacheStore else {
                self?.didApplyInitialPlaybackRestore = true
                self?.logger.info(
                    "playback restore skipped: cacheStore not ready id=\(expectedID)")
                return
            }
            let position = await cacheStore.loadPlaybackPosition(playableID: expectedID)
            guard !Task.isCancelled,
                self?.currentPlayable?.id == expectedID
            else { return }
            if self?.selectedKirinoForSession == true, self?.kirinoCanRestorePosition != true {
                return
            }
            self?.didApplyInitialPlaybackRestore = true
            guard let position else {
                self?.logger.info("no playback position found: id=\(expectedID)")
                return
            }
            guard !Task.isCancelled, position > 0, position < 1 else {
                if !Task.isCancelled {
                    self?.logger.info(
                        "playback position skipped by range: id=\(expectedID), position=\(position)"
                    )
                }
                return
            }
            guard self?.currentPlayable?.id == expectedID else { return }
            if let engine = self?.kirinoEngine {
                self?.invalidateCommercialSkipUndoForSeek()
                let seekTask = self?.enqueueKirinoCommand(
                    operation: "再生位置復元", resetsInformation: true
                ) { commandEngine in
                    guard commandEngine === engine else { return }
                    _ = try await commandEngine.seek(toByteFraction: Double(position))
                }
                await seekTask?.value
                guard !Task.isCancelled, self?.kirinoEngine === engine,
                    self?.currentPlayable?.id == expectedID
                else { return }
            } else if let player = self?.player {
                player.position = Double(position)
            } else {
                return
            }
            self?.logger.info(
                "restored playback position: id=\(expectedID), requested=\(position)"
            )
        }
    }

    private func releaseSecurityScopedPlaybackURL() {
        let previousSecurityScopeTask = securityScopeTask
        let playerTeardown = playerTeardownTask
        let securityScopeAccess = securityScopedResourceAccess
        securityScopeTask = Task<Bool, Never> {
            _ = await previousSecurityScopeTask?.value
            _ = await playerTeardown?.value
            await securityScopeAccess.stopAccessing()
            return true
        }
    }

    private func scheduleCaptionUpdate(_ text: String) {
        pendingCaptionUpdates.append(
            PendingCaptionUpdate(
                text: text,
                time: playbackStatus.time,
                position: playbackStatus.position,
                broadcastTime: {
                    if case .liveService = currentPlayable?.source { return Date() }
                    return nil
                }(),
                deliveryDate: Date().addingTimeInterval(1)
            )
        )
        guard captionUpdateTask == nil else { return }
        let taskID = UUID()
        captionUpdateTaskID = taskID
        captionUpdateTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let deliveryDate = self?.pendingCaptionUpdates.first?.deliveryDate else {
                    break
                }
                let delay = max(0, deliveryDate.timeIntervalSinceNow)
                if delay > 0 {
                    do {
                        try await Task.sleep(for: .seconds(delay))
                    } catch {
                        break
                    }
                }
                guard !Task.isCancelled else { break }
                self?.applyNextCaptionUpdate()
            }
            guard let self, self.captionUpdateTaskID == taskID else { return }
            self.captionUpdateTaskID = nil
            self.captionUpdateTask = nil
        }
    }

    private func applyNextCaptionUpdate() {
        guard !pendingCaptionUpdates.isEmpty else { return }
        let update = pendingCaptionUpdates.removeFirst()
        guard caption != update.text else { return }
        caption = update.text
        guard !update.text.isEmpty else { return }
        captionHistory.append(
            CaptionHistoryItem(
                text: update.text,
                time: update.time,
                position: update.position,
                broadcastTime: update.broadcastTime
            ))
        if captionHistory.count > 100 {
            captionHistory.removeFirst(captionHistory.count - 100)
        }
    }

    private var kirinoCaptureTask: Task<Void, Never>?

    func takeCapture() {
        if let engine = kirinoEngine {
            takeKirinoCapture(engine: engine)
            return
        }
        guard let player else { return }
        let tempDir = FileManager.default.temporaryDirectory
        let fileName = UUID().uuidString + ".jpg"
        let tempURL = tempDir.appendingPathComponent(fileName)
        pendingCapturePath = tempURL

        pendingDataBroadcastCapture =
            CaptureService.shared.shouldCompositeDataBroadcast
            && showsBMLContentInPlayer
        pendingOverlayManifestIDs =
            CaptureService.shared.shouldCompositePluginOverlay && !visibleOverlayPlugins.isEmpty
            ? visibleOverlayPlugins.map(\.manifestID)
            : []

        player.saveVideoSnapshot(
            at: tempURL.path, withWidth: 0, andHeight: 0)
    }

    private func saveCapturedImage(
        at path: URL, programName: String?, serviceName: String?, capturedCaption: String?,
        broadcastTime: Date, compositeDataBroadcast: Bool, overlayManifestIDs: [String]
    ) async throws {
        let captureSize = Self.captureImageSize(at: path)
        if captureSize == nil,
            compositeDataBroadcast || !overlayManifestIDs.isEmpty
        {
            logger.warning("capture composition skipped: image size unavailable")
        }

        var overlayImage: CGImage? = nil

        var dataBroadcastOverlayImage: CGImage?
        var dataBroadcastLayout: DataBroadcastCaptureLayout? = nil
        if compositeDataBroadcast,
            let captureSize,
            let session = dataBroadcastSession,
            let layout = session.captureLayout(outputHeight: captureSize.height),
            let snapshot = await session.takeCaptureSnapshot(layout: layout)
        {
            dataBroadcastOverlayImage = snapshot.image
            dataBroadcastLayout = snapshot.layout
        }

        if CaptureService.shared.shouldCompositePluginOverlay,
            !overlayManifestIDs.isEmpty,
            let captureSize
        {
            let targetSize = dataBroadcastLayout?.canvasSize ?? captureSize
            let targetAspectRatio = Double(targetSize.width / targetSize.height)
            overlayImage = await PluginOverlaySnapshotRegistry.shared.takeCompositeSnapshot(
                for: id,
                targetSize: targetSize,
                targetAspectRatio: targetAspectRatio,
                targetFrame: nil
            )
        }

        try Task.checkCancellation()
        try await CaptureService.shared.saveCapture(
            tempURL: path,
            programName: programName,
            serviceName: serviceName,
            playerID: id,
            caption: capturedCaption,
            broadcastTime: broadcastTime,
            overlayImage: overlayImage,
            overlayPluginManifestIDs: overlayManifestIDs,
            dataBroadcastOverlayImage: dataBroadcastOverlayImage,
            dataBroadcastLayout: dataBroadcastLayout
        )
    }

    private func takeKirinoCapture(engine: PlaybackSession) {
        guard kirinoCaptureTask == nil else { return }
        let includeCaptions = CaptureService.shared.shouldCompositeCaptions
        let imageSettings = CaptureService.shared.imageSettings
        let sdrVideo: ImageEncoding =
            switch imageSettings.sdrFormat {
            case .heif: .heif(quality: 0.95)
            case .jpeg: .jpeg(quality: 0.95)
            }
        let hdrVideo: HDRVideoImage =
            switch imageSettings.hdrFormat {
            case .hdrHEIF: .preserve(.heif(quality: 0.95))
            case .sdrHEIF: .sdr(.heif(quality: 0.95))
            case .sdrJPEG: .sdr(.jpeg(quality: 0.95))
            }
        let playable = currentPlayable
        let capturedCaption = caption
        let capturedAt = Date()
        let recordingPosition = kirinoInputIsFinite ? kirinoPosition : nil
        let compositeDataBroadcast =
            CaptureService.shared.shouldCompositeDataBroadcast && showsBMLContentInPlayer
        let overlayManifestIDs =
            CaptureService.shared.shouldCompositePluginOverlay
            ? visibleOverlayPlugins.map(\.manifestID) : []
        kirinoCaptureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { kirinoCaptureTask = nil }
            do {
                let snapshot = try await engine.captureImage(
                    .init(
                        includeCaptions: includeCaptions,
                        minimumOutputHeight: 720,
                        sdrVideo: sdrVideo,
                        hdrVideo: hdrVideo))
                try Task.checkCancellation()
                guard kirinoEngine === engine else { return }
                let broadcastTime =
                    recordingPosition.flatMap {
                        KirinoCaptureTime.broadcastDate(
                            for: snapshot.metadata.identity, position: $0,
                            fallbackStart: playable?.initialNetworkTime)
                    } ?? capturedAt
                guard let data = snapshot.encodedData, let encoding = snapshot.encoding else {
                    throw ImageCaptureFailure.encodingFailed
                }
                let fileExtension =
                    switch encoding {
                    case .jpeg: "jpg"
                    case .heif: "heic"
                    case .png: "png"
                    }
                let path = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString)
                    .appendingPathExtension(fileExtension)
                defer { try? FileManager.default.removeItem(at: path) }
                try data.write(to: path, options: .atomic)
                try Task.checkCancellation()
                guard kirinoEngine === engine else { return }
                try await saveCapturedImage(
                    at: path, programName: playable?.title, serviceName: playable?.serviceName,
                    capturedCaption: capturedCaption, broadcastTime: broadcastTime,
                    compositeDataBroadcast: compositeDataBroadcast,
                    overlayManifestIDs: overlayManifestIDs)
            } catch {
                if !Task.isCancelled {
                    logger.error("Kirino capture failed: \(error)")
                }
            }
        }
    }

    nonisolated private static func captureImageSize(at url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
            let height = properties[kCGImagePropertyPixelHeight] as? NSNumber
        else { return nil }

        let size = CGSize(width: width.doubleValue, height: height.doubleValue)
        guard size.width > 0, size.height > 0 else { return nil }
        return size
    }

    func toggleRecording() {
        guard canToggleRecording else { return }
        if selectedKirinoForSession {
            if isRecording { _ = finishNativeRecording() } else { startNativeRecording() }
            return
        }
        guard let player else { return }
        if isRecording {
            player.stopRecording()
        } else {
            let playbackTime = Double(max(0, player.time.intValue)) / 1000.0
            recordingStartBroadcastTime =
                (currentPlayable?.isSeekable ?? false)
                ? currentPlayable?.initialNetworkTime?.addingTimeInterval(playbackTime) : Date()
            let tempDir = FileManager.default.temporaryDirectory
            player.startRecording(atPath: tempDir.path)
            isRecording = true
        }
    }

    func setRecording(_ enabled: Bool) {
        guard enabled != isRecording else { return }
        toggleRecording()
    }

    private func startNativeRecording() {
        guard let engine = kirinoEngine, let session = kirinoLiveSession?.dvr,
            nativeRecordingTask == nil
        else { return }
        let recordingID = UUID()
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("kiririn-\(recordingID.uuidString)")
        let metadata = LiveRecordingMetadata(
            playable: currentPlayable, received: kirinoProgramPresentation.received?.present,
            usesBufferedPlayback: usesBufferedPlayback, caption: caption)
        nativeRecordingID = recordingID
        recordingErrorMessage = nil
        isRecordingTransitioning = true
        let startTask = Task<TSWriteJob?, Never> {
            do {
                let job = try await session.record(from: .liveEdge, to: tempURL)
                if kirinoEngine === engine, nativeRecordingID == recordingID,
                    nativeRecordingFinishTask == nil
                {
                    isRecording = true
                    isRecordingTransitioning = false
                }
                return job
            } catch {
                logger.error("Kirino recording start failed: \(String(reflecting: error))")
                guard kirinoEngine === engine, nativeRecordingID == recordingID,
                    !Task.isCancelled
                else { return nil }
                recordingErrorMessage = PlayerDVRErrorPresentation.message(for: error)
                await kirinoDVR?.refreshStatus()
                return nil
            }
        }
        nativeRecordingStartTask = startTask
        nativeRecordingTask = Task {
            defer {
                if nativeRecordingID == recordingID {
                    nativeRecordingID = nil
                    nativeRecordingStartTask = nil
                    nativeRecordingTask = nil
                    nativeRecordingFinishTask = nil
                    isRecording = false
                    isRecordingTransitioning = false
                }
            }
            guard let job = await startTask.value else { return }
            let result = await job.result()
            isRecordingTransitioning = true
            isRecording = false
            let succeeded =
                (result.end == .finished || result.end == .completed
                    || result.end == .inputEnded)
                && result.completePacketBytes > 0 && result.unsavedAcceptedBytes == 0
                && result.ioErrno == 0 && result.flushErrno == 0
                && result.closeErrno == 0 && result.syncErrno == 0
                && result.flushCompleted && result.closeCompleted
            if !succeeded {
                logger.error(
                    "Kirino recording ended: end=\(result.end.rawValue), bytes=\(result.completePacketBytes), unsaved=\(result.unsavedAcceptedBytes), io=\(result.ioErrno), flush=\(result.flushErrno), close=\(result.closeErrno), sync=\(result.syncErrno), partial=\(result.partialFile)"
                )
                recordingErrorMessage = "録画が正常に完了しませんでした。保存できたデータがある場合は録画履歴に残します。"
            }
            guard result.destinationCreated else { return }
            if result.fileSize == 0 {
                try? FileManager.default.removeItem(at: tempURL)
                return
            }
            guard result.closeCompleted, result.completePacketBytes > 0 else {
                recordingErrorMessage = "録画ファイルを保存できませんでした。一時ファイルは\(tempURL.path)に残っています。"
                return
            }
            do {
                try await CaptureService.shared.saveRecording(
                    tempURL: tempURL, savedOriginalTLV: result.savedOriginalTLV,
                    programName: metadata.programName, serviceName: metadata.serviceName,
                    caption: metadata.caption, broadcastTime: metadata.broadcastTime)
            } catch {
                logger.error("Kirino recording save failed: \(error)")
                recordingErrorMessage = "録画の保存に失敗しました。一時ファイルは\(tempURL.path)に残っています。"
            }
        }
    }

    private func finishNativeRecording() -> Task<Void, Never>? {
        if let nativeRecordingFinishTask { return nativeRecordingFinishTask }
        guard let completion = nativeRecordingTask, let start = nativeRecordingStartTask else {
            return nil
        }
        let recordingID = nativeRecordingID
        isRecordingTransitioning = true
        let finishTask = PendingRecordingSaves.shared.start { [self] in
            if let job = await start.value {
                do {
                    try await job.finish()
                } catch {
                    logger.error("Kirino recording finish failed: \(String(reflecting: error))")
                    if nativeRecordingID == recordingID {
                        recordingErrorMessage = PlayerDVRErrorPresentation.message(for: error)
                    }
                    await job.cancel()
                }
            }
            await completion.value
        }
        nativeRecordingFinishTask = finishTask
        return finishTask
    }

    private static func stopKirinoPlaybackEngine(_ engine: PlaybackSession) async {
        await engine.stop()
        releasePlaybackAudioSession(owner: engine)
    }

    private static func releasePlaybackAudioSession(owner: AnyObject) {
        do {
            try PlaybackAudioSessionCoordinator.shared.release(owner: owner)
        } catch {
            Logger(label: "PlayerState").error(
                "Playback audio session deactivation failed: \(error)")
        }
    }

    private func makePlayer() -> VLCMediaPlayer {
        var options = Self.mediaPlayerOptions
        if let hrtfPath = VLCKitAssets.resolveSofaPath() {
            options.append("--hrtf-file=\(hrtfPath)")
            logger.debug("SOFA HRTF file resolved: \(hrtfPath)")
        } else {
            logger.warning(
                "SOFA HRTF file not found; binaural mode will be unavailable")
        }

        let player = VLCMediaPlayer(options: options)
        PlaybackAudioSessionCoordinator.shared.retain(owner: player)
        player.delegate = self
        player.audio?.volume = Int32(volume.rounded())
        player.audio?.isMuted = isMuted
        vlcAudioOutputUpdater = VLCAudioOutputUpdater(player: player)
        player.libraryInstance.loggers = [vlcLogForwarder]
        return player
    }

    private func applyAudioOutput() {
        if player != nil {
            vlcAudioOutputUpdater?.submit(
                .init(volume: Int32(volume.rounded()), isMuted: isMuted))
        }
        applyKirinoAudioOutput()
        dataBroadcastSession?.setAudioOutput(volume: volume, isMuted: isMuted)
    }

    private func applyKirinoAudioOutput() {
        let outputVolume = volume / 100
        enqueueKirinoCommand(
            operation: "音量・ミュート変更", allowsDuringDVRTransition: true, recordsOperation: false
        ) {
            [isMuted] engine in
            try await engine.setVolume(outputVolume)
            await engine.setMuted(isMuted)
        }
    }

    private func applyAudioStereoMode() {
        guard let player else { return }
        let target = selectedAudioStereoMode.vlcMode
        if player.audioStereoMode != target {
            player.audioStereoMode = target
        }
    }

    private func applyAudioMixMode() {
        guard let player else { return }
        let target = selectedAudioMixMode.vlcMode
        if player.audioMixMode != target {
            player.audioMixMode = target
        }
    }

    private func syncAudioModesFromVLC() {
        guard let player else { return }
        let vlcStereoMode = player.audioStereoMode
        let mappedStereo = PlayerAudioStereoMode(vlcMode: vlcStereoMode)
        if selectedAudioStereoMode != mappedStereo {
            selectedAudioStereoMode = mappedStereo
        }
        let vlcMixMode = player.audioMixMode
        let mappedMix = PlayerAudioMixMode(vlcMode: vlcMixMode)
        if selectedAudioMixMode != mappedMix {
            selectedAudioMixMode = mappedMix
        }
    }

    private func recordKirinoError(
        _ message: String, operation: String, engine: PlaybackSession,
        captureObservation: Bool = true
    ) {
        let failed = kirinoPlaybackState == .failed
        let context = PlayerPlaybackErrorDetails(
            rawError: message, operation: operation,
            diagnostic: failed ? playbackErrorContext?.diagnostic : nil,
            failure: failed ? playbackErrorContext?.failure : nil)
        playbackErrorMessage = message
        playbackErrorContext = context
        guard captureObservation else { return }
        Task { @MainActor [weak self, weak engine] in
            guard let engine else { return }
            let observation = await engine.observation()
            let report = failed ? await engine.failureReport : nil
            guard let self, self.kirinoEngine === engine,
                self.playbackErrorContext?.id == context.id
            else { return }
            self.playbackErrorContext?.observation = observation
            if let report, self.playbackErrorContext?.failure == nil {
                self.playbackErrorContext?.failure = report
            }
        }
    }

    private func clearPlaybackError() {
        playbackErrorContext = nil
        if playbackErrorMessage != nil {
            playbackErrorMessage = nil
        }
    }

    // @Observable は同値でも代入のたびに通知するため、変化時のみ書き込むヘルパー。
    private func setPlaybackLoadingIfChanged(_ value: Bool) {
        if isPlaybackLoading != value {
            isPlaybackLoading = value
        }
    }

    private func setPlaybackSeekingIfChanged(_ value: Bool) {
        if isPlaybackSeeking != value {
            isPlaybackSeeking = value
        }
    }

    private func setPlayingIfChanged(_ value: Bool) {
        if isPlaying != value {
            isPlaying = value
        }
    }

    private func resolvePlaybackErrorMessage(preferredMessage: String?) -> String {
        if let raw = preferredMessage {
            let message = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !message.isEmpty {
                return message
            }
        }
        return fallbackPlaybackErrorMessage
    }

    private func syncCurrentPlayableSeekability() {
        guard let player else { return }
        let seekable = player.isSeekable
        if currentPlayable?.isSeekable != seekable {
            currentPlayable?.isSeekable = seekable
        }
    }

    var availableOverlayPlugins: [PluginDefinition] {
        plugins.filter {
            $0.isEnabled && $0.supports(area: .overlay)
        }
    }

    var visibleOverlayPlugins: [PluginDefinition] {
        guard showingPluginOverlay else { return [] }
        return availableOverlayPlugins
    }

    var availablePanelPlugins: [PluginDefinition] {
        plugins.filter {
            $0.isEnabled && $0.supports(area: .panel)
        }
    }
}

extension PlayerState {
    nonisolated func mediaPlayerStateChanged(_ state: VLCMediaPlayerState) {
        // VLCLibrary.currentErrorMessage is thread-local and must be read on the callback thread.
        let errorMessageOnCallbackThread = (state == .error) ? VLCLibrary.currentErrorMessage : nil
        Task { @MainActor [weak self] in
            guard let self, !self.selectedKirinoForSession else { return }
            // @Observable は同値でも代入のたびに通知するため、値が変わるときだけ書き込む。
            // （.buffering はライブ視聴中に高頻度で発火する）
            switch state {
            case .opening:
                logger.info("playback opening")
                setPlaybackLoadingIfChanged(!didStartPlayback)
            case .playing:
                crashReporter.update { $0.state = .playing }
                if !didObservePlayingForRestore { logger.info("playback started") }
                didStartPlayback = true
                setPlaybackLoadingIfChanged(false)
                setPlayingIfChanged(true)
                clearPlaybackError()
                didObservePlayingForRestore = true
                syncAudioModesFromVLC()
                applyAudioOutput()
                requestPlaybackRestoreIfPossible(trigger: "state.playing")
                // SSE connects only after VLC actually starts pulling the
                // stream, so it joins the tuner session `play()` created
                // instead of racing it into creating a second one.
                dataBroadcastSession?.startIfIdle()
            case .error:
                logger.error("playback failed")
                crashReporter.update { $0.state = .failed }
                setPlaybackLoadingIfChanged(false)
                setPlayingIfChanged(false)
                playbackErrorMessage = resolvePlaybackErrorMessage(
                    preferredMessage: errorMessageOnCallbackThread)
            case .paused, .stopped, .stopping:
                setPlaybackLoadingIfChanged(false)
                setPlayingIfChanged(false)
                crashReporter.update { $0.state = state == .paused ? .paused : .idle }
                if state == .paused {
                    savePlaybackPositionIfNeeded()
                }
            default:
                break
            }
            if playbackStatus.isPlaying != isPlaying {
                playbackStatus.isPlaying = isPlaying
            }
            syncCurrentPlayableSeekability()
        }
    }

    nonisolated func mediaPlayerTimeChanged(_ notification: Notification) {
        Task { @MainActor [weak self] in
            guard let self, !self.selectedKirinoForSession else { return }
            guard let player = player else { return }
            logger.debug(
                "playback time changed: position=\(player.position), bytePosition=\(player.bytePosition), time=\(player.time.intValue), duration=\(currentPlayable?.length ?? -1)"
            )
            let time = max(0, Double(player.time.intValue) / 1000.0)
            let duration = max(0, currentPlayable?.length ?? 0)
            // @Observable は同値でも代入のたびに通知するため、値が変わるときだけ書き込む。
            // （毎ティックの無条件代入は開いているメニュー等の UI を毎秒作り直してしまう）
            if duration == 0 || time <= duration {
                if playbackStatus.time != time {
                    playbackStatus.time = time
                }
            }
            let bytePosition = Float(player.bytePosition)
            if bytePosition.isFinite {
                let clampedBytePosition = min(max(bytePosition, 0), 1)
                if playbackStatus.bytePosition != clampedBytePosition {
                    playbackStatus.bytePosition = clampedBytePosition
                }
            }
            let position = Float(player.position)
            if position < 0 {
                setPlaybackSeekingIfChanged(true)
            } else if position.isFinite {
                setPlaybackSeekingIfChanged(false)
                let clampedPosition = min(max(position, 0), 1)
                if playbackStatus.position != clampedPosition {
                    playbackStatus.position = clampedPosition
                }
            }
            if playbackStatus.time > 0 || playbackStatus.position > 0.001 {
                didStartPlayback = true
                if isPlaybackLoading {
                    isPlaybackLoading = false
                }
                didObservePlaybackProgressForRestore = true
                requestPlaybackRestoreIfPossible(trigger: "time.changed")
            }
            syncCurrentPlayableSeekability()
            savePlaybackPositionIfNeeded()
        }
    }

    nonisolated func mediaPlayerTrackAdded(_ trackId: String, with trackType: VLCMedia.TrackType) {
        Task { @MainActor [weak self] in
            guard let self, !self.selectedKirinoForSession else { return }
            if trackType == .audio {
                refreshAudioTrackState()
            } else if trackType == .video {
                loadVideoTracks()
            } else if trackType == .text {
                refreshSubtitleTrack()
                applySubtitleSelection()
            }
        }
    }

    nonisolated func mediaPlayerTrackRemoved(_ trackId: String, with trackType: VLCMedia.TrackType)
    {
        Task { @MainActor [weak self] in
            guard let self, !self.selectedKirinoForSession else { return }
            if trackType == .audio {
                refreshAudioTrackState()
            } else if trackType == .video {
                loadVideoTracks()
            } else if trackType == .text {
                refreshSubtitleTrack()
                applySubtitleSelection()
            }
        }
    }

    nonisolated func mediaPlayerTrackUpdated(_ trackId: String, with trackType: VLCMedia.TrackType)
    {
        Task { @MainActor [weak self] in
            guard let self, !self.selectedKirinoForSession else { return }
            if trackType == .text {
                refreshSubtitleTrack()
                applySubtitleSelection()
            } else if trackType == .audio {
                refreshAudioTrackState(updatedTrackID: trackId)
            }
        }
    }

    nonisolated func mediaPlayerTrackSelected(
        _ trackType: VLCMedia.TrackType,
        selectedId: String,
        unselectedId: String
    ) {
        Task { @MainActor [weak self] in
            guard let self, !self.selectedKirinoForSession else { return }
            if trackType == .audio {
                selectedAudioTrackID = selectedId
                refreshAudioTrackState()
            } else if trackType == .text {
                selectedTextTrackID = selectedId.isEmpty ? nil : selectedId
                if selectedId.isEmpty && !unselectedId.isEmpty {
                    selectedTextTrackID = nil
                }
                refreshSubtitleTrack()
                applySubtitleSelection()
            } else if trackType == .video {
                selectedVideoTrackID = selectedId.isEmpty ? nil : selectedId
                loadVideoTracks()
            }
        }
    }

    nonisolated func mediaPlayerLengthChanged(_ length: Int64) {
        logger.debug("media player length changed: length=\(length)")
        Task { @MainActor [weak self] in
            guard let self, !self.selectedKirinoForSession else { return }
            if length > 0 {
                currentPlayable?.length = Double(length) / 1000.0
                requestPlaybackRestoreIfPossible(trigger: "length.changed")
            } else {
                currentPlayable?.length = 0
            }
            syncCurrentPlayableSeekability()
        }
    }

    nonisolated func mediaMetaDataDidChange(_ aMedia: VLCMedia) {
        let metadata: [String: String] = {
            guard let raw = aMedia.metaData.extra else { return [:] }
            return raw.reduce(into: [:]) { result, element in
                let key = String(describing: element.key)
                let value = String(describing: element.value)
                result[key] = value
            }
        }()
        let sortedMetadata = metadata.keys.sorted().map { "\($0)=\(metadata[$0] ?? "")" }.joined(
            separator: ", ")
        logger.trace("media metadata changed: [\(sortedMetadata)]")

        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let currentMedia = self.player?.media, currentMedia === aMedia else {
                self.logger.trace("ignored metadata update for stale media")
                return
            }
            let artwork = Self.resolvedArtworkPayload(from: aMedia.metaData.artwork)
            updateOverriddenProgram(from: metadata)
            updateOverriddenService(from: metadata)
            updateArtworkLogoIfNeeded(artwork: artwork, metadata: metadata, media: aMedia)
            updateInitialNetworkTime(from: metadata)
            if let program = self.currentPlayable?.displayProgram {
                self.logger.trace(
                    "overridden program updated: title=\(program.name), startAt=\(program.startAt.timeIntervalSince1970), duration=\(program.duration)"
                )
            } else {
                self.logger.trace("overridden program was not updated from metadata")
            }
        }
    }

    nonisolated func mediaPlayerStartedRecording(_ player: VLCMediaPlayer) {
        Task { @MainActor [weak self] in
            guard let self, !self.selectedKirinoForSession, self.player === player else { return }
            isRecording = true
        }
    }

    nonisolated func mediaPlayerSnapshot(_ notification: Notification) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let path = pendingCapturePath else { return }
            defer {
                pendingCapturePath = nil
                pendingDataBroadcastCapture = false
                pendingOverlayManifestIDs = []
            }

            let playbackTime = Double(max(0, player?.time.intValue ?? 0)) / 1000.0
            let broadcastTime =
                (currentPlayable?.isSeekable ?? false)
                ? currentPlayable?.initialNetworkTime?.addingTimeInterval(playbackTime)
                    ?? Date() : Date()

            do {
                try await saveCapturedImage(
                    at: path, programName: currentPlayable?.title,
                    serviceName: currentPlayable?.serviceName, capturedCaption: caption,
                    broadcastTime: broadcastTime,
                    compositeDataBroadcast: pendingDataBroadcastCapture,
                    overlayManifestIDs: pendingOverlayManifestIDs)
            } catch {
                logger.error("VLC capture save failed: \(error)")
            }
        }
    }

    @objc(mediaPlayer:recordingStoppedAtURL:)
    nonisolated func mediaPlayer(_ player: VLCMediaPlayer, recordingStoppedAtURL url: URL?) {
        Task { @MainActor [weak self] in
            guard let self, !self.selectedKirinoForSession, self.player === player else { return }
            isRecording = false
            if let url = url {
                try? await CaptureService.shared.saveRecording(
                    tempURL: url,
                    programName: currentPlayable?.title,
                    serviceName: currentPlayable?.serviceName,
                    caption: caption,
                    broadcastTime: recordingStartBroadcastTime
                )
            }
        }
    }

    @objc(mediaPlayer:didUpdateAribText:)
    nonisolated func mediaPlayer(_ player: VLCMediaPlayer, didUpdateAribText text: String) {
        Task { @MainActor [weak self] in
            guard let self, !self.selectedKirinoForSession, self.player === player else { return }
            self.scheduleCaptionUpdate(text)
        }
    }

    // Alternative variant just in case the selector is different in this VLCKit version
    @objc(mediaPlayer:stoppedRecordingAtURL:)
    nonisolated func mediaPlayer(_ player: VLCMediaPlayer, stoppedRecordingAtURL url: URL?) {
        self.mediaPlayer(player, recordingStoppedAtURL: url)
    }
}
