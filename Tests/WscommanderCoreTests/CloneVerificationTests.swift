import Darwin
import Foundation
import XCTest
import WscommanderCore

private struct CloneDisabledCapabilities: FileSystemCapabilities {
    private let darwin = DarwinFileSystemCapabilities()
    func volumeIdentifier(for url: URL) throws -> UInt64 { try darwin.volumeIdentifier(for: url) }
    func cloneFile(from source: URL, to destination: URL) throws -> Bool { false }
    func isCaseSensitive(at url: URL) -> Bool { darwin.isCaseSensitive(at: url) }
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

final class CloneVerificationTests: XCTestCase {
    func testAPFSCloneAndForcedStreamingShareBlockFlags() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("clone-verification-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceDirectory = root.appendingPathComponent("source", isDirectory: true)
        let cloneDirectory = root.appendingPathComponent("clone", isDirectory: true)
        let streamDirectory = root.appendingPathComponent("stream", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cloneDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: streamDirectory, withIntermediateDirectories: true)
        let source = sourceDirectory.appendingPathComponent("fixture.bin")
        try Data((0..<4096).map { UInt8($0 % 251) }).write(to: source)
        var fsInfo = statfs()
        guard statfs(root.path, &fsInfo) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "statfs failed for \(root.path)"]) }
        let filesystemTypeSize = MemoryLayout.size(ofValue: fsInfo.f_fstypename)
        let filesystemType = withUnsafePointer(to: &fsInfo.f_fstypename) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: filesystemTypeSize) { String(cString: $0) }
        }
        guard filesystemType == "apfs" else { throw XCTSkip("Clone block sharing is APFS-specific; fixture volume is \(filesystemType).") }

        let cloneReport = await LocalFileOperations().perform(.copy(sources: [source], destinationDirectory: cloneDirectory), resolveConflict: { _ in .replace }, progress: { _ in })
        let streamReport = await LocalFileOperations(capabilities: CloneDisabledCapabilities()).perform(.copy(sources: [source], destinationDirectory: streamDirectory), resolveConflict: { _ in .replace }, progress: { _ in })
        XCTAssertEqual(cloneReport.items.map(\.outcome), [.completed])
        XCTAssertEqual(streamReport.items.map(\.outcome), [.completed])
        let clone = cloneDirectory.appendingPathComponent(source.lastPathComponent)
        let streamed = streamDirectory.appendingPathComponent(source.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: clone), try Data(contentsOf: source))
        XCTAssertEqual(try Data(contentsOf: streamed), try Data(contentsOf: source))
        XCTAssertTrue(try hasSharedBlocks(clone), "Default Darwin copy should use an APFS clone")
        XCTAssertFalse(try hasSharedBlocks(streamed), "Forced streaming copy must not share blocks")
    }
}
