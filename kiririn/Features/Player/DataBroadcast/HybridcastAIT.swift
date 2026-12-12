import Foundation

nonisolated struct HybridcastAIT: Sendable {
    struct Application: Sendable {
        let organizationID: UInt16
        let applicationID: UInt32
        let controlCode: UInt8
        let priority: UInt8
        let entryURL: URL?
        let supportsBasicProfile: Bool
        fileprivate let permissions: [Boundary]

        func permission(for url: URL) -> UInt16? {
            HybridcastAIT.permission(for: url, boundaries: permissions)
        }
    }

    static func permission(for url: URL, declarations: [(urls: [String], bitmap: UInt16)])
        -> UInt16?
    {
        var boundaries: [Boundary] = []
        for declaration in declarations {
            guard let rules = Boundary.rules(urls: declaration.urls, bitmap: declaration.bitmap)
            else { return nil }
            boundaries.append(contentsOf: rules)
        }
        return permission(for: url, boundaries: boundaries)
    }

    private static func permission(for url: URL, boundaries: [Boundary]) -> UInt16? {
        guard let location = HTTPAddress(url) else { return nil }
        var best: (Int, Int)?
        var permission: UInt16?
        for boundary in boundaries {
            guard let specificity = boundary.specificity(for: location) else { continue }
            if let best, best >= specificity {
                if best == specificity, permission != boundary.permission { permission = 0 }
                continue
            }
            best = specificity
            permission = boundary.permission
        }
        return permission
    }

    private enum ParseError: Error {
        case invalidXML
        case invalidSection
    }

    static let maximumXMLBytes = 256 * 1024
    let applications: [Application]

    func select(organization: String, application: String) -> Application? {
        guard let organization = Self.hex(organization, as: UInt16.self),
            let application = Self.hex(application, as: UInt32.self),
            (organization == 0) == (application == 0)
        else { return nil }
        let matching = applications.filter {
            organization == 0
                ? $0.controlCode == 1
                : $0.organizationID == organization && $0.applicationID == application
        }
        guard matching.count == 1, let app = matching.first,
            app.controlCode == 1, app.organizationID != 0, app.applicationID != 0,
            app.supportsBasicProfile, let entry = app.entryURL, app.permission(for: entry) != nil
        else {
            return nil
        }
        return app
    }

    static func httpURL(_ value: String) -> URL? {
        guard value.utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7F && $0 != 0x5C }),
            let url = URL(string: value, encodingInvalidCharacters: false),
            HTTPAddress(url) != nil
        else { return nil }
        return url
    }

    private static func entry(base: String, location: String) -> URL? {
        guard base.utf8.count <= 255, base.hasSuffix("/"), let base = httpURL(base),
            base.query() == nil, base.fragment() == nil,
            !location.isEmpty, location.utf8.count <= 255,
            !location.hasPrefix("//"),
            location.utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7F && $0 != 0x5C }),
            let reference = URL(string: location, encodingInvalidCharacters: false),
            let components = URLComponents(url: reference, resolvingAgainstBaseURL: false),
            components.scheme == nil, components.host == nil,
            let resolved = URL(string: location, relativeTo: base)?.absoluteURL
        else { return nil }
        return httpURL(resolved.absoluteString)
    }

    private static func hex<T: FixedWidthInteger & UnsignedInteger>(_ text: String?, as: T.Type)
        -> T?
    {
        guard let text, !text.isEmpty,
            text.utf8.allSatisfy({
                (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
            })
        else { return nil }
        return T(text, radix: 16)
    }

    private static func decimal<T: FixedWidthInteger & UnsignedInteger>(_ text: String?, as: T.Type)
        -> T?
    {
        guard let text, !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }) else {
            return nil
        }
        return T(text)
    }

    private static func supportsProfile(
        _ profile: UInt16, _ major: UInt8, _ minor: UInt8, _ micro: UInt8
    ) -> Bool {
        // IPTVFJ STD-0013 1.0a, Annex B.3: profile group and required feature bits are separate.
        let supportedGroup: UInt16 = 0
        // §5.1.2 uses bit 0 for the phase-zero XML baseline. Other required features are unsupported.
        let supportedFeatures: UInt16 = 1
        return profile >> 13 == supportedGroup
            && profile & 0x1FFF & ~supportedFeatures == 0
            && (major, minor, micro) <= (1, 1, 1)
    }
}

