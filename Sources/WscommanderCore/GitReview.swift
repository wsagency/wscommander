import Darwin
import Foundation

public struct GitRevision: Sendable, Equatable {
    public let oid: String
    public let subject: String
    fileprivate let parents: [String]
    fileprivate let stash: Bool
}

public struct GitReviewFile: Sendable, Equatable {
    public enum Scope: Sendable { case repository, staged, unstaged, untracked, conflict, revision }
    public let path: String
    public let scope: Scope
    public let status: String
    fileprivate let before: String?
    fileprivate let after: String?
    fileprivate let theirs: String?
    fileprivate let revision: String?

    fileprivate init(_ path: String, _ scope: Scope, _ status: String, _ before: String?, _ after: String?,
                     theirs: String? = nil, revision: String? = nil) {
        self.path = path
        self.scope = scope
        self.status = status
        self.before = before
        self.after = after
        self.theirs = theirs
        self.revision = revision
    }
}

public struct GitBlameLine: Sendable {
    public let oid: String
    public let author: String
    public let text: String
}

public struct GitConflictLine: Sendable {
    public let base: String?
    public let ours: String?
    public let theirs: String?
}

extension GitRepository {
    public func reviewChanges(in snapshot: GitSnapshot) throws -> [GitReviewFile] {
        // Report moves as delete + add so that index and worktree paths never get
        // confused, even when both sides of a rename have been edited again.
        let data = try reviewRead(snapshot, ["status", "--porcelain=v2", "-z", "--no-renames",
                                             "--untracked-files=all", "--ignore-submodules=dirty"])
        var staged = [GitReviewFile](), working = [GitReviewFile]()
        for record in data.split(separator: 0) {
            try Task.checkCancellation()
            guard staged.count + working.count < 100_000 else { throw GitError.unavailable }
            let count: Int
            switch record.first {
            case 49: count = 8   // 1 XY sub mH mI mW hH hI path
            case 117: count = 10 // u XY sub m1 m2 m3 mW h1 h2 h3 path
            case 63: count = 1   // ? path
            default: throw GitError.invalidStatus
            }
            let parts = record.split(separator: 32, maxSplits: count, omittingEmptySubsequences: false)
            guard parts.count == count + 1 else { throw GitError.invalidStatus }
            let path = try reviewPath(parts[count])
            if count == 1 {
                working.append(.init(path, .untracked, "?", nil, nil))
            } else if count == 10 {
                working.append(.init(path, .conflict, "U", try blobID(parts[7]), try blobID(parts[8]),
                                     theirs: try blobID(parts[9])))
            } else {
                let xy = Array(parts[1])
                guard xy.count == 2 else { throw GitError.invalidStatus }
                let index = try blobID(parts[7])
                if xy[0] != 46 {
                    staged.append(.init(path, .staged, String(UnicodeScalar(xy[0])), try blobID(parts[6]), index))
                }
                if xy[1] != 46 {
                    working.append(.init(path, .unstaged, String(UnicodeScalar(xy[1])), index, nil))
                }
            }
        }
        return staged + working
    }

    public func repositoryFiles(in snapshot: GitSnapshot) throws -> [GitReviewFile] {
        // Preserve the actual stage IDs for conflicts and deletions. When both sides
        // changed, prefer the index-to-worktree comparison for the repository row.
        var changes = [Data: GitReviewFile]()
        for file in try reviewChanges(in: snapshot) where file.scope != .untracked {
            changes[Data(file.path.utf8)] = file
        }
        let data = try reviewRead(snapshot, ["ls-files", "-z", "--deduplicate"])
        var files = [GitReviewFile]()
        for bytes in data.split(separator: 0) {
            try Task.checkCancellation()
            guard files.count < 100_000 else { throw GitError.unavailable }
            let path = try reviewPath(bytes)
            files.append(changes[bytes] ?? .init(path, .repository, "", ":0:" + path, nil))
        }
        return files
    }

