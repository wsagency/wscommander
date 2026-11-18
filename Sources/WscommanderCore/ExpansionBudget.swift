import Darwin
import Foundation

/// How much decompressed data automation API operations may hold at a time.
///
/// A compressed archive says nothing reliable about what it expands to: a few kilobytes of
/// gzip, bzip2, or xz can hold gigabytes of zeros. An automation API operation decompresses
/// into a file before anything in it has been looked at (`CompressedTarReader`, into the
/// temporary folder; a gzip, xz, or bzip2 stream, into the folder it is extracted in), so
/// every piece is asked for here before it is written:
///
/// - all such operations together hold at most `limit` bytes of decompressed data, and
/// - the volume that is written to keeps `reserve` bytes free.
///
/// A piece that is refused is not written, the decompressor is stopped (a child process is
/// killed), and the item fails with `Exceeded`. What an operation holds is given back when
/// its decompressed file is released. Operations the user starts in the app are not asked.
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

        fileprivate init(budget: ExpansionBudget, archive: String) {
            self.budget = budget
            self.archive = archive
        }

        deinit { budget.release(bytes) }

        /// Asked before `count` more bytes are written to the file `descriptor` holds open.
        /// Throws `Exceeded`, and takes nothing, when they do not fit.
        func admit(_ count: Int, into descriptor: Int32) throws {
            let count = UInt64(max(0, count))
            lock.lock()
            defer { lock.unlock() }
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