// MARK: - Managed URLs

private nonisolated struct HTTPAddress: Sendable {
    let scheme: String
    let host: String
    let port: Int
    let path: String

    init?(_ url: URL) {
        guard !url.absoluteString.contains("\\"),
            let parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
            let scheme = parts.scheme?.lowercased(), scheme == "https" || scheme == "http",
            let host = parts.host?.lowercased(), !host.isEmpty,
            parts.user == nil, parts.password == nil
        else { return nil }
        let port = parts.port ?? (scheme == "https" ? 443 : 80)
        guard (1...65535).contains(port), let path = Self.canonicalPath(parts.percentEncodedPath)
        else { return nil }
        self.scheme = scheme
        self.host = host
        self.port = port
        self.path = path
    }

    private static func canonicalPath(_ path: String) -> String? {
        if path.isEmpty { return "" }
        let encodedSegments = path.dropFirst().split(
            separator: "/", omittingEmptySubsequences: false)
        var segments: [String] = []
        for (index, encoded) in encodedSegments.enumerated() {
            guard let segment = encoded.removingPercentEncoding,
                !segment.contains("/"), !segment.contains("\\"), !segment.contains("\0")
            else { return nil }
            if segment == "..", !segments.isEmpty { segments.removeLast() }
            if segment == "." || segment == ".." {
                if index == encodedSegments.count - 1 { segments.append("") }
            } else {
                segments.append(segment)
            }
        }
        return "/" + segments.joined(separator: "/")
    }
}

private nonisolated struct Boundary: Sendable {
    let address: HTTPAddress?
    let permission: UInt16

    static func rules(urls: [String], bitmap: UInt16) -> [Self]? {
        if urls.isEmpty { return [Self(address: nil, bitmap: bitmap)] }
        var rules: [Self] = []
        for url in urls {
            guard url.utf8.count <= 255, let parsed = HybridcastAIT.httpURL(url),
                parsed.query() == nil, parsed.fragment() == nil,
                let address = HTTPAddress(parsed)
            else { return nil }
            rules.append(Self(address: address, bitmap: bitmap))
        }
        return rules
    }

    private init(address: HTTPAddress?, bitmap: UInt16) {
        self.address = address
        // ARIB TR-B14 6.7-E1 §§8.3.3.4, 8.3.4.5.
        switch bitmap >> 13 {
        case 0: permission = bitmap == 0x1FFF ? bitmap : 0
        case 1: permission = bitmap & 0x3FE0
        default: permission = 0
        }
    }

    func specificity(for location: HTTPAddress) -> (Int, Int)? {
        guard let address else { return (0, 0) }
        guard address.scheme == location.scheme, address.port == location.port else { return nil }
        // A host-only boundary includes its subdomains. A path requires the exact host.
        if address.path.isEmpty {
            guard location.host == address.host || location.host.hasSuffix("." + address.host)
            else { return nil }
        } else {
            let path = location.path.isEmpty ? "/" : location.path
            let prefix = address.path.hasSuffix("/") ? address.path : address.path + "/"
            guard location.host == address.host,
                path == address.path || path.hasPrefix(prefix)
            else { return nil }
        }
        return (address.host.utf8.count, address.path.utf8.count)
    }
}

// MARK: - XML AIT (ARIB STD-B24 6.4-E1, Volume 4 §6)

