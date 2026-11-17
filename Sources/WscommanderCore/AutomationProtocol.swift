import Foundation

/// Version and limits of the local automation API (see dev-docs/automation-api.md).
public enum AutomationAPI {
    public static let version = 1
    public static let maximumMessageBytes = 1_048_576
    public static let maximumConnections = 8
    /// Replies queued for one connection whose client is not reading; beyond it the client is disconnected.
    public static let maximumPendingOutputBytes = 16 * 1_048_576
    /// Requests of one connection that run at the same time, and that wait for a turn.
    public static let maximumRunningRequestsPerConnection = 4
    public static let maximumWaitingRequestsPerConnection = 12
    /// The same limits across all connections.
    public static let maximumRunningRequests = 8
    public static let maximumWaitingRequests = 24
    public static let socketEnvironmentKey = "WSCOMMANDER_API_SOCKET"

    /// `~/Library/Application Support/Wscommander/ipc/api.sock`, or the environment override.
    public static func defaultSocketURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let override = environment[socketEnvironmentKey], override.hasPrefix("/") {
            return URL(fileURLWithPath: override)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Wscommander", isDirectory: true)
            .appendingPathComponent("ipc", isDirectory: true)
            .appendingPathComponent("api.sock")
    }
}

/// Stable error identifiers sent in `error.data.code`. Wire messages are English and not localized.
public enum AutomationErrorCode: String, Sendable, CaseIterable {
    case parseError, invalidRequest, methodNotFound, invalidParams, internalError
    case permissionDenied, destructiveNotAllowed, notFound, unsupportedLocation, notConnected
    case navigationFailed, timeout, busy, commandUnavailable, ioError, notText
    case unsupportedVersion, cancelled, appNotReady

    public var rpcCode: Int {
        switch self {
        case .parseError: -32700
        case .invalidRequest: -32600
        case .methodNotFound: -32601
        case .invalidParams: -32602
        case .internalError: -32603
        case .permissionDenied: 1002
        case .destructiveNotAllowed: 1003
        case .notFound: 1004
        case .unsupportedLocation: 1005
        case .notConnected: 1006
        case .navigationFailed: 1007
        case .timeout: 1008
        case .busy: 1009
        case .commandUnavailable: 1010
        case .ioError: 1011
        case .notText: 1012
        case .unsupportedVersion: 1013
        case .cancelled: 1014
        case .appNotReady: 1015
        }
    }
}

public struct AutomationError: Error, Equatable, Sendable {
    public let code: AutomationErrorCode
    public let message: String
    /// The parameter the error refers to, such as `params.sources[0].path`.
    public let path: String?

    public init(_ code: AutomationErrorCode, _ message: String, path: String? = nil) {
        self.code = code
        self.message = message
        self.path = path
    }

    /// Maps engine and filesystem errors onto API errors.
    public init(mapping error: Error) {
        if let error = error as? AutomationError { self = error; return }
        if let failure = error as? AutomationSchemaValidator.Failure {
            self.init(.invalidParams, "\(failure.path) \(failure.message)", path: failure.path)
            return
        }
        if error is CancellationError { self.init(.cancelled, "The request was cancelled."); return }
        let nsError = error as NSError
        let missing = (nsError.domain == NSCocoaErrorDomain
                       && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(nsError.code))
            || (nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOENT))
        if missing || (error as? FileInspectionError) == .ioFailure(ENOENT) {
            self.init(.notFound, error.localizedDescription)
        } else {
            self.init(.ioError, error.localizedDescription)
        }
    }

    public var json: JSONValue {
        .object(["code": .int(Int64(code.rpcCode)), "message": .string(message),
                 "data": .compact(["code": .string(code.rawValue), "path": path.map(JSONValue.string)])])
    }

    public init?(json: JSONValue) {
        guard let message = json["message"]?.stringValue else { return nil }
        let code = json["data"]?["code"]?.stringValue.flatMap(AutomationErrorCode.init(rawValue:))
            ?? AutomationErrorCode.allCases.first { $0.rpcCode == json["code"]?.intValue }
            ?? .internalError
        self.init(code, message, path: json["data"]?["path"]?.stringValue)
    }
}

