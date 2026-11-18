import Darwin
import Foundation

/// The rule for programs that are given a path to write to: bsdtar extracting an archive, and
/// an external archiver extracting or changing one.
///
/// What such a program writes cannot be recorded as it is created. It is recorded when the
/// program has exited, by what the archive lists (`StagedEntry.Folder.adopt`), so an entry that
/// another program puts in the place of one the tool has written, at any time while the tool
/// runs, is taken for the tool's: it is handed over, or removed. That is not a check followed
/// by its step; it is open for as long as the tool runs.
///
/// **An automation API operation therefore never starts such a program.** It is refused here,
/// in the statement before the program would be started, with an error that names the archive.
/// What an API operation may do with archives is what this process does itself, through
/// descriptors it holds: ZIP and TAR (read, extracted, and rewritten in this process), a
/// compressed TAR (`CompressedTarReader`), a gzip, xz, or bzip2 stream (written to a file this
/// process created), and a new compressed TAR or 7z archive that bsdtar writes to its standard
/// output (`BsdtarArchiveWriter`). Operations the user starts in the app are not asked.
enum PathWritingTool {
    /// What an operation was about to do with the archive.
    enum Use: Sendable { case extract, change }

    /// The refusal: the program was not started, and nothing was created or changed.
    struct Refused: Error, LocalizedError, Equatable, Sendable {
        let use: Use
        let archive: URL
        var errorDescription: String? { PathWritingTool.refusal(of: use, archive) }
    }

    /// Set for a task that an automation API operation starts for its work and that does not
    /// inherit the operation's task-local values (an archive rewrite runs detached).
    @TaskLocal static var startedByAutomation = false

    /// Whether the running task works for an automation API operation.
    static var isAutomated: Bool { OperationAuthority.current != nil || startedByAutomation }

    /// Called directly before a program that writes by path would be started for `archive`.
    static func requireUserOperation(to use: Use, _ archive: URL) throws {
        guard isAutomated else { return }
        throw Refused(use: use, archive: archive)
    }

    static func refusal(of use: Use, _ archive: URL) -> String {
        let name = archive.lastPathComponent
        switch use {
        case .extract:
            return String(localized: "“\(name)” cannot be extracted through automation: its format is unpacked by a separate program that writes the files itself. Extract it in WS Commander.", bundle: .main, comment: "Operation failure when an automation API operation would need bsdtar or an external archiver to extract an archive by path. The placeholder is the archive's file name.")
        case .change:
            return String(localized: "“\(name)” cannot be changed through automation: its format is rewritten by a separate program that writes the files itself. Change it in WS Commander.", bundle: .main, comment: "Operation failure when an automation API operation would need bsdtar or an external archiver to rewrite an archive by path. The placeholder is the archive's file name.")
        }
    }
}

/// A compressed TAR (`.tar.gz`, `.tar.xz`, `.tar.bz2`) read without a program that writes by
/// path, for automation API operations.
///
/// The archive is decompressed into a file this process creates and holds open. That file has
/// no name by the time the data arrives, so nothing can be put in its place. gzip and bzip2 are
/// decompressed by `/usr/bin/gzip` and `/usr/bin/bzip2`, whose standard output is a pipe that
/// this process copies into that file; xz is decoded in this process. The TAR in it is then
/// read by `TarArchive` through the same descriptor, which creates every entry itself and
/// records it.
///
/// The decompressed file is as large as the archive expands to, and nothing in it has been
/// looked at when it is written: it is held to `ExpansionBudget.shared` while it arrives, and
/// counts against that budget for as long as this reader holds it. The entries that are then
/// read out of it are a second copy of that data, in the folder they are extracted into,
/// which can be on another volume: they are asked for as well, piece by piece, against the
/// same budget and against the free space of the volume they are written to
/// (`extract(_:to:progress:)`). So a compressed TAR needs room for its data twice.
struct CompressedTarReader {
    let archive: TarArchive
    private let file: FileHandle
    private let lease: ExpansionBudget.Lease
    /// What this reader extracted, where the running task has no extraction folder with a
    /// lease of its own. A lease apart from `lease`: room that was read for the volume of the
    /// decompressed file is not room for the entries.
    private let extracted: ExpansionBudget.Lease

    /// The most entries the index of a decompressed archive may have. Each one is a record
    /// in memory, and a decompressed file of the budget's size has room for 16 million headers.
    static let entryLimit = 1_000_000

    init(url: URL, format: ArchiveFormat) throws {
        let stream: ArchiveFormat
        switch format {
        case .tarGzip: stream = .gzip
        case .tarXZ: stream = .xz
        case .tarBzip2: stream = .bzip2
        default: throw ArchiveProviderError.unsupportedFormat(format.rawValue)
        }
        let plain = FileManager.default.temporaryDirectory.appendingPathComponent("wscommander-untar-\(UUID().uuidString)")
        // The file is not an entry of the folder the running task extracts into.
        let descriptor = try StagedEntry.$recording.withValue(nil) { try StagedEntry.createFile(at: plain).descriptor }
        let reading = plain.withUnsafeFileSystemRepresentation { $0.map { open($0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC) } ?? -1 }
        // Its name goes while it still holds the file created here; the descriptors keep the file.
        let isCreated = reading >= 0 && StagedEntry.identity(of: reading) == StagedEntry.identity(of: descriptor)
        StagedEntry.unlink(plain, createdBy: descriptor)
        defer { _ = close(descriptor) }
        guard isCreated else {
            let code = reading >= 0 ? EIO : errno
            if reading >= 0 { _ = close(reading) }
            throw CorePOSIXError(code: code, path: plain.path)
        }
        file = FileHandle(fileDescriptor: reading, closeOnDealloc: true)
        lease = ExpansionBudget.shared.lease(for: url)
        extracted = ExpansionBudget.shared.lease(for: url)
        try CompressedStreamArchiveReader.decompress(url, format: stream, into: descriptor, lease: lease)
        archive = try TarArchive(reading: file, url: url, entryLimit: Self.entryLimit)
        // Names that are not UTF-8 are extracted by bsdtar only, as a whole archive.
        guard !archive.entries.contains(where: { $0.path.contains("\u{fffd}") }) else {
            throw PathWritingTool.Refused(use: .extract, archive: url)
        }
    }

    /// Extracts `selected` (nil: everything) into `destination` and records what it creates
    /// in the folder the running task works for. What is written counts against the budget,
    /// next to the decompressed archive: until the running task's extraction folder is
    /// removed, or, without one, for as long as this reader lives.
    func extract(_ selected: [TarEntry]?, to destination: URL,
                 progress: (@Sendable (String, UInt64, UInt64) -> Void)?) throws -> ArchiveExtractionResult {
        try archive.extract(selected, from: file.fileDescriptor, to: destination, conflict: .fail,
                            lease: ExpansionBudget.extraction ?? extracted, progress: progress)
    }
}
