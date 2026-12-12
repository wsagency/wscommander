import Foundation
import CryptoKit

/// Transient only. Hash a server host or mount identity with a per-history salt, never the
/// selected file, profile credentials, URL authority, or a label supplied by a caller.
struct AnalyticsEndpoint: Hashable, Sendable {
    let kind: String
    let name: String

    func identifier(salt: UUID) -> String {
        let digest = SHA256.hash(data: Data((salt.uuidString + name.lowercased()).utf8))
        return kind + "-" + digest.prefix(5).map { String(format: "%02x", $0) }.joined()
    }
}

struct AnalyticsTransfer: Sendable {
    var operation: AnalyticsOperation?
    var route: AnalyticsRoute = .local
    var endpoints: Set<AnalyticsEndpoint> = []
    var items = 0
    var bytes: Int64 = 0
    var seconds = 0.0
    var wait: Double?
    var cancelled = false
    var errors = 0
    var agent = false
    var counts: [AnalyticsCounter: Int] = [:]
    var retainedItems = 0
    var retainedBytes: Int64 = 0

    mutating func classify(source: PaneEntryReference?, destination: PaneLocation?, direct: Bool,
                           mounts: [MountedVolume] = NetworkVolumeMounter.mountedVolumes(),
                           profile: (String) -> RemoteConnectionProfile?) {
        func local(_ url: URL) -> AnalyticsEndpoint? {
            guard let mount = MountedVolume.containing(url, among: mounts),
                  mount.url.path != "/" else { return nil }
            if mount.networkVolume?.protocolName?.uppercased() == "SMB" || mount.networkVolume?.serverURL?.scheme == "smb" {
                return .init(kind: "SMB", name: mount.serverHost ?? mount.url.lastPathComponent)
            }
            if mount.isLocal, mount.url.path.hasPrefix("/Volumes/") {
                return .init(kind: "VOL", name: mount.url.lastPathComponent)
            }
            return nil
        }
        func server(_ id: String) -> AnalyticsEndpoint? {
            guard let value = profile(id) else { return nil }
            return .init(kind: value.protocolKind == .ftp ? "FTP" : "SFTP", name: value.host)
        }
        let from: AnalyticsEndpoint? = switch source {
        case .local(let url), .archive(let url, _): local(url)
        case .remote(let id, _): server(id)
        case nil: nil
        }
        let to: AnalyticsEndpoint? = switch destination {
        case .local(let url), .archive(let url, _): local(url)
        case .remote(let id, _): server(id)
        case nil: nil
        }
        endpoints = Set([from, to].compactMap { $0 })
        if direct { route = .direct; return }
        switch (from?.kind, to?.kind) {
        case ("FTP", _): route = .ftpRead
        case ("SFTP", _): route = .sftpRead
        case (_, "FTP"): route = .ftpWrite
        case (_, "SFTP"): route = .sftpWrite
        case ("SMB", "SMB"): route = .smbBoth
        case ("SMB", _): route = .smbRead
        case (_, "SMB"): route = .smbWrite
        case ("VOL", _), (_, "VOL"): route = .external
        default: break
        }
    }
}

/// One accumulator per job, including any foreground-to-background handoff. No work on
/// progress callbacks, directory listing or byte-copy loops. Only the terminal sample is sent.
final class TransferMeasurement: @unchecked Sendable {
    @TaskLocal static var current: TransferMeasurement?
    private let lock = NSLock()
    private var value = AnalyticsTransfer()
    private let generation: UUID
    private let store: AnalyticsStore
    private let queued = ProcessInfo.processInfo.systemUptime
    private var started: TimeInterval?

    init?(_ store: AnalyticsStore?) {
        guard let store, let generation = store.recordingGeneration else { return nil }
        self.generation = generation
        self.store = store
    }

