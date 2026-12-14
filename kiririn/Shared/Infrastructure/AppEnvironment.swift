import Foundation
import Synchronization

nonisolated enum AppEnvironment {
    #if DEBUG
        static let isTesting = ProcessInfo.processInfo.environment["KIRIRIN_TEST_MODE"] == "1"
    #else
        static let isTesting = false
    #endif

    // テストホストの起動時と各テストケースで別の保存先を使う。
    @TaskLocal static var testStorage: TestStorage? = isTesting ? TestStorage() : nil

    static var defaults: UserDefaults { testStorage?.defaults ?? .standard }

    static var documentsDirectory: URL {
        if let testStorage {
            return testStorage.directory.appendingPathComponent("Documents", isDirectory: true)
        }
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    final class TestStorage: Sendable {
        nonisolated(unsafe) let defaults: UserDefaults
        let directory: URL
        let credentials = Mutex<[String: [String: Data]]>([:])
        private let suiteName: String

        init() {
            let id = UUID().uuidString
            suiteName = "kiririn.tests.\(id)"
            guard let defaults = UserDefaults(suiteName: suiteName) else {
                fatalError("Cannot create isolated test defaults")
            }
            self.defaults = defaults
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(
                "kiririn-tests/\(id)", isDirectory: true)
        }

        deinit {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: directory)
        }
    }
}