    public func revisions(in snapshot: GitSnapshot, stashes: Bool) throws -> [GitRevision] {
        if stashes {
            let ref = try reviewRead(snapshot, ["for-each-ref", "--format=%(refname)", "refs/stash"])
            guard !ref.isEmpty else { return [] }
        } else if snapshot.oid == "(initial)" { return [] }
        let args = ["log", "--no-show-signature", "--no-patch", "-z", "-100", "--format=%H%x00%P%x00%s"]
            + (stashes ? ["-g", "refs/stash"] : [snapshot.oid]) + ["--"]
        let data = try reviewRead(snapshot, args)
        var fields = data.split(separator: 0, omittingEmptySubsequences: false).dropLast().makeIterator()
        var results = [GitRevision]()
        while let id = fields.next() {
            guard let oid = try blobID(id), let parents = fields.next(), let subject = fields.next() else {
                throw GitError.invalidStatus
            }
            let ids = try parents.split(separator: 32).compactMap { try blobID($0) }
            results.append(.init(oid: oid, subject: String(decoding: subject.prefix(512), as: UTF8.self),
                                 parents: ids, stash: stashes))
        }
        return results
    }

    public func revisionFiles(_ revision: GitRevision, in snapshot: GitSnapshot) throws -> [GitReviewFile] {
        func changes(_ oid: String, parent: String?) throws -> [GitReviewFile] {
            let args = ["diff-tree", "--root", "--no-commit-id", "-r", "--raw", "--no-abbrev", "--no-renames",
                        "--no-ext-diff", "--no-textconv", "-z"] + [parent, oid].compactMap { $0 } + ["--"]
            let data = try reviewRead(snapshot, args)
            var records = data.split(separator: 0).makeIterator()
            var files = [GitReviewFile]()
            while let record = records.next() {
                try Task.checkCancellation()
                let parts = record.split(separator: 32)
                guard parts.count == 5, let name = records.next(), files.count < 100_000 else {
                    throw GitError.invalidStatus
                }
                files.append(.init(try reviewPath(name), .revision, String(decoding: parts[4], as: UTF8.self),
                                   try blobID(parts[2]), try blobID(parts[3]), revision: oid))
            }
            return files
        }
        var files = try changes(revision.oid, parent: revision.parents.first)
        // A stash made with --include-untracked stores those files in a third, root commit.
        if revision.stash, revision.parents.count == 3 {
            files += try changes(revision.parents[2], parent: nil)
        }
        return files
    }

