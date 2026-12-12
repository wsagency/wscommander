import Foundation
import CryptoKit

/// The HTTPS origin lives in the existing host and port fields. Paths here and in the
/// pane are decoded strings. Only the HTTP boundary percent-encodes them.
public struct RemoteHTTPOptions: Codable, Equatable, Sendable {
    public enum Authentication: String, Codable, Sendable { case basic, bearer }
    public var root: String
    public var bucket: String
    public var region: String
    public var virtualHost: Bool
    public var authentication: Authentication
    /// Optional SHA-256 of the DER leaf certificate, in addition to system trust.
    public var certificateSHA256: String

    public init(root: String = "", bucket: String = "", region: String = "", virtualHost: Bool = false,
                authentication: Authentication = .basic, certificateSHA256: String = "") {
        self.root = root
        self.bucket = bucket
        self.region = region
        self.virtualHost = virtualHost
        self.authentication = authentication
        self.certificateSHA256 = certificateSHA256.lowercased()
    }
}

public extension RemoteConnectionProfile {
    static func https(id: String = UUID().uuidString, kind: RemoteProtocol, endpoint: String,
                      username: String, options: RemoteHTTPOptions, initialPath: String = "/") throws -> Self {
        guard kind.usesHTTPS, endpoint.hasPrefix("https://"), endpoint.rangeOfCharacter(from: .controlCharacters) == nil,
              !endpoint.contains(where: { $0.isWhitespace || $0 == "\\" }),
              let parts = URLComponents(string: endpoint), let host = parts.host,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              let port = UInt16(exactly: parts.port ?? 443),
              !endpoint.dropFirst(8).prefix(while: { $0 != "/" }).hasSuffix(":"),
              let path = parts.percentEncodedPath.removingPercentEncoding,
              !parts.percentEncodedPath.lowercased().contains("%2f") else { throw HTTPRemote.invalidEndpoint }
        var result = Self(id: id, host: host.lowercased(), port: port, username: username,
                          protocolKind: kind, initialPath: initialPath, tlsMode: .implicit)
        var settings = options
        settings.root = path.hasSuffix("/") ? String(path.dropLast()) : path
        result.http = settings
        try result.validateHTTPS()
        return result
    }

    func validateHTTPS() throws {
        guard protocolKind.usesHTTPS, let http, port > 0, tlsMode == .implicit,
              Self.validDNSName(host), username.rangeOfCharacter(from: .controlCharacters) == nil,
              http.certificateSHA256.isEmpty || (http.certificateSHA256.count == 64 &&
                http.certificateSHA256.allSatisfy({ $0.isASCII && $0.isHexDigit })) else { throw HTTPRemote.invalidEndpoint }
        if !http.root.isEmpty { try HTTPRemote.validate(http.root, allowRoot: false) }
        try HTTPRemote.validate(initialPath)
        if protocolKind == .s3 {
            guard Self.validDNSName(http.bucket), http.bucket == http.bucket.lowercased(),
                  !http.region.isEmpty, http.region.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }),
                  !username.isEmpty, username.utf8.allSatisfy({ (33...126).contains($0) && ![44, 47].contains($0) })
            else { throw HTTPRemote.invalidEndpoint }
        } else if http.authentication == .basic {
            guard !username.isEmpty, !username.contains(":") else { throw HTTPRemote.invalidEndpoint }
        } else if !username.isEmpty { throw HTTPRemote.invalidEndpoint }
    }

    private static func validDNSName(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 253 && value.split(separator: ".", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && $0.count <= 63 && $0.first != "-" && $0.last != "-" &&
                $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }

    var endpoint: String {
        "https://" + host + (port == 443 ? "" : ":\(port)") + HTTPRemote.encode(http?.root ?? "", path: true)
    }

    /// Bind stored secrets to the exact endpoint and account, even if a saved JSON
    /// profile is edited outside the app or reuses another profile's ID.
    var credentialID: String {
        guard protocolKind.usesHTTPS, let http else { return id }
        let fields = [id, protocolKind.rawValue, endpoint, username, http.bucket, http.region,
                      String(http.virtualHost), http.authentication.rawValue, http.certificateSHA256]
        return "https-" + HTTPRemote.hash(Data(fields.joined(separator: "\0").utf8))
    }

    var remoteLabel: String {
        if protocolKind == .s3 { return http?.bucket ?? host }
        return username.isEmpty ? host : username
    }

    func httpDisplayPath(_ path: String) -> String {
        let authority = host + (port == 443 ? "" : ":\(port)")
        let bucket = protocolKind == .s3 ? "/" + (http?.bucket ?? "") : ""
        return protocolKind.rawValue + "://" + authority + HTTPRemote.encode((http?.root ?? "") + bucket + path, path: true)
    }

    func makeFileSystem(credentials: any RemoteCredentialStore, settings: RemoteSettings = .init(),
                        password: String? = nil) async throws -> any RemoteFileSystem {
        switch protocolKind {
        case .ftp: return FTPClient(profile: self, credentials: credentials, remoteSettings: settings)
        case .sftp: return SFTPClient(profile: self, remoteSettings: settings, credentials: credentials, password: password)
        case .s3, .webdav:
            try validateHTTPS()
            let secret: String?
            if let password { secret = password } else { secret = try await credentials.password(for: credentialID) }
            guard let secret, !secret.isEmpty else { throw RemoteFileSystemError.authenticationFailed }
            let http = try HTTPRemote(profile: self, secret: secret, settings: settings)
            if protocolKind == .s3 { return S3Client(http: http) }
            return WebDAVClient(http: http)
        }
    }
}
