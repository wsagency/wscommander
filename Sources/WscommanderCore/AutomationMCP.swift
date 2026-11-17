import Darwin
import Foundation

/// MCP revisions the bridge serves: the per-request-metadata revision and the handshake-based ones.
public enum MCPProtocol {
    public static let modernVersion = "2026-07-28"
    public static let legacyVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    public static var supportedVersions: [String] { [modernVersion] + legacyVersions }
    public static let versionKey = "io.modelcontextprotocol/protocolVersion"
    public static let clientInfoKey = "io.modelcontextprotocol/clientInfo"
    public static let clientCapabilitiesKey = "io.modelcontextprotocol/clientCapabilities"
    public static let serverInfoKey = "io.modelcontextprotocol/serverInfo"
    public static let unsupportedVersionCode = -32022
    public static let serverName = "ws-commander"
    public static let instructions = "These tools drive the WS Commander file manager running on this Mac. Call get_state first to see both panes. Locations and entries are typed path objects such as {\"type\":\"local\",\"path\":\"/Users/me/Documents\"}. Reading and navigating need the user to enable the API in WS Commander Settings > Automation; tools that change files need \"Allow file changes\" there as well. File operations are queued: they return an operationId at once, so poll get_operation for the result. trash and delete wait for the user's confirmation in WS Commander unless the user allowed unattended destructive operations."

    /// The MCP tool definition for an API method under a protocol revision.
    public static func tool(for method: AutomationMethod, version: String) -> JSONValue? {
        let descriptor = method.descriptor
        guard let name = descriptor.tool else { return nil }
        let readOnly = descriptor.tier == .read
        return .compact([
            "name": .string(name),
            "title": version >= "2025-06-18" ? .string(descriptor.title) : nil,
            "description": .string(descriptor.summary),
            "inputSchema": descriptor.schema,
            "annotations": version >= "2025-03-26" ? [
                "title": .string(descriptor.title),
                "readOnlyHint": .bool(readOnly),
                "destructiveHint": .bool(!readOnly && descriptor.destructive),
                "idempotentHint": .bool(descriptor.idempotent),
                "openWorldHint": .bool(descriptor.openWorld)
            ] : nil
        ])
    }
}

/// Serves MCP over a line-delimited JSON-RPC stream and forwards tool calls to a backend.
public final class AutomationMCPServer: AutomationConnectionHandling, @unchecked Sendable {
    /// Runs one API method for a tool call and blocks until its reply.
    public typealias Backend = @Sendable (_ method: AutomationMethod, _ arguments: JSONValue, _ clientName: String?)
        -> Result<JSONValue, AutomationError>

    private let serverVersion: String
    private let backend: Backend
    private let cancelRunningCall: @Sendable () -> Void
    private let work = DispatchQueue(label: "io.wsagency.Wscommander.mcp.calls")
    private let pending = DispatchGroup()
    private let lock = NSLock()
    private var legacyVersion: String?
    private var legacyClientName: String?
    private var queuedCalls: Set<AutomationRequestID> = []
    private var cancelledCalls: Set<AutomationRequestID> = []
    private var runningCall: AutomationRequestID?

    public init(serverVersion: String, backend: @escaping Backend,
                cancelRunningCall: @escaping @Sendable () -> Void = {}) {
        self.serverVersion = serverVersion
        self.backend = backend
        self.cancelRunningCall = cancelRunningCall
    }

    /// Returns once every accepted tool call has been answered.
    public func waitUntilIdle() { pending.wait() }

    public func closed() {}

    private var serverInfo: JSONValue {
        ["name": .string(MCPProtocol.serverName), "title": "WS Commander", "version": .string(serverVersion)]
    }

    private static func error(id: AutomationRequestID?, code: Int, _ message: String, data: JSONValue? = nil) -> Data {
        JSONValue.object(["jsonrpc": "2.0", "id": id?.json ?? .null,
                          "error": .compact(["code": .int(Int64(code)), "message": .string(message), "data": data])]).serialized
    }

