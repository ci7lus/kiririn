import Foundation
import KirinoPlayer

nonisolated struct PlayerDVRSettings: Sendable {
    static let pastMiBKey = "dvrPastBufferMiB"
    static let futureMiBKey = "dvrFutureBufferMiB"
    let pastBytes: Int
    let futureBytes: Int
    let configuration: DVRConfiguration
    let liveInputConfiguration: LiveInputConfiguration
    var recordingConfiguration: DVRConfiguration {
        get throws {
            let buffers = PlaybackBufferConfiguration(
                pastBufferBytes: pastBytes, futureBufferBytes: 0)
            return DVRConfiguration(
                buffers: buffers, resourceLimits: try DVRResourceLimits().recommended(for: buffers))
        }
    }
    var isEnabled: Bool { pastBytes > 0 }

    enum InvalidCapacity: Error { case outOfRange }

    init(pastMiB: Int, futureMiB: Int) throws {
        guard pastMiB >= 0, futureMiB >= 0 else { throw InvalidCapacity.outOfRange }
        let (past, pastOverflow) = pastMiB.multipliedReportingOverflow(by: 1_048_576)
        let (future, futureOverflow) = futureMiB.multipliedReportingOverflow(by: 1_048_576)
        guard !pastOverflow, !futureOverflow else { throw InvalidCapacity.outOfRange }
        pastBytes = past
        futureBytes = past > 0 ? future : 0
        let buffers = PlaybackBufferConfiguration(
            pastBufferBytes: pastBytes, futureBufferBytes: futureBytes)
        do {
            configuration = DVRConfiguration(
                buffers: buffers, resourceLimits: try DVRResourceLimits().recommended(for: buffers))
            liveInputConfiguration = try LiveInputConfiguration(
                forDVR: configuration, liveReaderBytes: 4 * 1_048_576,
                dvrIngressBytes: 4 * 1_048_576)
        } catch {
            throw InvalidCapacity.outOfRange
        }
    }

    init(defaults: UserDefaults = AppEnvironment.defaults) throws {
        try self.init(
            pastMiB: defaults.integer(forKey: Self.pastMiBKey),
            futureMiB: defaults.integer(forKey: Self.futureMiBKey))
    }
}
