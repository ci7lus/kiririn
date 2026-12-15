import Foundation
import Testing

@testable import kiririn

struct MMTProgramInfoTests {
    @Test func suppliesCurrentAndFollowingEventsWithARIBNamesAndUnits() {
        let payload = BMLProgramInfoPayload(
            originalNetworkId: 11, transportStreamId: 45169, serviceId: 171,
            eventId: 42, eventName: "現在の番組", startTimeUnixMillis: 1_000,
            durationSeconds: 60, indefiniteDuration: false, networkId: 11,
            eventDescription: "現在の説明", eventExtendedText: "番組詳細",
            following: .init(
                eventId: 43, name: "次の番組", startTimeUnixMillis: 61_000,
                durationSeconds: 120, description: "次の説明"))
        let value = payload.aribHTML5Information
        #expect(value["transport_stream_id"] as? Int == 45169)
        #expect(value["name"] as? String == "現在の番組")
        #expect(value["desc"] as? String == "現在の説明")
        #expect(value["event_extended_text"] as? String == "番組詳細")
        #expect(value["start_time"] as? Double == 1_000)
        #expect(value["duration"] as? Double == 60_000)
        #expect(value["f_event_id"] as? Int == 43)
        #expect(value["f_name"] as? String == "次の番組")
        #expect(value["f_desc"] as? String == "次の説明")
        #expect(value["f_start_time"] as? Double == 61_000)
        #expect(value["f_duration"] as? Double == 120_000)
    }

    @Test func doesNotInventUnavailableFollowingInformation() {
        let payload = BMLProgramInfoPayload(
            originalNetworkId: 11, transportStreamId: nil, serviceId: 171,
            eventId: nil, eventName: nil, startTimeUnixMillis: nil,
            durationSeconds: nil, indefiniteDuration: nil, networkId: 11)
        #expect(payload.aribHTML5Information["f_start_time"] == nil)
        #expect(payload.aribHTML5Information["f_name"] == nil)
        #expect(payload.aribHTML5Information["start_time"] == nil)
    }
}
