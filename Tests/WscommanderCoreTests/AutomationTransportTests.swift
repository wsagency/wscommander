import Darwin
import Foundation
import XCTest
@testable import WscommanderCore

final class AutomationValueTests: XCTestCase {
    func testJSONValuesKeepIntegersBooleansAndStayOnOneLine() throws {
        let parsed = try XCTUnwrap(JSONValue.parse(Data(#"{"i":7,"big":9007199254740993,"f":1.5,"whole":3.0,"t":true,"n":null,"s":"a\nb","a":[1,"x"]}"#.utf8)))
        XCTAssertEqual(parsed["i"], .int(7))
        XCTAssertEqual(parsed["big"], .int(9_007_199_254_740_993))
        XCTAssertEqual(parsed["f"], .double(1.5))
        XCTAssertEqual(parsed["whole"]?.intValue, 3)
        XCTAssertEqual(parsed["t"], .bool(true))
        XCTAssertNotEqual(parsed["t"], .int(1))
        XCTAssertEqual(parsed["n"], .null)
        XCTAssertEqual(parsed["a"]?.arrayValue?.count, 2)
        let line = parsed.serialized
        XCTAssertFalse(line.contains(0x0a))
        XCTAssertEqual(JSONValue.parse(line), parsed)
        XCTAssertEqual(JSONValue.object(["b": 1, "a": "/x/y"]).serializedString, #"{"a":"/x/y","b":1}"#)
        XCTAssertNil(JSONValue.parse(Data("{".utf8)))
        XCTAssertEqual(JSONValue.compact(["a": 1, "b": nil]), ["a": 1])
        XCTAssertEqual(JSONValue.date(Date(timeIntervalSince1970: 0)), "1970-01-01T00:00:00Z")
    }

    func testSchemaValidatorReportsTheFailingParameter() {
        let schema: JSONValue = [
            "type": "object",
            "properties": [
                "name": ["type": "string", "minLength": 1, "maxLength": 3],
                "count": ["type": "integer", "minimum": 1, "maximum": 5],
                "flag": ["type": "boolean"],
                "mode": ["type": "string", "enum": ["a", "b"]],
                "ratio": ["type": "number", "maximum": 1],
                "items": ["type": "array", "items": ["type": "object", "properties": ["x": ["type": "integer"]],
                                                     "required": ["x"], "additionalProperties": false],
                          "minItems": 1, "maxItems": 2]
            ],
            "required": ["name"], "additionalProperties": false
        ]
        func failure(_ value: JSONValue) -> AutomationSchemaValidator.Failure? {
            do { try AutomationSchemaValidator.validate(value, against: schema); return nil }
            catch { return error as? AutomationSchemaValidator.Failure }
        }
        XCTAssertNil(failure(["name": "abc", "count": 5, "flag": false, "mode": "b", "ratio": 0.5, "items": [["x": 1]]]))
        XCTAssertEqual(failure([:])?.path, "params.name")
        XCTAssertEqual(failure(["name": 3])?.message, "must be a string")
        XCTAssertEqual(failure(["name": ""])?.message, "must not be empty")
        XCTAssertEqual(failure(["name": "abcd"])?.path, "params.name")
        XCTAssertEqual(failure(["name": "a", "count": 0])?.path, "params.count")
        XCTAssertEqual(failure(["name": "a", "count": 6])?.path, "params.count")
        XCTAssertEqual(failure(["name": "a", "count": 1.5])?.message, "must be an integer")
        XCTAssertEqual(failure(["name": "a", "count": "2"])?.path, "params.count")
        XCTAssertEqual(failure(["name": "a", "flag": 1])?.path, "params.flag")
        XCTAssertEqual(failure(["name": "a", "mode": "c"])?.path, "params.mode")
        XCTAssertEqual(failure(["name": "a", "ratio": 2])?.path, "params.ratio")
        XCTAssertEqual(failure(["name": "a", "items": []])?.path, "params.items")
        XCTAssertEqual(failure(["name": "a", "items": [["x": 1], ["x": 2], ["x": 3]]])?.path, "params.items")
        XCTAssertEqual(failure(["name": "a", "items": [["x": 1], ["y": 2]]])?.path, "params.items[1].x")
        XCTAssertEqual(failure(["name": "a", "items": [["x": 1, "z": 2]]])?.path, "params.items[0].z")
        XCTAssertEqual(failure(["name": "a", "other": 1])?.path, "params.other")
        XCTAssertEqual(failure("text")?.message, "must be an object")
    }

    func testPagesAndUTF8Prefixes() {
        let page = AutomationPage(Array(0..<10), offset: 8, limit: 5)
        XCTAssertEqual(Array(page.items), [8, 9])
        XCTAssertNil(page.nextOffset)
        XCTAssertEqual(AutomationPage(Array(0..<10), offset: 0, limit: 4).nextOffset, 4)
        XCTAssertEqual(AutomationPage(Array(0..<3), offset: 9, limit: 4).offset, 3)
        XCTAssertEqual(AutomationPage([Int](), offset: 0, limit: 4).total, 0)

        let euro = Data("a€".utf8)
        XCTAssertEqual(AutomationFileService.completeUTF8Prefix(euro), 4)
        XCTAssertEqual(AutomationFileService.completeUTF8Prefix(euro.prefix(3)), 1)
        XCTAssertEqual(AutomationFileService.completeUTF8Prefix(euro.prefix(2)), 1)
        XCTAssertEqual(AutomationFileService.completeUTF8Prefix(Data("ab".utf8)), 2)
        XCTAssertEqual(AutomationFileService.completeUTF8Prefix(Data()), 0)
        XCTAssertEqual(AutomationFileService.completeUTF8Prefix(Data("😀".utf8).prefix(3)), 0)
    }

    func testAutomationSettingsDefaultOffAndOlderSettingsFilesStillLoad() throws {
        XCTAssertEqual(ApplicationSettings.default.automation, AutomationSettings(enabled: false, allowMutations: false,
                                                                                  allowUnattendedDestructive: false))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(ApplicationSettings.default)) as? [String: Any])
        XCTAssertNotNil(object["automation"])
        object["automation"] = nil
        let older = try JSONDecoder().decode(ApplicationSettings.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(older, .default, "a settings file from before the API keeps it off")

        var enabled = ApplicationSettings.default
        enabled.automation = AutomationSettings(enabled: true, allowMutations: true, allowUnattendedDestructive: true)
        let fixture = try AutomationFixture(self)
        let store = SettingsStore(url: fixture.root.appendingPathComponent("settings.json"))
        try store.save(enabled)
        XCTAssertEqual(try store.loadOrBackup().settings, enabled)
    }
}

final class PaneConflictPolicyTests: XCTestCase {
    func testPresetsAnswerOnlyWhatTheConflictSheetCouldAnswer() {
        XCTAssertNil(PaneConflictPolicy.ask.presetResolution(isTypeMismatch: false, allowsKeepBoth: true))
        XCTAssertEqual(PaneConflictPolicy.skip.presetResolution(isTypeMismatch: true, allowsKeepBoth: false), .skipAll)
        XCTAssertEqual(PaneConflictPolicy.keepBoth.presetResolution(isTypeMismatch: true, allowsKeepBoth: true), .keepBothAll)
        XCTAssertNil(PaneConflictPolicy.keepBoth.presetResolution(isTypeMismatch: false, allowsKeepBoth: false))
        XCTAssertEqual(PaneConflictPolicy.overwrite.presetResolution(isTypeMismatch: false, allowsKeepBoth: true), .replaceAll)
        XCTAssertNil(PaneConflictPolicy.overwrite.presetResolution(isTypeMismatch: true, allowsKeepBoth: true))
        XCTAssertEqual(PaneConflictPolicy.overwriteOlder.presetResolution(isTypeMismatch: false, allowsKeepBoth: false), .replaceAllOlder)
        XCTAssertNil(PaneConflictPolicy.overwriteOlder.presetResolution(isTypeMismatch: true, allowsKeepBoth: false))

        let operation = PaneOperation.copy([.local(URL(fileURLWithPath: "/a"))], to: .local(URL(fileURLWithPath: "/b")))
        XCTAssertEqual(operation.conflictPolicy, .ask)
        let preset = operation.withConflictPolicy(.skip)
        XCTAssertEqual(preset.id, operation.id)
        XCTAssertEqual(preset.withSettings(OperationSettings(cloneEnabled: false)).conflictPolicy, .skip)
    }

    func testPolicyDrivesTheCopyEngineWithoutAskingExceptOnATypeClash() async throws {
        let fixture = try AutomationFixture(self)
        let source = fixture.file, destination = fixture.right.appendingPathComponent("a.txt")
        let operations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: []))
        let asked = AutomationPermissionsBox(AutomationPermissions())
        func copy(_ policy: PaneConflictPolicy) async -> PaneOperationReport {
            await operations.perform(PaneOperation.copy([.local(source)], to: .local(fixture.right)).withConflictPolicy(policy),
                                     resolveConflict: { _ in
                asked.set(AutomationPermissions(mutations: true))
                return .skip
            })
        }
        try Data("existing".utf8).write(to: destination)

        let skipped = await copy(.skip)
        XCTAssertEqual(skipped.items.map(\.outcome), [.skipped])
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "existing")

        let kept = await copy(.keepBoth)
        XCTAssertEqual(kept.items.map(\.outcome), [.completed])
        XCTAssertEqual(try String(contentsOf: fixture.right.appendingPathComponent("a (2).txt"), encoding: .utf8), "alpha\nbeta\n")
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "existing")

