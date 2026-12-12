import CryptoKit
import Darwin
import Foundation

public enum GitBadge: Int, Sendable {
    case ignored, untracked, staged, modified, conflict
}

public struct GitBranch: Sendable, Equatable {
    public let name: String
    public let remote: Bool
    public let checkedOut: Bool
    let oid: String
}

public struct GitSnapshot: Sendable, Equatable {
    public let root: URL
    public let branch: String?
    public let oid: String
    public let ahead: Int?
    public let behind: Int?
    public let changes: Int
    public let badges: [String: GitBadge]
    public let canSwitch: Bool
    let identity: ino_t
    let device: dev_t
    let directory: URL
    let insideIgnoredDirectory: Bool
    // Confirmation covers every porcelain record, even paths outside the pane's projection.
    private let statusDigest: SHA256.Digest

    public func badge(for name: String) -> GitBadge? {
        guard name != ".." else { return nil }
        return badges[name] ?? (insideIgnoredDirectory ? .ignored : nil)
    }

    // Porcelain v2 -z uses unquoted paths (including whitespace and newlines).
    // Only keep the children of the open directory. The counts cover the entire tree.
    static func parse(_ data: Data, root: URL, directory: URL, info: stat, writable: Bool) throws -> Self {
        guard data.last == 0 else { throw GitError.invalidStatus }
        let prefix = Array(directory.pathComponents.dropFirst(root.pathComponents.count))
        var branch: String?, oid: String?, ahead: Int?, behind: Int?
        var changes = 0, conflict = false, ignored = false
        var badges: [String: GitBadge] = [:]

        func project(_ path: Data, _ badge: GitBadge, renameSource: Bool = false) throws {
            // A leading combining mark can form a grapheme with a space or slash.
            // Separate the ASCII delimiters before decoding filename components.
            let components = try path.split(separator: UInt8(ascii: "/")).map { bytes -> String in
                guard let name = String(bytes: bytes, encoding: .utf8) else { throw GitError.invalidStatus }
                return name
            }
            if badge == .ignored, path.last == UInt8(ascii: "/"), prefix.starts(with: components) { ignored = true }
            guard components.starts(with: prefix), components.count > prefix.count else { return }
            let direct = components.count == prefix.count + 1
            // A rename removes the old file, but its enclosing folders have changed.
            if (renameSource && direct) || (badge == .ignored && !direct) { return }
            let name = components[prefix.count]
            if (badges[name]?.rawValue ?? -1) < badge.rawValue { badges[name] = badge }
        }

        var records = data.split(separator: 0, omittingEmptySubsequences: false).dropLast().makeIterator()
        while let bytes = records.next() {
            if bytes.starts(with: "# ".utf8) {
                if bytes.starts(with: "# branch.head ".utf8) { branch = String(bytes: bytes.dropFirst(14), encoding: .utf8) }
                if bytes.starts(with: "# branch.oid ".utf8) { oid = String(bytes: bytes.dropFirst(13), encoding: .utf8) }
                if bytes.starts(with: "# branch.ab ".utf8) {
                    let ab = String(decoding: bytes.dropFirst(12), as: UTF8.self).split(separator: " ")
                    if ab.count == 2 { ahead = Int(ab[0]); behind = Int(ab[1].dropFirst()) }
                }
                continue
            }
            let fields: Int
            switch bytes.first {
            case UInt8(ascii: "1"): fields = 8
            case UInt8(ascii: "2"): fields = 9
            case UInt8(ascii: "u"): fields = 10; conflict = true
            case UInt8(ascii: "?"), UInt8(ascii: "!"): fields = 1
            default: throw GitError.invalidStatus
            }
            let parts = bytes.split(separator: UInt8(ascii: " "), maxSplits: fields, omittingEmptySubsequences: false)
            guard parts.count == fields + 1, let path = parts.last, !path.isEmpty else { throw GitError.invalidStatus }
            let badge: GitBadge
            switch bytes.first {
            case UInt8(ascii: "!"): badge = .ignored
            case UInt8(ascii: "?"): badge = .untracked
            case UInt8(ascii: "u"): badge = .conflict
            default:
                guard parts[1].count == 2 else { throw GitError.invalidStatus }
                badge = parts[1].last == UInt8(ascii: ".") ? .staged : .modified
            }
            if badge != .ignored { changes += 1 }
            try project(path, badge)
            if bytes.first == UInt8(ascii: "2") {
                guard let source = records.next(), !source.isEmpty else { throw GitError.invalidStatus }
                if parts[8].first == UInt8(ascii: "R") {
                    try project(source, parts[1].first == UInt8(ascii: "R") ? .staged : .modified, renameSource: true)
                }
            }
        }
        guard let branch, let oid, !branch.isEmpty, !oid.isEmpty else { throw GitError.invalidStatus }
        return Self(root: root, branch: branch == "(detached)" ? nil : branch, oid: oid,
                    ahead: ahead, behind: behind, changes: changes, badges: badges,
                    canSwitch: writable && !conflict && oid != "(initial)", identity: info.st_ino,
                    device: info.st_dev, directory: directory, insideIgnoredDirectory: ignored,
                    statusDigest: SHA256.hash(data: data))
    }
}