    private func result(id: AutomationRequestID, _ body: [String: JSONValue], modern: Bool) -> Data {
        var body = body
        if modern {
            body["resultType"] = "complete"
            body["_meta"] = [MCPProtocol.serverInfoKey: serverInfo]
        }
        return JSONValue.object(["jsonrpc": "2.0", "id": id.json, "result": .object(body)]).serialized
    }

    public func receive(_ line: Data, reply: @escaping @Sendable (Data) -> Void) {
        guard let message = JSONValue.parse(line) else {
            reply(Self.error(id: nil, code: -32700, "Parse error: the line is not valid JSON."))
            return
        }
        let id = message["id"].flatMap(AutomationRequestID.init(json:))
        guard case .object = message, message["jsonrpc"] == .string("2.0"),
              let method = message["method"]?.stringValue else {
            // Responses are never expected from a client; anything else is not a request.
            if message["method"] == nil, message["result"] != nil || message["error"] != nil { return }
            reply(Self.error(id: id, code: -32600, "Invalid request: expected a JSON-RPC 2.0 request object."))
            return
        }
        let params = message["params"] ?? .object([:])
        guard let id else {
            if method == "notifications/cancelled", let target = params["requestId"].flatMap(AutomationRequestID.init(json:)) {
                cancel(target)
            }
            return
        }
        guard case .object = params else {
            reply(Self.error(id: id, code: -32602, "Invalid params: \"params\" must be an object."))
            return
        }

        if method == "initialize" {
            let requested = params["protocolVersion"]?.stringValue ?? ""
            let version = MCPProtocol.legacyVersions.contains(requested) ? requested : MCPProtocol.legacyVersions[0]
            lock.lock()
            legacyVersion = version
            legacyClientName = params["clientInfo"]?["name"]?.stringValue
            lock.unlock()
            reply(result(id: id, ["protocolVersion": .string(version),
                                  "capabilities": ["tools": ["listChanged": false]],
                                  "serverInfo": serverInfo,
                                  "instructions": .string(MCPProtocol.instructions)], modern: false))
            return
        }

        let meta = params["_meta"]
        let version: String, clientName: String?, modern: Bool
        if let declared = meta?[MCPProtocol.versionKey] {
            guard let requested = declared.stringValue, requested == MCPProtocol.modernVersion else {
                reply(Self.error(id: id, code: MCPProtocol.unsupportedVersionCode, "Unsupported protocol version",
                                 data: ["supported": .array(MCPProtocol.supportedVersions.map(JSONValue.string)),
                                        "requested": declared]))
                return
            }
            guard case .object? = meta?[MCPProtocol.clientCapabilitiesKey] else {
                reply(Self.error(id: id, code: -32602,
                                 "Invalid params: _meta[\"\(MCPProtocol.clientCapabilitiesKey)\"] is required on every request."))
                return
            }
            (version, modern) = (requested, true)
            clientName = meta?[MCPProtocol.clientInfoKey]?["name"]?.stringValue
        } else {
            lock.lock()
            let negotiated = legacyVersion, name = legacyClientName
            lock.unlock()
            guard let negotiated else {
                reply(Self.error(id: id, code: -32602,
                                 "Invalid params: the request carries no protocol version. Send _meta[\"\(MCPProtocol.versionKey)\"] (supported: \(MCPProtocol.modernVersion)) or start with initialize (supported: \(MCPProtocol.legacyVersions.joined(separator: ", ")))."))
                return
            }
            (version, modern, clientName) = (negotiated, false, name)
        }

        switch method {
        case "ping":
            reply(result(id: id, [:], modern: modern))
        case "server/discover" where modern:
            reply(result(id: id, ["supportedVersions": .array(MCPProtocol.supportedVersions.map(JSONValue.string)),
                                  "capabilities": ["tools": [:]],
                                  "instructions": .string(MCPProtocol.instructions),
                                  "ttlMs": 3_600_000, "cacheScope": "public"], modern: true))
        case "tools/list":
            var body: [String: JSONValue] = [
                "tools": .array(AutomationMethod.toolMethods.compactMap { MCPProtocol.tool(for: $0, version: version) })
            ]
            if modern {
                body["ttlMs"] = 3_600_000
                body["cacheScope"] = "public"
            }
            reply(result(id: id, body, modern: modern))
        case "tools/call":
            guard let name = params["name"]?.stringValue else {
                reply(Self.error(id: id, code: -32602, "Invalid params: \"name\" must be a string."))
                return
            }
            guard let tool = AutomationMethod.tool(named: name) else {
                reply(Self.error(id: id, code: -32602, "Unknown tool: \(name)"))
                return
            }
            let arguments: JSONValue
            switch params["arguments"] {
            case nil, .null?: arguments = .object([:])
            case .object(let members)?: arguments = .object(members)
            default:
                reply(Self.error(id: id, code: -32602, "Invalid params: \"arguments\" must be an object."))
                return
            }
            lock.lock()
            queuedCalls.insert(id)
            lock.unlock()
            pending.enter()
            work.async { [self] in
                defer { pending.leave() }
                lock.lock()
                queuedCalls.remove(id)
                let wasCancelled = cancelledCalls.remove(id) != nil
                if !wasCancelled { runningCall = id }
                lock.unlock()
                // A cancelled request gets no further messages.
                guard !wasCancelled else { return }
                let outcome = backend(tool, arguments, clientName)
                lock.lock()
                runningCall = nil
                let cancelledWhileRunning = cancelledCalls.remove(id) != nil
                lock.unlock()
                guard !cancelledWhileRunning else { return }
                var body: [String: JSONValue]
                switch outcome {
                case .success(let value):
                    body = ["content": [["type": "text", "text": .string(value.serializedString)]], "isError": false]
                    if version >= "2025-06-18" { body["structuredContent"] = value }
                case .failure(let failure):
                    body = ["content": [["type": "text", "text": .string("\(failure.code.rawValue): \(failure.message)")]],
                            "isError": true]
                }
                reply(result(id: id, body, modern: modern))
            }
        default:
            reply(Self.error(id: id, code: -32601, "Method not found: \(method)"))
        }
    }

