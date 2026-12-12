import ARIBStandardKit
import Foundation
import KirinoPlayer
import OrderedCollections

nonisolated enum KirinoSIMapper {
    /// The selected service with its broadcast identity. For MMT the stream ID
    /// is the TLV stream ID, which fills the role of the TS transport stream ID.
    struct Service {
        let id: PlaybackServiceID
        let serviceID: UInt16
        let streamID: UInt16
        let originalNetworkID: UInt16?
        let name: String?
    }

    struct Program {
        enum Details {
            case ts(BroadcastTSProgramDetails)
            case mmt(BroadcastMMTProgramDetails)
        }
        let content: BroadcastProgramContent
        let originalNetworkID: UInt16
        let streamID: UInt16
        let serviceID: UInt16
        let source: BroadcastSignallingSource
        let service: PlaybackServiceID
        let details: Details

        func sharesSignalling(with other: Program) -> Bool {
            service == other.service && originalNetworkID == other.originalNetworkID
                && streamID == other.streamID && serviceID == other.serviceID
                && source == other.source
        }
    }

    private struct Signalling: Equatable {
        let originalNetworkID, streamID, serviceID: UInt16
        init?(_ subject: BroadcastSubject?, source: BroadcastSignallingSource?) {
            switch (subject, source) {
            case (.ts(let subject), .ts):
                originalNetworkID = subject.originalNetworkID
                streamID = subject.transportStreamID
                serviceID = subject.serviceID
            case (.mmt(let subject), .mmt):
                originalNetworkID = subject.originalNetworkID
                streamID = subject.tlvStreamID
                serviceID = subject.serviceID
            default:
                return nil
            }
        }
    }

    static func service(
        in services: [BroadcastServiceContent], selected: PlaybackServiceID
    ) -> Service? {
        let rows = services.filter { $0.id == selected }
        guard let first = rows.first, let transport = first.transport,
            rows.allSatisfy({ $0.transport == transport })
        else { return nil }
        let signalling = rows.filter {
            $0.actual && $0.association == .bound(selected)
        }.compactMap { row in Signalling(row.subject, source: row.source).map { (row, $0) } }
        let identity: (streamID: UInt16, serviceID: UInt16)
        switch transport {
        case .ts(let ts):
            identity = (ts.transportStreamID, ts.serviceID)
        case .mmt:
            // MMT service transport names the package; the service and stream
            // IDs come from the bound MH-SDT signalling.
            let identities = Set(signalling.map { "\($0.1.streamID)-\($0.1.serviceID)" })
            guard identities.count == 1, let any = signalling.first?.1 else { return nil }
            identity = (any.streamID, any.serviceID)
        case .unknown:
            return nil
        }
        let matching = signalling.filter {
            $0.1.serviceID == identity.serviceID && $0.1.streamID == identity.streamID
        }
        let networks = Set(matching.map(\.1.originalNetworkID))
        guard networks.count <= 1 else { return nil }
        let names = Set(
            (matching.isEmpty
                ? rows.filter { $0.subject == nil && $0.source == nil }
                : matching.map(\.0)).compactMap { text($0.name) })
        return Service(
            id: selected, serviceID: identity.serviceID, streamID: identity.streamID,
            originalNetworkID: networks.count == 1 ? networks.first : nil,
            name: names.count == 1 ? names.first : nil)
    }

    static func service(
        in services: [BroadcastServiceContent], track: PlaybackTrackID?
    ) -> Service? {
        let matching = services.filter { row in
            track.map { track in row.components.contains { $0.id == track } } ?? false
        }
        let identities = Set((matching.isEmpty ? services : matching).compactMap(\.id))
        guard identities.count == 1, let selected = identities.first else { return nil }
        return service(in: services, selected: selected)
    }

    static func program(_ event: BroadcastProgramContent, service: Service) -> Program? {
        guard event.actual, event.association == .bound(service.id),
            let signalling = Signalling(event.subject, source: event.source),
            signalling.serviceID == service.serviceID,
            signalling.streamID == service.streamID,
            service.originalNetworkID == nil
                || signalling.originalNetworkID == service.originalNetworkID
        else { return nil }
        let details: Program.Details
        switch (event.subject, event.details) {
        case (.ts, .ts(let value)): details = .ts(value)
        case (.mmt, .mmt(let value)): details = .mmt(value)
        default: return nil
        }
        return Program(
            content: event, originalNetworkID: signalling.originalNetworkID,
            streamID: signalling.streamID, serviceID: signalling.serviceID,
            source: event.source, service: service.id, details: details)
    }

    static func programOverride(_ program: Program) -> PlayableProgramOverride {
        let event = program.content
        let name: String?
        let desc: String?
        var extended = OrderedDictionary<String, String>()
        switch program.details {
        case .ts(let details):
            let shortEvents = details.shortEvents
            let shortEvent = shortEvents.first { $0.language == "jpn" } ?? shortEvents.first
            name = shortEvent.flatMap { text($0.name) }
            desc =
                shortEvent.flatMap { text($0.text) }
                ?? details.extendedFragments.compactMap { text($0.text) }.first
            let group =
                details.extendedGroups.first { $0.language == "jpn" }
                ?? details.extendedGroups.first
            if let group {
                for item in group.items {
                    append(
                        title: text(item.description), value: text(item.joinedValue), to: &extended)
                }
            } else {
                for descriptor in details.extendedFragments {
                    for item in descriptor.items {
                        append(
                            title: text(item.description), value: text(item.value), to: &extended)
                    }
                }
            }
        case .mmt(let details):
            name = text(details.title)
            desc = text(details.description) ?? text(details.extendedDescription)
            for item in details.extendedItems {
                append(title: text(item.description), value: text(item.value), to: &extended)
            }
        }
        let startAt = date(event.startTime)
        let duration = seconds(event.duration)
        var genres: [ProgramGenre] = []
        for entry in event.genres {
            let genre = ProgramGenre(lv1: Int(entry.level1), lv2: Int(entry.level2))
            if !genres.contains(genre) { genres.append(genre) }
        }
        return PlayableProgramOverride(
            eventId: Int(event.eventID), serviceId: Int(program.serviceID),
            networkId: Int(program.originalNetworkID),
            startAt: startAt,
            endAt: startAt.flatMap { start in duration.map { start.addingTimeInterval($0) } },
            duration: duration, name: name, desc: desc,
            extended: extended.isEmpty ? nil : extended,
            genres: genres.isEmpty ? nil : genres
        )
    }

    static func seconds(_ time: PlaybackTime) -> Double? {
        guard time.valid, time.timescale > 0 else { return nil }
        let value = Double(time.value) / Double(time.timescale)
        return value.isFinite && value >= 0 ? value : nil
    }

    private static func date(_ time: PlaybackTime) -> Date? {
        seconds(time).map { Date(timeIntervalSince1970: $0) }
    }

    private static func text(_ value: BroadcastText) -> String? {
        guard let text = value.utf8, !text.isEmpty else { return nil }
        return text
    }

    private static func append(
        title: String?, value: String?, to extended: inout OrderedDictionary<String, String>
    ) {
        guard let title, !title.isEmpty, let value else { return }
        extended[title] = (extended[title] ?? "") + value
    }
}
