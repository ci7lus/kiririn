import Testing

@testable import kiririn

@Suite struct MMTApplicationLaunchPolicyTests {
    private struct Application: Equatable {
        let code: UInt8
        var priority: UInt8 = 0
        var eligible = true
    }

    private func select(_ applications: [Application]) -> Application? {
        MMTApplicationLaunchPolicy.dataButtonApplication(
            in: applications, controlCode: { $0.code }, priority: { $0.priority },
            eligible: { $0.eligible })
    }

    @Test func restartsAutostartApplicationAfterDocumentFailure() {
        let application = Application(code: 1)
        #expect(select([application]) == application)
    }

    @Test func stillLaunchesPresentApplication() {
        let application = Application(code: 2)
        #expect(select([application]) == application)
    }

    @Test func rejectsTerminatedAndIneligibleApplications() {
        #expect(select([Application(code: 1, eligible: false)]) == nil)
        for code: UInt8 in [0, 3, 4, 5, 255] {
            #expect(select([Application(code: code)]) == nil)
        }
    }

    @Test func choosesHighestPriorityEligibleApplication() {
        let selected = Application(code: 1, priority: 9)
        #expect(
            select([
                Application(code: 2, priority: 1),
                Application(code: 1, priority: 10, eligible: false), selected,
            ]) == selected)
    }
}
