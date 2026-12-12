import Darwin
import Foundation

extension DirectorySync {
    private static let stagingPrefix = ".wsc-sync-"

    static func isStagingName(_ name: String) -> Bool {
        name.hasPrefix(stagingPrefix) && UUID(uuidString: String(name.dropFirst(stagingPrefix.count))) != nil
    }

    /// Apply only selected, visible actions. Stop at the first error. Completed changes and
    /// recovery files remain on disk, but an interrupted run never advances the checkpoint.
    @discardableResult
    public func apply(_ plan: SyncPreview, selecting paths: Set<String>, prune: Bool = false) async throws -> Int {
        try Task.checkCancellation()
        let lock = try plan.store.acquireLock()
        defer { close(lock) }
        return try await applyLocked(plan, selecting: paths, prune: prune, validate: {})
    }

    /// The headless runner takes the same lock before preview to cover the entire run.
    func applyLocked(_ plan: SyncPreview, selecting paths: Set<String>, prune: Bool,
                     validate: () throws -> Void) async throws -> Int {
        try validate()
        let profile = plan.profile
        guard try plan.store.checkpoint(profile).revision == plan.state.revision,
              !plan.store.overlapsRoots(profile) else { throw SyncFailure.changed(profile.name) }
        let selected = plan.rows.filter { $0.selected(by: paths) && $0.action != .skip }
        let selectedPaths = Set(selected.map(\.path))
        let saved = try plan.store.profiles().contains { $0.id == profile.id }
        var state = plan.state
        state.roots = plan.roots
        // Recovery records must survive an interrupted run. Keep the new two-way baseline
        // separate until every selected action has succeeded.
        var nextCommon = state.common
        func persist() throws {
            guard saved else { return }
            state.revision = UUID()
            try JSONEncoder().encode(state).write(to: plan.store.checkpointURL(profile), options: .atomic)
        }
        var expected = plan.entries
        var completed = 0
        let roots = [profile.left, profile.right]

        func check(_ row: SyncRow) throws {
            try Task.checkCancellation()
            try validate()
            for (side, root) in roots.enumerated() {
                guard try SyncStamp.read(root)?.identity == plan.roots[side] else { throw SyncFailure.unsafeRoots }
                var path = ""
                for component in row.path.split(separator: "/") {
                    path += (path.isEmpty ? "" : "/") + component
                    var stamp = side == 0 ? expected[path]?.left : expected[path]?.right
                    stamp?.digest = nil
                    let versionedTarget = path == row.path && row.replacesOrRemoves && row.writesLeft == (side == 0)
                    guard try SyncStamp.read(root.appendingPathComponent(path), requireSingleLink: versionedTarget) == stamp else {
                        throw SyncFailure.changed(path)
                    }
                    if stamp == nil { break }
                }
            }
        }

        // Check the entire selection before any write, then again at each commit point.
        for row in selected {
            try check(row)
            let parent = (row.path as NSString).deletingLastPathComponent
            if !parent.isEmpty && !selectedPaths.contains(parent) {
                if (row.action == .copyLeft && expected[parent]?.left == nil)
                    || (row.action == .copyRight && expected[parent]?.right == nil) {
                    throw SyncFailure.missingParent(parent)
                }
            }
        }
        if profile.mode == .twoWay {
            for row in plan.rows where row.category == .equal {
                try check(row)
                nextCommon[row.path] = row.pair
            }
            for path in plan.vanished { nextCommon[path] = nil }
        }

        let copies = selected.filter { $0.action == .copyLeft || $0.action == .copyRight }
        let removals = selected.filter { $0.action == .removeLeft || $0.action == .removeRight }
        // Parents before children on creation. A rename's new name is safely copied before the
        // old one is retired. Never recurse through an unchecked, excluded or unselected child.
        for row in copies + removals.reversed() {
            try check(row)
            let left = row.writesLeft
            let root = left ? profile.left : profile.right
            let destination = root.appendingPathComponent(row.path)
            let source = (left ? profile.right : profile.left).appendingPathComponent(row.path)
            let remove = row.action == .removeLeft || row.action == .removeRight
            let old = left ? row.pair.left : row.pair.right
            let parent = destination.deletingLastPathComponent()
            guard try SyncStamp.read(parent)?.identity.directory == true else { throw SyncFailure.changed(parent.path) }

            if row.pair.isDirectory {
                if remove {
                    // rmdir is deliberately non-recursive and fails closed if anything remains.
                    guard rmdir(destination.path) == 0 else { throw CorePOSIXError(code: errno, path: row.path) }
                } else {
                    try await FileOperationQueue(operations: LocalFileOperations()).performSyncStep(.createDirectory(at: destination), path: row.path)
                }
            } else {
                let date = Date()
                let folder = date.ISO8601Format().replacingOccurrences(of: ":", with: "-") + "_" + UUID().uuidString
                let stage: URL
                if old != nil {
                    stage = try versionPath(root: root, folder: folder, path: row.path, create: true)
                } else {
                    stage = parent.appendingPathComponent(Self.stagingPrefix + UUID().uuidString)
                }
                var stagedIdentity: StagedEntry.Identity?
                var installed = false
                defer {
                    if !installed, let stagedIdentity {
                        _ = StagedEntry.remove(stage, created: stagedIdentity)
                    }
                }
                if !remove {
                    let operations = LocalFileOperations()
                    let outputs = StagedEntry.Manifest()
                    let transfer = try LocalFileOperations.TransferPaths(
                        source: operations.entryAndParent(at: source),
                        destination: operations.directoryVersion(at: stage.deletingLastPathComponent()),
                        copiedOutputs: outputs
                    )
                    try check(row)
                    try await LocalFileOperations.$transferPaths.withValue(transfer) {
                        try await FileOperationQueue(operations: operations).performSyncStep(
                            .copyItem(source: source, destination: stage), path: row.path
                        )
                    }
                    guard let identity = StagedEntry.identity(at: stage), outputs.contains(identity) else {
                        throw SyncFailure.changed(stage.path)
                    }
                    stagedIdentity = identity
                }
                try check(row)
                if old != nil {
                    guard try versionPath(root: root, folder: folder, path: row.path, create: false) == stage else {
                        throw SyncFailure.changed(stage.path)
                    }
                }
                if remove {
                    guard renamex_np(destination.path, stage.path, UInt32(RENAME_EXCL)) == 0 else {
                        throw CorePOSIXError(code: errno, path: row.path)
                    }
                } else {
                    guard let stagedIdentity, StagedEntry.identity(at: stage) == stagedIdentity,
                          let copy = try SyncStamp.read(stage, hash: true), !copy.identity.directory,
                          try FileChecksums.digest(source, algorithm: .blake3) == copy.digest else {
                        throw SyncFailure.changed(stage.path)
                    }
                    try check(row)
                    var expectedCopy = copy
                    expectedCopy.digest = nil
                    guard try SyncStamp.read(stage) == expectedCopy else { throw SyncFailure.changed(stage.path) }
                    // The exchange itself retains the previous file at the timestamped recovery
                    // path. Never fall back to deleting the target if the volume lacks atomic swap.
                    guard renamex_np(stage.path, destination.path, UInt32(old == nil ? RENAME_EXCL : RENAME_SWAP)) == 0 else {
                        throw CorePOSIXError(code: errno, path: stage.path)
                    }
                }
                installed = true
                if let old {
                    guard let displaced = try SyncStamp.read(stage), displaced.identity == old.identity else {
                        throw SyncFailure.changed(stage.path)
                    }
                    state.versions.append(SyncVersion(folder: folder, path: row.path, left: left, date: date, stamp: displaced))
                    try persist()
                }
            }
            let current = try SyncStamp.read(destination, hash: profile.mode == .twoWay)
            guard (current == nil) == remove else { throw SyncFailure.changed(row.path) }
            if left { expected[row.path]?.left = current } else { expected[row.path]?.right = current }
            if profile.mode == .twoWay {
                if !remove && current?.digest != (left ? row.pair.right : row.pair.left)?.digest {
                    throw SyncFailure.changed(row.path)
                }
                nextCommon[row.path] = remove ? nil : expected[row.path]
            }
            completed += 1
        }

        if prune {
            for record in plan.expired {
                try Task.checkCancellation()
                let side = record.left ? 0 : 1
                guard try SyncStamp.read(roots[side])?.identity == plan.roots[side],
                      !record.stamp.identity.directory else { throw SyncFailure.unsafeRoots }
                let file = try versionPath(root: roots[side], folder: record.folder, path: record.path, create: false)
                if let current = try SyncStamp.read(file) {
                    guard current == record.stamp else { throw SyncFailure.changed(file.path) }
                    try await FileOperationQueue(operations: LocalFileOperations()).performSyncStep(.trash(sources: [file], protecting: ProtectedLocations()),
                                                    path: file.path, expectedVersion: record.stamp, url: file)
                }
                state.versions.removeAll { $0.folder == record.folder }
                try persist()
            }
        }
        try Task.checkCancellation()
        try validate()
        state.common = nextCommon
        try persist()
        return completed
    }