        let replaced = await copy(.overwrite)
        XCTAssertEqual(replaced.items.map(\.outcome), [.completed])
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "alpha\nbeta\n")
        XCTAssertFalse(asked.get().mutations, "a preset policy never opens the conflict sheet for a file clash")

        try FileManager.default.removeItem(atPath: fixture.root.path + "/right/a.txt")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        try Data("inside".utf8).write(to: destination.appendingPathComponent("inner.txt"))
        let clash = await copy(.overwrite)
        XCTAssertTrue(asked.get().mutations, "a file never replaces a folder automatically: the user is asked")
        XCTAssertEqual(clash.items.map(\.outcome), [.skipped])
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("inner.txt"), encoding: .utf8), "inside")
    }
}

final class AutomationSocketTests: XCTestCase {
    private var fixture: AutomationFixture!
    private var host: FakeAutomationHost!
    private var dispatcher: AutomationDispatcher!
    private var server: AutomationSocketServer!
    private var events: ReplyCollector!

    override func setUpWithError() throws {
        fixture = try AutomationFixture(self)
        host = FakeAutomationHost()
        host.entries = [FakeAutomationHost.entry("a.txt")]
        dispatcher = AutomationDispatcher(host: host, permissions: { AutomationPermissions() }, homeDirectory: fixture.root.path)
        server = AutomationSocketServer(socketURL: fixture.socketURL, maximumConnections: 2, maximumMessageBytes: 4096)
        events = ReplyCollector()
    }

    override func tearDown() {
        server?.stop()
        dispatcher?.shutdown()
    }

    private func start() throws {
        let dispatcher = dispatcher!, events = events!
        try server.start(connected: { peer in
            events.add(JSONValue.object(["event": "connected", "pid": .int(Int64(peer.processID))]).serialized)
            return AutomationSession(dispatcher: dispatcher, processID: peer.processID) { name in
                events.add(JSONValue.object(["event": "identified", "name": .string(name)]).serialized)
            }
        }, disconnected: { _ in events.add(JSONValue.object(["event": "disconnected"]).serialized) })
    }

