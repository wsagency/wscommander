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
        let bareHost = hasScheme ? nil : Self.bracketBareIPv6(trimmed)
        let raw = hasScheme ? trimmed : "smb://\(bareHost ?? trimmed)"
        guard var components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(),
              ["smb", "afp", "nfs", "http", "https", "sftp", "ftp"].contains(scheme),
              let parsedHost = components.host, !parsedHost.isEmpty else {
            throw NetworkVolumeError.invalidAddress
        }
        if let port = components.port, !(0...Int(UInt16.max)).contains(port) {
            throw NetworkVolumeError.invalidAddress
        }
        let ignoredPassword = components.password != nil
        components.scheme = scheme
        if let zoneSeparator = parsedHost.firstIndex(of: "%") {
            let address = String(parsedHost[..<zoneSeparator])
            if Self.isIPv4(address) {
                components.host = address
            }
        }
        components.password = nil
        guard let normalized = components.url else { throw NetworkVolumeError.invalidAddress }
        self.url = normalized
        self.passwordWasIgnored = ignoredPassword
    }

    private static func isIPv4(_ host: String) -> Bool {
        var address = in_addr()
        return host.withCString { inet_pton(AF_INET, $0, &address) == 1 }
    }

    private static func bracketBareIPv6(_ input: String) -> String? {
        guard input.contains(":"),
              !input.hasPrefix("["),
              input.range(of: "^[0-9A-Fa-f:.%]+$", options: .regularExpression) != nil else { return nil }
        return "[\(input)]"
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
        case .invalidAddress:
            return String(localized: "Enter a valid SMB, AFP, NFS, HTTP, HTTPS, SFTP, or FTP server address.", comment: "Network error for an invalid server URL.")
        case .authenticationFailed:
            return String(localized: "The server rejected the supplied credentials.", comment: "Network error when server credentials are rejected.")
        case .hostUnreachable:
            return String(localized: "The network server could not be reached.", comment: "Network error when the server cannot be reached.")
        case .notFound:
            return String(localized: "The requested network share or resource was not found.", comment: "Network error when a share or resource does not exist.")
        case .cancelled:
            return String(localized: "Connecting to the network server was cancelled.", comment: "Network error when connecting is cancelled.")
        case .mountFailed(let code):
            return String(localized: "The network volume could not be mounted (error \(code)).", comment: "Network error with the NetFS mount failure code.")
        case .unmountFailed(let error):
            return String(localized: "The network volume could not be disconnected: \(error.localizedDescription)", comment: "Network error when a volume cannot be unmounted.")
        case .corruptRecentServers:
            return String(localized: "The recent network servers file is malformed.", comment: "Network error when recent-server data is malformed.")
        case .unsupportedRecentServersVersion(let version):
            return String(localized: "The recent network servers file uses unsupported version \(version).", comment: "Network error for an unsupported recent-server file version.")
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
    private static let protocolNames = [
        "smbfs": "SMB", "cifs": "SMB", "afpfs": "AFP", "nfs": "NFS",
        "webdav": "WebDAV", "webdavfs": "WebDAV", "sshfs": "SSHFS"
    ]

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
        let networkFileSystems = Set(protocolNames.keys).union(["fuse", "fusefs", "macfuse"])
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

    /// The kernel's cached mount table supplies labels even when accessing a share would fail.
    static func mountedNetworkVolumeLabels() -> [String: String] {
        var mounts: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&mounts, MNT_NOWAIT)
        guard let mounts else { return [:] }
        defer { free(mounts) }
        var labels: [String: String] = [:]
        for var mount in UnsafeBufferPointer(start: mounts, count: Int(count))
            where mount.f_flags & UInt32(MNT_LOCAL) == 0 {
            let path = withUnsafeBytes(of: &mount.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            guard path.hasPrefix("/Volumes/") else { continue }
            let type = withUnsafeBytes(of: &mount.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let source = withUnsafeBytes(of: &mount.f_mntfromname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            labels[path] = networkVolumeLabel(filesystemType: type, source: source)
        }
        return labels
    }

    static func networkVolumeLabel(filesystemType: String, source: String) -> String? {
        guard let protocolName = protocolNames[filesystemType] else { return nil }
        var address = source
        // NFS and SSHFS can report `server:/export` instead of a URL.
        if !source.hasPrefix("//"), !source.contains("://"), let separator = source.range(of: ":/") {
            let server = source[..<separator.lowerBound]
            let needsBrackets = filesystemType == "nfs" && server.contains(":") && !server.hasPrefix("[")
            address = needsBrackets ? "//[\(server)]" : "//\(server)"
        }
        guard var host = URLComponents(string: address)?.host?.trimmingCharacters(in: CharacterSet(charactersIn: ".")),
              !host.isEmpty, host.rangeOfCharacter(from: .controlCharacters) == nil else { return protocolName }
        let suffixes = ["._smb._tcp.local", "._afpovertcp._tcp.local", ".local"]
        if let suffix = suffixes.first(where: { host.lowercased().hasSuffix($0) }) {
            host.removeLast(suffix.count)
        }
        return host.isEmpty ? protocolName : "\(host) \(protocolName)"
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

    public var displayName: String {
        switch self {
        case .smb: "SMB"
        case .afp: "AFP"
        case .webdav: "WebDAV"
        case .webdavs: "WebDAV (HTTPS)"
        case .sftp, .ssh: "SFTP"
        case .ftp: "FTP"
        }
    }

    public var preferenceRank: Int {
        switch self {
        case .smb: 0
        case .afp: 1
        case .webdavs: 2
        case .webdav: 3
        case .sftp, .ssh: 4
        case .ftp: 5
        }
    }

    public static func preferredServices(in services: Set<Self>) -> [Self] {
        var seen: Set<String> = []
        return services.sorted {
            if $0.preferenceRank != $1.preferenceRank { return $0.preferenceRank < $1.preferenceRank }
            return $0.rawValue < $1.rawValue
        }.filter { seen.insert($0.displayName).inserted }
    }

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
    public let isLocalComputer: Bool

    fileprivate init(record: BonjourServiceRecord, services: Set<BonjourServerProtocol>, isLocalComputer: Bool = false) {
        id = record.identity
        name = record.name
        domain = record.domain
        self.services = services
        self.isLocalComputer = isLocalComputer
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

    public var servers: [NearbyServer] { servers(computerName: nil) }

    public func servers(computerName: String?) -> [NearbyServer] {
        let localKey = Self.comparisonKey(computerName ?? "")
        return records.compactMap { key, services in
            guard let record = representatives[key] else { return nil }
            let isLocal = !localKey.isEmpty && Self.comparisonKey(record.name) == localKey
            return NearbyServer(record: record, services: services, isLocalComputer: isLocal)
        }.sorted {
            if $0.isLocalComputer != $1.isLocalComputer { return !$0.isLocalComputer }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private static func comparisonKey(_ name: String) -> String {
        String(name.lowercased().filter { $0.isLetter || $0.isNumber })
    }
}

public enum BonjourAddressFormatter {
    public static func url(for type: BonjourServerProtocol, host: String, port: UInt16) -> URL? {
        let trimmed = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let hostname = trimmed.hasSuffix(".") ? String(trimmed.dropLast()) : trimmed
        guard !hostname.isEmpty else { return nil }
        let authorityHost: String
        if hostname.contains(":") {
            let parts = hostname.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)
            let address = String(parts[0])
            guard isIPv6(address) else { return nil }
            if parts.count == 2 {
                let addressPrefix = address.lowercased()
                let isLinkLocal = addressPrefix.hasPrefix("fe8") || addressPrefix.hasPrefix("fe9") ||
                    addressPrefix.hasPrefix("fea") || addressPrefix.hasPrefix("feb")
                var zoneCharacters = CharacterSet.alphanumerics
                zoneCharacters.formUnion(CharacterSet(charactersIn: "-._~"))
                guard isLinkLocal, !parts[1].isEmpty,
                      let zone = String(parts[1]).addingPercentEncoding(withAllowedCharacters: zoneCharacters) else { return nil }
                authorityHost = "[\(address)%25\(zone)]"
            } else {
                authorityHost = "[\(address)]"
            }
        } else {
            let parts = hostname.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)
            let address = String(parts[0])
            if isIPv4(address) {
                authorityHost = address
            } else {
                var hostCharacters = CharacterSet.alphanumerics
                hostCharacters.formUnion(CharacterSet(charactersIn: "-._~"))
                guard let encoded = hostname.addingPercentEncoding(withAllowedCharacters: hostCharacters) else { return nil }
                authorityHost = encoded
            }
        }
        let portSuffix = port == type.defaultPort ? "" : ":\(port)"
        let path = type.usesRemoteConnectionWindow ? "" : "/"
        return URL(string: "\(type.displayScheme)://\(authorityHost)\(portSuffix)\(path)")
    }

    private static func isIPv4(_ host: String) -> Bool {
        var address = in_addr()
        return host.withCString { inet_pton(AF_INET, $0, &address) == 1 }
    }

    private static func isIPv6(_ host: String) -> Bool {
        var address = in6_addr()
        return host.withCString { inet_pton(AF_INET6, $0, &address) == 1 }
    }
}