    private func versionPath(root: URL, folder: String, path: String, create: Bool) throws -> URL {
        guard Self.validPath(path), Self.validPath(folder), !folder.contains("/"),
              UUID(uuidString: String(folder.suffix(36))) != nil else { throw SyncFailure.invalidProfile }
        var result = root
        let components = [Self.historyName, folder] + path.split(separator: "/").dropLast().map(String.init)
        for (index, component) in components.enumerated() {
            result.appendPathComponent(component, isDirectory: true)
            if create && mkdir(result.path, 0o700) != 0 && (index != 0 || errno != EEXIST) {
                throw CorePOSIXError(code: errno, path: result.path)
            }
            guard try SyncStamp.read(result)?.identity.directory == true else { throw SyncFailure.changed(result.path) }
        }
        return result.appendingPathComponent((path as NSString).lastPathComponent)
    }
}

private extension FileOperationQueue {
    func performSyncStep(_ operation: FileOperation, path: String, expectedVersion: SyncStamp? = nil,
                         url: URL? = nil) async throws {
        try Task.checkCancellation()
        let id = enqueue(operation, id: UUID(), mayStart: {
            guard let expectedVersion, let url else { return true }
            return (try? SyncStamp.read(url)) == expectedVersion
        })
        await withTaskCancellationHandler {
            await waitUntilFinished(id)
        } onCancel: { Task { await self.cancel(id) } }
        let item = snapshot().operations.first { $0.id == id }?.report?.items.first
        guard item?.outcome == .completed else {
            try Task.checkCancellation()
            if case .failed(let reason) = item?.outcome { throw SyncFailure.changed(reason) }
            throw SyncFailure.changed(path)
        }
    }
}
