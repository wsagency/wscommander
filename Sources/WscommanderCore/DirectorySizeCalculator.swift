import Foundation

public struct LocalDirectoryTarget: Sendable {
    public let entry: PaneEntry
    public let url: URL

    public init(entry: PaneEntry, url: URL) {
        self.entry = entry
        self.url = url
    }
}

public enum DirectorySizeCalculator {
    /// Returns all selected subdirectories (excluding the parent `..` entry), preserving order.
    public static func selectedDirectories(in entries: [PaneEntry]) -> [PaneEntry] {
        entries.filter { $0.kind == .directory && $0.name != ".." }
    }

    /// Filters selected subdirectories to those backed by a local filesystem URL.
    public static func localDirectoryTargets(in entries: [PaneEntry]) -> [LocalDirectoryTarget] {
        selectedDirectories(in: entries).compactMap { entry in
            guard case .local(let url) = entry.reference else { return nil }
            return LocalDirectoryTarget(entry: entry, url: url)
        }
    }

    /// Computes the total byte size of regular files inside `url`, skipping symlink descendants.
    /// Returns `nil` if `isCancelled()` becomes `true`.
    public static func recursiveSize(of url: URL, isCancelled: () -> Bool = { false }) -> Int64? {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: Array(keys),
            options: []
        ) else {
            return isCancelled() ? nil : 0
        }
        var total: Int64 = 0
        while let item = enumerator.nextObject() as? URL {
            if isCancelled() { return nil }
            guard let values = try? item.resourceValues(forKeys: keys) else { continue }
            if values.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            guard values.isDirectory != true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }
}
