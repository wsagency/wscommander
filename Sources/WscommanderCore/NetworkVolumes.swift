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

    /// Pass a server-only SMB/AFP URL to NetFS so it can present its native share chooser.
    var netFSMountURL: URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "smb" || components.scheme == "afp",
              components.percentEncodedPath == "/" else { return url }
        components.percentEncodedPath = ""
        return components.url ?? url
    }
}

public enum NetworkVolumeError: Error, LocalizedError {
    case invalidAddress
    case authenticationFailed(code: Int32)
    case hostUnreachable(code: Int32)
    case notFound(code: Int32)
    case cancelled(code: Int32)
    case mountFailed(code: Int32)
    case unmountFailed(Error)
    case noLongerMounted
    case disconnectInProgress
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
        case .noLongerMounted:
            return String(localized: "This network volume is no longer mounted.")
        case .disconnectInProgress:
            return String(localized: "A network volume is already being disconnected.")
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
    public let serverHost: String?
    public let protocolName: String?
    public let capacity: Int64?

    public init(name: String, url: URL, serverURL: URL?, protocolName: String?, capacity: Int64? = nil, serverHost: String? = nil) {
        self.name = name
        self.url = url
        self.serverURL = serverURL
        self.serverHost = serverHost ?? NetworkVolumeMounter.normalizedHostName(serverURL?.host)
        self.protocolName = protocolName
        self.capacity = capacity
    }

    public var displayServerBadge: String? {
        Self.formatServerBadge(host: serverHost, protocolName: protocolName)
    }

    public static func formatServerBadge(host: String?, protocolName: String?) -> String? {
        let trimmedHost = host?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedProto = protocolName?.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (trimmedHost, trimmedProto) {
        case let (host?, proto?) where !host.isEmpty && !proto.isEmpty:
            return "\(host) · \(proto)"
        case let (host?, _) where !host.isEmpty:
            return host
        case let (_, proto?) where !proto.isEmpty:
            return proto
        default:
            return nil
        }
    }

    public static func formatLocationToolTip(
        path: String,
        serverLabel: String? = nil,
        serverURL: String? = nil
    ) -> String {
        let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedLabel = serverLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = (trimmedLabel?.isEmpty == false) ? trimmedLabel : nil
        let trimmedURL = serverURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = (trimmedURL?.isEmpty == false && trimmedURL != trimmedPath) ? trimmedURL : nil

        let detailLine: String?
        switch (label, url) {
        case (let label?, let url?):
            detailLine = "\(label) — \(url)"
        case (let label?, nil):
            detailLine = label == trimmedPath ? nil : label
        case (nil, let url?):
            detailLine = url
        case (nil, nil):
            detailLine = nil
        }

        guard let detailLine else { return trimmedPath }
        return trimmedPath.isEmpty ? detailLine : "\(trimmedPath)\n\(detailLine)"
    }
}

public struct MountedVolume: Sendable {
    public let url: URL
    public let isLocal: Bool
    public let isBrowsable: Bool
    public let availableCapacity: Int64?
    public let networkVolume: NetworkVolumeInfo?
    public let networkLabel: String?
    public let serverHost: String?

    public init(url: URL, isLocal: Bool, isBrowsable: Bool, availableCapacity: Int64?,
                networkVolume: NetworkVolumeInfo?, networkLabel: String?, serverHost: String? = nil) {
        self.url = url
        self.isLocal = isLocal
        self.isBrowsable = isBrowsable
        self.availableCapacity = availableCapacity
        self.networkVolume = networkVolume
        self.networkLabel = networkLabel
        self.serverHost = serverHost ?? networkVolume?.serverHost
    }

    public var displayServerBadge: String? {
        if let badge = networkVolume?.displayServerBadge {
            return badge
        }
        if let serverHost, !serverHost.isEmpty {
            if let networkLabel, networkLabel.hasPrefix(serverHost + " ") {
                let proto = String(networkLabel.dropFirst(serverHost.count + 1))
                return NetworkVolumeInfo.formatServerBadge(host: serverHost, protocolName: proto)
            }
            return serverHost
        }
        return networkLabel
    }

