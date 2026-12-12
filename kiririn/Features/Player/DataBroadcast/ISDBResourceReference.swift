import CoreFoundation
import Foundation

nonisolated struct ISDBResourceReference: Equatable, Sendable {
    struct Service: Codable, Equatable, Sendable {
        let originalNetworkID: UInt16
        let transportStreamID: UInt16
        let serviceID: UInt16
    }

    enum Destination: Equatable, Sendable {
        case entry
        case component(UInt8)
        case module(component: UInt8, id: UInt16, resource: String?)
    }

    struct Startup: Encodable, Equatable, Sendable {
        let service: Service
        let componentTag: UInt8?
        let moduleID: UInt16?
        let resourceName: String?
    }

    private let service: Service?
    private let destination: Destination

    init?(_ value: Any?) {
        guard let fields = value as? [String: Any],
            Set(fields.keys).isSubset(of: [
                "original_network_id", "transport_stream_id", "service_id", "content_id",
                "event_id",
                "component_tag", "channel_id", "module_id", "module_name", "resource_name",
            ]), fields["module_name"] == nil
        else { return nil }
        if fields["original_network_id"] != nil || fields["transport_stream_id"] != nil
            || fields["service_id"] != nil
        {
            guard let network = Self.integer(fields["original_network_id"], as: UInt16.self),
                let transport = Self.integer(fields["transport_stream_id"], as: UInt16.self),
                let id = Self.integer(fields["service_id"], as: UInt16.self)
            else { return nil }
            service = .init(originalNetworkID: network, transportStreamID: transport, serviceID: id)
        } else {
            service = nil
        }

        if fields["component_tag"] == nil {
            guard fields["module_id"] == nil, fields["resource_name"] == nil else { return nil }
            destination = .entry
            return
        }
        guard let component = Self.integer(fields["component_tag"], as: UInt8.self) else {
            return nil
        }
        if fields["module_id"] == nil {
            guard fields["resource_name"] == nil else { return nil }
            destination = .component(component)
            return
        }
        guard let module = Self.integer(fields["module_id"], as: UInt16.self) else { return nil }
        let resource: String?
        switch fields["resource_name"] {
        case nil:
            resource = nil
        case let name as String where Self.isResourceName(name):
            resource = name
        default:
            return nil
        }
        destination = .module(component: component, id: module, resource: resource)
    }

    func startup(in current: Service) -> Startup? {
        guard service == nil || service == current else { return nil }
        switch destination {
        case .entry:
            return .init(service: current, componentTag: nil, moduleID: nil, resourceName: nil)
        case .component(let tag):
            return .init(service: current, componentTag: tag, moduleID: nil, resourceName: nil)
        case .module(let tag, let id, let resource):
            return .init(service: current, componentTag: tag, moduleID: id, resourceName: resource)
        }
    }

    private static func integer<T: FixedWidthInteger>(_ value: Any?, as _: T.Type) -> T? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID()
        else { return nil }
        return T(exactly: number.doubleValue)
    }

    private static func isResourceName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 255 && name != "." && name != ".."
            && name.unicodeScalars.allSatisfy {
                $0.value >= 0x20 && $0.value != 0x7f && !"/\\%?#".unicodeScalars.contains($0)
            }
    }
}
