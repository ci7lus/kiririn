import Foundation
import KirinoPlayer
import os

nonisolated enum HybridcastAITReference: Hashable, Sendable {
    struct Carousel: Hashable, Sendable {
        let network: UInt16?
        let transport: UInt16?
        let serviceID: UInt16?
        let component: UInt8
    }

    struct Service: Hashable, Sendable {
        let network: UInt16
        let transport: UInt16?
        let id: UInt16
    }

    case communication(URL)
    case carousel(Carousel)

    init?(_ uri: String) {
        guard !uri.isEmpty, uri.utf8.count <= 255 else { return nil }
        if let url = HybridcastAIT.httpURL(uri), url.fragment == nil {
            self = .communication(url)
            return
        }

        let path: String
        let network: UInt16?
        let transport: UInt16?
        let serviceID: UInt16?
        if uri.hasPrefix("/") {
            path = uri
            network = nil
            transport = nil
            serviceID = nil
        } else {
            guard let uri = URLComponents(string: uri), uri.scheme?.lowercased() == "arib-dc",
                uri.user == nil, uri.password == nil, uri.port == nil,
                uri.query == nil, uri.fragment == nil, let host = uri.host
            else { return nil }
            path = uri.percentEncodedPath
            let ids = host.split(separator: ".", omittingEmptySubsequences: false)
            guard ids.count == 3 else { return nil }
            network = Self.hex(ids[0], maxLength: 4, as: UInt16.self)
            transport = Self.hex(ids[1], maxLength: 4, as: UInt16.self)
            serviceID = Self.hex(ids[2], maxLength: 4, as: UInt16.self)
            guard network != nil || ids[0] == "-1",
                transport != nil || ids[1] == "-1",
                serviceID != nil || ids[2] == "-1"
            else { return nil }
        }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0].isEmpty, parts[2].lowercased() == "9fff",
            parts[3].lowercased() == "default.ait",
            let component = Self.hex(parts[1], maxLength: 2, as: UInt8.self)
        else { return nil }
        self = .carousel(
            .init(
                network: network, transport: transport, serviceID: serviceID, component: component))
    }

    private static func hex<T: FixedWidthInteger>(
        _ value: Substring, maxLength: Int, as _: T.Type
    ) -> T? {
        guard (1...maxLength).contains(value.count),
            value.utf8.allSatisfy({
                (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
            })
        else { return nil }
        return T(value, radix: 16)
    }
}

@MainActor
final class HybridcastPlayback {
    struct Scope: Equatable, Sendable {
        let generation: UInt64
        let epoch: UInt64
        let acquisition: AcquisitionIdentity
        let service: PlaybackServiceID
        let transportID: UInt16
    }

    let access: PlaybackSession
    let service: HybridcastAITReference.Service
    private let canPlay: () -> Bool
    private let existingCollector: () -> Bool
    private let previousRelease: Task<Void, Never>?
    private var active = true
    private var requested: BroadcastInformation = []
    private var requestUpdate: Task<Void, Never>?

    init(
        access: PlaybackSession, service: HybridcastAITReference.Service,
        canPlay: @escaping () -> Bool, existingCollector: @escaping () -> Bool,
        after previousRelease: Task<Void, Never>?
    ) {
        self.access = access
        self.service = service
        self.canPlay = canPlay
        self.existingCollector = existingCollector
        self.previousRelease = previousRelease
    }

    func stop(after previous: Task<Void, Never>?) -> Task<Void, Never>? {
        active = false
        guard !requested.isEmpty else { return previous }
        requested = []
        let access = self.access
        let requestUpdate = self.requestUpdate
        return Task {
            await previous?.value
            await requestUpdate?.value
            await access.setBroadcastRequest(.playbackDefault)
        }
    }

    private func request(_ information: BroadcastInformation) async throws {
        await previousRelease?.value
        guard active, canPlay(), !Task.isCancelled else { throw BroadcastAccessError.cancelled }
        guard !existingCollector() else { return }
        let next = requested.union(information)
        if next != requested {
            let previousUpdate = requestUpdate
            let access = self.access
            let request = BroadcastRequest(information: next, services: [service.id])
            requested = next
            requestUpdate = Task {
                await previousUpdate?.value
                await access.setBroadcastRequest(request)
            }
        }
        await requestUpdate?.value
        guard active, canPlay(), !Task.isCancelled else { throw BroadcastAccessError.cancelled }
    }

    func broadcastEvents(in scope: Scope) async throws
        -> (subscription: BroadcastEventSubscription, baseline: BroadcastPresentationBaseline)
    {
        try await request([.catalog, .events])
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while await self.scope() == scope, !Task.isCancelled {
            do {
                let subscription = try await access.broadcastEvents()
                do {
                    let baseline = try await subscription.resynchronize()
                    guard baseline.stamp.observation == scope.acquisition,
                        baseline.presentationEpoch == scope.epoch,
                        await self.scope() == scope, !Task.isCancelled
                    else { throw BroadcastAccessError.stale }
                    return (subscription, baseline)
                } catch {
                    await subscription.cancel()
                    throw error
                }
            } catch BroadcastAccessError.pending, BroadcastAccessError.disabled {
                guard clock.now < deadline else { throw BroadcastAccessError.deadline }
                try await Task.sleep(for: .milliseconds(200))
            }
        }
        throw BroadcastAccessError.stale
    }