    private func cancel(_ id: AutomationRequestID) {
        lock.lock()
        let isRunning = runningCall == id
        if isRunning || queuedCalls.contains(id) { cancelledCalls.insert(id) }
        lock.unlock()
        if isRunning { cancelRunningCall() }
    }
}

/// The bridge's connection to the app: connects on demand, identifies the MCP client, and
/// reconnects after the app restarts. It never launches the app.
public final class AutomationBridgeBackend: @unchecked Sendable {
    private let socketURL: URL
    private let bridgeVersion: String
    private let callTimeout: TimeInterval
    private let lock = NSLock()
    private var client: AutomationSocketClient?
    private var identifiedAs: String?

    public init(socketURL: URL, bridgeVersion: String, callTimeout: TimeInterval = 600) {
        self.socketURL = socketURL
        self.bridgeVersion = bridgeVersion
        self.callTimeout = callTimeout
    }

    static let unavailable = AutomationError(.appNotReady,
        "WS Commander is not running or its automation API is turned off. Ask the user to open WS Commander and turn on Settings > Automation > Enable local automation API, then try again.")

    private func currentClient() -> AutomationSocketClient? {
        lock.lock()
        defer { lock.unlock() }
        return client
    }

    private func connected(as name: String) -> Result<AutomationSocketClient, AutomationError> {
        lock.lock()
        defer { lock.unlock() }
        do {
            let client = try self.client ?? AutomationSocketClient(socketURL: socketURL)
            self.client = client
            if identifiedAs != name {
                let hello = try client.call(AutomationMethod.hello.rawValue,
                                            ["client": ["name": .string(name), "version": .string(bridgeVersion)],
                                             "apiVersion": .int(Int64(AutomationAPI.version))], timeout: 15)
                if case .failure(let failure) = hello { return .failure(failure) }
                identifiedAs = name
            }
            return .success(client)
        } catch {
            client = nil
            identifiedAs = nil
            return .failure(Self.unavailable)
        }
    }

