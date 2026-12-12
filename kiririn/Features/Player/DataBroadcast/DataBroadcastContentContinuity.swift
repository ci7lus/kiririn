nonisolated struct DataBroadcastContentContinuity {
    struct Identity: Equatable {
        let sourceID: UInt64
        let acquisitionEpoch: UInt64
        let generation: UInt64
        let serviceID: UInt64
    }

    enum Update: Equatable {
        case preserve
        case resynchronizeEvents
        case replaceContent
    }

    private var identity: Identity?
    private var presentationEpoch: UInt64?

    mutating func synchronize(identity: Identity, presentationEpoch: UInt64) -> Update {
        let previousIdentity = self.identity
        let previousEpoch = self.presentationEpoch
        self.identity = identity
        self.presentationEpoch = presentationEpoch
        guard let previousIdentity else { return .preserve }
        if previousIdentity != identity { return .replaceContent }
        return previousEpoch == presentationEpoch ? .preserve : .resynchronizeEvents
    }
}
