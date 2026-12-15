import Testing

@testable import kiririn

@Suite struct DataBroadcastContentContinuityTests {
    @Test func initialSnapshotDoesNotReloadTheAlreadyCreatedBrowser() {
        var continuity = DataBroadcastContentContinuity()
        #expect(continuity.synchronize(identity: identity(), presentationEpoch: 1) == .preserve)
    }

    @Test func outputRecoveryOnlyResynchronizesEvents() {
        var continuity = DataBroadcastContentContinuity()
        _ = continuity.synchronize(identity: identity(), presentationEpoch: 1)
        #expect(
            continuity.synchronize(identity: identity(), presentationEpoch: 2)
                == .resynchronizeEvents)
        #expect(continuity.synchronize(identity: identity(), presentationEpoch: 2) == .preserve)
    }

    @Test func realSourceAndPlaybackChangesReplaceContentOnce() {
        let successors: [DataBroadcastContentContinuity.Identity] = [
            identity(sourceID: 11), identity(acquisitionEpoch: 2),
            identity(generation: 2), identity(serviceID: 21),
        ]
        for successor in successors {
            var continuity = DataBroadcastContentContinuity()
            _ = continuity.synchronize(identity: identity(), presentationEpoch: 1)
            #expect(
                continuity.synchronize(identity: successor, presentationEpoch: 2) == .replaceContent
            )
            #expect(continuity.synchronize(identity: successor, presentationEpoch: 2) == .preserve)
        }
    }

    private func identity(
        sourceID: UInt64 = 10, acquisitionEpoch: UInt64 = 1,
        generation: UInt64 = 1, serviceID: UInt64 = 20
    ) -> DataBroadcastContentContinuity.Identity {
        .init(
            sourceID: sourceID, acquisitionEpoch: acquisitionEpoch,
            generation: generation, serviceID: serviceID)
    }
}