nonisolated extension HybridcastAIT {
    static func parseXML(_ data: Data) throws -> Self {
        guard data.count <= maximumXMLBytes,
            let document = String(data: data, encoding: .utf8),
            !document.hasPrefix("\u{FEFF}"), !document.contains("\0"),
            !document.contains("<!DOCTYPE")
        else {
            throw ParseError.invalidXML
        }
        if document.range(of: #"^<\?xml[ \t\r\n]"#, options: .regularExpression) != nil,
            let declarationEnd = document.range(of: "?>")
        {
            let declaration = document[..<declarationEnd.lowerBound]
            if let encoding = declaration.range(
                of: #"encoding\s*=\s*(['"])[^'"]+\1"#, options: .regularExpression),
                declaration[encoding].range(
                    of: #"['"]UTF-8['"]$"#, options: [.regularExpression, .caseInsensitive]) == nil
            {
                throw ParseError.invalidXML
            }
        }
        let parser = XMLParser(data: data)
        let xml = AITXMLTree()
        parser.delegate = xml
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = true
        parser.externalEntityResolvingPolicy = .never
        guard parser.parse(), let root = xml.root, root.isARIB("ServiceDiscovery") else {
            throw ParseError.invalidXML
        }
        let lists = root.children("ApplicationDiscovery").flatMap { $0.children("ApplicationList") }
        guard !lists.isEmpty else { throw ParseError.invalidXML }
        let rows = lists.flatMap { $0.children("Application") }
        guard !rows.isEmpty else { throw ParseError.invalidXML }
        return try Self(applications: rows.map(xmlApplication))
    }

    private static func xmlApplication(_ row: AITXMLTree.Element) throws -> Application {
        guard let identifier = row.child("applicationIdentifier"),
            let organizationID = decimal(identifier.child("orgId")?.value, as: UInt16.self),
            let applicationID = decimal(identifier.child("appId")?.value, as: UInt32.self),
            let descriptor = row.child("applicationDescriptor"),
            let controlName = descriptor.child("controlCode")?.value,
            let priority = hex(descriptor.child("priority")?.value, as: UInt8.self)
        else {
            throw ParseError.invalidXML
        }
        let control: UInt8
        switch controlName {
        case "AUTOSTART": control = 1
        case "PRESENT": control = 2
        case "DESTROY": control = 3
        case "KILL": control = 4
        case "PREFETCH": control = 5
        case "REMOTE": control = 6
        case "DISABLED": control = 7
        case "PLAYBACK_AUTOSTART": control = 8
        default: control = 0
        }

        let profileSupported: Bool
        let mhp = AITXMLTree.mhp
        if descriptor.child("type")?.child("IsdbApp")?.value == "ISDB-HTML",
            let version = descriptor.child("mhpVersion"),
            let profile = hex(version.child("profile", in: mhp)?.value, as: UInt16.self),
            let major = hex(version.child("versionMajor", in: mhp)?.value, as: UInt8.self),
            let minor = hex(version.child("versionMinor", in: mhp)?.value, as: UInt8.self),
            let micro = hex(version.child("versionMicro", in: mhp)?.value, as: UInt8.self)
        {
            profileSupported = supportsProfile(profile, major, minor, micro)
        } else {
            profileSupported = false
        }

        let transports = row.children("applicationTransport").filter(\.isHTTPTransport)
        let entryURL: URL?
        if transports.count == 1, let transport = transports.first,
            transport.children("URLExtension").isEmpty,
            let base = transport.child("URLBase")?.value,
            let location = row.child("applicationLocation")?.value
        {
            entryURL = entry(base: base, location: location)
        } else {
            entryURL = nil
        }

        let permissions =
            xmlPermissions(row.child("applicationBoundaryAndPermissionDescriptor")) ?? []
        return Application(
            organizationID: organizationID, applicationID: applicationID, controlCode: control,
            priority: priority, entryURL: entryURL, supportsBasicProfile: profileSupported,
            permissions: permissions
        )
    }

    private static func xmlPermissions(_ descriptor: AITXMLTree.Element?) -> [Boundary]? {
        guard let descriptor else { return nil }
        let groups = descriptor.children("boundaryAndPermission")
        guard groups.count == descriptor.children.count else { return nil }
        var result: [Boundary] = []
        for group in groups {
            let urlElements = group.children("managedURL")
            let urls = urlElements.compactMap(\.value)
            guard let bitmap = hex(group.child("permissionBitmap")?.value, as: UInt16.self),
                urls.count == urlElements.count, group.children.count == urls.count + 1,
                let rules = Boundary.rules(urls: urls, bitmap: bitmap)
            else { return nil }
            result += rules
        }
        return result
    }

}

private nonisolated final class AITXMLTree: NSObject, XMLParserDelegate {
    static let arib = "urn:arib:isdb:2012"
    static let mhp = "urn:dvb:mhp:2009"
    private static let schema = "http://www.w3.org/2001/XMLSchema-instance"

    final class Element {
        let name: String
        let namespace: String?
        let isHTTPTransport: Bool
        var text = ""
        var children: [Element] = []

        init(name: String, namespace: String?, isHTTPTransport: Bool) {
            self.name = name
            self.namespace = namespace
            self.isHTTPTransport = isHTTPTransport
        }

        var value: String? {
            children.isEmpty ? text.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        }

        func isARIB(_ name: String) -> Bool { self.name == name && namespace == AITXMLTree.arib }

        func children(_ name: String, in namespace: String = AITXMLTree.arib) -> [Element] {
            children.filter { $0.name == name && $0.namespace == namespace }
        }

        func child(_ name: String, in namespace: String = AITXMLTree.arib) -> Element? {
            let matching = children(name, in: namespace)
            return matching.count == 1 ? matching[0] : nil
        }
    }

    private(set) var root: Element?
    private var stack: [Element] = []
    private var namespaces: [String: [String]] = [:]

    func parser(
        _ parser: XMLParser, didStartMappingPrefix prefix: String, toURI namespaceURI: String
    ) {
        namespaces[prefix, default: []].append(namespaceURI)
    }

    func parser(_ parser: XMLParser, didEndMappingPrefix prefix: String) {
        _ = namespaces[prefix]?.popLast()
    }

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName qName: String?, attributes attributeDict: [String: String]
    ) {
        guard stack.count < 32 else {
            parser.abortParsing()
            return
        }
        let http = attributeDict.contains { name, value in
            let name = name.split(separator: ":", omittingEmptySubsequences: false)
            let type = value.trimmingCharacters(in: .whitespacesAndNewlines)
                .split(separator: ":", omittingEmptySubsequences: false)
            return name.count == 2 && name[1] == "type"
                && namespaces[String(name[0])]?.last == Self.schema
                && type.last == "HTTPTransportType" && type.count <= 2
                && namespaces[type.count == 2 ? String(type[0]) : ""]?.last == Self.arib
        }
        let node = Element(name: elementName, namespace: namespaceURI, isHTTPTransport: http)
        if let parent = stack.last {
            parent.children.append(node)
        } else {
            root = node
        }
        stack.append(node)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        stack.last?.text.append(string)
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        if let value = String(data: data, encoding: .utf8) { stack.last?.text.append(value) }
    }

    func parser(
        _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        _ = stack.popLast()
    }
}

// MARK: - AIT section (ARIB STD-B24 6.4-E1, Volume 4 §5)

nonisolated extension HybridcastAIT {
    static func parseSection(_ data: Data) throws -> Self {
        guard (16...4096).contains(data.count), crc32MPEG(data) == 0 else {
            throw ParseError.invalidSection
        }
        var section = Bytes(Array(data.dropLast(4))[...])
        guard try section.byte() == 0x74,
            try section.word() & 0x8FFF == 0x8000 | (data.count - 3),
            try section.word() == 0x0010,
            try section.byte() & 1 == 1,
            try section.word() == 0
        else { throw ParseError.invalidSection }

        let common = try transports(in: section.descriptors())
        var applications = try section.block(length: section.length12())
        guard section.isEmpty else { throw ParseError.invalidSection }
        var rows: [Application] = []
        while !applications.isEmpty {
            let organizationID = UInt16(try applications.word())
            let applicationID =
                UInt32(try applications.word()) << 16 | UInt32(try applications.word())
            let control = try applications.byte()
            let descriptors = try applications.descriptors()
            let transport = try transports(in: descriptors) + common
            let details = try descriptors.filter { $0.tag == 0 }.map {
                try applicationDetails($0.body)
            }
            let locations = try descriptors.filter { $0.tag == 5 }.map { try Bytes.string($0.body) }
            let priorities = descriptors.filter { $0.tag == 0x31 }
            guard priorities.count <= 1, priorities.allSatisfy({ $0.body.count == 1 })
            else { throw ParseError.invalidSection }
            let priority = priorities.first?.body.first ?? 0xFF
            let permissionGroups = try descriptors.filter { $0.tag == 0x30 }.map {
                try sectionPermissions($0.body)
            }
            let validGroups = permissionGroups.compactMap { $0 }
            let permissions =
                permissionGroups.count == validGroups.count ? validGroups.flatMap { $0 } : []
            let detail = details.count == 1 ? details.first : nil
            let entryURL: URL?
            if let label = detail?.label, locations.count == 1, let location = locations.first {
                let selected = transport.filter { $0.label == label }
                entryURL =
                    selected.count == 1
                    ? selected.first?.base.flatMap { entry(base: $0, location: location) } : nil
            } else {
                entryURL = nil
            }
            rows.append(
                Application(
                    organizationID: organizationID, applicationID: applicationID,
                    controlCode: control,
                    priority: priority, entryURL: entryURL,
                    supportsBasicProfile: detail?.profileSupported ?? false,
                    permissions: permissions
                ))
        }
        return Self(applications: rows)
    }

    private static func applicationDetails(
        _ body: ArraySlice<UInt8>
    ) throws -> (profileSupported: Bool, label: UInt8?) {
        var details = Bytes(body)
        var profile = try details.block(length: Int(details.byte()))
        guard !profile.isEmpty else { throw ParseError.invalidSection }
        var profileSupported = false
        while !profile.isEmpty {
            let id = UInt16(try profile.word())
            let version = (try profile.byte(), try profile.byte(), try profile.byte())
            profileSupported =
                profileSupported || supportsProfile(id, version.0, version.1, version.2)
        }
        _ = try details.byte()  // Service-bound flag and visibility.
        _ = try details.byte()  // Application priority.
        let label = details.remaining == 1 ? try details.byte() : nil
        return (profileSupported, label)
    }

    private static func transports(
        in descriptors: [(tag: UInt8, body: ArraySlice<UInt8>)]
    ) throws -> [(label: UInt8, base: String?)] {
        try descriptors.filter { $0.tag == 2 }.map { descriptor in
            var transport = Bytes(descriptor.body)
            let protocolID = try transport.word()
            let label = try transport.byte()
            guard protocolID == 3 else { return (label, nil) }
            let base = try transport.countedString()
            let extensions = try transport.byte()
            for _ in 0..<extensions { _ = try transport.countedString() }
            // The terrestrial operation uses one base, with no extensions.
            let singleBase = transport.isEmpty
            while !transport.isEmpty {
                _ = try transport.countedString()
                for _ in 0..<(try transport.byte()) { _ = try transport.countedString() }
            }
            return (label, singleBase && extensions == 0 ? base : nil)
        }
    }

    private static func sectionPermissions(_ body: ArraySlice<UInt8>) throws -> [Boundary]? {
        var bytes = Bytes(body)
        guard !bytes.isEmpty else { throw ParseError.invalidSection }
        var result: [Boundary] = []
        var allValid = true
        while !bytes.isEmpty {
            let bitmaps = try (0..<bytes.byte()).map { _ in UInt16(try bytes.word()) }
            let urls = try (0..<bytes.byte()).map { _ in try bytes.countedString() }
            if bitmaps.count == 1, let bitmap = bitmaps.first,
                let rules = Boundary.rules(urls: urls, bitmap: bitmap)
            {
                result += rules
            } else {
                allValid = false
            }
        }
        return allValid ? result : nil
    }

    private static func crc32MPEG(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte) << 24
            for _ in 0..<8 {
                let highBit = crc & 0x8000_0000 != 0
                crc <<= 1
                if highBit { crc ^= 0x04C1_1DB7 }
            }
        }
        return crc
    }

    private struct Bytes {
        private var bytes: ArraySlice<UInt8>
        init(_ bytes: ArraySlice<UInt8>) { self.bytes = bytes }
        var isEmpty: Bool { bytes.isEmpty }
        var remaining: Int { bytes.count }

        mutating func byte() throws -> UInt8 {
            guard let value = bytes.popFirst() else { throw ParseError.invalidSection }
            return value
        }

        mutating func word() throws -> Int { try Int(byte()) << 8 | Int(byte()) }
        mutating func length12() throws -> Int { try word() & 0x0FFF }

        mutating func block(length: Int) throws -> Self {
            guard length <= bytes.count else { throw ParseError.invalidSection }
            let block = Self(bytes.prefix(length))
            bytes.removeFirst(length)
            return block
        }

        mutating func descriptors() throws -> [(tag: UInt8, body: ArraySlice<UInt8>)] {
            var loop = try block(length: length12())
            var descriptors: [(UInt8, ArraySlice<UInt8>)] = []
            while !loop.isEmpty {
                let tag = try loop.byte()
                let body = try loop.block(length: Int(loop.byte()))
                descriptors.append((tag, body.bytes))
            }
            return descriptors
        }

        mutating func countedString() throws -> String {
            let block = try block(length: Int(byte()))
            return try Self.string(block.bytes)
        }

        static func string(_ bytes: ArraySlice<UInt8>) throws -> String {
            guard let value = String(bytes: bytes, encoding: .utf8) else {
                throw ParseError.invalidSection
            }
            return value
        }
    }
}
