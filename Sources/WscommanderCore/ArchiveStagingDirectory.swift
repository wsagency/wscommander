import Darwin
import Foundation

enum ArchiveStagingDirectory {
    static func prepare(_ url: URL) throws {
        var metadata = stat()
        if lstat(url.path, &metadata) == 0 {
            guard (metadata.st_mode & S_IFMT) == S_IFDIR,
                  (metadata.st_mode & 0o077) == 0 else {
                throw TarArchiveError.unsafePath(url.path)
            }
            guard try FileManager.default.contentsOfDirectory(atPath: url.path).isEmpty else {
                throw TarArchiveError.conflict(url.path)
            }
            return
        }
        guard errno == ENOENT else { throw CorePOSIXError(code: errno, path: url.path) }
        guard mkdir(url.path, 0o700) == 0 else { throw CorePOSIXError(code: errno, path: url.path) }
        StagedEntry.created(StagedEntry.identity(at: url))
    }
}