    private func drop(_ failed: AutomationSocketClient) {
        lock.lock()
        if client === failed {
            client = nil
            identifiedAs = nil
        }
        lock.unlock()
    }

    public func call(_ method: AutomationMethod, _ arguments: JSONValue, clientName: String?) -> Result<JSONValue, AutomationError> {
        let name = String((clientName ?? "MCP client").prefix(80))
        // A kept connection may belong to a copy of the app that has quit: retry once on a fresh one.
        for attempt in 0..<2 {
            let reused = currentClient() != nil
            switch connected(as: name) {
            case .failure(let failure):
                if reused, attempt == 0, failure == Self.unavailable { continue }
                return .failure(failure)
            case .success(let client):
                do {
                    return try client.call(method.rawValue, arguments, timeout: callTimeout)
                } catch AutomationSocketError.timedOut {
                    drop(client)
                    return .failure(AutomationError(.timeout, "WS Commander did not answer \(method.rawValue) in time."))
                } catch {
                    drop(client)
                    if reused, attempt == 0 { continue }
                    return .failure(Self.unavailable)
                }
            }
        }
        return .failure(Self.unavailable)
    }

    public func cancelRunningCall() { currentClient()?.cancelCurrentCall() }
}

/// Entry point of the `wsc-mcp` helper.
public enum AutomationBridge {
    static let usage = """
    Usage: wsc-mcp [--version | --help]

    Serves WS Commander's automation tools as an MCP server on standard input and output.
    Start it from an MCP client, for example with the command "wsc mcp".
    WS Commander must be running with Settings > Automation enabled.

    """

    /// The version of the app bundle that contains the helper (`Contents/Helpers/wsc-mcp`).
    static func bundleVersion(executable: URL? = Bundle.main.executableURL) -> String {
        guard let contents = executable?.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent(),
              let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist")),
              let version = info["CFBundleShortVersionString"] as? String else { return "0" }
        return version
    }

    public static func run(arguments: [String] = CommandLine.arguments,
                           environment: [String: String] = ProcessInfo.processInfo.environment) -> Int32 {
        signal(SIGPIPE, SIG_IGN)
        let version = bundleVersion()
        if arguments.dropFirst().contains("--version") {
            print("wsc-mcp \(version)")
            return 0
        }
        if arguments.count > 1 {
            let isHelp = arguments.dropFirst().allSatisfy { $0 == "--help" || $0 == "-h" }
            FileHandle(fileDescriptor: isHelp ? STDOUT_FILENO : STDERR_FILENO).write(Data(usage.utf8))
            return isHelp ? 0 : 2
        }
        let backend = AutomationBridgeBackend(socketURL: AutomationAPI.defaultSocketURL(environment: environment),
                                              bridgeVersion: version)
        let server = AutomationMCPServer(serverVersion: version, backend: { backend.call($0, $1, clientName: $2) },
                                         cancelRunningCall: { backend.cancelRunningCall() })
        let outputLock = NSLock()
        while let line = readLine(strippingNewline: true) {
            guard !line.isEmpty else { continue }
            server.receive(Data(line.utf8)) { reply in
                var message = reply
                message.append(0x0a)
                outputLock.lock()
                message.withUnsafeBytes { buffer in
                    var offset = 0
                    while offset < buffer.count {
                        let count = write(STDOUT_FILENO, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                        if count > 0 { offset += count } else if count < 0, errno == EINTR { continue } else { break }
                    }
                }
                outputLock.unlock()
            }
        }
        // Standard input closed: answer the calls already accepted, then exit.
        server.waitUntilIdle()
        return 0
    }
}
