import Foundation
import WscommanderCore

struct WorkspaceSnapshot: Sendable, Equatable {
    let state: WorkspaceState

    init(state: WorkspaceState) {
        self.state = state
    }
}

@MainActor
final class WorkspacePersistenceCoordinator {
    private let store: WorkspaceStore
    private var pendingWrite: DispatchWorkItem?

    init(store: WorkspaceStore) {
        self.store = store
    }

    func restore(defaultLocation: PaneLocation) throws -> WorkspaceState {
        try store.load(defaultLocation: defaultLocation)
    }

    func schedule(snapshot: WorkspaceSnapshot) {
        pendingWrite?.cancel()
        let store = self.store
        let state = snapshot.state
        let work = DispatchWorkItem { try? store.save(state) }
        pendingWrite = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300), execute: work)
    }

    func flush(snapshot: WorkspaceSnapshot) throws {
        pendingWrite?.cancel()
        pendingWrite = nil
        try store.save(snapshot.state)
    }
}