    private func mode(_ url: URL) throws -> Int {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw CocoaError(.fileNoSuchFile) }
        return Int(info.st_mode & 0o777)
    }

    func testLineBufferSplitsMessagesAcrossChunksAndLimitsTheirSize() {
        var buffer = AutomationLineBuffer(maximumBytes: 8)
        XCTAssertEqual(buffer.append(Data("ab".utf8)).lines, [])
        let split = buffer.append(Data("c\n\r\n\nde\r\nf".utf8))
        XCTAssertEqual(split.lines.map { String(decoding: $0, as: UTF8.self) }, ["abc", "de\r"])
        XCTAssertFalse(split.overflow)
        XCTAssertTrue(buffer.append(Data("12345678".utf8)).overflow, "an unterminated message past the limit overflows")
        var second = AutomationLineBuffer(maximumBytes: 4)
        let long = second.append(Data("ok\ntoolong\nnext\n".utf8))
        XCTAssertEqual(long.lines.map { String(decoding: $0, as: UTF8.self) }, ["ok"])
        XCTAssertTrue(long.overflow)
    }

    func testEndpointIsPrivateAndServesRequestsOverTheSocket() async throws {
        try start()
        XCTAssertTrue(server.isRunning)
        XCTAssertEqual(try mode(fixture.socketURL.deletingLastPathComponent()), 0o700)
        XCTAssertEqual(try mode(fixture.socketURL), 0o600)
        var info = stat()
        XCTAssertEqual(lstat(fixture.socketURL.path, &info), 0)
        XCTAssertEqual(info.st_mode & S_IFMT, S_IFSOCK)

        let client = try AutomationSocketClient(socketURL: fixture.socketURL)
        let hello = try client.call("api.hello", ["client": ["name": "socket-test"]]).get()
        XCTAssertEqual(hello["apiVersion"], 1)
        let listed = try client.call("pane.list", ["pane": "left"]).get()
        XCTAssertEqual(listed["entries"]?.arrayValue?.first?["name"], "a.txt")
        let refused = try client.call("operation.trash", ["paths": [AutomationFixture.local(fixture.file)]])
        XCTAssertEqual(refused.errorCode, .permissionDenied)
        let unknown = try client.call("no.such")
        XCTAssertEqual(unknown.errorCode, .methodNotFound)

        try client.send(line: Data("not json".utf8))
        let invalid = try XCTUnwrap(AutomationResponse.decode(try client.readLine(timeout: 5)))
        XCTAssertNil(invalid.id)
        XCTAssertEqual(invalid.outcome.errorCode, .parseError)
        let after = try client.call("app.state").get()
        XCTAssertEqual(after["activePane"], "left", "a rejected line does not end the connection")

        let connected = try await events.next()
        XCTAssertEqual(connected["event"], "connected")
        XCTAssertEqual(connected["pid"], .int(Int64(getpid())), "the peer process is identified")
        let identified = try await events.next()
        XCTAssertEqual(identified["name"], "socket-test")
    }

    func testConnectionsAreLimitedAndOversizedMessagesCloseTheConnection() async throws {
        try start()
        let first = try AutomationSocketClient(socketURL: fixture.socketURL)
        let second = try AutomationSocketClient(socketURL: fixture.socketURL)
        _ = try first.call("app.state").get()
        _ = try second.call("app.state").get()
        let third = try AutomationSocketClient(socketURL: fixture.socketURL)
        let busy = try XCTUnwrap(AutomationResponse.decode(try third.readLine(timeout: 5)))
        XCTAssertEqual(busy.outcome.errorCode, .busy)
        XCTAssertThrowsError(try third.readLine(timeout: 5)) { XCTAssertEqual($0 as? AutomationSocketError, .closed) }

        try first.send(line: Data(repeating: 0x61, count: 5000))
        let tooLong = try XCTUnwrap(AutomationResponse.decode(try first.readLine(timeout: 5)))
        XCTAssertEqual(tooLong.outcome.errorCode, .invalidRequest)
        XCTAssertThrowsError(try first.readLine(timeout: 5)) { XCTAssertEqual($0 as? AutomationSocketError, .closed) }
        _ = try second.call("app.state").get()

        // The freed slot is usable again once the server has noticed the disconnect.
        var reconnected: JSONValue?
        for _ in 0..<200 where reconnected == nil {
            let retry = try AutomationSocketClient(socketURL: fixture.socketURL)
            reconnected = try? retry.call("app.state", timeout: 1).get()
            if reconnected == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        }
        XCTAssertNotNil(reconnected)
    }

    func testStopRemovesTheSocketAndDisconnectsClients() async throws {
        try start()
        let client = try AutomationSocketClient(socketURL: fixture.socketURL)
        _ = try client.call("app.state").get()
        server.stop()
        XCTAssertFalse(server.isRunning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.socketURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.socketURL.deletingLastPathComponent().path),
                      "stopping removes the socket only")
        XCTAssertThrowsError(try client.call("app.state", timeout: 5))
        XCTAssertThrowsError(try AutomationSocketClient(socketURL: fixture.socketURL)) {
            XCTAssertEqual($0 as? AutomationSocketError, .notRunning)
        }
        _ = try await events.next()
        let disconnected = try await events.next()
        XCTAssertEqual(disconnected["event"], "disconnected")
        try start()
        XCTAssertTrue(server.isRunning, "the endpoint can be turned on again")
        _ = try AutomationSocketClient(socketURL: fixture.socketURL).call("app.state").get()
    }

    func testStaleSocketIsReplacedButALiveEndpointAndForeignFilesAreLeftAlone() throws {
        try start()
        let other = AutomationSocketServer(socketURL: fixture.socketURL)
        XCTAssertThrowsError(try other.start(connected: { _ in fatalError("never connected") })) {
            XCTAssertEqual($0 as? AutomationSocketError, .alreadyServed)
        }
        _ = try AutomationSocketClient(socketURL: fixture.socketURL).call("app.state").get()
        server.stop()

        // A socket file left behind by a crashed copy: bound, but nobody listens.
        let stale = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(fixture.socketURL.path.utf8)) }
        XCTAssertEqual(withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(stale, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }, 0)
        close(stale)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.socketURL.path))
        try start()
        _ = try AutomationSocketClient(socketURL: fixture.socketURL).call("app.state").get()
        server.stop()

        try Data("mine".utf8).write(to: fixture.socketURL)
        XCTAssertThrowsError(try start())
        XCTAssertEqual(try String(contentsOf: fixture.socketURL, encoding: .utf8), "mine", "a file that is not a socket is never removed")
        server.stop()
        XCTAssertEqual(try String(contentsOf: fixture.socketURL, encoding: .utf8), "mine")
    }

    func testSocketFolderMustBeAPrivateRealDirectory() throws {
        let elsewhere = fixture.root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: fixture.socketURL.deletingLastPathComponent(), withDestinationURL: elsewhere)
        XCTAssertThrowsError(try start()) {
            guard case .insecureDirectory? = $0 as? AutomationSocketError else { return XCTFail("unexpected error \($0)") }
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path), [])

        let long = AutomationSocketServer(socketURL: fixture.root.appendingPathComponent(String(repeating: "d", count: 120), isDirectory: true)
            .appendingPathComponent("api.sock"))
        XCTAssertThrowsError(try long.start(connected: { _ in fatalError("never connected") })) {
            XCTAssertEqual($0 as? AutomationSocketError, .pathTooLong)
        }
        XCTAssertEqual(AutomationAPI.defaultSocketURL(environment: [AutomationAPI.socketEnvironmentKey: "/tmp/x.sock"]).path, "/tmp/x.sock")
        XCTAssertTrue(AutomationAPI.defaultSocketURL(environment: [AutomationAPI.socketEnvironmentKey: "relative.sock"]).path
            .hasSuffix("/Wscommander/ipc/api.sock"), "a relative override is ignored")
    }
}

