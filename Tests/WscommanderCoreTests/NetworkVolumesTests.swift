import Foundation
import XCTest
import WscommanderCore

final class NetworkVolumesTests: XCTestCase {
    func testAddressParsingAndNormalization() throws {
        XCTAssertEqual(try NetworkServerAddress("server").url.absoluteString, "smb://server")
        XCTAssertEqual(try NetworkServerAddress("server/share").url.absoluteString, "smb://server/share")
        let explicit = try NetworkServerAddress("smb://user@server/share")
        XCTAssertEqual(explicit.url.absoluteString, "smb://user@server/share")
        XCTAssertEqual(try NetworkServerAddress("afp://server/volume").url.scheme, "afp")
        XCTAssertEqual(try NetworkServerAddress("nfs://server/path").url.scheme, "nfs")
        XCTAssertEqual(try NetworkServerAddress("https://server:8443/dav").url.port, 8443)
        XCTAssertEqual(try NetworkServerAddress("[2001:db8::1]:445/share").url.host, "2001:db8::1")
        XCTAssertEqual(try NetworkServerAddress("smb://user:secret@server/share").url.password, nil)
        XCTAssertTrue(try NetworkServerAddress("smb://user:secret@server/share").passwordWasIgnored)
        for input in ["", "http:///resource", "ftp://server/path", "vnc://server", "://bad"] {
            XCTAssertThrowsError(try NetworkServerAddress(input), "Accepted invalid input: \(input)")
        }
    }

    func testRecentServersRoundTripDedupAndCap() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = RecentServersStore(fileURL: directory.appendingPathComponent("recent.json"))
        let first = try NetworkServerAddress("smb://user:secret@host/share")
        try store.record(first)
        try store.record(try NetworkServerAddress("server2/share"))
        try store.record(try NetworkServerAddress("smb://user@host/share"))
        var loaded = try store.load()
        XCTAssertEqual(loaded.count, 2)
        XCTAssertEqual(loaded.first?.url.host, "host")
        XCTAssertNil(loaded.first?.url.password)
        for index in 0..<25 { try store.record(try NetworkServerAddress("server\(index)/share")) }
        loaded = try store.load()
        XCTAssertEqual(loaded.count, RecentServersStore.maximumCount)
        XCTAssertEqual(loaded.first?.url.host, "server24")
    }

    func testRecentServersMalformedFileThrowsWithoutOverwrite() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("recent.json")
        let bytes = Data("not json".utf8)
        try bytes.write(to: file)
        XCTAssertThrowsError(try RecentServersStore(fileURL: file).record(NetworkServerAddress("server")))
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    func testRecentServersUnknownVersionThrowsWithoutOverwrite() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("recent.json")
        let bytes = Data(#"{"version":99,"addresses":[]}"#.utf8)
        try bytes.write(to: file)
        XCTAssertThrowsError(try RecentServersStore(fileURL: file).record(NetworkServerAddress("server"))) { error in
            guard case NetworkVolumeError.unsupportedRecentServersVersion(99) = error else {
                return XCTFail("Expected unsupported-version error, got \(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    func testMountedNetworkVolumesExcludeLocalVolumes() {
        XCTAssertTrue(NetworkVolumeMounter.mountedNetworkVolumes().allSatisfy { info in
            (try? info.url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == false
        })
    }

    func testMountFailsWithoutUserInterface() async {
        let mounter = NetworkVolumeMounter()
        do {
            _ = try await withThrowingTaskGroup(of: [URL].self) { group in
                group.addTask { try await mounter.mount(NetworkServerAddress("smb://127.0.0.1:1/nonexistent"), allowUserInteraction: false) }
                group.addTask {
                    try await Task.sleep(for: .seconds(15))
                    throw NetworkVolumeError.mountFailed(code: -9999)
                }
                defer { group.cancelAll() }
                return try await group.next()!
            }
            XCTFail("Mount unexpectedly succeeded")
        } catch let error as NetworkVolumeError {
            switch error {
            case .hostUnreachable(let code), .notFound(let code), .authenticationFailed(let code), .mountFailed(let code), .cancelled(let code):
                print("NetFS refused loopback mount with mapped code \(code)")
                XCTAssertNotEqual(code, -9999, "NetFS request exceeded the 15-second deadline")
            default:
                XCTFail("Unexpected network volume error: \(error)")
            }
        } catch {
            XCTFail("Unexpected mount error: \(error)")
        }
    }

    func testCancellingMountDoesNotHang() async throws {
        let mounter = NetworkVolumeMounter()
        let task = Task { try await mounter.mount(NetworkServerAddress("smb://192.0.2.1/share"), allowUserInteraction: false) }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        do {
            _ = try await withThrowingTaskGroup(of: [URL].self) { group in
                group.addTask { try await task.value }
                group.addTask {
                    try await Task.sleep(for: .seconds(15))
                    throw NetworkVolumeError.mountFailed(code: -9999)
                }
                defer { group.cancelAll() }
                return try await group.next()!
            }
            XCTFail("Cancelled mount unexpectedly succeeded")
        } catch let error as NetworkVolumeError {
            if case .cancelled = error { return }
            if case .mountFailed = error { XCTFail("Mount cancellation timed out") }
        } catch {
            // NetFS may report a platform-specific cancellation status.
        }
    }
}
