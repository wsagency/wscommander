import Foundation

/// Byte coverage of one ordinary copy or move, independent of the slot where it runs.
final class PaneTransferProgress: @unchecked Sendable {
    struct Item: Sendable {
        fileprivate let operation: PaneTransferProgress
        fileprivate let index: Int

        func local(_ update: FileOperationProgress) { operation.observeLocal(update, at: index) }

        func discard() { operation.discardCoverage(at: index) }

        var coveredBytes: Int64 { operation.lock.withLock { operation.currentCoverage } }

        func remote(_ transfer: (@escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome)
            async throws -> RemoteTransferOutcome {
            let attempt = operation.beginRemoteAttempt()
            do {
                let outcome = try await transfer { operation.observeRemote($0, at: index, attempt: attempt) }
                operation.endRemoteAttempt(at: index, published: outcome == .completed)
                return outcome
            } catch {
                operation.endRemoteAttempt(at: index, published: false)
                throw error
            }
        }
    }

    private let lock = NSLock()
    private let deliver: @Sendable (FileOperationProgress) -> Void
    private var sizes: [Int64?]
    private var unknownCount: Int
    private var sizedBytes: Int64? = 0
    private var bytesCopied: Int64 = 0
    private var completedItems = 0
    private var completedBytes: Int64 = 0
    private var currentPath: String?
    private var currentCopied: Int64 = 0
    private var currentCoverage: Int64 = 0
    private var currentActive = false
    private var remoteAttempt = 0
    private var remoteActive = false
    private var latestRemoteBytes: UInt64?
    private var lastReport: FileOperationProgress?

    init(sizes: [Int64?], deliver: @escaping @Sendable (FileOperationProgress) -> Void) {
        self.sizes = Array(repeating: nil, count: sizes.count)
        unknownCount = sizes.count
        self.deliver = deliver
        for (index, size) in sizes.enumerated() { updateSize(size, at: index) }
        publish()
    }

    /// Only reads selected entries' metadata. Folders have no byte total until their tree is known.
    /// Reuse the foreground path checks when available. Otherwise bound the extra lookups so a
    /// large selection or a slow mounted volume cannot add an unbounded metadata pass.
    static func estimateSources(_ sources: [PaneEntryReference], local: LocalFileOperations, toLocal: Bool,
                                checkedLocal: ((URL) -> LocalFileOperations.EntryVersion?)?,
                                listedRemote: (String, String) -> Int64?) throws -> [Int64?] {
        let deadline = DispatchTime.now() + .milliseconds(40)
        var localQueries = 0
        return try sources.map { source in
            try Task.checkCancellation()
            switch source {
            case .local(let url):
                let version: LocalFileOperations.EntryVersion?
                if let checkedLocal {
                    version = checkedLocal(url)
                } else {
                    guard localQueries < 256, DispatchTime.now() < deadline else { return nil }
                    localQueries += 1
                    version = try? local.entryVersion(at: url)
                }
                guard let version, toLocal || version.isRegularFile else { return nil }
                return version.transferPayloadSize
            case .remote(let id, let path): return listedRemote(id, path)
            case .archive: return nil
            }
        }
    }

    func beginItem(_ index: Int, path: String) -> Item {
        lock.withLock {
            currentPath = path
            currentCopied = 0
            currentCoverage = 0
            currentActive = true
            publish()
        }
        return Item(operation: self, index: index)
    }

    func completeItem() {
        lock.withLock {
            completedBytes = FileOperationProgress.addingBytes(completedBytes, currentCoverage)
            completedItems += 1
            currentCoverage = 0
            currentActive = false
            publish()
        }
    }

    func finish() {
        lock.withLock {
            currentActive = false
            remoteActive = false
            publish()
        }
    }

    private func observeLocal(_ update: FileOperationProgress, at index: Int) {
        lock.withLock {
            guard currentActive, completedItems == index else { return }
            addCopied(update.bytesCopied)
            currentCoverage = update.completedBytes
            if update.totalBytes != nil || update.completedItems > 0 || update.bytesCopied > 0 {
                updateSize(update.totalBytes, at: index)
            }
            publish()
        }
    }

    private func beginRemoteAttempt() -> Int {
        lock.withLock {
            remoteAttempt += 1
            remoteActive = true
            latestRemoteBytes = nil
            currentCopied = 0
            return remoteAttempt
        }
    }

    private func observeRemote(_ update: RemoteTransferProgress, at index: Int, attempt: Int) {
        lock.withLock {
            guard currentActive, completedItems == index, remoteActive, remoteAttempt == attempt else { return }
            guard update.bytesTransferred >= (latestRemoteBytes ?? 0) else { return }
            latestRemoteBytes = update.bytesTransferred
            let transferred = Int64(clamping: update.bytesTransferred)
            addCopied(transferred)
            currentCoverage = transferred
            updateSize(update.totalBytes.flatMap { Int64(exactly: $0) }, at: index)
            if let size = sizes[index], update.bytesTransferred > UInt64(size) { updateSize(nil, at: index) }
            publish()
        }
    }

    private func discardCoverage(at index: Int) {
        lock.withLock {
            guard currentActive, completedItems == index else { return }
            currentCoverage = 0
            publish()
        }
    }

    private func endRemoteAttempt(at index: Int, published: Bool) {
        lock.withLock {
            remoteActive = false
            if published {
                if let latestRemoteBytes { updateSize(Int64(exactly: latestRemoteBytes), at: index) }
            } else {
                // The client cleaned up staged bytes. A retry adds physical work but starts
                // coverage at zero, and a skip must leave the original size uncovered.
                currentCoverage = 0
            }
            publish()
        }
    }

    private func addCopied(_ copied: Int64) {
        if copied > currentCopied {
            bytesCopied = FileOperationProgress.addingBytes(bytesCopied, copied - currentCopied)
            currentCopied = copied
        }
    }

    private func updateSize(_ size: Int64?, at index: Int) {
        let previous = sizes[index]
        guard size != previous else { return }
        sizes[index] = size
        if previous == nil { unknownCount -= 1 }
        if size == nil { unknownCount += 1 }
        if let subtotal = sizedBytes {
            let (sum, overflow) = (subtotal - (previous ?? 0)).addingReportingOverflow(size ?? 0)
            sizedBytes = overflow ? nil : sum
        }
    }

    private func publish() {
        let covered = FileOperationProgress.addingBytes(completedBytes, currentCoverage)
        let total = unknownCount == 0 ? sizedBytes : nil
        let report = FileOperationProgress(completedItems: completedItems, totalItems: sizes.count, currentPath: currentPath,
                                           bytesCopied: bytesCopied, totalBytes: total, completedBytes: covered)
        guard report != lastReport else { return }
        lastReport = report
        deliver(report)
    }
}