final class AutomationMCPServerTests: XCTestCase {
    private final class Backend: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [(method: AutomationMethod, arguments: JSONValue, client: String?)] = []
        var result: Result<JSONValue, AutomationError> = .success(["ok": true])
        let gate = DispatchSemaphore(value: 0)
        var blocks = false
        var cancellations = 0
        var calls: [(method: AutomationMethod, arguments: JSONValue, client: String?)] { lock.lock(); defer { lock.unlock() }; return stored }

        func call(_ method: AutomationMethod, _ arguments: JSONValue, _ client: String?) -> Result<JSONValue, AutomationError> {
            lock.lock()
            stored.append((method, arguments, client))
            lock.unlock()
            if blocks { gate.wait() }
            return result
        }
    }

    private var backend: Backend!
    private var server: AutomationMCPServer!
    private var replies: ReplyCollector!
    private let modernMeta: JSONValue = [
        MCPProtocol.versionKey: "2026-07-28", MCPProtocol.clientCapabilitiesKey: [:],
        MCPProtocol.clientInfoKey: ["name": "modern-client", "version": "3"]
    ]

    override func setUp() {
        let backend = Backend()
        self.backend = backend
        server = AutomationMCPServer(serverVersion: "1.2.3", backend: { backend.call($0, $1, $2) },
                                     cancelRunningCall: { backend.cancellations += 1 })
        replies = ReplyCollector()
    }

    private func send(_ message: JSONValue) { server.receive(message.serialized, reply: replies.add) }

    private func request(_ id: Int64, _ method: String, _ params: JSONValue? = nil) async throws -> JSONValue {
        send(.compact(["jsonrpc": "2.0", "id": .int(id), "method": .string(method), "params": params]))
        let reply = try await replies.next()
        XCTAssertEqual(reply["id"], .int(id))
        XCTAssertEqual(reply["jsonrpc"], "2.0")
        return reply
    }

    private func initialize(_ version: String) async throws -> JSONValue {
        try await request(1, "initialize", ["protocolVersion": .string(version), "capabilities": [:],
                                            "clientInfo": ["name": "legacy-client", "version": "1"]])
    }

    func testInitializeNegotiatesAHandshakeRevision() async throws {
        let reply = try await initialize("2025-06-18")
        XCTAssertEqual(reply["result"]?["protocolVersion"], "2025-06-18")
        XCTAssertEqual(reply["result"]?["capabilities"], ["tools": ["listChanged": false]])
        XCTAssertEqual(reply["result"]?["serverInfo"], ["name": "ws-commander", "title": "WS Commander", "version": "1.2.3"])
        XCTAssertFalse((reply["result"]?["instructions"]?.stringValue ?? "").isEmpty)
        XCTAssertNil(reply["result"]?["resultType"], "handshake revisions have no resultType")

        for unknown in ["2026-07-28", "1999-01-01", ""] {
            let fallback = try await initialize(unknown)
            XCTAssertEqual(fallback["result"]?["protocolVersion"], "2025-11-25", "an unknown revision gets the newest handshake revision")
        }
        send(["jsonrpc": "2.0", "method": "notifications/initialized"])
        let ping = try await request(2, "ping")
        XCTAssertEqual(ping["result"], [:])
        XCTAssertEqual(replies.count, 5, "the notification got no reply")
    }

    func testRequestsWithoutAProtocolVersionAreRejectedBeforeInitialize() async throws {
        for method in ["tools/list", "tools/call", "server/discover", "ping"] {
            let reply = try await request(7, method, ["name": "get_state"])
            XCTAssertEqual(reply["error"]?["code"], -32602, method)
            XCTAssertTrue(reply["error"]?["message"]?.stringValue?.contains("2026-07-28") == true)
        }
        XCTAssertTrue(backend.calls.isEmpty)
    }

    func testStatelessRevisionDiscoversListsAndCallsWithPerRequestMetadata() async throws {
        let discovered = try await request(1, "server/discover", ["_meta": modernMeta])
        let result = try XCTUnwrap(discovered["result"])
        XCTAssertEqual(result["resultType"], "complete")
        XCTAssertEqual(result["supportedVersions"], ["2026-07-28", "2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"])
        XCTAssertEqual(result["capabilities"], ["tools": [:]])
        XCTAssertEqual(result["_meta"]?[MCPProtocol.serverInfoKey]?["version"], "1.2.3")
        XCTAssertEqual(result["ttlMs"], 3_600_000)
        XCTAssertEqual(result["cacheScope"], "public")

        let listed = try await request(2, "tools/list", ["_meta": modernMeta])
        XCTAssertEqual(listed["result"]?["resultType"], "complete")
        XCTAssertEqual(listed["result"]?["cacheScope"], "public")
        XCTAssertNotNil(listed["result"]?["ttlMs"]?.intValue)
        XCTAssertEqual(listed["result"]?["tools"]?.arrayValue?.count, AutomationMethod.toolMethods.count)

        let called = try await request(3, "tools/call", ["name": "list_directory", "arguments": ["pane": "left"], "_meta": modernMeta])
        XCTAssertEqual(called["result"]?["resultType"], "complete")
        XCTAssertEqual(called["result"]?["isError"], false)
        XCTAssertEqual(called["result"]?["structuredContent"], ["ok": true])
        XCTAssertEqual(called["result"]?["_meta"]?[MCPProtocol.serverInfoKey]?["name"], "ws-commander")
        XCTAssertEqual(backend.calls.last?.method, .paneList)
        XCTAssertEqual(backend.calls.last?.arguments, ["pane": "left"])
        XCTAssertEqual(backend.calls.last?.client, "modern-client")

        let unsupported = try await request(4, "tools/list", ["_meta": [MCPProtocol.versionKey: "2025-11-25", MCPProtocol.clientCapabilitiesKey: [:]]])
        XCTAssertEqual(unsupported["error"]?["code"], -32022)
        XCTAssertEqual(unsupported["error"]?["data"]?["requested"], "2025-11-25")
        XCTAssertEqual(unsupported["error"]?["data"]?["supported"]?.arrayValue?.first, "2026-07-28")
        let malformed = try await request(5, "tools/list", ["_meta": [MCPProtocol.versionKey: "2026-07-28"]])
        XCTAssertEqual(malformed["error"]?["code"], -32602, "client capabilities are required on every request")
        let unknown = try await request(6, "resources/list", ["_meta": modernMeta])
        XCTAssertEqual(unknown["error"]?["code"], -32601)
    }

    func testToolDefinitionsFollowTheNegotiatedRevisionAndTheMethodCatalog() async throws {
        _ = try await initialize("2025-11-25")
        let tools = try unwrapped(try await request(2, "tools/list")["result"]?["tools"]?.arrayValue)
        XCTAssertEqual(tools.compactMap { $0["name"]?.stringValue }, AutomationMethod.toolMethods.compactMap { $0.descriptor.tool })
        for tool in tools {
            let name = try XCTUnwrap(tool["name"]?.stringValue)
            let method = try XCTUnwrap(AutomationMethod.tool(named: name))
            XCTAssertEqual(tool["inputSchema"], method.descriptor.schema, "one schema validates the call and describes the tool")
            XCTAssertEqual(tool["inputSchema"]?["type"], "object")
            XCTAssertFalse((tool["description"]?.stringValue ?? "").isEmpty)
            XCTAssertFalse((tool["title"]?.stringValue ?? "").isEmpty)
            let annotations = try XCTUnwrap(tool["annotations"])
            XCTAssertEqual(annotations["readOnlyHint"], .bool(method.descriptor.tier == .read), name)
            XCTAssertEqual(annotations["destructiveHint"], .bool(method.descriptor.destructive), name)
            XCTAssertNotNil(annotations["idempotentHint"]?.boolValue)
            XCTAssertNotNil(annotations["openWorldHint"]?.boolValue)
        }
        let byName = Dictionary(uniqueKeysWithValues: tools.map { ($0["name"]?.stringValue ?? "", $0["annotations"] ?? .null) })
        XCTAssertEqual(byName["get_state"]?["readOnlyHint"], true)
        XCTAssertEqual(byName["navigate_pane"]?["readOnlyHint"], false)
        XCTAssertEqual(byName["navigate_pane"]?["destructiveHint"], false)
        XCTAssertEqual(byName["control_operation"]?["destructiveHint"], false)
        XCTAssertEqual(byName["create_directory"]?["destructiveHint"], false)
        XCTAssertEqual(byName["run_command"]?["destructiveHint"], false)
        for destructive in ["copy", "move", "rename", "pack", "extract", "trash", "delete"] {
            XCTAssertEqual(byName[destructive]?["destructiveHint"], true, destructive)
        }

        _ = try await initialize("2024-11-05")
        let oldest = try unwrapped(try await request(3, "tools/list")["result"]?["tools"]?.arrayValue?.first)
        XCTAssertNil(oldest["annotations"])
        XCTAssertNil(oldest["title"])
        XCTAssertNotNil(oldest["inputSchema"])
        _ = try await initialize("2025-03-26")
        let middle = try unwrapped(try await request(4, "tools/list")["result"]?["tools"]?.arrayValue?.first)
        XCTAssertNotNil(middle["annotations"])
        XCTAssertNil(middle["title"])
    }

    func testToolCallsMapResultsErrorsAndBadRequests() async throws {
        _ = try await initialize("2025-06-18")
        backend.result = .success(["operationId": "abc", "state": "queued"])
        let ok = try await request(2, "tools/call", ["name": "copy", "arguments": ["sources": [], "destination": [:]]])
        XCTAssertEqual(ok["result"]?["isError"], false)
        XCTAssertEqual(ok["result"]?["structuredContent"], ["operationId": "abc", "state": "queued"])
        let text = try XCTUnwrap(ok["result"]?["content"]?.arrayValue?.first)
        XCTAssertEqual(text["type"], "text")
        XCTAssertEqual(JSONValue.parse(Data((text["text"]?.stringValue ?? "").utf8)), ["operationId": "abc", "state": "queued"])
        XCTAssertEqual(backend.calls.last?.method, .operationCopy)
        XCTAssertEqual(backend.calls.last?.client, "legacy-client")

        backend.result = .failure(AutomationError(.permissionDenied, "operation.trash changes files."))
        let refused = try await request(3, "tools/call", ["name": "trash", "arguments": ["paths": []]])
        XCTAssertEqual(refused["result"]?["isError"], true, "API errors are tool errors the model can act on")
        XCTAssertEqual(refused["result"]?["content"]?.arrayValue?.first?["text"], "permissionDenied: operation.trash changes files.")
        XCTAssertNil(refused["result"]?["structuredContent"])
        XCTAssertNil(refused["error"])

        let noArguments = try await request(4, "tools/call", ["name": "get_state"])
        XCTAssertNotNil(noArguments["result"])
        XCTAssertEqual(backend.calls.last?.arguments, [:])
        let unknown = try await request(5, "tools/call", ["name": "format_disk", "arguments": [:]])
        XCTAssertEqual(unknown["error"]?["code"], -32602)
        XCTAssertEqual(unknown["error"]?["message"], "Unknown tool: format_disk")
        let hidden = try await request(6, "tools/call", ["name": "api.hello", "arguments": [:]])
        XCTAssertEqual(hidden["error"]?["code"], -32602, "methods without a tool cannot be called by name")
        let badArguments = try await request(7, "tools/call", ["name": "get_state", "arguments": [1]])
        XCTAssertEqual(badArguments["error"]?["code"], -32602)
        let noName = try await request(8, "tools/call", ["arguments": [:]])
        XCTAssertEqual(noName["error"]?["code"], -32602)
        let unknownMethod = try await request(9, "prompts/list")
        XCTAssertEqual(unknownMethod["error"]?["code"], -32601)
        XCTAssertEqual(backend.calls.count, 3)

        _ = try await initialize("2025-03-26")
        backend.result = .success(["a": 1])
        let older = try await request(10, "tools/call", ["name": "get_state", "arguments": [:]])
        XCTAssertNil(older["result"]?["structuredContent"], "structured content starts with 2025-06-18")
        XCTAssertEqual(older["result"]?["content"]?.arrayValue?.first?["text"], #"{"a":1}"#)
    }

    func testMalformedMessagesAndStringIdentifiers() async throws {
        server.receive(Data("{oops".utf8), reply: replies.add)
        let parse = try await replies.next()
        XCTAssertEqual(parse["error"]?["code"], -32700)
        XCTAssertEqual(parse["id"], .null)
        send(["id": 4, "method": "ping"])
        let invalid = try await replies.next()
        XCTAssertEqual(invalid["error"]?["code"], -32600)
        XCTAssertEqual(invalid["id"], 4)
        send(["jsonrpc": "2.0", "id": 9, "result": [:]])
        send(["jsonrpc": "2.0", "id": "abc", "method": "initialize", "params": ["protocolVersion": "2025-11-25"]])
        let initialized = try await replies.next()
        XCTAssertEqual(initialized["id"], "abc", "a stray response is ignored and string ids are echoed")
        send(["jsonrpc": "2.0", "id": 5, "method": "tools/list", "params": [1]])
        let badParams = try await replies.next()
        XCTAssertEqual(badParams["error"]?["code"], -32602)
    }

    func testCancelledCallsGetNoReply() async throws {
        _ = try await initialize("2025-11-25")
        backend.blocks = true
        send(["jsonrpc": "2.0", "id": 10, "method": "tools/call", "params": ["name": "checksum", "arguments": [:]]])
        send(["jsonrpc": "2.0", "id": 11, "method": "tools/call", "params": ["name": "get_state", "arguments": [:]]])
        send(["jsonrpc": "2.0", "id": 12, "method": "tools/call", "params": ["name": "get_selection", "arguments": [:]]])
        for _ in 0..<500 where backend.calls.isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(backend.calls.map(\.method), [.checksumCompute], "tool calls run one at a time")
        send(["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": 10, "reason": "user"]])
        send(["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": 11]])
        send(["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": 99]])
        XCTAssertEqual(backend.cancellations, 1, "only the running call is cancelled at the endpoint")
        backend.gate.signal()
        backend.gate.signal()
        let reply = try await replies.next()
        XCTAssertEqual(reply["id"], 12, "the cancelled calls 10 and 11 are never answered")
        server.waitUntilIdle()
        XCTAssertEqual(backend.calls.map(\.method), [.checksumCompute, .paneSelection], "a call cancelled while queued never runs")
        XCTAssertEqual(replies.count, 2)
    }
}