    func start() { started = ProcessInfo.processInfo.systemUptime }
    func count(_ key: AnalyticsCounter) { lock.withLock { value.counts[key, default: 0] += 1 } }
    func credit(_ size: Int64) { lock.withLock { value.bytes = FileOperationProgress.addingBytes(value.bytes, size) } }
    /// The report still marks the selection as skipped. Progress supplies its published
    /// bytes, so add one item here and classify a retained move source as a copy.
    func partialCopy(bytes: Int64, move: Bool) {
        lock.withLock { value.items += 1 }
        if move { retainedSource(bytes: bytes) }
    }
    func retainedSource(bytes: Int64) {
        lock.withLock {
            value.retainedItems += 1
            value.retainedBytes = FileOperationProgress.addingBytes(value.retainedBytes, bytes)
        }
    }
    func cloned() { lock.withLock { if value.route != .stream { value.route = .clone } } }
    func completedCopy(bytes: Int64, streamed: Bool) {
        lock.withLock {
            value.bytes = FileOperationProgress.addingBytes(value.bytes, bytes)
            if streamed { value.route = .stream }
        }
    }

    func conflict(_ resolution: ConflictResolution) {
        switch resolution {
        case .skip, .skipAll: count(.skip)
        case .keepBoth, .keepBothAll: count(.rename)
        case .replace, .replaceAll, .replaceAllOlder: count(.overwrite)
        case .cancelRemaining: break
        }
    }

    private func sample() -> AnalyticsTransfer {
        let end = ProcessInfo.processInfo.systemUptime
        var sample = lock.withLock { value }
        sample.wait = (started ?? end) - queued
        sample.seconds = end - (started ?? end)
        return sample
    }

    func cancel() {
        var job = sample()
        job.cancelled = true
        store.recordTransfer(job, generation: generation)
    }

    func finish(_ operation: PaneOperation, report: PaneOperationReport, progress: FileOperationProgress,
                agent: Bool, executor: PaneFileOperations) {
        var job = sample()
        job.agent = agent
        job.cancelled = report.wasCancelled
        job.operation = switch operation.kind {
        case .copy: .copy
        case .move: .move
        case .delete: .delete
        case .pack: .pack
        case .extractFromArchive: .extract
        case .rename, .createDirectory: nil
        }
        for item in report.items {
            switch item.outcome {
            case .completed, .copied: job.items += 1
            case .failed, .unsupported: job.errors += 1
            case .cancelled: job.cancelled = true
            case .skipped: break
            }
        }
        if operation.directCopy != nil, operation.settings.verifyCopiesWithChecksum {
            job.counts[.checksums] = job.items
        }
        if job.operation != .delete { job.bytes = progress.completedBytes }
        if job.operation == .copy, progress.bytesCopied > 0 { job.route = .stream }
        let source = operation.sources.first, destination = operation.destination, direct = operation.directCopy != nil
        store.recordTransfer(job, generation: generation) {
            $0.classify(source: source, destination: destination, direct: direct, profile: executor.analyticsProfile)
        }
    }

    func finish(_ operation: FileOperation, report: FileOperationReport, agent: Bool) {
        var job = sample()
        job.agent = agent
        job.cancelled = report.wasCancelled
        switch operation {
        case .trash: job.operation = .trash
        case .copy, .copyItem: job.operation = .copy
        case .move, .moveItem: job.operation = .move
        default: break
        }
        for item in report.items {
            switch item.outcome {
            case .completed: job.items += 1
            case .failed, .partialOutput: job.errors += 1
            case .cancelled: job.cancelled = true
            case .skipped: break
            }
        }
        let first = report.items.first
        store.recordTransfer(job, generation: generation) {
            $0.classify(source: first?.source.map(PaneEntryReference.local), destination: first?.destination.map(PaneLocation.local),
                        direct: false, profile: { _ in nil })
        }
    }

    func finishSync(_ report: SyncExecutionReport, plan: SyncPlan) {
        var job = sample()
        job.operation = .sync
        job.wait = nil
        job.cancelled = report.wasCancelled
        for item in report.outcomes {
            switch item.outcome {
            case .completed: job.items += 1
            case .failed, .partialOutput: job.errors += 1
            case .cancelled: job.cancelled = true
            case .skipped: break
            }
        }
        let first = plan.actions.first(where: { $0.enabled })
        store.recordTransfer(job, generation: generation) {
            $0.classify(source: first.map { .local($0.source) }, destination: first.map { .local($0.destination) },
                        direct: false, profile: { _ in nil })
        }
    }
}
