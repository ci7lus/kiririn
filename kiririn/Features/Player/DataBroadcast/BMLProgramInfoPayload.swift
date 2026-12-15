import Foundation

// MARK: - Native -> Web bridge payloads
// The original fields use web-bml ProgramInfoMessage names. HTML5 metadata is
// mapped separately to the receiverDevice current/following-event API.

nonisolated struct BMLProgramInfoPayload: Encodable, Sendable {
    let type = "programInfo"
    let originalNetworkId: Int?
    let transportStreamId: Int?
    let serviceId: Int?
    let eventId: Int?
    let eventName: String?
    let startTimeUnixMillis: Double?
    let durationSeconds: Double?
    let indefiniteDuration: Bool?
    let networkId: Int?
    var eventDescription: String?
    var eventExtendedText: String?
    var following: BMLFollowingProgramInfoPayload?

    var aribHTML5Information: [String: Any] {
        var value: [String: Any] = [:]
        value["original_network_id"] = originalNetworkId
        value["transport_stream_id"] = transportStreamId
        value["service_id"] = serviceId
        value["event_id"] = eventId
        value["name"] = eventName
        value["desc"] = eventDescription
        value["event_extended_text"] = eventExtendedText
        value["start_time"] = startTimeUnixMillis
        value["duration"] = durationSeconds.map { $0 * 1000 }
        value["f_event_id"] = following?.eventId
        value["f_name"] = following?.name
        value["f_desc"] = following?.description
        value["f_start_time"] = following?.startTimeUnixMillis
        value["f_duration"] = following?.durationSeconds.map { $0 * 1000 }
        return value
    }
}

nonisolated struct BMLFollowingProgramInfoPayload: Encodable, Sendable {
    let eventId: Int?
    let name: String?
    let startTimeUnixMillis: Double?
    let durationSeconds: Double?
    let description: String?
}
