import Foundation
import Testing

@testable import kiririn

@MainActor
@Suite struct HybridcastSessionTests {
    @Test func prefetchReportsPendingRowsAndThenClearsOnDocumentChange() async throws {
        let session = HybridcastSession()
        session.beginDocument(1)
        let gate = Gate()
        let load = try loaded()
        #expect(
            session.prefetch(document: 1, uri: "https://example.com/ait") {
                await gate.wait()
                return load
            }.number == 1)
        #expect(session.query(document: 1, uri: "https://example.com/ait").number == 0)
        gate.open()
        for _ in 0..<20 {
            if session.query(document: 1, uri: "https://example.com/ait").number == nil { break }
            await Task.yield()
        }
        let response = session.query(document: 1, uri: "https://example.com/ait")
        #expect(response.rows?.first == [.number(0x10)])
        #expect(
            response.rows?.last == [
                .text("13"), .text("80000123"), .number(1),
                .text("https://example.com/app/start.html"),
            ])
        session.beginDocument(2)
        #expect(session.query(document: 1, uri: "https://example.com/ait").isFailure)
        #expect(session.query(document: 2, uri: "https://example.com/ait").number == 0)
    }

    @Test func fetchFailureIsDistinctFromPending() async {
        let session = HybridcastSession()
        session.beginDocument(1)
        #expect(
            session.prefetch(document: 1, uri: "https://example.com/ait") {
                throw URLError(.badServerResponse)
            }.number == 1)
        for _ in 0..<20 {
            if session.query(document: 1, uri: "https://example.com/ait").number == -1 { break }
            await Task.yield()
        }
        #expect(session.query(document: 1, uri: "https://example.com/ait").number == -1)
    }

    @Test func oldDocumentCannotApplyACompletedAIT() async throws {
        let session = HybridcastSession()
        session.beginDocument(1)
        let gate = Gate()
        let load = try loaded()
        let task = Task {
            defer { gate.open() }
            return await session.launch(
                document: 1, organization: "13", application: "80000123",
                load: {
                    await gate.wait()
                    return load
                },
                present: { _, _ in
                    Issue.record("Superseded request tried to present HTML")
                    return true
                })
        }
        await gate.awaitWaiter()
        session.beginDocument(2)
        gate.open()
        #expect(await task.value.isFailure)
    }

    @Test func presentationMustRevalidatePlaybackAtCommit() async throws {
        let session = HybridcastSession()
        session.beginDocument(1)
        let validity = Validity()
        let load = try loaded { validity.current }
        let gate = Gate()
        let task = Task {
            defer { gate.open() }
            return await session.launch(
                document: 1, organization: "13", application: "80000123",
                load: {
                    load
                },
                present: { _, current in
                    await gate.wait()
                    return await current()
                })
        }
        await gate.awaitWaiter()
        validity.current = false
        gate.open()
        #expect(await task.value.isFailure)
    }

    @Test func launchUsesFreshAITAndCommitsOnce() async throws {
        let session = HybridcastSession()
        session.beginDocument(1)
        let load = try loaded()
        let gate = Gate()
        #expect(
            session.prefetch(document: 1, uri: "https://example.com/ait") {
                await gate.wait()
                return load
            }.number == 1)
        await gate.awaitWaiter()
        var fetched = 0
        var presented = 0
        let response = await session.launch(
            document: 1, organization: "13", application: "80000123",
            load: {
                fetched += 1
                return load
            },
            present: { application, current in
                guard await current() else { return false }
                #expect(application.entryURL?.path == "/app/start.html")
                presented += 1
                return true
            })
        gate.open()
        #expect(response.number == 1)
        #expect(fetched == 1)
        #expect(presented == 1)
    }

    private func loaded(current: @escaping @MainActor () async -> Bool = { true }) throws
        -> HybridcastSession.Loaded
    {
        let data = Data(
            """
            <isdb:ServiceDiscovery xmlns:isdb="urn:arib:isdb:2012"
                xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:mhp="urn:dvb:mhp:2009">
              <isdb:ApplicationDiscovery DomainName="example.com"><isdb:ApplicationList>
                <isdb:Application>
                  <isdb:applicationIdentifier><isdb:orgId>19</isdb:orgId><isdb:appId>2147483939</isdb:appId></isdb:applicationIdentifier>
                  <isdb:applicationDescriptor>
                    <isdb:type><isdb:IsdbApp>ISDB-HTML</isdb:IsdbApp></isdb:type><isdb:controlCode>AUTOSTART</isdb:controlCode>
                    <isdb:priority>ff</isdb:priority><isdb:version>0</isdb:version>
                    <isdb:mhpVersion><mhp:profile>1</mhp:profile><mhp:versionMajor>1</mhp:versionMajor>
                      <mhp:versionMinor>1</mhp:versionMinor><mhp:versionMicro>1</mhp:versionMicro></isdb:mhpVersion>
                  </isdb:applicationDescriptor>
                  <isdb:applicationTransport xsi:type="isdb:HTTPTransportType"><isdb:URLBase>https://example.com/app/</isdb:URLBase></isdb:applicationTransport>
                  <isdb:applicationLocation>start.html</isdb:applicationLocation>
                  <isdb:applicationBoundaryAndPermissionDescriptor><isdb:boundaryAndPermission>
                    <isdb:permissionBitmap>0000</isdb:permissionBitmap><isdb:managedURL>https://example.com/app/</isdb:managedURL>
                  </isdb:boundaryAndPermission></isdb:applicationBoundaryAndPermissionDescriptor>
                </isdb:Application>
              </isdb:ApplicationList></isdb:ApplicationDiscovery>
            </isdb:ServiceDiscovery>
            """.utf8)
        return .init(table: try HybridcastAIT.parseXML(data), carousel: false, isCurrent: current)
    }

    private final class Validity {
        var current = true
    }

    @MainActor
    private final class Gate {
        private var continuation: CheckedContinuation<Void, Never>?
        private var waiter: CheckedContinuation<Void, Never>?
        private var isOpen = false

        func wait() async {
            guard !isOpen else { return }
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                waiter?.resume()
                waiter = nil
            }
        }

        func awaitWaiter() async {
            guard !isOpen, continuation == nil else { return }
            await withCheckedContinuation { waiter = $0 }
        }

        func open() {
            isOpen = true
            continuation?.resume()
            continuation = nil
            waiter?.resume()
            waiter = nil
        }
    }
}