public enum GitError: Error {
    case unavailable, invalidStatus, unsafeSwitch, switchFailed, stashMayExist
}

/// Serialized off the main actor, including revalidation and the entire user-confirmed switch.
/// Only explicitly discovered work trees are passed to Git. Never run through a shell.
public actor GitRepository {
    public static let shared = GitRepository()

    public func inspect(_ directory: URL) throws -> GitSnapshot? {
        guard directory.isFileURL else { return nil }
        let folder = directory.resolvingSymlinksInPath()
        var volume = statfs()
        guard statfs(folder.path, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0 else { return nil }
        var root = folder
        var info = stat()
        while root.path != "/" {
            try Task.checkCancellation()
            if root.lastPathComponent == ".git" { return nil }
            if lstat(root.appendingPathComponent(".git").path, &info) == 0 {
                guard sameVolume(root, folder) else { return nil }
                let kind = info.st_mode & S_IFMT
                guard kind == S_IFDIR || kind == S_IFREG else { return nil }
                let data = try git(root, ["status", "--porcelain=v2", "-z", "-b", "--ahead-behind",
                                           "--untracked-files=all", "--ignored=matching", "--ignore-submodules=dirty"])
                return try GitSnapshot.parse(data, root: root, directory: folder, info: info, writable: kind == S_IFDIR)
            }
            guard errno == ENOENT else { return nil }
            root.deleteLastPathComponent()
        }
        return nil
    }

    private func sameVolume(_ lhs: URL, _ rhs: URL) -> Bool {
        var a = stat(), b = stat()
        return stat(lhs.path, &a) == 0 && stat(rhs.path, &b) == 0 && a.st_dev == b.st_dev
    }

    public func branches(in snapshot: GitSnapshot) throws -> [GitBranch] {
        // Emit a flag rather than an arbitrary (possibly multi-line) worktree path.
        let format = "%(refname)%00%(objectname)%00%(symref)%00%(if)%(worktreepath)%(then)1%(end)"
        let data = try git(snapshot.root, ["for-each-ref", "--format=" + format, "refs/heads", "refs/remotes"])
        return data.split(separator: 10).compactMap { bytes in
            guard let line = String(bytes: bytes, encoding: .utf8) else { return nil }
            let parts = line.split(separator: "\0", omittingEmptySubsequences: false)
            guard parts.count == 4, parts[2].isEmpty else { return nil }
            let remote = parts[0].hasPrefix("refs/remotes/")
            let name = String(parts[0].dropFirst(remote ? 13 : 11))
            guard !name.isEmpty, !name.hasPrefix("-"), name != "@", name != "HEAD" else { return nil }
            return GitBranch(name: name, remote: remote, checkedOut: parts[3] == "1", oid: String(parts[1]))
        }
    }

    public func switchBranch(_ branch: GitBranch, in expected: GitSnapshot, stash: Bool,
                             admission: OperationAdmissionOrder) throws {
        let root = expected.root
        let claim = UUID()
        guard admission.startForeground(claim, scope: .init([.local(root)])) == .started else {
            throw GitError.unsafeSwitch
        }
        defer { admission.release(claim) }
        guard expected.canSwitch, !branch.checkedOut, expected.changes == 0 || stash,
              try inspect(expected.directory) == expected,
              ProtectedLocations().refusal(for: root.path) == nil else { throw GitError.unsafeSwitch }
        let available = try branches(in: expected)
        guard available.contains(branch) else { throw GitError.unsafeSwitch }
        let metadata = root.appendingPathComponent(".git")
        for marker in ["MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "BISECT_START", "sequencer",
                       "rebase-apply", "rebase-merge", "index.lock", "commondir"] {
            var info = stat()
            guard lstat(metadata.appendingPathComponent(marker).path, &info) != 0, errno == ENOENT else {
                throw GitError.unsafeSwitch
            }
        }
        let keys = try git(root, ["config", "--list", "--name-only", "-z"])
        guard !keys.split(separator: 0).contains(where: {
            let key = String(decoding: $0, as: UTF8.self).lowercased()
            return key.hasPrefix("filter.") || key.hasPrefix("hook.") || key == "core.worktree" || key == "core.sparsecheckout"
                || key == "extensions.partialclone" || key.hasSuffix(".promisor")
        }) else { throw GitError.unsafeSwitch }
        // Hidden index changes and submodules cannot be protected by a normal stash.
        let index = try git(root, ["ls-files", "-v", "--stage", "-z"])
        guard index.split(separator: 0).allSatisfy({ $0.starts(with: "H ".utf8) && !$0.starts(with: "H 160000 ".utf8) }) else {
            throw GitError.unsafeSwitch
        }
        var args = ["switch", "--no-guess", "--no-overwrite-ignore", "--no-recurse-submodules"]
        if branch.remote {
            let local = String(branch.name.drop(while: { $0 != "/" }).dropFirst())
            guard !local.isEmpty, !local.hasPrefix("-"), local != "HEAD", local != "@",
                  !available.contains(where: { !$0.remote && $0.name == local }) else {
                throw GitError.unsafeSwitch
            }
            args += ["--track", "-c", local, "--", "refs/remotes/" + branch.name]
        } else {
            guard branch.name != expected.branch else { throw GitError.unsafeSwitch }
            args += ["--", branch.name]
        }
        if expected.changes > 0 {
            try protectIgnoredFiles(root, index: index, head: expected.oid, target: branch.oid)
            guard try inspect(expected.directory) == expected else { throw GitError.unsafeSwitch }
        }
        do {
            if expected.changes > 0 {
                _ = try git(root, ["stash", "push", "--include-untracked"], writing: true)
            }
            guard let current = try inspect(root), current.changes == 0, current.canSwitch,
                  current.identity == expected.identity, current.device == expected.device,
                  current.oid == expected.oid, current.branch == expected.branch,
                  try branches(in: current).contains(branch) else { throw GitError.unsafeSwitch }
            _ = try git(root, args, writing: true)
        } catch {
            throw expected.changes > 0 ? GitError.stashMayExist : GitError.switchFailed
        }
    }

    // Stash resets the index and work tree to HEAD. Unlike switch --no-overwrite-ignore,
    // that reset can remove an ignored file under a directory replacing a tracked file.
    // Check both kinds of file/directory collision before stash creates any refs or writes.
    private func protectIgnoredFiles(_ root: URL, index: Data, head: String, target: String) throws {
        let ignored = try git(root, ["ls-files", "--others", "--ignored", "--exclude-standard", "-z"])
        guard !ignored.isEmpty else { return }
        func components(_ path: Data) throws -> [String] {
            try path.split(separator: UInt8(ascii: "/")).map {
                guard let name = String(bytes: $0, encoding: .utf8) else { throw GitError.unsafeSwitch }
                return name.lowercased()
            }
        }
        var files = Set<[String]>(), parents = Set<[String]>()
        for path in ignored.split(separator: 0) {
            var names = try components(path)
            files.insert(names)
            while names.count > 1 {
                names.removeLast()
                if !parents.insert(names).inserted { break }
            }
        }
        func check(_ path: Data) throws {
            var names = try components(path)
            guard !parents.contains(names) else { throw GitError.unsafeSwitch }
            while !names.isEmpty {
                guard !files.contains(names) else { throw GitError.unsafeSwitch }
                names.removeLast()
            }
        }
        for entry in index.split(separator: 0) {
            guard let tab = entry.firstIndex(of: 9) else { throw GitError.unsafeSwitch }
            try check(entry[entry.index(after: tab)...])
        }
        for oid in Set([head, target]) {
            let paths = try git(root, ["ls-tree", "-r", "--name-only", "-z", oid])
            for path in paths.split(separator: 0) { try check(path) }
        }
    }

    // Use the real Apple tool, not the /usr/bin/git installer shim. Disable optional writes,
    // prompts, external protocols and repository hooks. The sandbox is mandatory: even an
    // unknown filter driver in an included config cannot run arbitrary code on navigation.
    private func git(_ root: URL, _ arguments: [String], writing: Bool = false) throws -> Data {
        guard let executable = ["/Library/Developer/CommandLineTools/usr/bin/git",
                                "/Applications/Xcode.app/Contents/Developer/usr/bin/git"]
            .first(where: FileManager.default.isExecutableFile(atPath:)) else { throw GitError.unavailable }
        // Foundation can shorten /private/var to /var. Seatbelt compares the physical
        // path, so use the kernel spelling for the write boundary.
        var physical = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard realpath(root.path, &physical) != nil else { throw GitError.unavailable }
        let profile = """
        (version 1)
        (allow default)
        (deny network*)
        (deny process-exec)
        (allow process-exec (literal (param "GIT")))
        (deny file-write*)
        (allow file-write* (literal "/dev/null"))
        """ + (writing ? "(allow file-write* (subpath (param \"ROOT\")))" : "(deny process-fork)")
        let bin = (executable as NSString).deletingLastPathComponent
        let args = ["-i", "PATH=\(bin):/usr/bin:/bin", "GIT_EXEC_PATH=\(bin)", "HOME=/var/empty", "LC_ALL=C",
                    "GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=/dev/null", "GIT_TERMINAL_PROMPT=0",
                    "GIT_OPTIONAL_LOCKS=0", "GIT_ALLOW_PROTOCOL=", "GIT_NO_LAZY_FETCH=1",
                    "/usr/bin/sandbox-exec", "-D", "GIT=\(executable)", "-D", "ROOT=\(String(cString: physical))", "-p", profile,
                    executable, "--no-pager", "--git-dir=.git", "--work-tree=.", "-c", "core.hooksPath=/dev/null",
                    "-c", "core.fsmonitor=false", "-c", "submodule.recurse=false", "-c", "checkout.workers=1",
                    "-c", "maintenance.auto=false", "-c", "gc.auto=0"]
        let result = try ProcessGroupRunner.runCaptured(executable: "/usr/bin/env", arguments: args + arguments,
                                                        workingDirectory: root, timeout: writing ? nil : 10,
                                                        outputLimit: 16 * 1024 * 1024, errorLimit: 8192)
        guard result.exitStatus == 0, !result.timedOut, !result.outputTruncated else { throw GitError.unavailable }
        return result.standardOutput
    }
}