/// Runs the built `wsc-mcp` helper against a stub endpoint served over a real Unix socket.
final class MCPBridgeProcessTests: XCTestCase {
    private final class Bridge {
        let process = Process()
        private let input = Pipe(), output = Pipe()
        private var pending = Data()

        init(executable: URL, socketURL: URL, arguments: [String] = []) throws {
            process.executableURL = executable
            process.arguments = arguments
            process.environment = ["WSCOMMANDER_API_SOCKET": socketURL.path, "HOME": NSHomeDirectory()]
            process.currentDirectoryURL = URL(fileURLWithPath: "/tmp", isDirectory: true)
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
        }

        func send(_ message: JSONValue) {
            var line = message.serialized
            line.append(0x0a)
            input.fileHandleForWriting.write(line)
        }

        func closeInput() { try? input.fileHandleForWriting.close() }

        func readAll() -> String {
            String(decoding: pending + output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        }

        func read(timeout: TimeInterval = 20) throws -> JSONValue {
            let descriptor = output.fileHandleForReading.fileDescriptor
            let deadline = Date().addingTimeInterval(timeout)
            while true {
                if let newline = pending.firstIndex(of: 0x0a) {
                    let line = pending.subdata(in: pending.startIndex..<newline)
                    pending.removeSubrange(pending.startIndex...newline)
                    return try XCTUnwrap(JSONValue.parse(line), "the bridge wrote a line that is not JSON: \(String(decoding: line, as: UTF8.self))")
                }
                var poller = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
                let remaining = deadline.timeIntervalSinceNow
                guard remaining > 0, poll(&poller, 1, Int32(remaining * 1000)) > 0 else { throw AutomationSocketError.timedOut }
                var chunk = [UInt8](repeating: 0, count: 65_536)
                let count = chunk.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
                guard count > 0 else { throw AutomationSocketError.closed }
                pending.append(contentsOf: chunk[0..<count])
            }
        }

        func request(_ id: Int64, _ method: String, _ params: JSONValue? = nil) throws -> JSONValue {
            send(.compact(["jsonrpc": "2.0", "id": .int(id), "method": .string(method), "params": params]))
            let reply = try read()
            XCTAssertEqual(reply["id"], .int(id))
            return reply
        }

        func stop() {
            closeInput()
            if process.isRunning { process.waitUntilExit() }
        }
    }

