import Foundation

nonisolated struct HybridcastReceiverStorage {
    private enum Namespace: String, Decodable {
        case network = "original_network_id"
        case affiliation = "affiliation_id"
    }

    private struct Area: Decodable {
        let prefix: String
        let namespace: Namespace
        let first: Int
        let last: Int
        let size: Int
    }

    private struct Grant {
        let key: String
        let size: Int
    }

    struct Write {
        let key: String
        let value: String
    }

    private static let areas: [Area] = {
        guard let url = Bundle.main.url(forResource: "HybridcastNVRAMAreas", withExtension: "json")
        else { return [] }
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Area].self, from: data)) ?? []
    }()

    private let grants: [String: Grant]

    init(originalNetworkID: UInt16, affiliationIDs: Set<UInt8> = []) {
        var grants: [String: Grant] = [:]
        for area in Self.areas {
            let ids: [Int]
            switch area.namespace {
            case .affiliation: ids = affiliationIDs.map(Int.init)
            case .network: ids = [Int(originalNetworkID)]
            }
            for id in ids {
                let address =
                    area.namespace == .affiliation
                    ? String(format: "%02x;", id) + area.prefix : area.prefix
                let key = "nvram_\(area.namespace.rawValue)=\(id)&prefix=\(area.prefix)"
                for block in area.first...area.last {
                    grants["nvram://\(address)/\(block)"] = .init(
                        key: "\(key)&block=\(block)", size: area.size)
                }
            }
        }
        self.grants = grants
    }

    func snapshot(from storage: [String: String], postalCode: String?) -> [String: [String: Any]] {
        var blocks = grants.mapValues { grant in
            Self.seed(size: grant.size, writable: true, value: storage[grant.key])
        }
        let zipcode = postalCode.map { Data($0.utf8).base64EncodedString() }
        blocks["nvram://receiverinfo/zipcode"] = Self.seed(size: 7, writable: false, value: zipcode)
        blocks["nvram://receiverinfo/prefecture"] = Self.seed(
            size: 1, writable: false,
            value: storage["nvram_prefix=receiverinfo%2Fprefecture"])
        blocks["nvram://receiverinfo/regioncode"] = Self.seed(
            size: 2, writable: false,
            value: storage["nvram_prefix=receiverinfo%2Fregioncode"])
        return blocks
    }

    func write(uri: String, value: String) -> Write? {
        guard let grant = grants[uri], let bytes = Self.bytes(value, size: grant.size),
            bytes.count == grant.size
        else { return nil }
        return Write(key: grant.key, value: bytes.base64EncodedString())
    }

    private static func seed(size: Int, writable: Bool, value: String?) -> [String: Any] {
        var seed: [String: Any] = ["size": size, "writable": writable]
        seed["value"] = value.flatMap { bytes($0, size: size) }?.base64EncodedString()
        return seed
    }

    private static func bytes(_ value: String, size: Int) -> Data? {
        guard value.utf8.count <= (size + 2) / 3 * 4,
            let bytes = Data(base64Encoded: value), bytes.count <= size
        else { return nil }
        return bytes
    }
}
