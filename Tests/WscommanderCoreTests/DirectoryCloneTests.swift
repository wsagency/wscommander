import Darwin
import Foundation
import XCTest
import WscommanderCore

final class DirectoryCloneTests: XCTestCase {
    func testDirectoryCopyOnAPFSClonesTreeAndPreservesSymlinks() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("directory-clone-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        let destinationDirectory = root.appendingPathComponent("destination", isDirectory: true)
        let nested = source.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        let contents = Data((0..<64 * 1024).map { UInt8($0 % 251) })
        let sourceFile = nested.appendingPathComponent("payload.bin")
        try contents.write(to: sourceFile)
        let sourceLink = source.appendingPathComponent("shortcut")
        try FileManager.default.createSymbolicLink(atPath: sourceLink.path, withDestinationPath: "nested/payload.bin")

        var volumeInfo = statfs()
        guard statfs(root.path, &volumeInfo) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "statfs failed"]) }
        let filesystemTypeSize = MemoryLayout.size(ofValue: volumeInfo.f_fstypename)
        let filesystemType = withUnsafePointer(to: &volumeInfo.f_fstypename) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: filesystemTypeSize) { String(cString: $0) }
        }
        guard filesystemType == "apfs" else { throw XCTSkip("Directory clone sharing is APFS-specific; fixture volume is \(filesystemType).") }

        let xattrName = "com.wscommander.directory-clone-test"
        let xattrValue = Data("clone metadata".utf8)
        for url in [source, sourceFile] {
            let result = xattrValue.withUnsafeBytes { value in
                url.withUnsafeFileSystemRepresentation { path -> Int32 in
                    guard let path else { return -1 }
                    return xattrName.withCString { Darwin.setxattr(path, $0, value.baseAddress, value.count, 0, 0) }
                }
            }
            XCTAssertEqual(result, 0)
        }

        let progress = ProgressRecorder()
        let cloneCalls = DirectoryCloneRecorder()
        let report = await LocalFileOperations(capabilities: DirectoryCloneRecordingCapabilities(recorder: cloneCalls)).perform(
            .copy(sources: [source], destinationDirectory: destinationDirectory),
            resolveConflict: { _ in .replace },
            progress: { progress.record($0) }
        )

        let copied = destinationDirectory.appendingPathComponent("source", isDirectory: true)
        let copiedFile = copied.appendingPathComponent("nested/payload.bin")
        let copiedLink = copied.appendingPathComponent("shortcut")
        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(try Data(contentsOf: copiedFile), contents)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: copiedLink.path), "nested/payload.bin")
        var linkInfo = stat()
        XCTAssertEqual(lstat(copiedLink.path, &linkInfo), 0)
        XCTAssertEqual(linkInfo.st_mode & mode_t(S_IFMT), mode_t(S_IFLNK))
        XCTAssertTrue(try hasSharedBlocks(copiedFile))
        XCTAssertEqual(try readExtendedAttribute(copied, name: xattrName), xattrValue)
        XCTAssertEqual(try readExtendedAttribute(copiedFile, name: xattrName), xattrValue)
        XCTAssertEqual(progress.last?.completedItems, 1)
        XCTAssertEqual(progress.last?.totalItems, 1)
        XCTAssertEqual(cloneCalls.sources, [source])
    }

    func testDirectoryCopyOntoExistingDirectoryMergesWithoutDirectoryClone() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("directory-copy-merge-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("incoming", isDirectory: true)
        let destinationDirectory = root.appendingPathComponent("destination", isDirectory: true)
        let existing = destinationDirectory.appendingPathComponent("incoming", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true)
        try Data("new".utf8).write(to: source.appendingPathComponent("new.txt"))
        let previous = Data("keep original".utf8)
        try previous.write(to: existing.appendingPathComponent("old.txt"))

        // A directory clone would throw here; merging must not attempt one over an existing directory.
        let report = await LocalFileOperations(capabilities: FailingDirectoryCloneCapabilities()).perform(
            .copy(sources: [source], destinationDirectory: destinationDirectory),
            resolveConflict: { _ in .cancelRemaining },
            progress: { _ in }
        )

        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(try Data(contentsOf: existing.appendingPathComponent("old.txt")), previous)
        XCTAssertEqual(try Data(contentsOf: existing.appendingPathComponent("new.txt")), Data("new".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destinationDirectory.path), ["incoming"])
    }

    func testCancellationBeforeDirectoryCopyLeavesNoOutput() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("directory-copy-cancel-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        let destinationDirectory = root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        try Data("source payload".utf8).write(to: source.appendingPathComponent("payload.txt"))

        let gate = AsyncStream<Void>.makeStream()
        let started = StartRecorder()
        let task = Task {
            started.markStarted()
            for await _ in gate.stream { break }
            return await LocalFileOperations().perform(
                .copy(sources: [source], destinationDirectory: destinationDirectory),
                resolveConflict: { _ in .replace },
                progress: { _ in }
            )
        }
        while !started.hasStarted { await Task.yield() }
        task.cancel()
        gate.continuation.yield(())
        gate.continuation.finish()
        let report = await task.value

        XCTAssertTrue(report.wasCancelled)
        XCTAssertEqual(report.items.map(\.outcome), [.cancelled])
        XCTAssertFalse(FileManager.default.fileExists(atPath: destinationDirectory.appendingPathComponent("source").path))
    }
}
private func readExtendedAttribute(_ url: URL, name: String) throws -> Data {
    let size = url.withUnsafeFileSystemRepresentation { path -> Int in
        guard let path else { return -1 }
        return name.withCString { Darwin.getxattr(path, $0, nil, 0, 0, 0) }
    }
    guard size >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "getxattr failed for \(url.path)"]) }
    var value = Data(count: size)
    let readCount = value.withUnsafeMutableBytes { buffer in
        url.withUnsafeFileSystemRepresentation { path -> Int in
            guard let path else { return -1 }
            return name.withCString { Darwin.getxattr(path, $0, buffer.baseAddress, buffer.count, 0, 0) }
        }
    }
    guard readCount == size else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "getxattr read failed for \(url.path)"]) }
    return value
}

