import Foundation
import Darwin

/// Resolve each directory relative to a held descriptor. Never follow a user-controlled
/// symlink, chmod a path after publishing, or recursively remove an unexpected object.
struct AnalyticsFile {
    let url: URL

    private func withDirectory<T>(create: Bool, _ body: (Int32, String) throws -> T) throws -> T? {
        var components = url.pathComponents
        guard url.isFileURL, components.first == "/", components.count >= 3,
              components.last == "analytics.json",
              components.allSatisfy({ !$0.utf8.contains(0) && $0 != ".." && $0 != "." }) else {
            throw POSIXError(.EINVAL)
        }
        let name = components.removeLast()
        components.removeFirst()
        // These system aliases are used by NSTemporaryDirectory and the test fixtures.
        if ["tmp", "var", "etc"].contains(components[0]) { components.insert("private", at: 0) }
        let flags = O_DIRECTORY | O_RDONLY | O_CLOEXEC | O_NOFOLLOW
        var folder = Darwin.open("/", flags)
        guard folder >= 0 else { throw error() }
        defer { Darwin.close(folder) }
        for component in components {
            var next = Darwin.openat(folder, component, flags)
            if next < 0 && errno == ENOENT {
                guard create else { return nil }
                guard mkdirat(folder, component, 0o700) == 0 || errno == EEXIST else { throw error() }
                next = Darwin.openat(folder, component, flags)
            }
            guard next >= 0 else { throw error() }
            Darwin.close(folder)
            folder = next
        }
        var info = stat()
        guard fstat(folder, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o022 == 0 else {
            throw POSIXError(.EACCES)
        }
        return try body(folder, name)
    }

    private func error() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    private func regular(_ folder: Int32, _ name: String) throws -> stat? {
        var info = stat()
        guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return nil }
            throw error()
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(), info.st_nlink == 1 else {
            throw POSIXError(.EACCES)
        }
        return info
    }

    func read() throws -> Data? {
        try withDirectory(create: false) { folder, name -> Data? in
            guard let expected = try regular(folder, name) else { return nil }
            let fd = Darwin.openat(folder, name, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
            guard fd >= 0 else { throw error() }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_dev == expected.st_dev, info.st_ino == expected.st_ino,
                  info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { throw POSIXError(.EACCES) }
            return try handle.readToEnd()
        } ?? nil
    }

    func write(_ data: Data) throws {
        try withDirectory(create: true) { folder, name in
            let temporary = ".analytics-" + UUID().uuidString
            let fd = Darwin.openat(folder, temporary, O_WRONLY | O_CLOEXEC | O_NOFOLLOW | O_EXCL | O_CREAT, 0o600)
            guard fd >= 0 else { throw error() }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var published = false
            defer { if !published { unlinkat(folder, temporary, 0) } }
            try handle.write(contentsOf: data)
            var info = stat()
            guard fstat(fd, &info) == 0, let staged = try regular(folder, temporary),
                  staged.st_dev == info.st_dev, staged.st_ino == info.st_ino else { throw POSIXError(.EACCES) }
            _ = try regular(folder, name)
            guard renameat(folder, temporary, folder, name) == 0 else { throw error() }
            published = true
        }
    }

    func reset() throws {
        try withDirectory(create: false) { folder, name in
            guard try regular(folder, name) != nil else { return }
            guard unlinkat(folder, name, 0) == 0 else { throw error() }
        }
    }
}
