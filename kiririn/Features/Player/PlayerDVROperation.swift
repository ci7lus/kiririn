import Foundation

@MainActor final class PlayerDVROperation {
    private(set) var id = UUID()
    private(set) var task: Task<Void, Never>?

    func begin() -> (id: UUID, previous: Task<Void, Never>?) {
        let previous = task
        previous?.cancel()
        id = UUID()
        task = nil
        return (id, previous)
    }

    func install(_ task: Task<Void, Never>, id: UUID) {
        guard self.id == id else {
            task.cancel()
            return
        }
        self.task = task
    }

    func finish(id: UUID) {
        guard self.id == id else { return }
        task = nil
    }

    func cancelAndWait() async {
        let current = id
        let pending = task
        pending?.cancel()
        await pending?.value
        finish(id: current)
    }
}
