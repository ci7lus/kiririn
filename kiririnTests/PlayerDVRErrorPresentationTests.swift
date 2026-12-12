import Foundation
import Testing

@testable import KirinoPlayer
@testable import kiririn

@Suite struct PlayerDVRErrorPresentationTests {
    @Test @MainActor func playbackDiagnosticsIncludeTheFullLoggedFailureWhenItArrives() {
        var details = PlayerPlaybackErrorDetails(rawError: "failed", operation: "再生開始")
        let errorID = details.id
        #expect(details.diagnosticText == details.formatted)

        let report = PlaybackFailureReport(
            failure: .failed(code: 8),
            diagnostic: .init(code: 8, recoverable: false, origin: .workerOpen),
            budgets: [], recent: [], worker: nil,
            recoveries: [
                .init(
                    observedAt: 1, generation: 2, epoch: 3, videoRevision: 4, input: nil,
                    output: nil, worker: nil, pendingMediaBytes: 5, retainedOutputBytes: 6)
            ])
        details.failure = report
        let loggedFailure = "Kirino failure: \(String(reflecting: report))"

        #expect(details.id == errorID)
        #expect(details.summary.contains("元のエラー：failed"))
        #expect(details.summary.contains("診断コード：\(report.diagnostic.code)"))
        #expect(details.summary.contains("発生元：workerOpen"))
        #expect(details.diagnosticText.hasSuffix(loggedFailure))
        #expect(details.diagnosticText.contains("recoveries: ["))
        #expect(!details.summary.contains(loggedFailure))
    }

    @Test @MainActor func playbackDiagnosticsRetainFailureOrigin() {
        let diagnostic = PlaybackDiagnostic(
            code: 8, recoverable: false, origin: .workerStep,
            context: .init(
                generation: 17, nativeStatus: 8, metadataStatus: 7,
                platformError: .osStatus(code: -50)))
        let details = PlayerPlaybackErrorDetails(
            rawError: "failed", operation: "再生中", diagnostic: diagnostic)
        #expect(details.formatted.contains("workerStep"))
        #expect(details.formatted.contains("17"))
        #expect(details.formatted.contains("ネイティブ状態：8"))
        #expect(details.formatted.contains("メタデータ状態：7"))
        #expect(details.formatted.contains("-50"))
    }

    @Test @MainActor func playbackDiagnosticsNameTheExceededBudget() {
        let diagnostic = PlaybackDiagnostic(
            code: 7, recoverable: false,
            cause: .budget(
                .init(
                    budget: .packetBytes, kind: .audio, limit: 131072, used: 77335,
                    requested: 54140)),
            origin: .workerStep)
        let details = PlayerPlaybackErrorDetails(
            rawError: "failed", operation: "再生中", diagnostic: diagnostic)
        #expect(details.formatted.contains("原因：packetBytes audio 使用 77335 要求 54140 上限 131072"))
    }

    @Test func limitsDoNotClaimAllocationFailure() {
        let limit = PlayerDVRErrorPresentation.summary(for: .limit)
        let allocation = PlayerDVRErrorPresentation.summary(for: .noMemory)
        #expect(limit.contains("上限"))
        #expect(!limit.contains("メモリを確保"))
        #expect(allocation.contains("メモリを確保"))
        #expect(limit != allocation)
    }

    @Test func recordingRequiresAdmission() {
        #expect(PlayerDVRPolicy.canRecord(availability: .canAttempt))
        #expect(!PlayerDVRPolicy.canRecord(availability: nil))
        #expect(!PlayerDVRPolicy.canRecord(availability: .requiresRecovery(.recoveryRequired)))
        #expect(!PlayerDVRPolicy.canRecord(availability: .blocked(.inputRecreationRequired)))
        #expect(!PlayerDVRPolicy.canRecord(availability: .blocked(.terminalState)))
    }

    @Test func restartDoesNotDiscardActiveHistoryOrRecording() {
        let recovery = DVRRecordingAvailability.requiresRecovery(.recoveryRequired)
        #expect(
            PlayerDVRPolicy.canRestartReception(
                availability: recovery, mode: .live, readers: 0, jobs: 0))
        #expect(
            !PlayerDVRPolicy.canRestartReception(
                availability: recovery, mode: .history, readers: 0, jobs: 0))
        #expect(
            !PlayerDVRPolicy.canRestartReception(
                availability: recovery, mode: .live, readers: 1, jobs: 0))
        #expect(
            !PlayerDVRPolicy.canRestartReception(
                availability: recovery, mode: .live, readers: 0, jobs: 1))
        #expect(
            !PlayerDVRPolicy.canRestartReception(
                availability: .canAttempt, mode: .live, readers: 0, jobs: 0))
        #expect(
            !PlayerDVRPolicy.canRestartReception(
                availability: .blocked(.inputRecreationRequired), mode: .live, readers: 0, jobs: 0))
        #expect(!PlayerDVRMode.restartingReception.isDVRMode)
        #expect(PlayerDVRMode.restartingReception.isTransitioning)
    }

    @Test @MainActor func publicSessionFailureRetainsOperationAndStatus() async throws {
        let session = try DVRSession(
            configuration: .init(buffers: .init(pastBufferBytes: 0, futureBufferBytes: 0)))
        let status = await session.status()
        #expect(!PlayerDVRPolicy.canRecord(availability: status.recordingAvailability))
        do {
            _ = try await session.record(
                from: .liveEdge,
                to: FileManager.default.temporaryDirectory.appendingPathComponent(
                    "unused-dvr-test.ts"))
            Issue.record("An idle session must reject recording")
        } catch let failure as DVRFailure {
            let message = PlayerDVRErrorPresentation.message(for: failure)
            #expect(message.contains("record"))
            #expect(message.contains("recordPrecondition"))
            #expect(message.contains("idle"))
            #expect(message.contains("notReceiving"))
            #expect(
                message == PlayerDVRErrorPresentation.message(for: PlaybackFailure.dvr(failure)))
            let error = PlaybackFailure.dvr(failure)
            let presentation = PlayerDVRErrorPresentation.Failure(error: error)
            #expect(presentation.message == message)
            #expect(
                presentation.diagnosticText == "DVR operation failed: \(String(reflecting: error))")
            #expect(presentation.diagnosticText.contains("snapshotBytes: 0"))
            let diagnostic = PlaybackDiagnostic(
                code: 0, recoverable: false, origin: .dvrInput,
                dvrContext: failure.context)
            let details = PlayerPlaybackErrorDetails(
                rawError: "failed", operation: "再生中", diagnostic: diagnostic)
            #expect(details.formatted.contains("recordPrecondition"))
            #expect(details.formatted.contains("notReceiving"))
        }
    }
}