private func hasSharedBlocks(_ url: URL) throws -> Bool {
    var attributes = attrlist()
    attributes.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
    attributes.forkattr = attrgroup_t(ATTR_CMNEXT_EXT_FLAGS)
    let bufferSize = MemoryLayout<(UInt32, UInt32, UInt32)>.size
    var resultBuffer = (length: UInt32(0), flagsLow: UInt32(0), flagsHigh: UInt32(0))
    let result = url.withUnsafeFileSystemRepresentation { path -> Int32 in
        guard let path else { return -1 }
        return withUnsafeMutablePointer(to: &resultBuffer) { pointer in
            pointer.withMemoryRebound(to: UInt8.self, capacity: bufferSize) { buffer in
                getattrlist(path, &attributes, buffer, bufferSize, UInt32(FSOPT_ATTR_CMN_EXTENDED))
            }
        }
    }
    guard result == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "getattrlist failed for \(url.path)"]) }
    return resultBuffer.flagsLow & UInt32(EF_MAY_SHARE_BLOCKS) != 0
}

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [FileOperationProgress] = []
    var last: FileOperationProgress? {
        lock.lock()
        defer { lock.unlock() }
        return values.last
    }
    func record(_ value: FileOperationProgress) {
        lock.lock()
        values.append(value)
        lock.unlock()
    }
}

private final class StartRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var started = false
    var hasStarted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return started
    }
    func markStarted() {
        lock.lock()
        started = true
        lock.unlock()
    }
}
private struct FailingDirectoryCloneCapabilities: FileSystemCapabilities {
    private let darwin = DarwinFileSystemCapabilities()
    func volumeIdentifier(for url: URL) throws -> UInt64 { try darwin.volumeIdentifier(for: url) }
    func cloneFile(from source: URL, to destination: URL) throws -> Bool {
        if source.hasDirectoryPath { throw NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)) }
        return false
    }
    func isCaseSensitive(at url: URL) -> Bool { darwin.isCaseSensitive(at: url) }
}

private struct DirectoryCloneRecordingCapabilities: FileSystemCapabilities {
    let recorder: DirectoryCloneRecorder
    private let darwin = DarwinFileSystemCapabilities()
    func volumeIdentifier(for url: URL) throws -> UInt64 { try darwin.volumeIdentifier(for: url) }
    func cloneFile(from source: URL, to destination: URL) throws -> Bool {
        recorder.record(source)
        return try darwin.cloneFile(from: source, to: destination)
    }
    func isCaseSensitive(at url: URL) -> Bool { darwin.isCaseSensitive(at: url) }
}

private final class DirectoryCloneRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [URL] = []
    var sources: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
    func record(_ source: URL) {
        lock.lock()
        values.append(source)
        lock.unlock()
    }
}
