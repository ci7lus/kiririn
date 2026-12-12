nonisolated enum MMTApplicationLaunchPolicy {
    static func dataButtonApplication<Application>(
        in applications: [Application], controlCode: (Application) -> UInt8,
        priority: (Application) -> UInt8, eligible: (Application) -> Bool
    ) -> Application? {
        applications.filter {
            [1, 2].contains(controlCode($0)) && eligible($0)
        }.max { priority($0) < priority($1) }
    }
}