    func receiverStorage(in scope: Scope) async -> HybridcastReceiverStorage {
        let affiliations = await receiverAffiliations(in: scope)
        return .init(originalNetworkID: service.network, affiliationIDs: affiliations)
    }

    private func receiverAffiliations(in scope: Scope) async -> Set<UInt8> {
        do { try await request(.catalog) } catch { return [] }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        while await self.scope() == scope, !Task.isCancelled {
            if let snapshot = try? await access.broadcastSnapshot(),
                snapshot.stamp.observation == scope.acquisition,
                snapshot.catalogState == .available,
                let catalog = snapshot.catalog,
                catalog.services.contains(where: {
                    $0.serviceID == service.id
                        && ($0.originalNetworkID ?? service.network) == service.network
                        && $0.components.contains { $0.service == scope.service }
                }),
                let network = catalog.networks.first(where: {
                    $0.originalNetworkID == service.network
                }),
                let broadcaster = network.broadcasters.first(where: { $0.broadcasterID == 255 }),
                broadcaster.issues == 0
            {
                let descriptors = broadcaster.terrestrial.filter {
                    $0.layoutDecoded && $0.broadcasterType == 1
                }
                guard descriptors.count == 1, let descriptor = descriptors.first,
                    let ids = try? descriptor.affiliationIDs.copy()
                else { return [] }
                return Set(ids)
            }
            guard clock.now < deadline else { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return []
    }

    func scope() async -> Scope? {
        guard active, canPlay() else { return nil }
        let before = await access.observation()
        let input = await access.inputInformation()
        let services = await access.serviceInformation()
        let after = await access.observation()
        guard active, canPlay(), before.generation == after.generation, before.epoch == after.epoch,
            after.state == .playing || after.state == .buffering,
            !after.presentationFrozen, input.format?.inner == .ts,
            input.selection.acquisition.state == .available,
            let acquisition = input.stamp.observation, input.selection.observation == acquisition,
            let selected = input.selection.selectedService, selected.sourceID == acquisition.source,
            services.stamp.observation == acquisition,
            let entry = services.services.first(where: { $0.id == selected }),
            case .ts(let transport) = entry.transport,
            transport.serviceID == service.id,
            service.transport.map({ $0 == transport.transportStreamID }) ?? true
        else { return nil }
        for row in services.services where row.actual && row.association == .bound(selected) {
            if case .ts(let subject) = row.subject,
                subject.serviceID == transport.serviceID,
                subject.transportStreamID == transport.transportStreamID,
                subject.originalNetworkID != service.network
            {
                return nil
            }
        }
        return .init(
            generation: after.generation, epoch: after.epoch,
            acquisition: acquisition, service: selected,
            transportID: transport.transportStreamID)
    }

    func load(_ reference: HybridcastAITReference, in scope: Scope) async throws
        -> HybridcastSession.Loaded
    {
        guard await self.scope() == scope else { throw BroadcastAccessError.stale }
        switch reference {
        case .communication(let url):
            let data = try await HybridcastAITDownload.fetch(url)
            let table = try await Task.detached { try HybridcastAIT.parseXML(data) }.value
            return .init(
                table: table, carousel: false,
                isCurrent: { [weak self] in
                    await self?.scope() == scope
                })
        case .carousel(let address):
            guard address.network.map({ $0 == service.network }) ?? true,
                address.transport.map({ $0 == scope.transportID }) ?? true,
                address.serviceID.map({ $0 == service.id }) ?? true
            else { throw BroadcastAccessError.invalidRequest }
            let updates = try await access.broadcastUpdates()
            try await request([.catalog, .resources])
            let key = try await waitForModule(address, scope: scope, updates: updates)
            let bundle = try await access.module(key, timeout: .seconds(5))
            let matches = bundle.resources.filter { Self.isAIT($0.metadata) }
            guard matches.count == 1, let asset = matches.first, asset.key.module == key
            else { throw BroadcastAccessError.invalidRequest }
            let bytes = try asset.copyBody()
            let table = try await Task.detached { try HybridcastAIT.parseSection(bytes) }.value
            let receipt = asset.key
            return .init(
                table: table, carousel: true,
                isCurrent: { [weak self] in
                    guard let self else { return false }
                    return await self.isCurrent(receipt, address: address, scope: scope)
                })
        }
    }

    private func waitForModule(
        _ address: HybridcastAITReference.Carousel, scope: Scope, updates: AsyncStream<Void>
    ) async throws -> BroadcastModuleKey {
        try await withThrowingTaskGroup(of: BroadcastModuleKey.self) { group in
            group.addTask { @MainActor [self] in
                if let key = try await moduleKey(address, scope: scope) { return key }
                for await _ in updates {
                    if let key = try await moduleKey(address, scope: scope) { return key }
                }
                throw BroadcastAccessError.cancelled
            }
            group.addTask {
                try await Task.sleep(for: .seconds(5))
                throw BroadcastAccessError.deadline
            }
            defer { group.cancelAll() }
            guard let key = try await group.next() else { throw BroadcastAccessError.cancelled }
            return key
        }
    }

    private func moduleKey(
        _ address: HybridcastAITReference.Carousel, scope: Scope
    ) async throws -> BroadcastModuleKey? {
        guard await self.scope() == scope else { throw BroadcastAccessError.stale }
        do {
            let snapshot = try await access.broadcastSnapshot()
            return try moduleKey(in: snapshot, address: address, scope: scope)
        } catch BroadcastAccessError.pending, BroadcastAccessError.disabled {
            return nil
        }
    }

    private func moduleKey(
        in snapshot: BroadcastSnapshot, address: HybridcastAITReference.Carousel, scope: Scope
    ) throws -> BroadcastModuleKey? {
        guard snapshot.stamp.observation == scope.acquisition else {
            throw BroadcastAccessError.stale
        }
        switch snapshot.catalogState {
        case .available, .partial: break
        case .absent: throw BroadcastAccessError.stale
        case .limited: throw BroadcastAccessError.limited
        case .unsupported: throw BroadcastAccessError.unsupported
        case .unobserved, .stale: return nil
        }
        guard
            let selected = snapshot.catalog?.services.first(where: {
                $0.serviceID == service.id
            }), selected.originalNetworkID.map({ $0 == service.network }) ?? true,
            let component = selected.components.first(where: {
                $0.componentTag == address.component && $0.service == scope.service
            })
        else {
            if snapshot.catalogState == .partial { return nil }
            throw BroadcastAccessError.invalidRequest
        }
        // An available DII also certifies the current PAT and PMT of this service.
        guard
            let dii = snapshot.diis.first(where: {
                $0.identity.service == scope.service && $0.serviceID == service.id
                    && $0.identity.componentTag == address.component
                    && $0.identity.pid == component.pid
                    && $0.identity.requestRevision == snapshot.stamp.requestRevision
                    && $0.identity.observation == scope.acquisition
            }), dii.state == .available, dii.hasDII,
            component.bxml.map({
                !$0.hasCarouselInfo || $0.dataEventID == 0x0f || $0.dataEventID == dii.dataEventID
            })
                ?? true
        else { return nil }
        guard let key = dii.modules.first(where: { $0.key.moduleID == 0x9fff })?.key
        else { throw BroadcastAccessError.stale }
        return key
    }

    private func isCurrent(
        _ key: BroadcastResourceKey, address: HybridcastAITReference.Carousel, scope: Scope
    ) async -> Bool {
        guard await self.scope() == scope,
            let snapshot = try? await access.broadcastSnapshot(),
            let module = try? moduleKey(in: snapshot, address: address, scope: scope),
            module == key.module,
            let receipt = snapshot.modules.first(where: {
                $0.key == module && $0.state == .available
            }),
            receipt.resources.contains(where: { $0.key == key && Self.isAIT($0) })
        else { return false }
        return active && canPlay() && !Task.isCancelled
    }

    private static func isAIT(_ metadata: BroadcastResourceMetadata) -> Bool {
        guard (1...4096).contains(metadata.byteCount),
            (metadata.contentLocation?.utf8 ?? metadata.locator?.utf8)?.lowercased()
                == "default.ait",
            case .available(let type, let subtype) = metadata.mime
        else { return false }
        return type.lowercased() == "application" && subtype.lowercased() == "x-arib-ait"
    }
}

nonisolated private enum HybridcastAITDownload {
    static func fetch(_ url: URL) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.blockNetworkInTests()
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 10
        let session = URLSession(
            configuration: configuration, delegate: RedirectPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(
            url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("application/X-arib-ait+xml", forHTTPHeaderField: "Accept")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        let (bytes, response) = try await session.bytes(for: request)
        let limit = HybridcastAIT.maximumXMLBytes
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
            let mimeType = http.mimeType?.lowercased(),
            mimeType == "application/x-arib-ait+xml" || mimeType == "text/xml"
                || mimeType == "application/xml",
            http.expectedContentLength <= Int64(limit)
        else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return data
    }

    private final class RedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
        private let count = OSAllocatedUnfairLock(initialState: 0)

        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            guard let destination = request.url,
                HybridcastAIT.httpURL(destination.absoluteString) != nil,
                response.url?.scheme != "https" || destination.scheme == "https",
                count.withLock({ value in
                    value += 1
                    return value <= 5
                })
            else {
                completionHandler(nil)
                return
            }
            completionHandler(
                URLRequest(url: destination, cachePolicy: .reloadIgnoringLocalCacheData))
        }
    }
}