    private var fixture: AutomationFixture!
    private var host: FakeAutomationHost!
    private var permissions: AutomationPermissionsBox!
    private var audit: AutomationAuditLog!
    private var dispatcher: AutomationDispatcher!
    private var server: AutomationSocketServer!
    private var executable: URL!

    override func setUpWithError() throws {
        fixture = try AutomationFixture(self)
        host = FakeAutomationHost()
        host.entries = [FakeAutomationHost.entry("a.txt"), FakeAutomationHost.entry("b.txt")]
        permissions = AutomationPermissionsBox(AutomationPermissions())
        audit = AutomationAuditLog(fileURL: nil)
        let permissions = permissions!
        dispatcher = AutomationDispatcher(host: host, permissions: { permissions.get() }, auditLog: audit, homeDirectory: fixture.root.path)
        server = AutomationSocketServer(socketURL: fixture.socketURL)
        executable = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("wsc-mcp")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw XCTSkip("wsc-mcp is not built next to the test bundle; build the Wscommander scheme first")
        }
    }

    override func tearDown() {
        server?.stop()
        dispatcher?.shutdown()
    }

    private func startEndpoint() throws {
        let dispatcher = dispatcher!
        try server.start(connected: { AutomationSession(dispatcher: dispatcher, processID: $0.processID) })
    }