public enum AutomationRequestID: Hashable, Sendable {
    case int(Int64)
    case string(String)

    public var json: JSONValue {
        switch self {
        case .int(let value): .int(value)
        case .string(let value): .string(value)
        }
    }

    public init?(json: JSONValue) {
        switch json {
        case .int(let value): self = .int(value)
        case .string(let value): self = .string(value)
        default: return nil
        }
    }
}

/// One decoded JSON-RPC 2.0 request or notification.
public struct AutomationRequest: Equatable, Sendable {
    public let id: AutomationRequestID?
    public let method: String
    public let params: JSONValue

    public init(id: AutomationRequestID?, method: String, params: JSONValue = .object([:])) {
        self.id = id
        self.method = method
        self.params = params
    }

    public var line: Data {
        JSONValue.compact(["jsonrpc": "2.0", "id": id?.json, "method": .string(method), "params": params]).serialized
    }

    public struct Rejection: Error, Equatable, Sendable {
        public let id: AutomationRequestID?
        public let error: AutomationError
    }

    public static func decode(_ line: Data) -> Result<AutomationRequest, Rejection> {
        guard line.count <= AutomationAPI.maximumMessageBytes else {
            return .failure(Rejection(id: nil, error: AutomationError(.invalidRequest, "The message exceeds 1 MiB.")))
        }
        guard let value = JSONValue.parse(line) else {
            return .failure(Rejection(id: nil, error: AutomationError(.parseError, "The line is not valid JSON.")))
        }
        guard case .object(let members) = value else {
            return .failure(Rejection(id: nil, error: AutomationError(.invalidRequest, "A request must be a JSON object.")))
        }
        let id = members["id"].flatMap(AutomationRequestID.init(json:))
        func reject(_ message: String) -> Result<AutomationRequest, Rejection> {
            .failure(Rejection(id: id, error: AutomationError(.invalidRequest, message)))
        }
        guard members["jsonrpc"] == .string("2.0") else { return reject("\"jsonrpc\" must be \"2.0\".") }
        if let rawID = members["id"], id == nil, !rawID.isNull { return reject("\"id\" must be a string or an integer.") }
        guard let method = members["method"]?.stringValue, !method.isEmpty else { return reject("\"method\" must be a non-empty string.") }
        let params = members["params"] ?? .object([:])
        guard case .object = params else { return reject("\"params\" must be an object.") }
        return .success(AutomationRequest(id: id, method: method, params: params))
    }
}

public enum AutomationResponse {
    public static func success(id: AutomationRequestID, result: JSONValue) -> Data {
        JSONValue.object(["jsonrpc": "2.0", "id": id.json, "result": result]).serialized
    }

    public static func failure(id: AutomationRequestID?, error: AutomationError) -> Data {
        JSONValue.object(["jsonrpc": "2.0", "id": id?.json ?? .null, "error": error.json]).serialized
    }

    /// Decodes a reply line into its id and outcome.
    public static func decode(_ line: Data) -> (id: AutomationRequestID?, outcome: Result<JSONValue, AutomationError>)? {
        guard let value = JSONValue.parse(line), value["jsonrpc"] == .string("2.0") else { return nil }
        let id = value["id"].flatMap(AutomationRequestID.init(json:))
        if let error = value["error"] {
            return (id, .failure(AutomationError(json: error) ?? AutomationError(.internalError, "Malformed error reply.")))
        }
        guard let result = value["result"] else { return nil }
        return (id, .success(result))
    }
}

/// What a method may change. `mutating` needs the user's "Allow file changes" setting.
public enum AutomationTier: String, Sendable, CaseIterable {
    case read, view, mutating
}

public struct AutomationPermissions: Equatable, Sendable {
    public var mutations: Bool
    public var unattendedDestructive: Bool

