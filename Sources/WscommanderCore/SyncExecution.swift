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
        return try await applyLocked(plan, selecting: paths, prune: prune, additionsOnly: false, validate: {})
    }

    /// The headless runner takes the same lock before preview to cover the entire run.
    func applyLocked(_ plan: SyncPreview, selecting paths: Set<String>, prune: Bool, additionsOnly: Bool,
                     validate: () throws -> Void) async throws -> Int {
        try validate()
        let profile = plan.profile
        guard try plan.store.checkpoint(profile).revision == plan.state.revision,
              !plan.store.overlapsRoots(profile) else { throw SyncFailure.changed(profile.name) }
        let selected = plan.rows.filter { $0.selected(by: paths) && $0.action != .skip }
        guard !additionsOnly || (!prune && !selected.contains(where: \.replacesOrRemoves)) else {
            throw SyncRunError.needsReview
        }
        var histories = plan.histories
        let selectedPaths = Set(selected.map(\.path))
        let saved = plan.savedProfile != nil
        func checkProfile() throws {
            guard try SyncStamp.read(plan.store.url(profile.id)) == plan.savedProfile else {
                throw SyncFailure.changed(profile.name)
            }
        }
        try checkProfile()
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
            try checkProfile()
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
            if row.replacesOrRemoves && !row.pair.isDirectory && profile.recoveryPolicy == .versioning {
                let side = row.writesLeft ? 0 : 1
                try histories[side].validate(on: plan.roots[side].device)
            }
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

            let side = left ? 0 : 1
            let device = plan.roots[side].device
            if remove, let old, profile.recoveryPolicy == .trash {
                try await trash(destination, expected: old)
            } else if row.pair.isDirectory {
                if remove {
                    // rmdir is deliberately non-recursive and fails closed if anything remains.
                    guard rmdir(destination.path) == 0 else { throw CorePOSIXError(code: errno, path: row.path) }
                } else {
                    try await FileOperationQueue(operations: LocalFileOperations()).performSyncStep(.createDirectory(at: destination), path: row.path)
                }
            } else if remove && profile.recoveryPolicy == .permanent {
                try check(row)
                guard unlink(destination.path) == 0 else { throw CorePOSIXError(code: errno, path: row.path) }
            } else {
                let date = Date()
                let folder = date.ISO8601Format().replacingOccurrences(of: ":", with: "-") + "_" + UUID().uuidString
                let stage: URL
                let versioning = old != nil && profile.recoveryPolicy == .versioning
                let temporary = parent.appendingPathComponent(Self.stagingPrefix + UUID().uuidString)
                if versioning {
                    guard let path = try histories[side].versionPath(folder: folder, path: row.path, on: device, create: true)
                    else { throw SyncFailure.unsafeHistory }
                    stage = path
                } else if old != nil {
                    // Preserve the leaf name in the Trash, even when replacing a file.
                    guard mkdir(temporary.path, 0o700) == 0 else { throw CorePOSIXError(code: errno, path: temporary.path) }
                    stage = temporary.appendingPathComponent(destination.lastPathComponent)
                } else {
                    stage = temporary
                }
                let stageParent = stage.deletingLastPathComponent()
                guard let parentID = try SyncStamp.read(stageParent)?.identity, parentID.directory,
                      parentID.device == device else { throw SyncFailure.changed(stageParent.path) }
                func checkStageParent() throws {
                    guard try SyncStamp.read(stageParent)?.identity == parentID else { throw SyncFailure.changed(stageParent.path) }
                    if versioning, try histories[side].versionPath(folder: folder, path: row.path, on: device, create: false) != stage {
                        throw SyncFailure.changed(stage.path)
                    }
                }
                var stagedIdentity: StagedEntry.Identity?
                var installed = false
                defer {
                    if (try? SyncStamp.read(stageParent)?.identity) == parentID {
                        if !installed, let stagedIdentity { _ = StagedEntry.remove(stage, created: stagedIdentity) }
                        if old != nil && !versioning { _ = rmdir(stageParent.path) }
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
                try checkStageParent()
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
                    try checkStageParent()
                    var expectedCopy = copy
                    expectedCopy.digest = nil
                    guard try SyncStamp.read(stage) == expectedCopy else { throw SyncFailure.changed(stage.path) }
                    // The exchange retains the previous file until the selected policy can
                    // finish. Never delete the target first on a volume without atomic swap.
                    guard renamex_np(stage.path, destination.path, UInt32(old == nil ? RENAME_EXCL : RENAME_SWAP)) == 0 else {
                        throw CorePOSIXError(code: errno, path: stage.path)
                    }
                }
                installed = true
                if let old {
                    try checkStageParent()
                    guard let displaced = try SyncStamp.read(stage, requireSingleLink: true),
                          displaced.identity == old.identity, displaced.size == old.size, displaced.modified == old.modified else {
                        throw SyncFailure.changed(stage.path)
                    }
                    if versioning {
                        state.versions.append(SyncVersion(folder: folder, path: row.path, left: left, date: date,
                                                          stamp: displaced, customFolder: histories[side].customFolder))
                        try persist()
                    } else {
                        guard let stagedIdentity, StagedEntry.identity(at: destination) == stagedIdentity,
                              let replacement = try SyncStamp.read(destination) else { throw SyncFailure.recoveryKept(stage.path) }
                        do {
                            try Task.checkCancellation()
                            if profile.recoveryPolicy == .trash {
                                try await trash(stage, expected: displaced)
                            } else {
                                guard try SyncStamp.read(stage) == displaced else { throw SyncFailure.changed(stage.path) }
                                guard unlink(stage.path) == 0 else { throw CorePOSIXError(code: errno, path: stage.path) }
                            }
                        } catch {
                            // Reverse the exchange only while both names still hold our files.
                            // Otherwise keep the displaced bytes and report the recovery path.
                            guard (try? SyncStamp.read(stageParent)?.identity) == parentID,
                                  (try? SyncStamp.read(stage)) == displaced,
                                  (try? SyncStamp.read(destination)) == replacement,
                                  renamex_np(stage.path, destination.path, UInt32(RENAME_SWAP)) == 0 else {
                                throw SyncFailure.recoveryKept(stage.path)
                            }
                            installed = false
                            throw error
                        }
                    }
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
                try checkProfile()
                let side = record.left ? 0 : 1
                guard try SyncStamp.read(roots[side])?.identity == plan.roots[side],
                      !record.stamp.identity.directory else { throw SyncFailure.unsafeRoots }
                if let file = try histories[side].versionPath(folder: record.folder, path: record.path,
                                                               on: plan.roots[side].device, create: false),
                   let current = try SyncStamp.read(file) {
                    guard current == record.stamp else { throw SyncFailure.changed(file.path) }
                    try await trash(file, expected: record.stamp)
                }
                state.versions.removeAll { $0.folder == record.folder }
                try persist()
            }
        }
        try Task.checkCancellation()
        try validate()
        try checkProfile()
        state.common = nextCommon
        try persist()
        return completed
    }

    private func trash(_ url: URL, expected: SyncStamp) async throws {
        try Task.checkCancellation()
        try ProtectedLocations().validate(url)
        var version = expected
        version.digest = nil
        guard Self.canTrash(url, version) else { throw SyncFailure.changed(url.path) }
        if let trashOverride {
            try trashOverride(url)
        } else {
            try await FileOperationQueue(operations: LocalFileOperations()).performSyncStep(
                .trash(sources: [url], protecting: ProtectedLocations()), path: url.path, expectedVersion: version, url: url
            )
        }
    }

    fileprivate static func canTrash(_ url: URL, _ expected: SyncStamp) -> Bool {
        guard (try? SyncStamp.read(url, requireSingleLink: true)) == expected else { return false }
        return !expected.identity.directory || (try? FileManager.default.contentsOfDirectory(atPath: url.path).isEmpty) == true
    }
}

private extension FileOperationQueue {
    func performSyncStep(_ operation: FileOperation, path: String, expectedVersion: SyncStamp? = nil,
                         url: URL? = nil) async throws {
        try Task.checkCancellation()
        let id = enqueue(operation, id: UUID(), mayStart: {
            guard let expectedVersion, let url else { return true }
            return DirectorySync.canTrash(url, expectedVersion)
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
