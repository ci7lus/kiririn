import CoreFoundation
import Foundation

nonisolated enum HybridcastUserAgent {
    static func applicationName(version: String, revision: String) -> String {
        let fields = [
            "", "", "KIRI-R1N", String(version.prefix(8)), String(revision.prefix(8)), "",
        ]
        return "Hybridcast/1.0 (\(fields.joined(separator: ";")))"
    }
}

nonisolated enum HybridcastReceiverAccess {
    static func allowsReceiver(
        _ application: HybridcastAIT.Application, document: URL, entry: URL
    ) -> Bool {
        hasFullPermission(application, at: entry) && hasFullPermission(application, at: document)
    }

    static func hasFullPermission(_ application: HybridcastAIT.Application, at url: URL) -> Bool {
        HybridcastAIT.httpURL(url.absoluteString) != nil
            && application.permission(for: url) == 0x1fff
    }

    static func sameOrigin(_ first: URL, _ second: URL) -> Bool {
        first.scheme?.lowercased() == second.scheme?.lowercased()
            && first.host?.lowercased() == second.host?.lowercased()
            && effectivePort(first) == effectivePort(second)
    }

    private static func effectivePort(_ url: URL) -> Int {
        url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)
    }
}

nonisolated struct HybridcastReceiverSnapshot {
    let originalNetworkID: UInt16
    let transportStreamID: UInt16
    let serviceID: UInt16
    var program: BMLProgramInfoPayload?
    var greg: [String]
    let storage: HybridcastReceiverStorage

    var service: ISDBResourceReference.Service {
        .init(
            originalNetworkID: originalNetworkID, transportStreamID: transportStreamID,
            serviceID: serviceID)
    }

    var programValue: Any {
        guard let program, program.originalNetworkId == Int(originalNetworkID),
            program.serviceId == Int(serviceID),
            program.transportStreamId.map({ $0 == Int(transportStreamID) }) ?? true
        else { return NSNull() }
        return program.aribHTML5Information
    }

    static func registers(from value: Any?) -> [String] {
        guard let values = value as? [Any], values.count == 64 else {
            return Array(repeating: "", count: 64)
        }
        return values.map { validatedRegister($0) ?? "" }
    }

    static func validatedRegister(_ value: Any?) -> String? {
        guard let value = value as? String, value.utf8.count <= 768 else { return nil }
        return value
    }
}

nonisolated enum HybridcastReceiverOperation: Equatable {
    case close
    case returnToBML(ISDBResourceReference)
    case storage(uri: String, value: String)
    case greg(index: Int, value: String)

    init?(_ operation: String, body: [String: Any]) {
        switch operation {
        case "close":
            self = .close
        case "bml":
            guard let startup = ISDBResourceReference(body["startup"]) else { return nil }
            self = .returnToBML(startup)
        case "receiverStorage":
            guard let uri = body["uri"] as? String, uri.utf8.count <= 96,
                let value = body["value"] as? String, value.utf8.count <= 88
            else { return nil }
            self = .storage(uri: uri, value: value)
        case "receiverGreg":
            guard let index = Self.integer(body["index"], range: 0...63),
                let value = HybridcastReceiverSnapshot.validatedRegister(body["value"])
            else { return nil }
            self = .greg(index: index, value: value)
        default:
            return nil
        }
    }

    private static func integer(_ value: Any?, range: ClosedRange<Int>) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
            let integer = Int(exactly: number.doubleValue), range.contains(integer)
        else { return nil }
        return integer
    }
}
