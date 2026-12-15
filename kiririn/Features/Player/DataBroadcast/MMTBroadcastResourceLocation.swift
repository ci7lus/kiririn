import Foundation

nonisolated struct MMTBroadcastResourceLocation {
    let baseDirectory: String
    let path: String

    init?(url: URL, baseDirectories: [String], defaultBase: String?) {
        var path = url.path(percentEncoded: false)
        if path.hasPrefix("/data-broadcast/") { path.removeFirst("/data-broadcast".count) }
        let directories = baseDirectories.sorted { $0.count > $1.count }
        if let matched = directories.first(where: {
            let base = "/" + $0.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return path.hasPrefix(base + "/")
        }) {
            baseDirectory = matched
            self.path = String(
                path.dropFirst(
                    matched.trimmingCharacters(in: CharacterSet(charactersIn: "/")).count + 2))
        } else if let defaultBase, directories.contains(defaultBase) {
            baseDirectory = defaultBase
            self.path = String(path.drop(while: { $0 == "/" }))
        } else {
            return nil
        }
    }
}