    private func blobID(_ bytes: Data) throws -> String? {
        guard [40, 64].contains(bytes.count),
              bytes.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw GitError.invalidStatus
        }
        return bytes.allSatisfy { $0 == 48 } ? nil : String(decoding: bytes, as: UTF8.self)
    }

    private func reviewPath(_ bytes: Data) throws -> String {
        guard bytes.count < Int(PATH_MAX), let path = String(data: bytes, encoding: .utf8),
              bytes.split(separator: 47, omittingEmptySubsequences: false).allSatisfy({
                  let name = String(decoding: $0, as: UTF8.self)
                  return !name.isEmpty && name != "." && name != ".." && name.lowercased() != ".git"
              }) else { throw GitError.invalidStatus }
        return path
    }

    private func withWorkingFile<T>(_ file: GitReviewFile, in snapshot: GitSnapshot,
                                    body: (Int32, stat) throws -> T) throws -> T {
        try Task.checkCancellation()
        guard file.scope != .revision, file.status != "D" else { throw GitError.unavailable }
        let root = open(try physicalGitRoot(snapshot.root), O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard root >= 0 else { throw GitError.unavailable }
        defer { close(root) }
        var marker = stat()
        guard fstatat(root, ".git", &marker, AT_SYMLINK_NOFOLLOW) == 0,
              marker.st_dev == snapshot.device, marker.st_ino == snapshot.identity else { throw GitError.unavailable }
        let fd = openat(root, file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { throw GitError.unavailable }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_dev == snapshot.device, info.st_mode & S_IFMT == S_IFREG else {
            throw GitError.unavailable
        }
        // A case-insensitive lookup can open the new spelling of a renamed file.
        // Match the kernel's paths for both descriptors, including every parent.
        func openedPath(_ descriptor: Int32) throws -> String {
            var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
            guard fcntl(descriptor, F_GETPATH, &buffer) == 0,
                  let path = String(validatingUTF8: buffer) else { throw GitError.unavailable }
            return path
        }
        guard try openedPath(fd) == openedPath(root) + "/" + file.path else { throw GitError.unavailable }
        return try body(fd, info)
    }

    public func workingURL(_ file: GitReviewFile, in snapshot: GitSnapshot) throws -> URL {
        try withWorkingFile(file, in: snapshot) { _, _ in snapshot.root.appendingPathComponent(file.path) }
    }

    private func blob(_ name: String?, in snapshot: GitSnapshot) throws -> Data {
        guard let name else { return Data() }
        return try reviewRead(snapshot, ["cat-file", "blob", name])
    }

    public func reviewDiff(_ file: GitReviewFile, in snapshot: GitSnapshot) throws -> [TextDiffLine] {
        guard file.scope != .conflict else { throw GitError.invalidStatus }
        let before = try blob(file.before, in: snapshot)
        let after: Data
        if file.scope == .revision || file.scope == .staged {
            after = try blob(file.after, in: snapshot)
        } else if file.status == "D" {
            after = Data()
        } else {
            after = try withWorkingFile(file, in: snapshot) { fd, info in
                guard info.st_size <= 2 * 1024 * 1024 else { throw FileComparisonError.textTooLarge }
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
                let data = try handle.read(upToCount: Int(info.st_size) + 1) ?? Data()
                guard data.count == info.st_size else { throw GitError.unavailable }
                return data
            }
        }
        return try FileComparison.gitDiff(before, after)
    }

    public func reviewConflict(_ file: GitReviewFile, in snapshot: GitSnapshot) throws -> [GitConflictLine] {
        guard file.scope == .conflict else { throw GitError.invalidStatus }
        let base = try blob(file.before, in: snapshot)
        let ours = try FileComparison.gitDiff(base, blob(file.after, in: snapshot))
        let theirs = try FileComparison.gitDiff(base, blob(file.theirs, in: snapshot))
        var rows = [GitConflictLine]()
        var i = 0, j = 0
        // Walk both edit scripts in lockstep on the common ancestor. Insertions
        // consume no base line and must not shift later unchanged lines.
        while i < ours.count || j < theirs.count {
            try Task.checkCancellation()
            let a = i < ours.count ? ours[i] : nil, b = j < theirs.count ? theirs[j] : nil
            let insert = a?.kind == .inserted || b?.kind == .inserted
            let left = insert && a?.kind != .inserted ? nil : a
            let right = insert && b?.kind != .inserted ? nil : b
            rows.append(.init(base: left?.left ?? right?.left, ours: left?.right, theirs: right?.right))
            if left != nil { i += 1 }
            if right != nil { j += 1 }
        }
        return rows
    }

    public func blame(_ file: GitReviewFile, in snapshot: GitSnapshot) throws -> [GitBlameLine] {
        let revision = file.revision ?? snapshot.oid
        guard revision != "(initial)" else { throw GitError.unavailable }
        let data = try reviewRead(snapshot, ["blame", "--no-textconv", "--line-porcelain", revision, "--", file.path])
        guard !data.contains(0) else { throw FileComparisonError.invalidText }
        var rows = [GitBlameLine](), oid: String?, author: String?
        for line in data.split(separator: 10) {
            try Task.checkCancellation()
            if oid == nil {
                guard let id = line.split(separator: 32, maxSplits: 1).first else { throw GitError.invalidStatus }
                oid = try blobID(id)
            } else if line.starts(with: "author ".utf8) {
                author = String(decoding: line.dropFirst(7).prefix(512), as: UTF8.self)
            } else if line.first == 9 {
                guard let id = oid, let name = author, let text = String(data: line.dropFirst(), encoding: .utf8),
                      rows.count < 50_000, line.count <= 16_385 else { throw GitError.invalidStatus }
                rows.append(.init(oid: id, author: name, text: text))
                oid = nil
                author = nil
            }
        }
        guard oid == nil else { throw GitError.invalidStatus }
        return rows
    }
}