    private func assertValidSchema(_ schema: JSONValue?, _ path: String) {
        guard let members = schema?.objectValue, let type = members["type"]?.stringValue else {
            return XCTFail("\(path) is not a typed schema object")
        }
        XCTAssertTrue(["object", "array", "string", "integer", "number", "boolean"].contains(type), "\(path): \(type)")
        if type == "object" {
            let properties = members["properties"]?.objectValue ?? [:]
            for name in members["required"]?.arrayValue?.compactMap(\.stringValue) ?? [] {
                XCTAssertNotNil(properties[name], "\(path) requires the undeclared property \(name)")
            }
            XCTAssertEqual(members["additionalProperties"], false, "\(path)")
            properties.forEach { assertValidSchema($0.value, "\(path).\($0.key)") }
        }
        if type == "array" { assertValidSchema(members["items"], "\(path)[]") }
        if let values = members["enum"]?.arrayValue { XCTAssertFalse(values.isEmpty, "\(path) has an empty enum") }
    }

    func testHandshakeToolListAndToolCallsRoundTripThroughTheRealSocket() throws {
        try startEndpoint()
        let bridge = try Bridge(executable: executable, socketURL: fixture.socketURL)
        defer { bridge.stop() }
        let initialized = try bridge.request(1, "initialize", ["protocolVersion": "2025-11-25", "capabilities": [:],
                                                               "clientInfo": ["name": "bridge-test", "version": "0.1"]])
        XCTAssertEqual(initialized["result"]?["protocolVersion"], "2025-11-25")
        XCTAssertEqual(initialized["result"]?["serverInfo"]?["name"], "ws-commander")
        XCTAssertNotNil(initialized["result"]?["capabilities"]?["tools"])
        bridge.send(["jsonrpc": "2.0", "method": "notifications/initialized"])

        let tools = try XCTUnwrap(try bridge.request(2, "tools/list")["result"]?["tools"]?.arrayValue)
        XCTAssertEqual(tools.count, AutomationMethod.toolMethods.count)
        XCTAssertEqual(Set(tools.compactMap { $0["name"]?.stringValue }).count, tools.count)
        for tool in tools {
            let name = try XCTUnwrap(tool["name"]?.stringValue)
            XCTAssertNotNil(name.range(of: "^[A-Za-z0-9_.-]{1,64}$", options: .regularExpression), name)
            XCTAssertFalse((tool["description"]?.stringValue ?? "").isEmpty, name)
            assertValidSchema(tool["inputSchema"], name)
            XCTAssertEqual(tool["inputSchema"]?["type"], "object", name)
            XCTAssertNotNil(tool["annotations"]?["readOnlyHint"]?.boolValue, name)
            XCTAssertNotNil(tool["annotations"]?["destructiveHint"]?.boolValue, name)
        }

        let state = try bridge.request(3, "tools/call", ["name": "get_state", "arguments": [:]])
        XCTAssertEqual(state["result"]?["isError"], false)
        XCTAssertEqual(state["result"]?["structuredContent"]?["activePane"], "left")
        XCTAssertEqual(state["result"]?["structuredContent"]?["permissions"]?["mutations"], false)

        let listed = try bridge.request(4, "tools/call", ["name": "list_directory", "arguments": ["pane": "left", "limit": 1]])
        XCTAssertEqual(listed["result"]?["structuredContent"]?["entries"]?.arrayValue?.first?["name"], "a.txt")
        XCTAssertEqual(listed["result"]?["structuredContent"]?["nextOffset"], 1)
        let text = try XCTUnwrap(listed["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue)
        XCTAssertEqual(JSONValue.parse(Data(text.utf8)), listed["result"]?["structuredContent"])

        let source = AutomationFixture.local(fixture.file), destination = AutomationFixture.local(fixture.right)
        let refused = try bridge.request(5, "tools/call", ["name": "copy", "arguments": ["sources": [source], "destination": destination]])
        XCTAssertEqual(refused["result"]?["isError"], true)
        XCTAssertTrue(refused["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue?.hasPrefix("permissionDenied:") == true)
        XCTAssertTrue(host.submissions.isEmpty)

        let invalid = try bridge.request(6, "tools/call", ["name": "list_directory", "arguments": ["pane": "left", "surprise": 1]])
        XCTAssertEqual(invalid["result"]?["isError"], true, "invalid arguments are tool errors, not protocol errors")
        XCTAssertTrue(invalid["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue?.hasPrefix("invalidParams:") == true)
        let unknown = try bridge.request(7, "tools/call", ["name": "nope", "arguments": [:]])
        XCTAssertEqual(unknown["error"]?["code"], -32602)

        permissions.set(AutomationPermissions(mutations: true))
        let queued = try bridge.request(8, "tools/call", ["name": "copy", "arguments": ["sources": [source], "destination": destination]])
        XCTAssertEqual(queued["result"]?["isError"], false)
        XCTAssertEqual(queued["result"]?["structuredContent"]?["state"], "queued")
        let operationID = try XCTUnwrap(queued["result"]?["structuredContent"]?["operationId"]?.stringValue)
        XCTAssertEqual(host.submissions.count, 1)
        XCTAssertEqual(host.submissions.first?.client, "bridge-test", "the MCP client's name reaches the app")
        let polled = try bridge.request(9, "tools/call", ["name": "get_operation", "arguments": ["operationId": .string(operationID)]])
        XCTAssertEqual(polled["result"]?["structuredContent"]?["operationId"]?.stringValue, operationID)

        XCTAssertEqual(audit.entries.first?.method, "api.hello")
        XCTAssertTrue(audit.entries.dropFirst().allSatisfy { $0.client == "bridge-test" })
        XCTAssertEqual(audit.entries.map(\.outcome).filter { $0 != "ok" }, ["permissionDenied", "invalidParams"])
    }

    func testStatelessRevisionWorksWithoutAHandshake() throws {
        try startEndpoint()
        let bridge = try Bridge(executable: executable, socketURL: fixture.socketURL)
        defer { bridge.stop() }
        let meta: JSONValue = [MCPProtocol.versionKey: "2026-07-28", MCPProtocol.clientCapabilitiesKey: [:],
                               MCPProtocol.clientInfoKey: ["name": "stateless-test", "version": "1"]]
        let discovered = try bridge.request(1, "server/discover", ["_meta": meta])
        XCTAssertEqual(discovered["result"]?["resultType"], "complete")
        XCTAssertEqual(discovered["result"]?["supportedVersions"]?.arrayValue?.first, "2026-07-28")
        let listed = try bridge.request(2, "tools/list", ["_meta": meta])
        XCTAssertEqual(listed["result"]?["tools"]?.arrayValue?.count, AutomationMethod.toolMethods.count)
        XCTAssertNotNil(listed["result"]?["ttlMs"])
        let called = try bridge.request(3, "tools/call", ["name": "get_selection", "arguments": ["pane": "active"], "_meta": meta])
        XCTAssertEqual(called["result"]?["resultType"], "complete")
        XCTAssertEqual(called["result"]?["isError"], false)
        XCTAssertEqual(audit.entries.last?.client, "stateless-test")
        let noVersion = try bridge.request(4, "tools/list")
        XCTAssertEqual(noVersion["error"]?["code"], -32602)
    }

    func testToolCallsExplainAMissingEndpointAndRecoverWhenItAppears() throws {
        let bridge = try Bridge(executable: executable, socketURL: fixture.socketURL)
        defer { bridge.stop() }
        _ = try bridge.request(1, "initialize", ["protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "late", "version": "1"]])
        XCTAssertEqual(try bridge.request(2, "tools/list")["result"]?["tools"]?.arrayValue?.count, AutomationMethod.toolMethods.count,
                       "the tool list never needs the app")
        let offline = try bridge.request(3, "tools/call", ["name": "get_state", "arguments": [:]])
        XCTAssertEqual(offline["result"]?["isError"], true)
        let message = try XCTUnwrap(offline["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue)
        XCTAssertTrue(message.hasPrefix("appNotReady:") && message.contains("Settings > Automation"), message)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.socketURL.path), "the bridge never creates the endpoint")

        try startEndpoint()
        let online = try bridge.request(4, "tools/call", ["name": "get_state", "arguments": [:]])
        XCTAssertEqual(online["result"]?["isError"], false, "the bridge connects once the app listens")

        server.stop()
        let gone = try bridge.request(5, "tools/call", ["name": "get_state", "arguments": [:]])
        XCTAssertEqual(gone["result"]?["isError"], true)
        try startEndpoint()
        let back = try bridge.request(6, "tools/call", ["name": "get_state", "arguments": [:]])
        XCTAssertEqual(back["result"]?["isError"], false, "the bridge reconnects after the app restarts")
    }

    func testPipedInputIsAnsweredBeforeTheBridgeExitsAndVersionIsPrinted() throws {
        try startEndpoint()
        let bridge = try Bridge(executable: executable, socketURL: fixture.socketURL)
        bridge.send(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-11-25"]])
        bridge.send(["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": "get_state", "arguments": [:]]])
        bridge.closeInput()
        let lines = bridge.readAll().split(separator: "\n")
        bridge.process.waitUntilExit()
        XCTAssertEqual(bridge.process.terminationStatus, 0)
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines.count == 2 ? JSONValue.parse(Data(lines[1].utf8))?["result"]?["isError"] : nil, false)

        let version = try Bridge(executable: executable, socketURL: fixture.socketURL, arguments: ["--version"])
        XCTAssertTrue(version.readAll().hasPrefix("wsc-mcp "))
        version.process.waitUntilExit()
        XCTAssertEqual(version.process.terminationStatus, 0)
        let usage = try Bridge(executable: executable, socketURL: fixture.socketURL, arguments: ["--bogus"])
        usage.process.waitUntilExit()
        XCTAssertEqual(usage.process.terminationStatus, 2)
    }
}
