import Foundation
import Darwin
import NetFS

public struct NetworkServerAddress: Codable, Equatable, Sendable {
    public let url: URL
    public let passwordWasIgnored: Bool

    public init(_ input: String) throws {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw NetworkVolumeError.invalidAddress }
        let hasScheme = trimmed.range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression) != nil
        let raw = hasScheme ? trimmed : "smb://\(trimmed)"
        guard var components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(),
              ["smb", "afp", "nfs", "http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty else {
            throw NetworkVolumeError.invalidAddress
        }
        let ignoredPassword = components.password != nil
        components.scheme = scheme
        components.password = nil
        guard let normalized = components.url else { throw NetworkVolumeError.invalidAddress }
        self.url = normalized
        self.passwordWasIgnored = ignoredPassword
    }

    public init(url: URL) throws { try self.init(url.absoluteString) }
}

public enum NetworkVolumeError: Error, LocalizedError {
    case invalidAddress
    case authenticationFailed(code: Int32)
    case hostUnreachable(code: Int32)
    case notFound(code: Int32)
    case cancelled(code: Int32)
    case mountFailed(code: Int32)
    case unmountFailed(Error)
    case corruptRecentServers
    case unsupportedRecentServersVersion(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidAddress: return "Enter a valid SMB, AFP, NFS, HTTP, or HTTPS server address."
        case .authenticationFailed: return "The server rejected the supplied credentials."
        case .hostUnreachable: return "The network server could not be reached."
        case .notFound: return "The requested network share or resource was not found."
        case .cancelled: return "Connecting to the network server was cancelled."
        case .mountFailed(let code): return "The network volume could not be mounted (error \(code))."
        case .unmountFailed(let error): return "The network volume could not be disconnected: \(error.localizedDescription)"
        case .corruptRecentServers: return "The recent network servers file is malformed."
        case .unsupportedRecentServersVersion(let version): return "The recent network servers file uses unsupported version \(version)."
        }
    }
}

public struct NetworkVolumeInfo: Equatable, Sendable {
    public let name: String
    public let url: URL
    public let serverURL: URL?
    public let capacity: Int64?
}

public actor NetworkVolumeMounter {
    public init() {}

    public func mount(_ address: NetworkServerAddress, mountPoint: URL? = nil, allowUserInteraction: Bool) async throws -> [URL] {
        let context = MountContext()
        let openOptions = NSMutableDictionary()
        if !allowUserInteraction { openOptions[kNAUIOptionKey] = kNAUIOptionNoUI }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                context.install(continuation)
                var requestID: AsyncRequestID?
                let status = NetFSMountURLAsync(
                    address.url as CFURL,
                    mountPoint as CFURL?,
                    nil,
                    nil,
                    openOptions,
                    nil,
                    &requestID,
                    DispatchQueue.global(),
                    { status, _, mountPoints in
                        let paths = (mountPoints as? [String] ?? []).map { URL(fileURLWithPath: $0) }
                        context.complete(status: Int32(status), mountPoints: paths)
                    }
                )
                if status != 0 {
                    context.complete(status: Int32(status), mountPoints: nil)
                } else if let requestID {
                    context.setRequestID(requestID)
                }
            }
        } onCancel: {
            context.cancel()
        }
    }
    public func unmount(_ volumeURL: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            FileManager.default.unmountVolume(at: volumeURL, options: []) { error in
                if let error { continuation.resume(throwing: NetworkVolumeError.unmountFailed(error)) }
                else { continuation.resume(returning: ()) }
            }
        }
    }

    public static func mountedNetworkVolumes() -> [NetworkVolumeInfo] {
        let keys: [URLResourceKey] = [
            .volumeIsLocalKey, .volumeIsBrowsableKey, .volumeIsAutomountedKey,
            .volumeNameKey, .volumeURLForRemountingKey, .volumeTotalCapacityKey
        ]
        let networkFileSystems: Set<String> = [
            "smbfs", "afpfs", "nfs", "webdav", "webdavfs", "fuse", "fusefs", "macfuse", "sshfs", "cifs"
        ]
        return (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: []) ?? []).compactMap { url -> NetworkVolumeInfo? in
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.volumeIsLocal == false,
                  values.volumeIsBrowsable != false,
                  values.volumeIsAutomounted != true else { return nil }
            var filesystem = statfs()
            guard statfs(url.path, &filesystem) == 0 else { return nil }
            let filesystemNameSize = MemoryLayout.size(ofValue: filesystem.f_fstypename)
            let filesystemType = withUnsafePointer(to: &filesystem.f_fstypename) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: filesystemNameSize) {
                    String(cString: $0)
                }
            }
            guard networkFileSystems.contains(filesystemType),
                  filesystem.f_flags & UInt32(bitPattern: MNT_AUTOMOUNTED | MNT_DONTBROWSE) == 0 else { return nil }
            return NetworkVolumeInfo(
                name: values.volumeName ?? url.lastPathComponent,
                url: url,
                serverURL: values.volumeURLForRemounting,
                capacity: values.volumeTotalCapacity.map(Int64.init)
            )
        }
    }
}

private final class MountContext {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<[URL], Error>?
    private var requestID: AsyncRequestID?
    private var cancellationRequested = false
    private var completed = false

    func install(_ continuation: CheckedContinuation<[URL], Error>) {
        lock.lock()
        self.continuation = continuation
        let shouldCancel = cancellationRequested
        lock.unlock()
        if shouldCancel { complete(status: -128, mountPoints: nil) }
    }

