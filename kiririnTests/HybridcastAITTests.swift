import Foundation
import Testing

@testable import kiririn

@Suite struct HybridcastAITTests {
    @Test func xmlAndSectionDescribeTheSameHTTPApplication() throws {
        let xml = try HybridcastAIT.parseXML(Self.xml())
        let section = try HybridcastAIT.parseSection(Self.section())
        for table in [xml, section] {
            let application = try #require(
                table.select(organization: "13", application: "89abcdef"))
            #expect(application.organizationID == 19)
            #expect(application.applicationID == 0x89AB_CDEF)
            #expect(application.controlCode == 1)
            #expect(application.priority == 0xFF)
            #expect(application.entryURL?.absoluteString == "https://example.test/app/index.html")
            #expect(application.permission(for: try #require(application.entryURL)) == 0x1FFF)
            #expect(table.select(organization: "0", application: "0")?.applicationID == 0x89AB_CDEF)
        }
    }

    @Test func sectionReportsAutostartPriorityInsteadOfApplicationPriority() throws {
        let ait = try HybridcastAIT.parseSection(Self.section(autostartPriority: 7))
        let row = try #require(ait.select(organization: "13", application: "89abcdef"))
        #expect(row.priority == 7)
    }

    @Test func phaseZeroXMLProfileCanLaunch() throws {
        let table = try HybridcastAIT.parseXML(Self.xml(profile: "1"))
        #expect(table.select(organization: "0", application: "0")?.supportsBasicProfile == true)
    }

    @Test func onlyAnAvailableProfileCanLaunch() throws {
        let cases = [
            Self.xml(profile: "2"),
            Self.xml(profile: "2000"),
            Self.xml(version: "1.1.2"),
            Self.xml().replacingOccurrences(of: "urn:dvb:mhp:2009", with: "urn:wrong"),
        ]
        for data in cases {
            let table = try HybridcastAIT.parseXML(data)
            #expect(table.applications.map(\.supportsBasicProfile) == [false])
            #expect(table.select(organization: "0", application: "0") == nil)
        }
    }

    @Test func xmlRequiresTheARIBHierarchyAndDisallowsDTDs() {
        let xml = String(decoding: Self.xml(), as: UTF8.self)
        for input in [
            xml.replacingOccurrences(of: "urn:arib:isdb:2012", with: "urn:wrong"),
            xml.replacingOccurrences(
                of: "<isdb:ApplicationList>", with: "<isdb:ApplicationList><wrapper>"
            )
            .replacingOccurrences(
                of: "</isdb:ApplicationList>", with: "</wrapper></isdb:ApplicationList>"),
            xml.replacingOccurrences(
                of: "<isdb:ServiceDiscovery",
                with: """
                    <!DOCTYPE isdb:ServiceDiscovery [
                      <!ENTITY external SYSTEM "file:///some/external/entity">
                    ]>
                    <isdb:ServiceDiscovery
                    """),
        ] {
            #expect(throws: (any Error).self) { try HybridcastAIT.parseXML(Data(input.utf8)) }
        }
        #expect(throws: (any Error).self) {
            try HybridcastAIT.parseXML(Self.xml() + Data([0xFF]))
        }
        #expect(throws: (any Error).self) {
            try HybridcastAIT.parseXML(
                Self.xml().replacingOccurrences(
                    of: "<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
                    with: "<?xml\tversion=\"1.0\" encoding=\"ISO-8859-1\"?>"
                ))
        }
    }

    @Test func invalidSectionLengthsAndCRCFailIndependently() {
        var wrongCRC = Self.section()
        wrongCRC[wrongCRC.count - 1] ^= 1
        for data in [wrongCRC, Self.section(malformedDescriptor: true), Self.section() + Data([0])]
        {
            #expect(throws: (any Error).self) { try HybridcastAIT.parseSection(data) }
        }
    }

    @Test func unmatchedTransportLabelDoesNotProvideAnEntry() throws {
        let table = try HybridcastAIT.parseSection(Self.section(transportLabel: 9))
        #expect(table.applications.count == 1)
        #expect(table.applications[0].entryURL == nil)
        #expect(table.select(organization: "0", application: "0") == nil)
    }

    @Test func managedPathsUseComponentsAndMostSpecificPermission() throws {
        let table = try HybridcastAIT.parseXML(
            Self.xml(
                boundaries: """
                    <isdb:boundaryAndPermission><isdb:permissionBitmap>0</isdb:permissionBitmap>
                      <isdb:managedURL>https://example.test/app/private/</isdb:managedURL>
                    </isdb:boundaryAndPermission>
                    <isdb:boundaryAndPermission><isdb:permissionBitmap>1fff</isdb:permissionBitmap>
                      <isdb:managedURL>https://example.test/app</isdb:managedURL>
                    </isdb:boundaryAndPermission>
                    """))
        let app = try #require(table.select(organization: "0", application: "0"))
        let cases: [(String, UInt16?)] = [
            ("https://example.test/app/index.html", 0x1FFF),
            ("https://example.test/app/private/page", 0),
            ("https://example.test/application", nil),
            ("https://example.test.foreign.test/app/index.html", nil),
            ("https://sub.example.test/app/index.html", nil),
            ("https://example.test:8443/app/index.html", nil),
            ("https://example.test/app/%2e%2e/outside", nil),
            ("https://example.test/app%2Findex.html", nil),
            ("http://example.test/app/index.html", nil),
        ]
        for (url, permission) in cases {
            #expect(app.permission(for: try #require(URL(string: url))) == permission)
        }
    }

    @Test func hostOnlyBoundariesIncludeSubdomainsAndUnknownPermissionGrantsNothing() throws {
        let table = try HybridcastAIT.parseXML(
            Self.xml(
                boundaries: """
                    <isdb:boundaryAndPermission><isdb:permissionBitmap>1fff</isdb:permissionBitmap>
                      <isdb:managedURL>https://example.test</isdb:managedURL>
                    </isdb:boundaryAndPermission>
                    <isdb:boundaryAndPermission><isdb:permissionBitmap>5fff</isdb:permissionBitmap>
                      <isdb:managedURL>https://example.test/</isdb:managedURL>
                    </isdb:boundaryAndPermission>
                    """))
        let app = try #require(table.select(organization: "0", application: "0"))
        let subdomain = try #require(URL(string: "https://sub.example.test/app"))
        let hostSuffix = try #require(URL(string: "https://notexample.test/app"))
        #expect(app.permission(for: subdomain) == 0x1FFF)
        #expect(app.permission(for: hostSuffix) == nil)
        #expect(app.permission(for: try #require(app.entryURL)) == 0)
    }

    @Test func entryRequiresHTTPAndAnExplicitManagedBoundary() throws {
        for data in [
            Self.xml(location: "//example.test/app/index.html"),
            Self.xml(location: "../outside.html"),
            Self.xml(boundaries: ""),
            Self.xml().replacingOccurrences(of: "xsi:type", with: "other:type"),
        ] {
            let table = try HybridcastAIT.parseXML(data)
            #expect(table.applications.count == 1)
            #expect(table.select(organization: "0", application: "0") == nil)
        }
    }

    @Test func malformedSpecificBoundaryCannotInheritBroaderPermission() throws {
        let table = try HybridcastAIT.parseXML(
            Self.xml(
                boundaries: """
                    <isdb:boundaryAndPermission><isdb:permissionBitmap>1fff</isdb:permissionBitmap>
                      <isdb:managedURL>https://example.test/app</isdb:managedURL>
                    </isdb:boundaryAndPermission>
                    <isdb:boundaryAndPermission><isdb:permissionBitmap>not-a-bitmap</isdb:permissionBitmap>
                      <isdb:managedURL>https://example.test/app/private</isdb:managedURL>
                    </isdb:boundaryAndPermission>
                    """))
        #expect(table.applications.count == 1)
        #expect(table.select(organization: "0", application: "0") == nil)
    }

    @Test func aForeignManagedURLElementDoesNotGrantGlobalPermission() throws {
        let table = try HybridcastAIT.parseXML(
            Self.xml().replacingOccurrences(of: "isdb:managedURL", with: "other:managedURL"))
        #expect(table.applications.count == 1)
        #expect(table.select(organization: "0", application: "0") == nil)
    }

    @Test func explicitGlobalBoundaryCanBeOverriddenAndRetainsKnownPermissionBits() throws {
        let table = try HybridcastAIT.parseXML(
            Self.xml(
                boundaries: """
                    <isdb:boundaryAndPermission><isdb:permissionBitmap>1fff</isdb:permissionBitmap></isdb:boundaryAndPermission>
                    <isdb:boundaryAndPermission><isdb:permissionBitmap>3000</isdb:permissionBitmap>
                      <isdb:managedURL>https://example.test/app</isdb:managedURL>
                    </isdb:boundaryAndPermission>
                    """))
        let app = try #require(table.select(organization: "0", application: "0"))
        #expect(app.permission(for: try #require(app.entryURL)) == 0x3000)
        #expect(app.permission(for: try #require(URL(string: "https://other.test"))) == 0x1FFF)
    }

    @Test func wildcardCountsAllAutostartsAndExactIDCannotChooseAnAmbiguousRow() throws {
        let table = try HybridcastAIT.parseXML(Self.xml(extraRows: true))
        #expect(table.applications.map(\.applicationID) == [0x89AB_CDEF, 2, 3])
        #expect(table.select(organization: "0", application: "0") == nil)
        #expect(table.select(organization: "13", application: "89ABCDEF") != nil)
        #expect(table.select(organization: "13", application: "2") == nil)
        #expect(table.select(organization: "13", application: "3") == nil)

        let xml = String(decoding: Self.xml(extraRows: true), as: UTF8.self)
            .replacingOccurrences(of: ">2</isdb:appId>", with: ">2309737967</isdb:appId>")
        let duplicate = try HybridcastAIT.parseXML(Data(xml.utf8))
        #expect(duplicate.select(organization: "13", application: "89abcdef") == nil)
    }

    @Test func applicationIDsRejectPartialZeroAndOverflowWithoutTruncation() throws {
        let table = try HybridcastAIT.parseXML(Self.xml())
        let invalid = [
            ("0", "89abcdef"), ("13", "0"), ("10013", "89abcdef"), ("13", "189abcdef"),
            ("-13", "89abcdef"), ("13", "+89abcdef"), ("13", "89abcdef\n"),
        ]
        for (organization, application) in invalid {
            #expect(table.select(organization: organization, application: application) == nil)
        }
        for data in [
            Self.xml().replacingOccurrences(of: ">19</isdb:orgId>", with: ">65536</isdb:orgId>"),
            Self.xml().replacingOccurrences(
                of: ">2309737967</isdb:appId>", with: ">4294967296</isdb:appId>"),
        ] {
            #expect(throws: (any Error).self) { try HybridcastAIT.parseXML(data) }
        }
    }

    private static func xml(
        profile: String = "0", version: String = "1.1.1", location: String = "index.html",
        boundaries: String = """
        <isdb:boundaryAndPermission><isdb:permissionBitmap>1fff</isdb:permissionBitmap>
          <isdb:managedURL>https://example.test/app/</isdb:managedURL>
        </isdb:boundaryAndPermission>
        """, extraRows: Bool = false
    ) -> Data {
        let v = version.split(separator: ".")
        func row(_ id: UInt32, _ profile: String, _ controlCode: String) -> String {
            """
            <isdb:Application>
              <isdb:applicationIdentifier>
                <isdb:orgId>19</isdb:orgId><isdb:appId>\(id)</isdb:appId>
              </isdb:applicationIdentifier>
              <isdb:applicationDescriptor>
                <isdb:type><isdb:IsdbApp>ISDB-HTML</isdb:IsdbApp></isdb:type>
                <isdb:controlCode>\(controlCode)</isdb:controlCode><isdb:priority>ff</isdb:priority>
                <isdb:version>00</isdb:version>
                <isdb:mhpVersion><mhp:profile>\(profile)</mhp:profile>
                  <mhp:versionMajor>\(v[0])</mhp:versionMajor><mhp:versionMinor>\(v[1])</mhp:versionMinor>
                  <mhp:versionMicro>\(v[2])</mhp:versionMicro>
                </isdb:mhpVersion>
              </isdb:applicationDescriptor>
              <isdb:applicationTransport xsi:type="isdb:HTTPTransportType">
                <isdb:URLBase>https://example.test/app/</isdb:URLBase>
              </isdb:applicationTransport>
              <isdb:applicationLocation>\(location)</isdb:applicationLocation>
              <isdb:applicationBoundaryAndPermissionDescriptor>
                \(boundaries)
              </isdb:applicationBoundaryAndPermissionDescriptor>
            </isdb:Application>
            """
        }
        return Data(
            """
            <?xml version="1.0" encoding="UTF-8"?>
            <isdb:ServiceDiscovery xmlns:isdb="urn:arib:isdb:2012"
              xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:other="urn:other"
              xmlns:mhp="urn:dvb:mhp:2009">
              <isdb:ApplicationDiscovery DomainName="example.test"><isdb:ApplicationList>
                \(row(0x89AB_CDEF, profile, "AUTOSTART"))
                \(extraRows ? row(2, "2", "AUTOSTART") + row(3, "0", "PRESENT") : "")
              </isdb:ApplicationList></isdb:ApplicationDiscovery>
            </isdb:ServiceDiscovery>
            """.utf8)
    }

    private static func section(
        malformedDescriptor: Bool = false, transportLabel: UInt8 = 7,
        autostartPriority: UInt8? = nil
    ) -> Data {
        func length12(_ length: Int) -> [UInt8] {
            [0xF0 | UInt8(length >> 8), UInt8(truncatingIfNeeded: length)]
        }
        func descriptor(_ tag: UInt8, _ body: [UInt8]) -> [UInt8] {
            [tag, UInt8(body.count)] + body
        }
        let base = Array("https://example.test/app/".utf8)
        let boundary = Array("https://example.test/app/".utf8)
        let info = descriptor(0, [5, 0, 0, 1, 1, 1, 0xFF, 0xFF, 7])
        let transport = descriptor(2, [0, 3, transportLabel, UInt8(base.count)] + base + [0])
        let location = descriptor(5, Array("index.html".utf8))
        var permissions = descriptor(0x30, [1, 0x1F, 0xFF, 1, UInt8(boundary.count)] + boundary)
        if malformedDescriptor { permissions[1] += 1 }
        let priority = autostartPriority.map { descriptor(0x31, [$0]) } ?? []
        let descriptors = info + transport + location + priority + permissions
        let identifier: [UInt8] = [0, 19, 0x89, 0xAB, 0xCD, 0xEF]
        let application = identifier + [1] + length12(descriptors.count) + descriptors
        let header: [UInt8] = [0, 0x10, 0xC1, 0, 0, 0xF0, 0]
        let content = header + length12(application.count) + application
        let length = content.count + 4
        let bytes = [0x74, 0xF0 | UInt8(length >> 8), UInt8(truncatingIfNeeded: length)] + content
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            for shift in (0...7).reversed() {
                let bit = (UInt32(byte) >> shift) & 1
                let polynomial: UInt32 = ((crc >> 31) ^ bit) == 1 ? 0x04C1_1DB7 : 0
                crc = (crc << 1) ^ polynomial
            }
        }
        return Data(bytes + [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: crc >> $0) })
    }
}

extension Data {
    fileprivate func replacingOccurrences(of original: String, with replacement: String) -> Data {
        Data(
            String(decoding: self, as: UTF8.self).replacingOccurrences(
                of: original, with: replacement
            ).utf8)
    }
}