    public static func containing(_ url: URL, among volumes: [Self]) -> Self? {
        let path = url.standardizedFileURL.path
        return volumes.lazy.filter { volume in
            let root = volume.url.path
            return root == "/" || path == root || path.hasPrefix(root + "/")
        }.max { $0.url.path.count < $1.url.path.count }
    }
}

public actor NetworkVolumeMounter {
    private static let protocolNames = [
        "smbfs": "SMB", "cifs": "SMB", "afpfs": "AFP", "nfs": "NFS",
        "webdav": "WebDAV", "webdavfs": "WebDAV", "sshfs": "SSHFS"
    ]
    private static let networkFileSystems = Set(protocolNames.keys).union(["fuse", "fusefs", "macfuse"])

    public init() {}

    public func mount(_ address: NetworkServerAddress, mountPoint: URL? = nil, allowUserInteraction: Bool) async throws -> [URL] {
        let context = MountContext()
        let openOptions = NSMutableDictionary()
        openOptions[kNAUIOptionKey] = allowUserInteraction ? kNAUIOptionAllowUI : kNAUIOptionNoUI
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                context.install(continuation)
                var requestID: AsyncRequestID?
                let status = NetFSMountURLAsync(
                    address.netFSMountURL as CFURL,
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
        mountedVolumes().compactMap(\.networkVolume)
    }

    /// Read the kernel's cached mount table without asking any mounted server for metadata.
    public static func mountedVolumes() -> [MountedVolume] {
        var mounts: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&mounts, MNT_NOWAIT)
        guard let mounts else { return [] }
        defer { free(mounts) }
        return UnsafeBufferPointer(start: mounts, count: Int(count)).compactMap { mount in
            let path = mountString(mount.f_mntonname)
            guard path.hasPrefix("/") else { return nil }
            let url = URL(fileURLWithPath: path, isDirectory: true)
            let isLocal = mount.f_flags & UInt32(MNT_LOCAL) != 0
            let isBrowsable = mount.f_flags & UInt32(bitPattern: MNT_DONTBROWSE) == 0
            let blockSize = UInt64(mount.f_bsize)
            let available = mount.f_blocks == 0 ? nil : capacity(blocks: mount.f_bavail, blockSize: blockSize)
            var networkVolume: NetworkVolumeInfo?
            var networkLabel: String?
            var serverHost: String?
            if !isLocal {
                let type = mountString(mount.f_fstypename)
                let source = mountString(mount.f_mntfromname)
                serverHost = normalizedServerHost(filesystemType: type, source: source)
                networkLabel = networkVolumeLabel(filesystemType: type, source: source)
                if isBrowsable, mount.f_flags & UInt32(bitPattern: MNT_AUTOMOUNTED) == 0,
                   networkFileSystems.contains(type) {
                    let total = mount.f_blocks == 0 ? nil : capacity(blocks: mount.f_blocks, blockSize: blockSize)
                    networkVolume = NetworkVolumeInfo(name: url.lastPathComponent, url: url,
                                                      serverURL: networkServerURL(filesystemType: type, source: source),
                                                      protocolName: protocolNames[type],
                                                      capacity: total,
                                                      serverHost: serverHost)
                }
            }
            return MountedVolume(url: url, isLocal: isLocal, isBrowsable: isBrowsable,
                                 availableCapacity: available, networkVolume: networkVolume,
                                 networkLabel: networkLabel, serverHost: serverHost)
        }
    }

    static func mountedNetworkVolumeLabels() -> [String: String] {
        mountedVolumes().reduce(into: [:]) { labels, volume in
            let path = volume.url.path
            if path.hasPrefix("/Volumes/") { labels[path] = volume.networkLabel }
        }
    }

    private static func mountString<T>(_ value: T) -> String {
        withUnsafeBytes(of: value) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    private static func capacity(blocks: UInt64, blockSize: UInt64) -> Int64? {
        let (bytes, overflow) = blocks.multipliedReportingOverflow(by: blockSize)
        return overflow || blockSize == 0 ? nil : Int64(exactly: bytes)
    }

    public static func normalizedHostName(_ rawHost: String?) -> String? {
        let decoded = rawHost?.removingPercentEncoding ?? rawHost
        let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "."))
        guard var host = decoded?.trimmingCharacters(in: trimSet),
              !host.isEmpty, host.rangeOfCharacter(from: .controlCharacters) == nil
        else {
            return nil
        }
        let suffixes = ["._smb._tcp.local", "._afpovertcp._tcp.local", ".local"]
        if let suffix = suffixes.first(where: { host.lowercased().hasSuffix($0) }) {
            host.removeLast(suffix.count)
        }
        return host.isEmpty ? nil : host
    }

    public static func localHostDisplayName() -> String {
        normalizedHostName(ProcessInfo.processInfo.hostName) ?? "This Mac"
    }

    public static func normalizedServerHost(filesystemType: String, source: String) -> String? {
        guard let parts = parseMountSourceParts(filesystemType: filesystemType, source: source) else {
            return nil
        }
        let hostForNormalization = (parts.isIPv6 && !parts.host.hasPrefix("[")) ? "[\(parts.host)]" : parts.host
        return normalizedHostName(hostForNormalization)
    }

    static func networkVolumeLabel(filesystemType: String, source: String) -> String? {
        guard let protocolName = protocolNames[filesystemType] else { return nil }
        guard let host = normalizedServerHost(filesystemType: filesystemType, source: source) else {
            return protocolName
        }
        return "\(host) \(protocolName)"
    }

    static func networkServerURL(filesystemType: String, source: String) -> URL? {
        guard let parts = parseMountSourceParts(filesystemType: filesystemType, source: source) else {
            return nil
        }
        let scheme: String
        if let explicitScheme = parts.scheme, !explicitScheme.isEmpty {
            scheme = explicitScheme
        } else {
            switch filesystemType {
            case "smbfs", "cifs": scheme = "smb"
            case "afpfs": scheme = "afp"
            case "nfs": scheme = "nfs"
            case "webdav", "webdavfs": scheme = "https"
            case "sshfs": scheme = "sshfs"
            default: return nil
            }
        }

        let encodedHost: String
        if parts.isIPv6 {
            let bare = parts.host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            encodedHost = "[\(bare)]"
        } else {
            var allowedHost = CharacterSet.alphanumerics
            allowedHost.formUnion(CharacterSet(charactersIn: "-._~"))
            guard let escaped = parts.host.addingPercentEncoding(withAllowedCharacters: allowedHost),
                  !escaped.isEmpty else {
                return nil
            }
            encodedHost = escaped
        }

        let portSuffix = parts.port.map { ":\($0)" } ?? ""
        let encodedPath: String
        if parts.path.isEmpty {
            encodedPath = ""
        } else {
            encodedPath = parts.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? parts.path
        }
        return URLComponents(string: "\(scheme)://\(encodedHost)\(portSuffix)\(encodedPath)")?.url
    }

    private struct MountSourceParts {
        let scheme: String?
        let host: String
        let isIPv6: Bool
        let port: Int?
        let path: String
    }

    private static func parseMountSourceParts(filesystemType: String, source: String) -> MountSourceParts? {
        var address = source
        // NFS and SSHFS can report `server:/export` instead of a URL.
        if !source.hasPrefix("//"), !source.contains("://"), let separator = source.range(of: ":/") {
            let server = source[..<separator.lowerBound]
            let path = source[source.index(after: separator.lowerBound)...]
            let needsBrackets = filesystemType == "nfs" && server.contains(":") && !server.hasPrefix("[")
            address = needsBrackets ? "//[\(server)]\(path)" : "//\(server)\(path)"
        }

        if let components = URLComponents(string: address),
           let rawHost = components.host, !rawHost.isEmpty {
            let isIPv6 = rawHost.hasPrefix("[") || rawHost.contains(":")
            return MountSourceParts(
                scheme: components.scheme?.lowercased(),
                host: rawHost,
                isIPv6: isIPv6,
                port: components.port,
                path: components.path
            )
        }

        // Manual fallback for mounts containing unescaped spaces/characters in Bonjour host names or share paths.
        let scheme: String?
        let rest: Substring
        if let schemeRange = address.range(of: "://") {
            let prefix = address[..<schemeRange.lowerBound]
            guard !prefix.isEmpty, !prefix.contains("/"), !prefix.contains(" ") else { return nil }
            scheme = String(prefix).lowercased()
            rest = address[schemeRange.upperBound...]
        } else if address.hasPrefix("//") {
            scheme = nil
            rest = address.dropFirst(2)
        } else {
            return nil
        }

        let beforeQuery = rest.split(whereSeparator: { $0 == "?" || $0 == "#" }).first ?? rest
        let authority: Substring
        let rawPath: String
        if let slash = beforeQuery.firstIndex(of: "/") {
            authority = beforeQuery[..<slash]
            rawPath = String(beforeQuery[slash...])
        } else {
            authority = beforeQuery
            rawPath = ""
        }

        let hostPort = authority.lastIndex(of: "@").map { authority[authority.index(after: $0)...] } ?? authority
        guard !hostPort.isEmpty else { return nil }

        let parsedHost: String
        let isIPv6: Bool
        var parsedPort: Int?
        if hostPort.hasPrefix("[") {
            guard let closeBracket = hostPort.firstIndex(of: "]") else { return nil }
            let bracketed = String(hostPort[...closeBracket])
            guard bracketed.count > 2 else { return nil }
            parsedHost = bracketed
            isIPv6 = true
            let afterBracket = hostPort[hostPort.index(after: closeBracket)...]
            if afterBracket.hasPrefix(":") {
                let portSlice = afterBracket.dropFirst()
                guard !portSlice.isEmpty, portSlice.allSatisfy(\.isNumber),
                      let value = Int(portSlice), (1...Int(UInt16.max)).contains(value) else {
                    return nil
                }
                parsedPort = value
            } else if !afterBracket.isEmpty {
                return nil
            }
        } else if let colon = hostPort.lastIndex(of: ":"),
                  !hostPort[hostPort.index(after: colon)...].isEmpty,
                  hostPort[hostPort.index(after: colon)...].allSatisfy(\.isNumber),
                  let value = Int(hostPort[hostPort.index(after: colon)...]),
                  (1...Int(UInt16.max)).contains(value) {
            let rawHost = String(hostPort[..<colon])
            parsedHost = rawHost.removingPercentEncoding ?? rawHost
            isIPv6 = false
            parsedPort = value
        } else {
            let rawHost = String(hostPort)
            parsedHost = rawHost.removingPercentEncoding ?? rawHost
            isIPv6 = false
        }

        guard !parsedHost.isEmpty else { return nil }
        let decodedPath = rawPath.removingPercentEncoding ?? rawPath
        return MountSourceParts(
            scheme: scheme,
            host: parsedHost,
            isIPv6: isIPv6,
            port: parsedPort,
            path: decodedPath
        )
    }
}

