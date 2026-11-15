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
    /// Called on the main actor when a debounced save fails; flush errors are thrown to the caller.
    var onSaveError: ((Error) -> Void)?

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
        let work = DispatchWorkItem { [weak self] in
            do {
                try store.save(state)
            } catch {
                self?.onSaveError?(error)
            }
        }
        pendingWrite = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300), execute: work)
    }

    func flush(snapshot: WorkspaceSnapshot) throws {
        pendingWrite?.cancel()
        pendingWrite = nil
        try store.save(snapshot.state)
    }
}
