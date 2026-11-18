import Darwin
import Foundation

/// How much extracted data automation API operations may hold at a time.
///
/// An archive says nothing reliable about what it expands to: a few kilobytes of gzip, bzip2,
/// xz, or deflate can hold gigabytes of zeros, and the size a ZIP entry or a TAR header states
/// is a claim. An automation API operation extracts into a folder of its own before anything
/// is handed over, and a compressed TAR is decompressed into a file before anything in it has
/// been looked at (`CompressedTarReader`). So every piece is asked for here before it is
/// written, whatever writes it: the gzip, bzip2, and xz decoders, the ZIP reader, and the TAR
/// reader.
///
/// - All such operations together hold at most `limit` bytes of extracted data, and
/// - the volume a piece is written to keeps `reserve` bytes free.
///
/// What a compressed TAR holds is counted twice while it is extracted: its decompressed
/// archive, until the reader lets go of that file, and the entries read out of it, which are
/// a second copy on disk.
///
/// A piece that is refused is not written, the decompressor is stopped (a child process is
/// killed), and the item fails with `Exceeded`. What an operation holds is given back when
/// its decompressed file is released, and when the folder it extracted into is removed.
/// Operations the user starts in the app are not asked.
final class ExpansionBudget: @unchecked Sendable {
    /// 8 GiB for all automation API operations together: the largest file a classic ustar
    /// header can describe, more than the source and data archives a client usually unpacks,
    /// and little enough that a Mac keeps working while it is held. 1 GiB stays free, the size
    /// of one swap file, so that the system and other programs do not run out of space while
    /// the data arrives.
    static let automation = ExpansionBudget(limit: 8 * 1024 * 1024 * 1024, reserve: 1024 * 1024 * 1024)

    /// The budget automation API operations share.
    static var shared: ExpansionBudget { replacement ?? automation }

    /// The budget of the running task: `shared` for an automation API operation, none otherwise.
    static var current: ExpansionBudget? { PathWritingTool.isAutomated ? shared : nil }

    /// Takes the place of `automation` for the running task, so that tests need not write gigabytes.
    @TaskLocal static var replacement: ExpansionBudget?

    /// The lease of the folder the running task extracts into (`PaneFileOperations.usingStaging`):
    /// what a reader writes there counts until that folder is removed.
    @TaskLocal static var extraction: Lease?

    /// What a reader asks before it writes extracted data of `archive`: the lease of the
    /// folder the running task extracts into, or one that lasts for this extraction; none for
    /// an operation the user started.
    static func outputLease(for archive: URL) -> Lease? { extraction ?? current?.lease(for: archive) }

    let limit: UInt64
    let reserve: UInt64
    /// The free space on the volume of an open file, in bytes; nil when it cannot be read.
    private let freeSpace: @Sendable (Int32) -> UInt64?
    private let lock = NSLock()
    private var heldBytes: UInt64 = 0

    /// How much is written between two readings of the free space.
    private static let interval: UInt64 = 16 * 1024 * 1024

    init(limit: UInt64, reserve: UInt64, freeSpace: @escaping @Sendable (Int32) -> UInt64? = ExpansionBudget.freeSpace(onVolumeOf:)) {
        self.limit = limit
        self.reserve = reserve
        self.freeSpace = freeSpace
    }

    /// What all leases hold together.
    var held: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return heldBytes
    }

    /// The archive did not fit: it was not extracted, and what was decompressed of it is discarded.
    struct Exceeded: Error, LocalizedError, Equatable, Sendable {
        let archive: String
        let limit: UInt64
        let reserve: UInt64

        var errorDescription: String? {
            let limit = ByteCountFormatter.string(fromByteCount: Int64(clamping: limit), countStyle: .memory)
            let reserve = ByteCountFormatter.string(fromByteCount: Int64(clamping: reserve), countStyle: .memory)
            return String(localized: "“\(archive)” was not extracted: the archive expands beyond the allowed size. Automation operations may hold \(limit) of decompressed data at a time and leave \(reserve) free on the volume. Extract it in WS Commander.", bundle: .main, comment: "Operation failure when an automation API operation decompresses an archive that expands to more than the budget allows, or than the volume has room for. The placeholders are the archive's file name, the size limit, and the free space that is kept, both as formatted byte counts.")
        }
    }

    /// The decompressed data of one archive. It counts against the budget until this object
    /// goes, which is when whoever holds it lets go of the decompressed file.
    final class Lease: @unchecked Sendable {
        private let budget: ExpansionBudget
        private let archive: String
        private let lock = NSLock()
        private var bytes: UInt64 = 0
        /// What may still be written before the free space is read again.
        private var verified: UInt64 = 0
        /// The volume `verified` was read for. A lease can be asked for files on two volumes.
        private var verifiedVolume: dev_t?

        fileprivate init(budget: ExpansionBudget, archive: String) {
            self.budget = budget
            self.archive = archive
        }

        deinit { budget.release(bytes) }

        /// Counts a file being copied out of the extraction folder and checks the space on
        /// its destination volume independently of the space checked during extraction.
        func leaseForDelivery() -> Lease { Lease(budget: budget, archive: archive) }

        /// Asked before `count` more bytes are written to the file `descriptor` holds open.
        /// Throws `Exceeded`, and takes nothing, when they do not fit.
        func admit(_ count: Int, into descriptor: Int32) throws {
            let count = UInt64(max(0, count))
            lock.lock()
            defer { lock.unlock() }
            // Room that was read for one volume says nothing about another.
            var info = stat()
            let volume = fstat(descriptor, &info) == 0 ? info.st_dev : nil
            if volume != verifiedVolume {
                verified = 0
                verifiedVolume = volume
            }
            if verified < count {
                // Free space that cannot be read is no free space.
                let free = budget.freeSpace(descriptor) ?? 0
                guard free >= budget.reserve, free - budget.reserve >= count else { throw exceeded }
                verified = max(count, min(ExpansionBudget.interval, free - budget.reserve))
            }
            guard budget.take(count) else { throw exceeded }
            verified -= count
            bytes += count
        }

        private var exceeded: Exceeded { Exceeded(archive: archive, limit: budget.limit, reserve: budget.reserve) }
    }

    /// A lease for the decompressed data of `archive`, which holds nothing yet.
    func lease(for archive: URL) -> Lease { Lease(budget: self, archive: archive.lastPathComponent) }

    private func take(_ count: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard count <= limit, heldBytes <= limit - count else { return false }
        heldBytes += count
        return true
    }

    private func release(_ count: UInt64) {
        lock.lock()
        heldBytes -= min(heldBytes, count)
        lock.unlock()
    }

    static func freeSpace(onVolumeOf descriptor: Int32) -> UInt64? {
        var info = statfs()
        guard fstatfs(descriptor, &info) == 0 else { return nil }
        return UInt64(info.f_bavail) * UInt64(info.f_bsize)
    }
}