    public init(mutations: Bool = false, unattendedDestructive: Bool = false) {
        self.mutations = mutations
        self.unattendedDestructive = unattendedDestructive
    }

    public var json: JSONValue { ["mutations": .bool(mutations), "unattendedDestructive": .bool(unattendedDestructive)] }
}

public enum AutomationPaneSelector: String, Sendable, CaseIterable {
    case left, right, active, inactive
}

public enum AutomationPaneSide: String, Sendable, CaseIterable {
    case left, right
}

/// Validation of the typed location and name arguments the API accepts.
public enum AutomationPath {
    public static let maximumPathBytes = 4096
    public static let maximumNameBytes = 255

    private static func invalid(_ path: String, _ message: String) -> AutomationError {
        AutomationError(.invalidParams, "\(path) \(message)", path: path)
    }

    /// Returns an absolute path with `.`, `..`, and empty components removed lexically.
    public static func absolute(_ raw: String, at path: String) throws -> String {
        guard !raw.isEmpty else { throw invalid(path, "must not be empty") }
        guard raw.hasPrefix("/") else { throw invalid(path, "must be an absolute path starting with /") }
        guard !raw.utf8.contains(0) else { throw invalid(path, "must not contain a NUL byte") }
        guard raw.utf8.count <= maximumPathBytes else { throw invalid(path, "must be at most \(maximumPathBytes) bytes") }
        var components: [Substring] = []
        for component in raw.split(separator: "/", omittingEmptySubsequences: true) {
            if component == "." { continue }
            if component == ".." { _ = components.popLast(); continue }
            components.append(component)
        }
        return "/" + components.joined(separator: "/")
    }

    /// Returns a normalized path inside an archive; `""` is the archive root.
    public static func archiveInner(_ raw: String, at path: String) throws -> String {
        guard !raw.utf8.contains(0) else { throw invalid(path, "must not contain a NUL byte") }
        guard raw.utf8.count <= maximumPathBytes else { throw invalid(path, "must be at most \(maximumPathBytes) bytes") }
        guard !raw.hasPrefix("/") else { throw invalid(path, "must be relative to the archive root, without a leading /") }
        let trimmed = raw.hasSuffix("/") ? String(raw.dropLast()) : raw
        guard !trimmed.isEmpty else { return "" }
        for component in trimmed.split(separator: "/", omittingEmptySubsequences: false) {
            guard !component.isEmpty, component != ".", component != ".." else {
                throw invalid(path, "must not contain empty, \".\" or \"..\" components")
            }
        }
        return trimmed
    }

    /// Returns a valid single path component for rename, new folders, and archive names.
    public static func name(_ raw: String, at path: String) throws -> String {
        guard !raw.isEmpty, raw != ".", raw != ".." else { throw invalid(path, "must be a file or folder name") }
        guard !raw.contains("/"), !raw.contains(":"), !raw.utf8.contains(0) else {
            throw invalid(path, "must be a single name without /, : or NUL")
        }
        guard raw.precomposedStringWithCanonicalMapping.utf8.count <= maximumNameBytes,
              raw.decomposedStringWithCanonicalMapping.utf16.count <= maximumNameBytes else {
            throw invalid(path, "is longer than the filesystem allows")
        }
        return raw
    }

    private static func profile(_ value: JSONValue, at path: String) throws -> String {
        guard let profile = value["profile"]?.stringValue, !profile.isEmpty else {
            throw invalid("\(path).profile", "is required for a remote path")
        }
        guard profile.utf8.count <= 256, !profile.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else {
            throw invalid("\(path).profile", "is not a valid profile id")
        }
        return profile
    }

    private static func reject(_ keys: [String], in value: JSONValue, at path: String, type: String) throws {
        for key in keys where value[key] != nil {
            throw invalid("\(path).\(key)", "does not apply to a \(type) path")
        }
    }

    private static func parts(_ value: JSONValue, at path: String) throws -> (type: String, raw: String) {
        guard let type = value["type"]?.stringValue, let raw = value["path"]?.stringValue else {
            throw invalid(path, "must be an object with \"type\" and \"path\"")
        }
        return (type, raw)
    }

