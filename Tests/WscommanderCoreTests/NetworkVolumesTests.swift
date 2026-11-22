import Foundation
import XCTest
@testable import WscommanderCore

final class NetworkVolumesTests: XCTestCase {
    func testNetFSUsesServerOnlyAddressesForNativeShareSelection() throws {
        for address in ["smb://nas.example/", "afp://account@nas.example:1548/"] {
            let input = try NetworkServerAddress(address)
            XCTAssertEqual(input.netFSMountURL.absoluteString, String(address.dropLast()))
            XCTAssertEqual(input.url.absoluteString, address)
        }
        for address in ["smb://nas.example", "smb://nas.example/Shared%20Files", "afp://nas.example/Photos",
                        "nfs://nas.example/", "nfs://nas.example/export", "https://nas.example/dav", "https://nas.example/"] {
            let input = try NetworkServerAddress(address)
            XCTAssertEqual(input.netFSMountURL, input.url)
        }
        let sanitized = try NetworkServerAddress("smb://account:password@nas.example/")
        XCTAssertEqual(sanitized.netFSMountURL.absoluteString, "smb://account@nas.example")
    }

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
        for input in ["", "http:///resource", "vnc://server", "://bad"] {
            XCTAssertThrowsError(try NetworkServerAddress(input), "Accepted invalid input: \(input)")
        }
        XCTAssertEqual(try NetworkServerAddress("ftp://server/path").url.scheme, "ftp")
        XCTAssertEqual(try NetworkServerAddress("sftp://host:65535").url.port, 65535)
        XCTAssertThrowsError(try NetworkServerAddress("sftp://host:65536"))
        XCTAssertThrowsError(try NetworkServerAddress("ftp://host:65536"))
    }

    func testBonjourAddressFormattingAndAddressParsing() throws {
        XCTAssertEqual(
            BonjourAddressFormatter.url(for: .smb, host: "192.168.0.128%en0", port: 445)?.absoluteString,
            "smb://192.168.0.128/"
        )
        XCTAssertEqual(
            BonjourAddressFormatter.url(for: .smb, host: "fe80::1%en0", port: 445)?.absoluteString,
            "smb://[fe80::1%25en0]/"
        )
        XCTAssertEqual(
            BonjourAddressFormatter.url(for: .smb, host: "nas920.local.", port: 445)?.absoluteString,
            "smb://nas920.local/"
        )
        XCTAssertEqual(
            BonjourAddressFormatter.url(for: .smb, host: "nas%920.local.", port: 445)?.absoluteString,
            "smb://nas%25920.local/"
        )
        XCTAssertEqual(
            BonjourAddressFormatter.url(for: .smb, host: "nas920.local.", port: 1445)?.absoluteString,
            "smb://nas920.local:1445/"
        )
        XCTAssertEqual(
            BonjourAddressFormatter.url(for: .sftp, host: "m5air.local.", port: 22)?.absoluteString,
            "sftp://m5air.local"
        )
        XCTAssertEqual(try NetworkServerAddress("192.168.0.128").url.absoluteString, "smb://192.168.0.128")
        XCTAssertEqual(try NetworkServerAddress("  nas920.local  ").url.host, "nas920.local")
        XCTAssertEqual(try NetworkServerAddress("2001:db8::1").url.absoluteString, "smb://[2001:db8::1]")
        XCTAssertEqual(try NetworkServerAddress("smb://192.168.0.128%25en0/").url.absoluteString,
                       "smb://192.168.0.128/")
    }

    func testBonjourFriendlyLabelsPreferenceAndSSHDeDuplication() {
        let services: Set<BonjourServerProtocol> = [.ftp, .ssh, .sftp, .webdav, .webdavs, .afp, .smb]
        XCTAssertEqual(BonjourServerProtocol.preferredServices(in: services).map(\.displayName),
                       ["SMB", "AFP", "WebDAV (HTTPS)", "WebDAV", "SFTP", "FTP"])
    }

    func testNearbyLocalComputerIsMarkedAndSortedLast() {
        var state = NearbyServersState()
        state.apply([
            BonjourServiceRecord(name: "Kristijan-M5", type: .smb),
            BonjourServiceRecord(name: "nas920", type: .smb),
            BonjourServiceRecord(name: "m5air", type: .sftp)
        ])
        let servers = state.servers(computerName: "Kristijan M5")
        XCTAssertEqual(servers.map(\.name), ["m5air", "nas920", "Kristijan-M5"])
        XCTAssertEqual(servers.map(\.isLocalComputer), [false, false, true])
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

    func testMountedVolumeLabelUsesTheServerAndProtocolWithoutCredentials() {
        XCTAssertEqual(NetworkVolumeMounter.networkVolumeLabel(filesystemType: "smbfs",
            source: "//account:password@Kristijan-m5._smb._tcp.local./Downloads"), "Kristijan-m5 SMB")
        XCTAssertEqual(NetworkVolumeMounter.networkVolumeLabel(filesystemType: "afpfs",
            source: "afp://user@Mac.local/Home"), "Mac AFP")
        XCTAssertEqual(NetworkVolumeMounter.networkVolumeLabel(filesystemType: "nfs",
            source: "nas.example:/exports/shared"), "nas.example NFS")
        XCTAssertEqual(NetworkVolumeMounter.networkVolumeLabel(filesystemType: "nfs",
            source: "2001:db8::1:/exports/shared"), "[2001:db8::1] NFS")
        XCTAssertEqual(NetworkVolumeMounter.networkVolumeLabel(filesystemType: "webdav",
            source: "https://storage.example/dav"), "storage.example WebDAV")
        XCTAssertEqual(NetworkVolumeMounter.networkVolumeLabel(filesystemType: "smbfs",
            source: ""), "SMB")
        XCTAssertNil(NetworkVolumeMounter.networkVolumeLabel(filesystemType: "apfs",
            source: "/dev/disk3s1"))
    }

    func testMountedServerURLKeepsSharePathWithoutCredentials() {
        XCTAssertEqual(NetworkVolumeMounter.networkServerURL(filesystemType: "smbfs",
            source: "//account:password@server.example/Shared%20Folder?secret=value#fragment")?.absoluteString,
            "smb://server.example/Shared%20Folder")
        XCTAssertEqual(NetworkVolumeMounter.networkServerURL(filesystemType: "nfs",
            source: "2001:db8::1:/exports/shared")?.absoluteString, "nfs://[2001:db8::1]/exports/shared")
    }

    func testFindEnclosingMountUsesPathComponentsAndPrefersDeepestMount() {
        func mount(_ path: String, isLocal: Bool) -> MountedVolume {
            MountedVolume(url: URL(fileURLWithPath: path, isDirectory: true), isLocal: isLocal,
                          isBrowsable: true, availableCapacity: nil, networkVolume: nil, networkLabel: nil)
        }
        let root = mount("/", isLocal: true)
        let share = mount("/Volumes/Home", isLocal: false)
        let nested = mount("/Volumes/Home/local", isLocal: true)
        let volumes = [root, nested, share]
        XCTAssertEqual(MountedVolume.containing(URL(fileURLWithPath: "/Volumes/Home/Documents"), among: volumes)?.url, share.url)
        XCTAssertEqual(MountedVolume.containing(URL(fileURLWithPath: "/Volumes/Home Backup"), among: volumes)?.url, root.url)
        XCTAssertEqual(MountedVolume.containing(URL(fileURLWithPath: "/Volumes/Home/local/pictures"), among: volumes)?.url, nested.url)
    }

    func testVolumesListingDecoratesTheMountWithoutChangingItsNameOrLocation() async throws {
        let volumes = URL(fileURLWithPath: "/Volumes", isDirectory: true)
        let downloads = volumes.appendingPathComponent("Downloads", isDirectory: true)
        let provider = LocalPaneLocationProvider(listing: VolumeListFixture()) {
            [downloads.path: "Kristijan-m5 SMB"]
        }
        let listing = try await provider.list(.local(volumes))
        XCTAssertEqual(listing.entries.map(\.name), ["Downloads", "Downloads Backup"])
        XCTAssertEqual(listing.entries.map(\.displayName), ["Downloads (Kristijan-m5 SMB)", "Downloads Backup"])
        let share = try XCTUnwrap(listing.entries.first)
        XCTAssertEqual(share.id, .local(downloads.path))
        XCTAssertEqual(share.reference, .local(downloads))
        XCTAssertEqual(provider.childLocation(for: share, in: .local(volumes)), .local(downloads))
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

private struct VolumeListFixture: DirectoryListing {
    func list(_ directory: URL) async throws -> [FileEntry] {
        ["Downloads", "Downloads Backup"].map { name in
            FileEntry(url: directory.appendingPathComponent(name, isDirectory: true),
                      name: name, isDirectory: true, size: 0, modifiedAt: nil)
        }
    }
}