    func setRequestID(_ requestID: AsyncRequestID) {
        lock.lock()
        self.requestID = requestID
        let shouldCancel = cancellationRequested
        lock.unlock()
        if shouldCancel { _ = NetFSMountURLCancel(requestID); complete(status: -128, mountPoints: nil) }
    }

    func cancel() {
        lock.lock()
        cancellationRequested = true
        let requestID = self.requestID
        lock.unlock()
        if let requestID { _ = NetFSMountURLCancel(requestID); complete(status: -128, mountPoints: nil) }
    }

    func complete(status: Int32, mountPoints: [URL]?) {
        lock.lock()
        guard !completed else { lock.unlock(); return }
        completed = true
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        guard let continuation else { return }
        if status == 0 { continuation.resume(returning: mountPoints ?? []) }
        else { continuation.resume(throwing: Self.map(status)) }
    }

    private static func map(_ code: Int32) -> NetworkVolumeError {
        if code == ECANCELED || code == -128 { return .cancelled(code: code) }
        if code == EAUTH || code == EACCES || code == EPERM || code == -6000 { return .authenticationFailed(code: code) }
        if code == EHOSTUNREACH || code == ENETUNREACH || code == ECONNREFUSED || code == ETIMEDOUT { return .hostUnreachable(code: code) }
        if code == ENOENT { return .notFound(code: code) }
        return .mountFailed(code: code)
    }
}


public struct RecentServersStore {
    private struct Document: Codable {
        let version: Int
        let addresses: [NetworkServerAddress]
    }
    public static let maximumCount = 20
    private let fileURL: URL

    public init(fileURL: URL) { self.fileURL = fileURL }

    public func load() throws -> [NetworkServerAddress] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        do {
            let document = try JSONDecoder().decode(Document.self, from: Data(contentsOf: fileURL))
            guard document.version == 1 else { throw NetworkVolumeError.unsupportedRecentServersVersion(document.version) }
            return Array(document.addresses.prefix(Self.maximumCount))
        } catch let error as NetworkVolumeError { throw error }
        catch { throw NetworkVolumeError.corruptRecentServers }
    }

    public func record(_ address: NetworkServerAddress) throws {
        var addresses = try load()
        addresses.removeAll { $0.url == address.url }
        addresses.insert(address, at: 0)
        addresses = Array(addresses.prefix(Self.maximumCount))
        let data = try JSONEncoder().encode(Document(version: 1, addresses: addresses))
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }
}

public enum BonjourServerProtocol: String, CaseIterable, Sendable {
    case smb = "_smb._tcp"
    case afp = "_afpovertcp._tcp"
    case webdav = "_webdav._tcp"
    case webdavs = "_webdavs._tcp"
    case sftp = "_sftp-ssh._tcp"
    case ssh = "_ssh._tcp"
    case ftp = "_ftp._tcp"

    public var displayScheme: String {
        switch self {
        case .smb: "smb"
        case .afp: "afp"
        case .webdav: "http"
        case .webdavs: "https"
        case .sftp, .ssh: "sftp"
        case .ftp: "ftp"
        }
    }

    public var defaultPort: UInt16 {
        switch self {
        case .smb: 445
        case .afp: 548
        case .webdav: 80
        case .webdavs: 443
        case .sftp, .ssh: 22
        case .ftp: 21
        }
    }

    public var usesRemoteConnectionWindow: Bool { self == .sftp || self == .ssh || self == .ftp }
}

public struct BonjourServiceRecord: Hashable, Sendable {
    public let name: String
    public let domain: String
    public let type: BonjourServerProtocol

    public init(name: String, domain: String = "local.", type: BonjourServerProtocol) {
        self.name = name
        self.domain = domain
        self.type = type
    }

    public var identity: String { "\(name.lowercased()).\(domain.lowercased())" }
}

public struct NearbyServer: Hashable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let domain: String
    public let services: Set<BonjourServerProtocol>

    fileprivate init(record: BonjourServiceRecord, services: Set<BonjourServerProtocol>) {
        id = record.identity
        name = record.name
        domain = record.domain
        self.services = services
    }
}

public struct NearbyServersState: Sendable {
    private var records: [String: Set<BonjourServerProtocol>] = [:]
    private var representatives: [String: BonjourServiceRecord] = [:]

    public init() {}

    public mutating func apply(_ changes: [BonjourServiceRecord], removing removed: [BonjourServiceRecord] = []) {
        for record in removed {
            let key = record.identity
            records[key]?.remove(record.type)
            if records[key]?.isEmpty == true {
                records.removeValue(forKey: key)
                representatives.removeValue(forKey: key)
            }
        }
        for record in changes {
            let key = record.identity
            records[key, default: []].insert(record.type)
            representatives[key] = record
        }
    }

    public var servers: [NearbyServer] {
        records.compactMap { key, services in
            guard let record = representatives[key] else { return nil }
            return NearbyServer(record: record, services: services)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

public enum BonjourAddressFormatter {
    public static func url(for type: BonjourServerProtocol, host: String, port: UInt16) -> URL? {
        let host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let authorityHost = host.contains(":") ? "[\(host)]" : host.addingPercentEncoding(withAllowedCharacters: .urlHostAllowed)
        guard let authorityHost else { return nil }
        let portSuffix = port == type.defaultPort ? "" : ":\(port)"
        let path = type.usesRemoteConnectionWindow ? "" : "/"
        return URL(string: "\(type.displayScheme)://\(authorityHost)\(portSuffix)\(path)")
    }
}
