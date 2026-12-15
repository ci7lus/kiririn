import Foundation
import Testing

@testable import kiririn

@Suite struct HybridcastReceiverTests {
    @Test func userAgentSeparatesTerminalIdentityAndVersionFields() {
        #expect(
            HybridcastUserAgent.applicationName(version: "0.4.2", revision: "1")
                == "Hybridcast/1.0 (;;KIRI-R1N;0.4.2;1;)")
        #expect(
            HybridcastUserAgent.applicationName(version: "", revision: "")
                == "Hybridcast/1.0 (;;KIRI-R1N;;;)")
    }

    @Test func userAgentVersionFieldsStayWithinEightCharacters() {
        #expect(
            HybridcastUserAgent.applicationName(version: "123456789", revision: "987654321")
                == "Hybridcast/1.0 (;;KIRI-R1N;12345678;98765432;)")
    }

    @Test func receiverFollowsFullAITPermissionAcrossOriginsAndPaths() throws {
        let paths = ["http://station.test", "https://unlisted.test/interactive"]
        let app = try application(bitmap: "1FFF", paths: paths)
        let entry = try #require(app.entryURL)
        let destination = try #require(
            URL(string: "https://unlisted.test/interactive/welcome.html"))
        let reduced = try application(bitmap: "3000", paths: paths)
        #expect(HybridcastReceiverAccess.allowsReceiver(app, document: destination, entry: entry))
        #expect(
            !HybridcastReceiverAccess.allowsReceiver(reduced, document: destination, entry: entry))
        #expect(!HybridcastReceiverAccess.sameOrigin(entry, destination))
        for address in [
            "https://unlisted.test/interactive-other/home",
            "https://unlisted.test:8443/interactive/welcome.html",
            "https://other.test/interactive/welcome.html",
            "http://unlisted.test/interactive/welcome.html",
        ] {
            let url = try #require(URL(string: address))
            #expect(!HybridcastReceiverAccess.allowsReceiver(app, document: url, entry: entry))
        }
    }

    @Test func exactReturnTargetIsValidatedAgainstTheCurrentService() throws {
        let current = ISDBResourceReference.Service(
            originalNetworkID: 32744, transportStreamID: 2, serviceID: 3)
        let payload: [String: Any] = [
            "original_network_id": 32744, "transport_stream_id": 2, "service_id": 3,
            "component_tag": 0x61, "module_id": 0x1234, "resource_name": "menu.bml",
            "content_id": 1, "event_id": 2, "channel_id": 3,
        ]
        let reference = try #require(ISDBResourceReference(payload))
        #expect(
            reference.startup(in: current)
                == .init(
                    service: current, componentTag: 0x61, moduleID: 0x1234, resourceName: "menu.bml"
                ))
        #expect(
            reference.startup(
                in: .init(originalNetworkID: 32744, transportStreamID: 2, serviceID: 4)) == nil)
        #expect(
            HybridcastReceiverOperation("bml", body: ["startup": payload])
                == .returnToBML(reference))
        #expect(ISDBResourceReference(["service_id": 3]) == nil)
        #expect(ISDBResourceReference(["component_tag": 0x40, "module_name": "main"]) == nil)
        #expect(ISDBResourceReference(["component_tag": 0x40, "module_id": false]) == nil)
        #expect(
            ISDBResourceReference(["component_tag": 0x40, "module_id": 1, "resource_name": "../x"])
                == nil)
        #expect(
            ISDBResourceReference(["component_tag": 0x40])?.startup(in: current)?.componentTag
                == 0x40)
        #expect(
            ISDBResourceReference([:])?.startup(in: current)
                == .init(
                    service: current, componentTag: nil, moduleID: nil, resourceName: nil))
        let resource = String(repeating: "あ", count: 83) + "ab.bml"
        var boundary = payload
        boundary["resource_name"] = resource
        #expect(resource.utf8.count == 255)
        #expect(ISDBResourceReference(boundary)?.startup(in: current)?.resourceName == resource)
        boundary["resource_name"] = "c" + resource
        #expect(ISDBResourceReference(boundary) == nil)
    }

    @Test func storageKeepsCanonicalKeysAndRejectsUntrustedNamespaceOrSize() throws {
        let value = Data(repeating: 1, count: 64).base64EncodedString()
        let oldGroup = "nvram_affiliation_id=3&prefix=group&block=18"
        let oldLocal = "nvram_original_network_id=32744&prefix=local_web&block=31"
        let storage = HybridcastReceiverStorage(
            originalNetworkID: 32744, affiliationIDs: [3])
        let group = "nvram://03;group/18"
        let local = "nvram://local_web/31"
        let short = Data([1, 2, 3]).base64EncodedString()
        let seed = storage.snapshot(
            from: [
                oldGroup: short, oldLocal: value, "unrelated.setting": "ignored",
                "nvram_original_network_id=32743&prefix=local_web&block=31": "other broadcast",
            ], postalCode: "1234567")
        #expect(seed[group]?["value"] as? String == short)
        #expect(seed[local]?["value"] as? String == value)
        #expect(seed["unrelated.setting"] == nil)
        #expect(seed["nvram://04;group/18"] == nil)
        #expect(seed["nvram://receiverinfo/zipcode"]?["writable"] as? Bool == false)
        #expect(storage.write(uri: group, value: value)?.key == oldGroup)
        #expect(storage.write(uri: local, value: value)?.key == oldLocal)
        #expect(
            storage.write(uri: "nvram://local/63", value: value)?.key
                == "nvram_original_network_id=32744&prefix=local&block=63")
        for uri in [
            "nvram://local_web/32", "nvram://04;group/18", "nvram://0001;local_web/31",
            "nvram://receiverinfo/zipcode", "nvram_affiliation_id=3&prefix=group&block=18",
        ] {
            #expect(storage.write(uri: uri, value: value) == nil)
        }
        #expect(storage.write(uri: group, value: short) == nil)
        #expect(storage.write(uri: group, value: String(repeating: "A", count: 1000)) == nil)
        let unknown = HybridcastReceiverStorage(
            originalNetworkID: 32744)
        #expect(unknown.write(uri: group, value: value) == nil)
        #expect(unknown.snapshot(from: [oldGroup: value], postalCode: nil)[group] == nil)

    }

    @Test func regionalSnapshotUsesOnlyStoredReadOnlyValues() {
        let storage = HybridcastReceiverStorage(originalNetworkID: 32741)
        let prefecture = "nvram://receiverinfo/prefecture"
        let regionCode = "nvram://receiverinfo/regioncode"
        let zipcode = "nvram://receiverinfo/zipcode"
        let absent = storage.snapshot(from: [:], postalCode: nil)
        for uri in [prefecture, regionCode, zipcode] {
            #expect(absent[uri]?["value"] == nil)
            #expect(absent[uri]?["writable"] as? Bool == false)
        }

        let stored = storage.snapshot(
            from: [
                "nvram_prefix=receiverinfo%2Fprefecture": "/w==",
                "nvram_prefix=receiverinfo%2Fregioncode": "ASA=",
            ], postalCode: "1234567")
        #expect(stored[prefecture]?["value"] as? String == "/w==")
        #expect(stored[regionCode]?["value"] as? String == "ASA=")
        #expect(stored[zipcode]?["value"] as? String == "MTIzNDU2Nw==")
        #expect(storage.write(uri: prefecture, value: "/w==") == nil)
        #expect(storage.write(uri: regionCode, value: "ASA=") == nil)
    }

    @Test func bridgeRejectsBooleanFractionalAndUnboundedValues() {
        #expect(
            HybridcastReceiverOperation("receiverStorage", body: ["uri": true, "value": "AA=="])
                == nil)
        #expect(
            HybridcastReceiverOperation(
                "receiverStorage",
                body: ["uri": "nvram://local_web/6", "value": String(repeating: "A", count: 1000)])
                == nil)
        for index: Any in [true, 1.5, 64] {
            #expect(
                HybridcastReceiverOperation("receiverGreg", body: ["index": index, "value": "a"])
                    == nil)
        }
        #expect(
            HybridcastReceiverOperation(
                "receiverGreg", body: ["index": 0, "value": String(repeating: "あ", count: 400)])
                == nil)
    }

    @Test func gregPreservesAllRegisterPositions() {
        var incoming: [Any] = Array(repeating: "", count: 64)
        incoming[5] = "ex:launch:/61/0000/topmenu.bml"
        incoming[63] = String(repeating: "あ", count: 400)
        let registers = HybridcastReceiverSnapshot.registers(from: incoming)
        #expect(registers.count == 64)
        #expect(registers[5] == "ex:launch:/61/0000/topmenu.bml")
        #expect(registers[63].isEmpty)
    }

    private func application(bitmap: String, paths: [String]) throws
        -> HybridcastAIT.Application
    {
        let boundaries = paths.map { "<managedURL>\($0)</managedURL>" }.joined()
        let xml = """
            <ServiceDiscovery xmlns="urn:arib:isdb:2012" xmlns:mhp="urn:dvb:mhp:2009"
              xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
              <ApplicationDiscovery DomainName="station.test">
                <ApplicationList><Application>
                  <applicationIdentifier><orgId>1</orgId><appId>1</appId></applicationIdentifier>
                  <applicationDescriptor>
                    <type><IsdbApp>ISDB-HTML</IsdbApp></type>
                    <controlCode>AUTOSTART</controlCode><priority>FF</priority>
                    <mhpVersion><mhp:profile>1</mhp:profile><mhp:versionMajor>1</mhp:versionMajor>
                      <mhp:versionMinor>1</mhp:versionMinor><mhp:versionMicro>0</mhp:versionMicro></mhpVersion>
                  </applicationDescriptor>
                  <applicationTransport xsi:type="HTTPTransportType">
                    <URLBase>http://station.test/</URLBase>
                  </applicationTransport>
                  <applicationLocation>index.html</applicationLocation>
                  <applicationBoundaryAndPermissionDescriptor><boundaryAndPermission>
                    <permissionBitmap>\(bitmap)</permissionBitmap>\(boundaries)
                  </boundaryAndPermission></applicationBoundaryAndPermissionDescriptor>
                </Application></ApplicationList>
              </ApplicationDiscovery>
            </ServiceDiscovery>
            """
        let table = try HybridcastAIT.parseXML(Data(xml.utf8))
        return try #require(table.select(organization: "1", application: "1"))
    }
}
