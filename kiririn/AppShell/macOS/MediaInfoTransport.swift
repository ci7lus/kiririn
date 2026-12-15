#if os(macOS)
    import Foundation
    import KirinoPlayer

    enum MediaInfoTrackUsage: String {
        case dataCarousel = "データカルーセル"
        case dsmcc = "DSM-CC"

        init?(streamType: UInt8, hasCarouselInfo: Bool) {
            if hasCarouselInfo {
                self = .dataCarousel
            } else if streamType == 0x0D {
                self = .dsmcc
            } else {
                return nil
            }
        }
    }

    struct MediaInfoTransport: Equatable {
        struct Table: Identifiable, Equatable {
            enum Kind: String {
                case pmt = "PMT"
                case sdt = "SDT"
                case bit = "BIT"
            }

            let id: Kind
            let pid: UInt16
            let tableID: UInt8
            let version: UInt8?
            let originalNetworkID: UInt16?

            var detail: String {
                [
                    String(format: "PID 0x%04X", pid),
                    String(format: "ID 0x%02X", tableID),
                    version.map { "v\($0)" },
                    originalNetworkID.map { String(format: "ONID 0x%04X", $0) },
                ].compactMap { $0 }.joined(separator: "／")
            }
        }

        let carouselPIDs: Set<UInt16>
        let tables: [Table]

        init(
            service: TSTrackInformation, scope: InformationScope,
            services: ServiceInformationSnapshot, broadcast: BroadcastSnapshot?
        ) {
            let catalog: BroadcastCatalog?
            if let broadcast, Self.matches(broadcast.stamp.observation, scope: scope),
                broadcast.requested.contains(.catalog),
                [InformationState.available, .partial, .absent].contains(broadcast.catalogState)
            {
                catalog = broadcast.catalog
            } else {
                catalog = nil
            }

            let sdt = Self.actualSDT(for: service, in: services, scope: scope)
            let sdtNetworkID: UInt16? =
                if case .ts(let subject)? = sdt?.subject { subject.originalNetworkID } else { nil }
            let knownNetworkID = service.originalNetworkID ?? sdtNetworkID
            let catalogService = catalog?.services.first {
                $0.serviceID == service.serviceID && $0.pmtPID == service.pmtPID
                    && (knownNetworkID == nil || $0.originalNetworkID == nil
                        || $0.originalNetworkID == knownNetworkID)
            }
            carouselPIDs = Set(
                catalogService?.components.compactMap {
                    $0.bxml?.hasCarouselInfo == true ? $0.pid : nil
                } ?? [])

            var tables = [
                Table(
                    id: .pmt, pid: service.pmtPID, tableID: 0x02, version: catalogService?.version,
                    originalNetworkID: nil)
            ]
            if let sdt, case .ts(let pid)? = sdt.source {
                tables.append(
                    Table(
                        id: .sdt, pid: pid, tableID: 0x42, version: sdt.version,
                        originalNetworkID: nil))
            }

            let originalNetworkID = knownNetworkID ?? catalogService?.originalNetworkID
            if let originalNetworkID,
                let network = catalog?.networks.first(where: {
                    $0.originalNetworkID == originalNetworkID
                })
            {
                tables.append(
                    Table(
                        id: .bit, pid: 0x24, tableID: 0xC4, version: network.version,
                        originalNetworkID: originalNetworkID))
            }
            self.tables = tables
        }

        private static func actualSDT(
            for service: TSTrackInformation, in information: ServiceInformationSnapshot,
            scope: InformationScope
        ) -> BroadcastService? {
            guard information.state != .stale, matches(information.stamp.observation, scope: scope)
            else { return nil }

            return information.services.first { candidate in
                guard candidate.actual, candidate.tableID == 0x42,
                    case .ts(let subject)? = candidate.subject
                else { return false }
                return subject.serviceID == service.serviceID
                    && subject.transportStreamID == service.transportStreamID
                    && (service.originalNetworkID == nil
                        || service.originalNetworkID == subject.originalNetworkID)
            }
        }

        private static func matches(_ observation: AcquisitionIdentity?, scope: InformationScope)
            -> Bool
        {
            guard let observation else { return false }
            return observation.source == scope.sourceID
                && observation.acquisitionEpoch == scope.acquisitionEpoch
        }
    }
#endif