    /// Decodes a TypedPath as a pane location (a folder, an archive folder, or a remote folder).
    public static func location(_ value: JSONValue, at path: String) throws -> PaneLocation {
        let (type, raw) = try parts(value, at: path)
        switch type {
        case "local":
            try reject(["archive", "profile"], in: value, at: path, type: type)
            return .local(URL(fileURLWithPath: try absolute(raw, at: "\(path).path"), isDirectory: true))
        case "archive":
            try reject(["profile"], in: value, at: path, type: type)
            guard let archive = value["archive"]?.stringValue else {
                throw invalid("\(path).archive", "is required for an archive path")
            }
            return .archive(archiveURL: URL(fileURLWithPath: try absolute(archive, at: "\(path).archive")),
                            innerPath: try archiveInner(raw, at: "\(path).path"))
        case "remote":
            try reject(["archive"], in: value, at: path, type: type)
            return .remote(profileID: try profile(value, at: path),
                           path: RemotePaneLocationProvider.normalize(try absolute(raw, at: "\(path).path")))
        default:
            throw invalid("\(path).type", "must be \"local\", \"archive\" or \"remote\"")
        }
    }

    /// Decodes a TypedPath as an entry (a file or folder to act on).
    public static func reference(_ value: JSONValue, at path: String) throws -> PaneEntryReference {
        switch try location(value, at: path) {
        case .local(let url):
            return .local(URL(fileURLWithPath: url.path))
        case .archive(let archiveURL, let innerPath):
            return .archive(archiveURL: archiveURL, path: innerPath)
        case .remote(let profileID, let remotePath):
            return .remote(profileID: profileID, path: remotePath)
        }
    }

    public static func json(_ location: PaneLocation) -> JSONValue {
        switch location {
        case .local(let url):
            ["type": "local", "path": .string(url.path)]
        case .archive(let archiveURL, let innerPath):
            ["type": "archive", "archive": .string(archiveURL.path), "path": .string(innerPath)]
        case .remote(let profileID, let path):
            ["type": "remote", "profile": .string(profileID), "path": .string(path)]
        }
    }

    /// Whether two locations name the same place, whatever form their URLs take.
    public static func sameLocation(_ first: PaneLocation, _ second: PaneLocation) -> Bool {
        func key(_ location: PaneLocation) -> JSONValue {
            if case .local(let url) = location {
                return ["type": "local", "path": .string(url.standardizedFileURL.path)]
            }
            return json(location)
        }
        return key(first) == key(second)
    }

    public static func json(_ reference: PaneEntryReference) -> JSONValue {
        switch reference {
        case .local(let url):
            ["type": "local", "path": .string(url.path)]
        case .archive(let archiveURL, let path):
            ["type": "archive", "archive": .string(archiveURL.path), "path": .string(path)]
        case .remote(let profileID, let path):
            ["type": "remote", "profile": .string(profileID), "path": .string(path)]
        }
    }

    public static func json(_ entry: PaneEntry) -> JSONValue {
        .compact([
            "name": .string(entry.name),
            "kind": .string(entry.kind.rawValue),
            "size": entry.size.map { .int(Int64(clamping: $0)) },
            "modified": entry.modifiedAt.map(JSONValue.date),
            "attributes": entry.attributes.map(JSONValue.string),
            "path": json(entry.reference)
        ])
    }
}

/// Splits a result list into a page; `nextOffset` is nil on the last page.
public struct AutomationPage<Element> {
    public let items: ArraySlice<Element>
    public let total: Int
    public let offset: Int
    public var nextOffset: Int? { offset + items.count < total ? offset + items.count : nil }

    public init(_ all: [Element], offset: Int, limit: Int) {
        let start = min(max(offset, 0), all.count)
        items = all[start..<min(all.count, start + max(limit, 0))]
        total = all.count
        self.offset = start
    }
}