public struct ResolvedLocationServerMetadata: Equatable, Sendable {
    public let badge: String?
    public let serverHost: String?
    public let serverURL: String?

    public init(badge: String?, serverHost: String?, serverURL: String?) {
        self.badge = badge
        self.serverHost = serverHost
        self.serverURL = serverURL
    }
}

public struct CachedNetworkVolumeHost: Codable, Equatable, Sendable {
    public let serverHost: String?
    public let protocolName: String?
    public let serverURLString: String?

    public init(serverHost: String?, protocolName: String?, serverURLString: String? = nil) {
        self.serverHost = serverHost
        self.protocolName = protocolName
        self.serverURLString = serverURLString
    }

    public var displayServerBadge: String? {
        NetworkVolumeInfo.formatServerBadge(host: serverHost, protocolName: protocolName)
    }
}

/// Persistent mount-path to server-host cache so recently visited shares keep their host badges after unmounting.
public struct NetworkVolumeHostCache: Sendable {
    public static let maximumEntries = 100

    public static var defaultFileURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return support
            .appendingPathComponent("Wscommander", isDirectory: true)
            .appendingPathComponent("volume-host-cache.json")
    }

    private let fileURL: URL

    public init(fileURL: URL = Self.defaultFileURL) {
        self.fileURL = fileURL
    }

    public func load() -> [String: CachedNetworkVolumeHost] {
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: CachedNetworkVolumeHost].self, from: data) else {
            return [:]
        }
        return decoded
    }

    public func record(volumes: [MountedVolume]) {
        let candidates = volumes.filter { !$0.isLocal && ($0.serverHost != nil || $0.networkVolume?.protocolName != nil) }
        guard !candidates.isEmpty else { return }
        var entries = load()
        let previous = entries
        for volume in candidates {
            let path = volume.url.standardizedFileURL.path
            guard path != "/" else { continue }
            let proto = volume.networkVolume?.protocolName ?? inferredProtocolName(from: volume)
            entries[path] = CachedNetworkVolumeHost(
                serverHost: volume.serverHost,
                protocolName: proto,
                serverURLString: volume.networkVolume?.serverURL?.absoluteString
            )
        }
        if entries.count > Self.maximumEntries {
            let activePaths = Set(candidates.map { $0.url.standardizedFileURL.path })
            for key in entries.keys.sorted() where entries.count > Self.maximumEntries && !activePaths.contains(key) {
                entries.removeValue(forKey: key)
            }
            if entries.count > Self.maximumEntries {
                for key in entries.keys.sorted() where entries.count > Self.maximumEntries {
                    entries.removeValue(forKey: key)
                }
            }
        }
        guard entries != previous else { return }
        save(entries)
    }

    public func cachedHost(for url: URL) -> CachedNetworkVolumeHost? {
        let path = url.standardizedFileURL.path
        let entries = load()
        return entries.lazy.filter { key, _ in
            key != "/" && (path == key || path.hasPrefix(key + "/"))
        }.max { $0.key.count < $1.key.count }?.value
    }

    public func resolveLocalMetadata(
        for url: URL,
        volumes: [MountedVolume],
        localHost: String
    ) -> ResolvedLocationServerMetadata {
        let standardized = url.standardizedFileURL
        if let volume = MountedVolume.containing(standardized, among: volumes) {
            if !volume.isLocal {
                return ResolvedLocationServerMetadata(
                    badge: volume.displayServerBadge,
                    serverHost: volume.serverHost,
                    serverURL: volume.networkVolume?.serverURL?.absoluteString
                )
            }
            if volume.url.standardizedFileURL.path == "/",
               standardized.path.hasPrefix("/Volumes/"),
               standardized.path != "/Volumes" {
                if let cached = cachedHost(for: standardized) {
                    return ResolvedLocationServerMetadata(
                        badge: cached.displayServerBadge,
                        serverHost: cached.serverHost,
                        serverURL: cached.serverURLString
                    )
                }
                return ResolvedLocationServerMetadata(badge: nil, serverHost: nil, serverURL: nil)
            }
            return ResolvedLocationServerMetadata(badge: localHost, serverHost: localHost, serverURL: nil)
        }
        if let cached = cachedHost(for: standardized) {
            return ResolvedLocationServerMetadata(
                badge: cached.displayServerBadge,
                serverHost: cached.serverHost,
                serverURL: cached.serverURLString
            )
        }
        if standardized.path.hasPrefix("/Volumes/"), standardized.path != "/Volumes" {
            return ResolvedLocationServerMetadata(badge: nil, serverHost: nil, serverURL: nil)
        }
        return ResolvedLocationServerMetadata(badge: localHost, serverHost: localHost, serverURL: nil)
    }

    private func inferredProtocolName(from volume: MountedVolume) -> String? {
        guard let label = volume.networkLabel, !label.isEmpty else { return nil }
        if let host = volume.serverHost, label.hasPrefix(host + " ") {
            return String(label.dropFirst(host.count + 1))
        }
        return label
    }

    private func save(_ entries: [String: CachedNetworkVolumeHost]) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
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
        if code == ENOENT || code == ENETFSNOSHARESAVAIL || code == -6003 { return .notFound(code: code) }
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
        case .sftp: "SFTP"
        case .ssh: "SSH"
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
        services.sorted {
            if $0.preferenceRank != $1.preferenceRank { return $0.preferenceRank < $1.preferenceRank }
            return $0.rawValue < $1.rawValue
        }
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
