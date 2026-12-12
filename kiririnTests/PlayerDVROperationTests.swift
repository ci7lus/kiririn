import Testing

@testable import kiririn

@Suite @MainActor struct PlayerDVROperationTests {
    @Test func staleCompletionCannotForgetCurrentOperation() async {
        let owner = PlayerDVROperation()
        let first = owner.begin()
        let old = Task<Void, Never> {}
        owner.install(old, id: first.id)
        let second = owner.begin()
        let current = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
        owner.install(current, id: second.id)
        owner.finish(id: first.id)
        await owner.cancelAndWait()
        #expect(current.isCancelled)
        #expect(owner.task == nil)
    }
}
