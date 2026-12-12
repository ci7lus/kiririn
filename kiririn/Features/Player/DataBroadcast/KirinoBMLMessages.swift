import Foundation
import KirinoPlayer

nonisolated enum KirinoBMLMessages {
    static let maximumBytes = 12 * 1024 * 1024

    /// 再試行しても変換できないモジュール。
    struct UndeliverableModule: Error {
        let reason: String
    }

    static func encode(_ message: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: message, options: [.sortedKeys])
        guard data.count <= maximumBytes else { throw BroadcastAccessError.limited }
        return String(decoding: data, as: UTF8.self)
    }

    static func pmt(_ service: BroadcastCatalogService) throws -> String {
        let components: [[String: Any]] = service.components.compactMap { component in
            guard let tag = component.componentTag else { return nil }
            var result: [String: Any] = [
                "pid": component.pid, "componentId": tag,
                "streamType": component.streamType,
            ]
            result["dataComponentId"] = component.dataComponentID
            if let bxml = component.bxml {
                var info: [String: Any] = [
                    "transmissionFormat": bxml.transmissionFormat,
                    "entryPointFlag": bxml.entryPoint,
                ]
                if bxml.hasEntryInfo {
                    let entry = bxml
                    var point: [String: Any] = [
                        "autoStartFlag": entry.autoStart,
                        "documentResolution": entry.documentResolution, "useXML": entry.useXML,
                        "defaultVersionFlag": entry.defaultVersion,
                        "independentFlag": entry.independent,
                        "styleForTVFlag": entry.styleForTV,
                        "bmlMajorVersion": entry.bmlMajorVersion,
                        "bmlMinorVersion": entry.bmlMinorVersion,
                    ]
                    point["bxmlMajorVersion"] = entry.bxmlMajorVersion
                    point["bxmlMinorVersion"] = entry.bxmlMinorVersion
                    info["entryPointInfo"] = point
                }
                if bxml.hasCarouselInfo {
                    let carousel = bxml
                    info["additionalAribCarouselInfo"] =
                        [
                            "dataEventId": carousel.dataEventID,
                            "eventSectionFlag": carousel.eventSection,
                            "ondemandRetrievalFlag": carousel.onDemandRetrieval,
                            "fileStorableFlag": carousel.fileStorable,
                            "startPriority": carousel.startPriority,
                        ] as [String: Any]
                }
                result["bxmlInfo"] = info
            }
            return result
        }
        return try encode(["type": "pmt", "components": components])
    }

    static func bit(_ network: BroadcastNetwork) throws -> String? {
        guard network.broadcasters.allSatisfy({ $0.issues == 0 }) else { return nil }
        let values: [[String: Any]] = try network.broadcasters.map { broadcaster in
            let terrestrial = broadcaster.terrestrial.filter { $0.layoutDecoded }
            var value: [String: Any] = [
                "broadcasterId": broadcaster.broadcasterID,
                "broadcasterName": try broadcaster.nameUTF8.map {
                    String(data: try $0.copy(), encoding: .utf8) as Any? ?? NSNull()
                } ?? NSNull(),
                "affiliations": try terrestrial.flatMap { Array(try $0.affiliationIDs.copy()) },
                "affiliationBroadcasters": terrestrial.flatMap { $0.broadcasters }.map {
                    [
                        "originalNetworkId": Int($0.originalNetworkID),
                        "broadcasterId": Int($0.broadcasterID),
                    ]
                },
                "services": broadcaster.services.map {
                    ["serviceId": Int($0.serviceID), "serviceType": Int($0.serviceType)]
                },
            ]
            value["terrestrialBroadcasterId"] = terrestrial.compactMap(\.terrestrialID).first
            return value
        }
        return try encode([
            "type": "bit", "originalNetworkId": network.originalNetworkID, "broadcasters": values,
        ])
    }

    static func moduleList(
        _ dii: BroadcastDIISnapshot, excluding excluded: Set<BroadcastModuleKey> = []
    ) throws -> String {
        let modules: [[String: Any]] = dii.modules.filter {
            !excluded.contains($0.key)
        }.sorted {
            $0.key.moduleID < $1.key.moduleID
        }.map {
            ["id": $0.key.moduleID, "version": $0.key.wireVersion, "size": $0.declaredSize]
        }
        var message: [String: Any] = [
            "type": "moduleListUpdated", "componentId": dii.identity.componentTag,
            "dataEventId": dii.dataEventID, "modules": modules,
        ]
        message["returnToEntryFlag"] = dii.returnToEntryFlag
        return try encode(message)
    }

    static func module(_ module: BroadcastModuleSnapshot) throws -> String {
        var byteCount = 0
        let values = try module.resources.map { resource -> [String: Any] in
            let descriptor = resource.metadata
            guard case .available(let major, let minor) = descriptor.mime else {
                throw UndeliverableModule(reason: "unavailable MIME type")
            }
            guard resource.byteCount <= maximumBytes - byteCount else {
                throw UndeliverableModule(reason: "too large")
            }
            byteCount += resource.byteCount
            let parameters = try descriptor.parameters.map { parameter -> [String: String] in
                guard let name = parameter.name.utf8, let value = parameter.value.utf8 else {
                    throw UndeliverableModule(reason: "non-UTF-8 MIME parameter")
                }
                return ["attribute": name.lowercased(), "originalAttribute": name, "value": value]
            }
            if let location = descriptor.contentLocation, location.utf8 == nil {
                throw UndeliverableModule(reason: "non-UTF-8 content location")
            }
            return [
                "contentLocation": descriptor.contentLocation?.utf8 as Any? ?? NSNull(),
                "dataBase64": try resource.copyBody().base64EncodedString(),
                "contentType": [
                    "type": major.lowercased(), "originalType": major,
                    "subtype": minor.lowercased(), "originalSubtype": minor,
                    "parameters": parameters,
                ] as [String: Any],
            ]
        }
        do {
            return try encode([
                "type": "moduleDownloaded", "componentId": module.key.componentTag,
                "moduleId": module.key.moduleID, "version": module.key.wireVersion,
                "dataEventId": module.key.dataEventID, "files": values,
            ])
        } catch BroadcastAccessError.limited {
            throw UndeliverableModule(reason: "too large")
        }
    }

    static func events(_ values: [PresentedBroadcastEvent]) throws -> [String] {
        try values.map { presented in
            let event = presented.event
            return try encode([
                "type": "esEventUpdated", "componentId": event.componentTag,
                "dataEventId": event.dataEventID,
                "events": [
                    [
                        "type": "immediateEvent", "timeMode": 0,
                        "eventMessageGroupId": event.groupID, "eventMessageId": event.messageID,
                        "eventMessageType": event.messageType,
                        "privateDataByte": Array(event.privateBytes),
                    ]
                ],
            ])
        }
    }
}
