import Foundation
import KirinoPlayer

nonisolated struct LibkirinoLicenseInfo: Sendable {
    nonisolated struct Component: Identifiable, Sendable {
        let id: String
        let name: String
        let version: String?
        let license: String
    }

    let product: Component
    let dependencies: [Component]

    static let bundled: LibkirinoLicenseInfo? = {
        guard let data = try? KirinoSDK.sbomData() else { return nil }
        return try? LibkirinoLicenseInfo(data: data)
    }()

    init(data: Data) throws {
        let graph = try JSONDecoder().decode(Document.self, from: data).graph
        let nodes = Dictionary(
            graph.compactMap { node in node.id.map { ($0, node) } },
            uniquingKeysWith: { _, last in last })
        let licenses = graph.filter { $0.relationshipType == "hasDeclaredLicense" }

        func component(_ id: String) -> Component? {
            guard let node = nodes[id], node.type == "software_Package",
                let name = node.name, !name.isEmpty
            else { return nil }
            let expressions = licenses.filter { $0.from == id }
                .flatMap { $0.to ?? [] }
                .compactMap { nodes[$0]?.licenseExpression }
            guard !expressions.isEmpty else { return nil }
            return Component(
                id: id, name: name, version: node.version,
                license: expressions.joined(separator: "\n"))
        }

        guard
            let productID = graph.first(where: { $0.type == "software_Sbom" })?.rootElement?.first,
            let product = component(productID)
        else { throw ParseError.missingProduct }

        var edges: [String: [String]] = [:]
        for node in graph {
            guard let from = node.from,
                node.relationshipType == "dependsOn" || node.relationshipType == "hasPrerequisite"
            else { continue }
            edges[from, default: []].append(contentsOf: node.to ?? [])
        }
        var visited: Set<String> = []
        var pending = [productID]
        while let id = pending.popLast() {
            guard visited.insert(id).inserted else { continue }
            pending.append(contentsOf: edges[id] ?? [])
        }

        self.product = product
        dependencies = visited.filter { $0 != productID }.compactMap(component)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private nonisolated enum ParseError: Error {
        case missingProduct
    }

    private nonisolated struct Document: Decodable {
        let graph: [Node]

        enum CodingKeys: String, CodingKey {
            case graph = "@graph"
        }
    }

    private nonisolated struct Node: Decodable {
        let type: String
        let id: String?
        let name: String?
        let version: String?
        let licenseExpression: String?
        let rootElement: [String]?
        let relationshipType: String?
        let from: String?
        let to: [String]?

        enum CodingKeys: String, CodingKey {
            case type, name, rootElement, relationshipType, from, to
            case id = "spdxId"
            case version = "software_packageVersion"
            case licenseExpression = "simplelicensing_licenseExpression"
        }
    }
}
