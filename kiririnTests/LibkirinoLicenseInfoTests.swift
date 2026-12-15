import Foundation
import Testing

@testable import kiririn

@Suite struct LibkirinoLicenseInfoTests {
    @Test func dependencyTraversalHandlesCyclesAndIgnoresUnrelatedLicensedPackages() throws {
        let info = try LibkirinoLicenseInfo(data: Data(Self.graph.utf8))
        #expect(info.product.name == "SDK")
        #expect(info.dependencies.map(\.name) == ["zlib"])
        #expect(info.dependencies.first?.version == "1.3")
        #expect(info.dependencies.first?.license == "Zlib")
    }

    @Test func invalidDocumentsDoNotProduceAnEmptyLicenseList() {
        for text in ["invalid json", "{}", #"{"@graph":[]}"#] {
            #expect(throws: (any Error).self) {
                try LibkirinoLicenseInfo(data: Data(text.utf8))
            }
        }
    }

    private static let graph = #"""
        {"@graph":[
          {"type":"software_Sbom","rootElement":["sdk"]},
          {"type":"software_Package","spdxId":"sdk","name":"SDK"},
          {"type":"software_Package","spdxId":"bridge","name":"Bridge"},
          {"type":"software_Package","spdxId":"zlib","name":"zlib","software_packageVersion":"1.3"},
          {"type":"software_Package","spdxId":"unrelated","name":"Not included"},
          {"type":"simplelicensing_LicenseExpression","spdxId":"mpl","simplelicensing_licenseExpression":"MPL-2.0"},
          {"type":"simplelicensing_LicenseExpression","spdxId":"zlib-license","simplelicensing_licenseExpression":"Zlib"},
          {"type":"Relationship","relationshipType":"hasDeclaredLicense","from":"sdk","to":["mpl"]},
          {"type":"Relationship","relationshipType":"hasDeclaredLicense","from":"zlib","to":["zlib-license"]},
          {"type":"Relationship","relationshipType":"hasDeclaredLicense","from":"unrelated","to":["mpl"]},
          {"type":"Relationship","relationshipType":"dependsOn","from":"sdk","to":["bridge","bridge"]},
          {"type":"Relationship","relationshipType":"hasPrerequisite","from":"bridge","to":["zlib"]},
          {"type":"Relationship","relationshipType":"hasPrerequisite","from":"zlib","to":["bridge"]}
        ]}
        """#
}
