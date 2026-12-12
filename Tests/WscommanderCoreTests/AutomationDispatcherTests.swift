import Foundation
import XCTest
@testable import WscommanderCore

final class AutomationDispatcherTests: XCTestCase {
    private var fixture: AutomationFixture!
    private var host: FakeAutomationHost!
    private var permissions: AutomationPermissionsBox!
    private var audit: AutomationAuditLog!
    private var dispatcher: AutomationDispatcher!
    private var session: AutomationSession!

    override func setUpWithError() throws {
        fixture = try AutomationFixture(self)
        host = FakeAutomationHost()
        host.entries = [FakeAutomationHost.entry("a.txt"), FakeAutomationHost.entry("b.txt"), FakeAutomationHost.entry("c.txt")]
        permissions = AutomationPermissionsBox(AutomationPermissions(mutations: true, unattendedDestructive: false))
        audit = AutomationAuditLog(fileURL: nil)
        let permissions = permissions!
        dispatcher = AutomationDispatcher(host: host, permissions: { permissions.get() }, auditLog: audit,
                                          homeDirectory: fixture.root.path)
        session = AutomationSession(dispatcher: dispatcher, processID: 4242)
    }

    override func tearDown() {
        dispatcher?.shutdown()
    }

    private func call(_ method: AutomationMethod, _ params: JSONValue = [:]) async -> Result<JSONValue, AutomationError> {
        await dispatcher.perform(AutomationRequest(id: .int(1), method: method.rawValue, params: params), session: session)
    }

    private func local(_ url: URL) -> JSONValue { AutomationFixture.local(url) }

    private func merging(_ params: JSONValue, _ extra: [String: JSONValue]) -> JSONValue {
        var members = params.objectValue ?? [:]
        extra.forEach { members[$0.key] = $0.value }
        return .object(members)
    }

    /// A search and a queued operation that later calls can refer to.
    private func prepareIdentifiers() async throws -> (search: UUID, operation: UUID) {
        let search = try unwrapped(await call(.searchStart, ["roots": [local(fixture.left)]]).value?["searchId"]?.stringValue)
        let copy = await call(.operationCopy, ["sources": [local(fixture.file)], "destination": local(fixture.right)])
        let operation = try XCTUnwrap(copy.value?["operationId"]?.stringValue)
        return (try XCTUnwrap(UUID(uuidString: search)), try XCTUnwrap(UUID(uuidString: operation)))
    }

    // MARK: Catalog

    func testEveryMethodHasAStrictObjectSchemaAndConsistentClassification() throws {
        let keywords: Set<String> = ["type", "description", "properties", "required", "additionalProperties", "enum",
                                     "items", "minimum", "maximum", "minItems", "maxItems", "minLength", "maxLength"]
        func check(_ schema: JSONValue, _ path: String, isRoot: Bool) {
            guard let members = schema.objectValue else { return XCTFail("\(path) is not a schema object") }
            XCTAssertTrue(Set(members.keys).isSubset(of: keywords), "\(path) uses unsupported keywords: \(members.keys.sorted())")
            let type = members["type"]?.stringValue
            XCTAssertNotNil(type, "\(path) has no type")
            if !isRoot { XCTAssertFalse((members["description"]?.stringValue ?? "").isEmpty, "\(path) has no description") }
            if type == "object" {
                XCTAssertEqual(members["additionalProperties"], false, "\(path) must reject unknown keys")
                let properties = members["properties"]?.objectValue ?? [:]
                for name in members["required"]?.arrayValue?.compactMap(\.stringValue) ?? [] {
                    XCTAssertNotNil(properties[name], "\(path) requires an undeclared property \(name)")
                }
                properties.forEach { check($0.value, "\(path).\($0.key)", isRoot: false) }
            }
            if type == "array" {
                XCTAssertNotNil(members["maxItems"], "\(path) has no item limit")
                if let items = members["items"] { check(items, "\(path)[]", isRoot: false) } else { XCTFail("\(path) has no items") }
            }
            if type == "string", members["enum"] == nil { XCTAssertNotNil(members["maxLength"], "\(path) has no length limit") }
            if type == "integer" { XCTAssertNotNil(members["maximum"], "\(path) has no maximum") }
        }
        var tools = Set<String>()
        for method in AutomationMethod.allCases {
            let descriptor = method.descriptor
            check(descriptor.schema, method.rawValue, isRoot: true)
            XCTAssertEqual(descriptor.schema["type"], "object")
            XCTAssertFalse(descriptor.summary.isEmpty)
            if descriptor.tier == .read {
                XCTAssertFalse(descriptor.destructive, "\(method.rawValue) is read-only and cannot be destructive")
                XCTAssertTrue(descriptor.idempotent)
            }
            if descriptor.destructive { XCTAssertNotEqual(descriptor.tier, .read) }
            if let tool = descriptor.tool {
                XCTAssertTrue(tools.insert(tool).inserted, "duplicate tool name \(tool)")
                XCTAssertNotNil(tool.range(of: "^[a-z][a-z_]{1,63}$", options: .regularExpression), "bad tool name \(tool)")
                XCTAssertEqual(AutomationMethod.tool(named: tool), method)
            }
        }
        XCTAssertEqual(AutomationMethod.allCases.filter { $0.descriptor.tool == nil }, [.hello, .methods])
        XCTAssertEqual(Set(AutomationMethod.allCases.filter { $0.descriptor.destructive }),
                       [.operationCopy, .operationMove, .operationRename, .operationPack, .operationExtract,
                        .operationTrash, .operationDelete],
                       "every method that can replace or remove existing data, whatever the settings")
        XCTAssertEqual(Set(AutomationMethod.allCases.filter { $0.descriptor.tier == .mutating }),
                       [.operationCopy, .operationMove, .operationRename, .operationMkdir, .operationPack,
                        .operationExtract, .operationTrash, .operationDelete, .operationControl])
        XCTAssertEqual(Set(AutomationMethod.allCases.filter { $0.descriptor.tier == .view }),
                       [.paneNavigate, .paneActivate, .paneSelect, .tabOpen, .tabClose, .tabSelect, .commandRun])
    }

    func testEveryMethodSucceedsWithValidParametersWhenPermitted() async throws {
        permissions.set(AutomationPermissions(mutations: true, unattendedDestructive: true))
        let ids = try await prepareIdentifiers()
        for method in AutomationMethod.allCases {
            let result = await call(method, fixture.validParameters(for: method, searchID: ids.search, operationID: ids.operation))
            XCTAssertNotNil(result.value, "\(method.rawValue) failed: \(String(describing: result.errorMessage))")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.file.path), "the dispatcher never changes files itself")
    }

    func testEveryMethodRejectsUnknownParametersAndMissingRequiredOnes() async throws {
        let ids = try await prepareIdentifiers()
        for method in AutomationMethod.allCases {
            let valid = fixture.validParameters(for: method, searchID: ids.search, operationID: ids.operation)
            let extra = await call(method, merging(valid, ["bogus": 1]))
            XCTAssertEqual(extra.errorCode, .invalidParams, "\(method.rawValue) accepted an unknown parameter")
            guard case .failure(let error) = extra else { continue }
            XCTAssertEqual(error.path, "params.bogus")
            let required = method.descriptor.schema["required"]?.arrayValue?.compactMap(\.stringValue) ?? []
            for name in required {
                var members = valid.objectValue ?? [:]
                members[name] = nil
                let missing = await call(method, .object(members))
                XCTAssertEqual(missing.errorCode, .invalidParams, "\(method.rawValue) accepted params without \(name)")
            }
        }
        XCTAssertEqual(host.submissions.count, 1, "only the prepared copy may have reached the queue")
    }

    func testMutatingMethodsAreRefusedWithoutThePermissionAndNeverReachTheApp() async throws {
        let ids = try await prepareIdentifiers()
        permissions.set(AutomationPermissions(mutations: false, unattendedDestructive: false))
        let callsBefore = host.calls.count
        for method in AutomationMethod.allCases where method.descriptor.tier == .mutating {
            let result = await call(method, fixture.validParameters(for: method, searchID: ids.search, operationID: ids.operation))
            XCTAssertEqual(result.errorCode, .permissionDenied, method.rawValue)
            XCTAssertTrue(result.errorMessage?.contains("Allow file changes") == true)
        }
        XCTAssertEqual(host.calls.count, callsBefore, "a refused call must not reach the app")
        XCTAssertEqual(host.submissions.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.file.path))
        for method in AutomationMethod.allCases where method.descriptor.tier != .mutating {
            let result = await call(method, fixture.validParameters(for: method, searchID: ids.search, operationID: ids.operation))
            XCTAssertNotNil(result.value, "\(method.rawValue) needs only the main switch: \(String(describing: result.errorMessage))")
        }
    }

    // MARK: Envelope

    func testRequestEnvelopeDecoding() throws {
        func rejection(_ text: String) -> AutomationRequest.Rejection? {
            if case .failure(let rejection) = AutomationRequest.decode(Data(text.utf8)) { return rejection }
            return nil
        }
        XCTAssertEqual(rejection("{nope")?.error.code, .parseError)
        XCTAssertEqual(rejection("[1]")?.error.code, .invalidRequest)
        XCTAssertEqual(rejection(#"{"id":1,"method":"app.state"}"#)?.error.code, .invalidRequest)
        XCTAssertEqual(rejection(#"{"jsonrpc":"2.0","id":7,"method":""}"#)?.id, .int(7))
        XCTAssertEqual(rejection(#"{"jsonrpc":"2.0","id":1.5,"method":"app.state"}"#)?.error.code, .invalidRequest)
        XCTAssertEqual(rejection(#"{"jsonrpc":"2.0","id":true,"method":"app.state"}"#)?.error.code, .invalidRequest)
        XCTAssertEqual(rejection(#"{"jsonrpc":"2.0","id":1,"method":"app.state","params":[1]}"#)?.error.code, .invalidRequest)
        let large = #"{"jsonrpc":"2.0","id":1,"method":"app.state","params":{"x":""# + String(repeating: "a", count: AutomationAPI.maximumMessageBytes) + #""}}"#
        XCTAssertEqual(rejection(large)?.error.code, .invalidRequest)

        let request = try AutomationRequest.decode(Data(#"{"jsonrpc":"2.0","id":"x","method":"pane.list","params":{"pane":"left"}}"#.utf8)).get()
        XCTAssertEqual(request, AutomationRequest(id: .string("x"), method: "pane.list", params: ["pane": "left"]))
        let notification = try AutomationRequest.decode(Data(#"{"jsonrpc":"2.0","method":"api.cancel","params":{"id":3}}"#.utf8)).get()
        XCTAssertNil(notification.id)
        XCTAssertEqual(try AutomationRequest.decode(request.line).get(), request)
        XCTAssertFalse(request.line.contains(0x0a))

        let reply = try XCTUnwrap(AutomationResponse.decode(AutomationResponse.failure(
            id: .int(4), error: AutomationError(.permissionDenied, "no", path: "params.x"))))
        XCTAssertEqual(reply.id, .int(4))
        XCTAssertEqual(reply.outcome.errorCode, .permissionDenied)
        let success = try XCTUnwrap(AutomationResponse.decode(AutomationResponse.success(id: .string("a"), result: ["ok": true])))
        XCTAssertEqual(success.outcome.value, ["ok": true])
        XCTAssertEqual(Set(AutomationErrorCode.allCases.map(\.rpcCode)).count, AutomationErrorCode.allCases.count)
    }

    func testUnknownMethodIsReported() async {
        let result = await dispatcher.perform(AutomationRequest(id: .int(1), method: "pane.format"), session: session)
        XCTAssertEqual(result.errorCode, .methodNotFound)
        XCTAssertEqual(audit.entries.last?.outcome, "methodNotFound")
    }

    // MARK: Typed paths

    func testTypedPathValidation() throws {
        func location(_ value: JSONValue) throws -> PaneLocation { try AutomationPath.location(value, at: "params.p") }
        func failure(_ value: JSONValue) -> AutomationError? {
            do { _ = try location(value); return nil } catch { return error as? AutomationError }
        }
        XCTAssertEqual(try location(["type": "local", "path": "/a/./b/../c//d/"]), .local(URL(fileURLWithPath: "/a/c/d", isDirectory: true)))
        XCTAssertEqual(try location(["type": "local", "path": "/../.."]), .local(URL(fileURLWithPath: "/", isDirectory: true)))
        XCTAssertEqual(failure(["type": "local", "path": "relative/x"])?.path, "params.p.path")
        XCTAssertEqual(failure(["type": "local", "path": "~/x"])?.code, .invalidParams)
        XCTAssertEqual(failure(["type": "local", "path": ""])?.code, .invalidParams)
        XCTAssertEqual(failure(["type": "local", "path": "/a\u{0}b"])?.code, .invalidParams)
        XCTAssertEqual(failure(["type": "local", "path": .string("/" + String(repeating: "a", count: 4097))])?.code, .invalidParams)
        XCTAssertEqual(failure(["type": "ftp", "path": "/x"])?.path, "params.p.type")
        XCTAssertEqual(failure(["path": "/x"])?.code, .invalidParams)
        XCTAssertEqual(failure(["type": "local", "path": "/x", "archive": "/y.zip"])?.path, "params.p.archive")
        XCTAssertEqual(failure(["type": "local", "path": "/x", "profile": "p"])?.path, "params.p.profile")
        XCTAssertEqual(failure(["type": "archive", "archive": "/y.zip", "path": "", "profile": "p"])?.path, "params.p.profile")

        XCTAssertEqual(try location(["type": "archive", "archive": "/t/../y.zip", "path": "in/dir/"]),
                       .archive(archiveURL: URL(fileURLWithPath: "/y.zip"), innerPath: "in/dir"))
        XCTAssertEqual(try location(["type": "archive", "archive": "/y.zip", "path": ""]),
                       .archive(archiveURL: URL(fileURLWithPath: "/y.zip"), innerPath: ""))
        XCTAssertEqual(failure(["type": "archive", "path": "x"])?.path, "params.p.archive")
        XCTAssertEqual(failure(["type": "archive", "archive": "y.zip", "path": "x"])?.path, "params.p.archive")
        for inner in ["/abs", "a/../b", "../x", "a//b", "./a"] {
            XCTAssertEqual(failure(["type": "archive", "archive": "/y.zip", "path": .string(inner)])?.path, "params.p.path", inner)
        }

        XCTAssertEqual(try location(["type": "remote", "profile": "srv", "path": "/a/../b/"]), .remote(profileID: "srv", path: "/b"))
        XCTAssertEqual(failure(["type": "remote", "path": "/a"])?.path, "params.p.profile")
        XCTAssertEqual(failure(["type": "remote", "profile": "", "path": "/a"])?.path, "params.p.profile")
        XCTAssertEqual(failure(["type": "remote", "profile": "a\nb", "path": "/a"])?.path, "params.p.profile")
        XCTAssertEqual(failure(["type": "remote", "profile": "srv", "path": "a"])?.path, "params.p.path")
        XCTAssertEqual(failure(["type": "remote", "profile": "srv", "path": "/a", "archive": "/z"])?.path, "params.p.archive")

        XCTAssertEqual(try AutomationPath.reference(["type": "archive", "archive": "/y.zip", "path": "a/b.txt"], at: "p"),
                       .archive(archiveURL: URL(fileURLWithPath: "/y.zip"), path: "a/b.txt"))
        XCTAssertEqual(AutomationPath.json(PaneEntryReference.remote(profileID: "srv", path: "/x")),
                       ["type": "remote", "profile": "srv", "path": "/x"])
        XCTAssertEqual(AutomationPath.json(PaneLocation.archive(archiveURL: URL(fileURLWithPath: "/y.zip"), innerPath: "d")),
                       ["type": "archive", "archive": "/y.zip", "path": "d"])
        XCTAssertTrue(AutomationPath.sameLocation(.local(URL(fileURLWithPath: "/usr/lib", isDirectory: true)),
                                                  .local(URL(fileURLWithPath: "/usr/lib"))))
        XCTAssertFalse(AutomationPath.sameLocation(.local(URL(fileURLWithPath: "/usr/lib")), .local(URL(fileURLWithPath: "/usr"))))

        for name in ["", ".", "..", "a/b", "a:b", "a\u{0}", String(repeating: "x", count: 256)] {
            XCTAssertThrowsError(try AutomationPath.name(name, at: "params.name"), name)
        }
        XCTAssertEqual(try AutomationPath.name("Čćžšđ report (2).txt", at: "params.name"), "Čćžšđ report (2).txt")
    }

    // MARK: Listing and state

    func testStateReportsPanesPermissionsAndPendingOperations() async throws {
        host.live = []
        host.enqueue(UUID(), state: .running)
        host.enqueue(UUID(), state: .completed)
        permissions.set(AutomationPermissions(mutations: false, unattendedDestructive: false))
        let state = try unwrapped(await call(.appState).value)
        XCTAssertEqual(state["activePane"], "left")
        XCTAssertEqual(state["pendingOperations"], 1)
        XCTAssertEqual(state["permissions"], ["mutations": false, "unattendedDestructive": false])
        let left = try XCTUnwrap(state["panes"]?["left"])
        XCTAssertEqual(left["location"], ["type": "local", "path": "/tmp/left"])
        XCTAssertEqual(left["cursor"]?["name"], "a.txt")
        XCTAssertEqual(left["tabs"]?.arrayValue?.count, 1)
        XCTAssertEqual(left["capabilities"], ["create", "rename", "delete", "write"])
        XCTAssertEqual(left["loading"], false)
        XCTAssertEqual(left["listingGeneration"], 3)
    }

    func testPaneListPagesAndLocationListingSortsAndHidesDotFiles() async throws {
        let first = try unwrapped(await call(.paneList, ["pane": "left", "limit": 2]).value)
        XCTAssertEqual(first["entries"]?.arrayValue?.compactMap { $0["name"]?.stringValue }, ["a.txt", "b.txt"])
        XCTAssertEqual(first["total"], 3)
        XCTAssertEqual(first["nextOffset"], 2)
        XCTAssertEqual(first["entries"]?.arrayValue?.first?["path"], ["type": "local", "path": "/tmp/left/a.txt"])
        let last = try unwrapped(await call(.paneList, ["pane": "left", "limit": 2, "offset": 2]).value)
        XCTAssertEqual(last["entries"]?.arrayValue?.count, 1)
        XCTAssertNil(last["nextOffset"])
        let past = try unwrapped(await call(.paneList, ["pane": "left", "offset": 99]).value)
        XCTAssertEqual(past["entries"], [])

        let bothResult = await call(.paneList, ["pane": "left", "location": local(fixture.left)])
        XCTAssertEqual(bothResult.errorCode, .invalidParams)
        let neitherResult = await call(.paneList)
        XCTAssertEqual(neitherResult.errorCode, .invalidParams)
        let badLimit = await call(.paneList, ["pane": "left", "limit": 5001])
        XCTAssertEqual(badLimit.errorCode, .invalidParams)
        let badPane = await call(.paneList, ["pane": "middle"])
        XCTAssertEqual(badPane.errorCode, .invalidParams)

        let folder = PaneLocation.local(URL(fileURLWithPath: fixture.left.path, isDirectory: true))
        host.listings[FakeAutomationHost.key(folder)] = [
            FakeAutomationHost.entry("zeta.txt"), FakeAutomationHost.entry(".hidden"),
            FakeAutomationHost.entry("Beta", kind: .directory), FakeAutomationHost.entry("alpha10.txt"),
            FakeAutomationHost.entry("alpha2.txt")
        ]
        let listed = try unwrapped(await call(.paneList, ["location": local(fixture.left)]).value)
        XCTAssertEqual(listed["entries"]?.arrayValue?.compactMap { $0["name"]?.stringValue },
                       ["Beta", "alpha2.txt", "alpha10.txt", "zeta.txt"])
        XCTAssertEqual(listed["location"], local(fixture.left))
        let withHidden = try unwrapped(await call(.paneList, ["location": local(fixture.left), "includeHidden": true]).value)
        XCTAssertEqual(withHidden["total"], 5)
        let missing = await call(.paneList, ["location": local(fixture.right)])
        XCTAssertEqual(missing.errorCode, .notFound)

        host.selection = [host.entries[1]]
        let selection = try unwrapped(await call(.paneSelection, ["pane": "left"]).value)
        XCTAssertEqual(selection["entries"]?.arrayValue?.compactMap { $0["name"]?.stringValue }, ["b.txt"])
        XCTAssertEqual(selection["cursor"]?["name"], "a.txt")
    }

    func testRemoteLocationsNeedAProfileThatIsAlreadyConnected() async throws {
        let remote: JSONValue = ["type": "remote", "profile": "srv", "path": "/data"]
        let unknown = await call(.paneList, ["location": remote])
        XCTAssertEqual(unknown.errorCode, .notFound)
        host.profiles = [AutomationRemoteProfile(id: "srv", protocolName: "sftp", host: "example.org", port: 22,
                                                 username: "me", isConnected: false)]
        for (method, params) in [(AutomationMethod.paneList, ["location": remote] as JSONValue),
                                 (.paneNavigate, ["pane": "left", "location": remote]),
                                 (.tabOpen, ["pane": "left", "location": remote]),
                                 (.fileInfo, ["path": ["type": "remote", "profile": "srv", "path": "/data/x"]]),
                                 (.operationCopy, ["sources": [local(fixture.file)], "destination": remote]),
                                 (.operationDelete, ["paths": [["type": "remote", "profile": "srv", "path": "/data/x"]]])] {
            let result = await call(method, params)
            XCTAssertEqual(result.errorCode, .notConnected, method.rawValue)
        }
        XCTAssertFalse(host.calls.contains { $0.hasPrefix("list:") || $0.hasPrefix("navigate") || $0 == "submit" })

        host.profiles = [AutomationRemoteProfile(id: "srv", protocolName: "sftp", host: "example.org", port: 22,
                                                 username: "me", isConnected: true)]
        host.listings[FakeAutomationHost.key(.remote(profileID: "srv", path: "/data"))] = [
            PaneEntry(id: .remote("srv", "/data/x"), reference: .remote(profileID: "srv", path: "/data/x"), name: "x",
                      kind: .file, size: 9, modifiedAt: nil)
        ]
        let listed = try unwrapped(await call(.paneList, ["location": remote]).value)
        XCTAssertEqual(listed["entries"]?.arrayValue?.first?["path"], ["type": "remote", "profile": "srv", "path": "/data/x"])
        let info = try unwrapped(await call(.fileInfo, ["path": ["type": "remote", "profile": "srv", "path": "/data/x"]]).value)
        XCTAssertEqual(info["size"], 9)
        let root = await call(.fileInfo, ["path": ["type": "remote", "profile": "srv", "path": "/"]])
        XCTAssertEqual(root.errorCode, .unsupportedLocation)

        let profiles = try unwrapped(await call(.remoteProfiles).value?["profiles"]?.arrayValue?.first)
        XCTAssertEqual(profiles, ["id": "srv", "protocol": "sftp", "host": "example.org", "port": 22, "username": "me", "connected": true])
        let rendered = profiles.serializedString.lowercased()
        XCTAssertFalse(rendered.contains("password") || rendered.contains("key"))
    }

    // MARK: Files

    func testFileInfoDescribesLocalEntriesWithoutFollowingLinks() async throws {
        let link = fixture.left.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "a.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: fixture.file.path)
        let info = try unwrapped(await call(.fileInfo, ["path": local(fixture.file)]).value)
        XCTAssertEqual(info["name"], "a.txt")
        XCTAssertEqual(info["kind"], "file")
        XCTAssertEqual(info["size"], 11)
        XCTAssertEqual(info["permissions"], "rw-r-----")
        XCTAssertEqual(info["mode"], "640")
        XCTAssertEqual(info["hidden"], false)
        XCTAssertEqual(info["owner"]?.stringValue, NSUserName())
        XCTAssertNotNil(info["modified"]?.stringValue)
        XCTAssertEqual(info["path"], local(fixture.file))
        let linkInfo = try unwrapped(await call(.fileInfo, ["path": local(link)]).value)
        XCTAssertEqual(linkInfo["kind"], "symbolicLink")
        XCTAssertEqual(linkInfo["symlinkTarget"], "a.txt")
        let folder = try unwrapped(await call(.fileInfo, ["path": local(fixture.left)]).value)
        XCTAssertEqual(folder["kind"], "directory")
        XCTAssertNil(folder["size"])
        let missing = await call(.fileInfo, ["path": local(fixture.left.appendingPathComponent("nope"))])
        XCTAssertEqual(missing.errorCode, .notFound)

        let archiveFolder = PaneLocation.archive(archiveURL: fixture.archive, innerPath: "docs")
        let reference = PaneEntryReference.archive(archiveURL: fixture.archive, path: "docs/readme.md")
        host.listings[FakeAutomationHost.key(archiveFolder)] = [
            PaneEntry(id: .archive(fixture.archive.path, "docs/readme.md"), reference: reference, name: "readme.md",
                      kind: .file, size: 5, modifiedAt: nil)
        ]
        let archivePath: JSONValue = ["type": "archive", "archive": .string(fixture.archive.path), "path": "docs/readme.md"]
        let inArchive = try unwrapped(await call(.fileInfo, ["path": archivePath]).value)
        XCTAssertEqual(inArchive["name"], "readme.md")
        XCTAssertEqual(inArchive["path"], archivePath)
        let notInArchive = await call(.fileInfo, ["path": ["type": "archive", "archive": .string(fixture.archive.path), "path": "docs/other"]])
        XCTAssertEqual(notInArchive.errorCode, .notFound)
        let archiveRoot = await call(.fileInfo, ["path": ["type": "archive", "archive": .string(fixture.archive.path), "path": ""]])
        XCTAssertEqual(archiveRoot.errorCode, .unsupportedLocation)
    }

    func testReadTextIsBoundedPagedAndRefusesBinaryAndNonFiles() async throws {
        let whole = try unwrapped(await call(.fileReadText, ["path": local(fixture.file)]).value)
        XCTAssertEqual(whole["text"], "alpha\nbeta\n")
        XCTAssertEqual(whole["encoding"], "utf8")
        XCTAssertEqual(whole["bytesRead"], 11)
        XCTAssertNil(whole["nextOffset"])

        // "a" and three two-byte characters are seven bytes; a three-byte page must stop before a split character.
        let accented = fixture.left.appendingPathComponent("accented.txt")
        try Data("a\u{17e}\u{17e}\u{17e}".utf8).write(to: accented)
        var collected = "", offset = 0, pages = 0
        while true {
            let page = try unwrapped(await call(.fileReadText, ["path": local(accented), "offset": .int(Int64(offset)), "maxBytes": 3]).value)
            collected += page["text"]?.stringValue ?? ""
            pages += 1
            XCTAssertEqual(page["encoding"], "utf8")
            guard let next = page["nextOffset"]?.intValue else { break }
            XCTAssertGreaterThan(next, offset)
            offset = next
            if pages > 10 { break }
        }
        XCTAssertEqual(collected, "a\u{17e}\u{17e}\u{17e}")
        XCTAssertEqual(pages, 3)

        let latin = fixture.left.appendingPathComponent("latin.txt")
        try Data([0x63, 0x61, 0x66, 0xe9]).write(to: latin)
        let detected = try unwrapped(await call(.fileReadText, ["path": local(latin)]).value)
        XCTAssertEqual(detected["text"], "café")
        XCTAssertEqual(detected["encoding"], "windowsCP1252")
        let forced = try unwrapped(await call(.fileReadText, ["path": local(latin), "encoding": "windowsCP1250"]).value)
        XCTAssertEqual(forced["encoding"], "windowsCP1250")

        let binary = fixture.left.appendingPathComponent("blob.bin")
        try Data([0x89, 0x50, 0x00, 0x01, 0x02]).write(to: binary)
        let binaryResult = await call(.fileReadText, ["path": local(binary)])
        XCTAssertEqual(binaryResult.errorCode, .notText)
        let folderResult = await call(.fileReadText, ["path": local(fixture.left)])
        XCTAssertEqual(folderResult.errorCode, .unsupportedLocation)
        let link = fixture.left.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "a.txt")
        let linkResult = await call(.fileReadText, ["path": local(link)])
        XCTAssertEqual(linkResult.errorCode, .unsupportedLocation)
        let missing = await call(.fileReadText, ["path": local(fixture.left.appendingPathComponent("nope"))])
        XCTAssertEqual(missing.errorCode, .notFound)
        let pastEnd = await call(.fileReadText, ["path": local(fixture.file), "offset": 12])
        XCTAssertEqual(pastEnd.errorCode, .invalidParams)
        let tooMuch = await call(.fileReadText, ["path": local(fixture.file), "maxBytes": 1_048_577])
        XCTAssertEqual(tooMuch.errorCode, .invalidParams)
        let archived = await call(.fileReadText, ["path": ["type": "archive", "archive": .string(fixture.archive.path), "path": "x.txt"]])
        XCTAssertEqual(archived.errorCode, .unsupportedLocation)
    }

    func testChecksumUsesTheRequestedAlgorithm() async throws {
        let sha = try unwrapped(await call(.checksumCompute, ["path": local(fixture.file)]).value)
        XCTAssertEqual(sha["algorithm"], "sha256")
        XCTAssertEqual(sha["digest"]?.stringValue, try Checksums.sha256(of: fixture.file).sha256)
        XCTAssertEqual(sha["size"], 11)
        for name in AutomationChecksum.names {
            let algorithm = try XCTUnwrap(AutomationChecksum.algorithm(named: name), name)
            let result = try unwrapped(await call(.checksumCompute, ["path": local(fixture.file), "algorithm": .string(name)]).value)
            XCTAssertEqual(result["digest"]?.stringValue, try FileChecksums.digest(fixture.file, algorithm: algorithm).lowercased(), name)
        }
        let unknown = await call(.checksumCompute, ["path": local(fixture.file), "algorithm": "sha0"])
        XCTAssertEqual(unknown.errorCode, .invalidParams)
        let folder = await call(.checksumCompute, ["path": local(fixture.left)])
        XCTAssertEqual(folder.errorCode, .unsupportedLocation)
        let missing = await call(.checksumCompute, ["path": local(fixture.left.appendingPathComponent("nope"))])
        XCTAssertEqual(missing.errorCode, .notFound)
        let remote = await call(.checksumCompute, ["path": ["type": "remote", "profile": "p", "path": "/x"]])
        XCTAssertEqual(remote.errorCode, .unsupportedLocation)
    }

    func testCompareDirectoriesPreviewsWithoutWriting() async throws {
        try Data("same".utf8).write(to: fixture.left.appendingPathComponent("same.txt"))
        try FileManager.default.copyItem(at: fixture.left.appendingPathComponent("same.txt"), to: fixture.right.appendingPathComponent("same.txt"))
        try Data("right only".utf8).write(to: fixture.right.appendingPathComponent("r.txt"))
        let before = try FileManager.default.contentsOfDirectory(atPath: fixture.right.path).sorted()

        let compared = try unwrapped(await call(.compareDirectories, ["left": local(fixture.left), "right": local(fixture.right),
                                                                      "direction": "leftToRight"]).value)
        let differences = Dictionary(uniqueKeysWithValues: (compared["comparisons"]?.arrayValue ?? []).map {
            ($0["relativePath"]?.stringValue ?? "", $0["difference"]?.stringValue ?? "")
        })
        XCTAssertEqual(differences, ["a.txt": "leftOnly", "a.zip": "leftOnly", "r.txt": "rightOnly"])
        XCTAssertEqual(compared["total"], 3)
        XCTAssertEqual(compared["truncated"], false)
        let actions = compared["actions"]?.arrayValue ?? []
        XCTAssertEqual(Set(actions.compactMap { $0["relativePath"]?.stringValue }), ["a.txt", "a.zip"])
        XCTAssertTrue(actions.allSatisfy { $0["action"] == "copyLeftToRight" && $0["overwritesExisting"] == false })
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.right.path).sorted(), before)

        let all = try unwrapped(await call(.compareDirectories, ["left": local(fixture.left), "right": local(fixture.right),
                                                                 "includeIdentical": true, "limit": 1]).value)
        XCTAssertEqual(all["total"], 1, "a truncated comparison stopped at its limit and counts what it returns")
        XCTAssertEqual(all["truncated"], true)
        XCTAssertNil(all["actions"])
        let missing = await call(.compareDirectories, ["left": local(fixture.left), "right": local(fixture.root.appendingPathComponent("nope"))])
        XCTAssertEqual(missing.errorCode, .notFound)
        let file = await call(.compareDirectories, ["left": local(fixture.file), "right": local(fixture.right)])
        XCTAssertEqual(file.errorCode, .invalidParams)
        let archive = await call(.compareDirectories, ["left": ["type": "archive", "archive": .string(fixture.archive.path), "path": ""],
                                                       "right": local(fixture.right)])
        XCTAssertEqual(archive.errorCode, .unsupportedLocation)
    }

    func testSearchStartsPollsAndStops() async throws {
        try FileManager.default.createDirectory(at: fixture.left.appendingPathComponent("sub"), withIntermediateDirectories: false)
        try Data("needle here".utf8).write(to: fixture.left.appendingPathComponent("sub/deep.txt"))
        func finished(_ id: String) async throws -> JSONValue {
            for _ in 0..<400 {
                let result = try unwrapped(await call(.searchResults, ["searchId": .string(id)]).value)
                if result["state"] != "running" { return result }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTFail("search did not finish")
            return .null
        }
        let byName = try unwrapped(await call(.searchStart, ["roots": [local(fixture.left)], "name": "*.txt"]).value?["searchId"]?.stringValue)
        let names = try await finished(byName)
        XCTAssertEqual(names["state"], "finished")
        XCTAssertEqual(Set((names["matches"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue }), ["a.txt", "deep.txt"])
        XCTAssertEqual(names["matches"]?.arrayValue?.first?["path"]?["type"], "local")
        let paged = try unwrapped(await call(.searchResults, ["searchId": .string(byName), "limit": 1]).value)
        XCTAssertEqual(paged["matches"]?.arrayValue?.count, 1)
        XCTAssertEqual(paged["nextOffset"], 1)

        let shallow = try unwrapped(await call(.searchStart, ["roots": [local(fixture.left)], "name": "*.txt", "maxDepth": 0]).value?["searchId"]?.stringValue)
        let shallowNames = try await finished(shallow)
        XCTAssertEqual((shallowNames["matches"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue }, ["a.txt"])
        let content = try unwrapped(await call(.searchStart, ["roots": [local(fixture.left)], "content": "NEEDLE"]).value?["searchId"]?.stringValue)
        let contentNames = try await finished(content)
        XCTAssertEqual((contentNames["matches"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue }, ["deep.txt"])

        host.paneLocation = .local(URL(fileURLWithPath: fixture.left.path, isDirectory: true))
        let byPane = try unwrapped(await call(.searchStart, ["pane": "active", "nameRegex": "^deep"]).value?["searchId"]?.stringValue)
        let paneNames = try await finished(byPane)
        XCTAssertEqual((paneNames["matches"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue }, ["deep.txt"])

        let stopped = try unwrapped(await call(.searchStop, ["searchId": .string(byName)]).value)
        XCTAssertEqual(stopped["stopped"], false, "a finished search has nothing to stop")
        let stillReadable = await call(.searchResults, ["searchId": .string(byName)])
        XCTAssertNotNil(stillReadable.value)

        let unknown = await call(.searchResults, ["searchId": .string(UUID().uuidString)])
        XCTAssertEqual(unknown.errorCode, .notFound)
        let malformed = await call(.searchStop, ["searchId": .string(String(repeating: "z", count: 36))])
        XCTAssertEqual(malformed.errorCode, .invalidParams)
        let both = await call(.searchStart, ["roots": [local(fixture.left)], "pane": "left"])
        XCTAssertEqual(both.errorCode, .invalidParams)
        let badRegex = await call(.searchStart, ["roots": [local(fixture.left)], "nameRegex": "(["])
        XCTAssertEqual(badRegex.errorCode, .invalidParams)
        let badContentRegex = await call(.searchStart, ["roots": [local(fixture.left)], "content": "([", "contentRegex": true])
        XCTAssertEqual(badContentRegex.errorCode, .invalidParams)
        let missingRoot = await call(.searchStart, ["roots": [local(fixture.root.appendingPathComponent("nope"))]])
        XCTAssertEqual(missingRoot.errorCode, .notFound)
        let fileRoot = await call(.searchStart, ["roots": [local(fixture.file)]])
        XCTAssertEqual(fileRoot.errorCode, .invalidParams)
        host.paneLocation = .archive(archiveURL: fixture.archive, innerPath: "")
        let archivePane = await call(.searchStart, ["pane": "left"])
        XCTAssertEqual(archivePane.errorCode, .unsupportedLocation)
    }

    func testRunningSearchesAreLimitedAndStoppable() throws {
        let sessions = AutomationSearchSessions()
        let root = URL(fileURLWithPath: "/usr", isDirectory: true)
        var ids: [UUID] = []
        for _ in 0..<AutomationSearchSessions.maximumRunning {
            ids.append(try sessions.start(roots: [root], criteria: SearchCriteria(namePatterns: "no-such-name-*"), maximumResults: 10))
        }
        XCTAssertThrowsError(try sessions.start(roots: [root], criteria: SearchCriteria(), maximumResults: 10)) {
            XCTAssertEqual(($0 as? AutomationError)?.code, .busy)
        }
        XCTAssertTrue(try sessions.stop(ids[0]))
        sessions.stopAll()
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline, try ids.contains(where: { try sessions.results($0, offset: 0, limit: 1)["state"] == "running" }) {
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTAssertEqual(try sessions.results(ids[0], offset: 0, limit: 1)["state"], "cancelled")
        XCTAssertNoThrow(try sessions.start(roots: [fixture.left], criteria: SearchCriteria(), maximumResults: 10))
    }

    // MARK: Navigation and selection

    func testNavigationSelectionAndTabsReachTheAppWithValidatedArguments() async throws {
        let navigated = try unwrapped(await call(.paneNavigate, ["pane": "right", "location": local(fixture.right), "select": "a.txt", "timeoutMs": 2500]).value)
        XCTAssertEqual(navigated["changed"], true)
        XCTAssertEqual(navigated["location"], local(fixture.right))
        XCTAssertTrue(host.calls.contains { $0.hasPrefix("navigate:right:location:") && $0.hasSuffix(":a.txt:2.5") })
        let action = await call(.paneNavigate, ["pane": "left", "action": "up"])
        XCTAssertNotNil(action.value)
        XCTAssertTrue(host.calls.contains("navigate:left:action:up:-:10.0"))
        for params in [["pane": "left"], ["pane": "left", "location": local(fixture.right), "action": "up"],
                       ["pane": "left", "action": "sideways"], ["pane": "left", "action": "up", "select": "a/b"],
                       ["pane": "left", "action": "up", "timeoutMs": 60_001]] as [JSONValue] {
            let result = await call(.paneNavigate, params)
            XCTAssertEqual(result.errorCode, .invalidParams, params.serializedString)
        }

        let activated = try unwrapped(await call(.paneActivate, ["pane": "inactive"]).value)
        XCTAssertEqual(activated["activePane"], "right")

        let selected = try unwrapped(await call(.paneSelect, ["pane": "left", "mode": "add", "pattern": "*.txt"]).value)
        XCTAssertEqual(selected["selectedCount"], 0)
        XCTAssertTrue(host.calls.contains("select:left:add::*.txt"))
        _ = await call(.paneSelect, ["pane": "left", "mode": "invert"])
        XCTAssertTrue(host.calls.contains("select:left:invert::-"))
        for params in [["pane": "left", "mode": "replace"], ["pane": "left", "mode": "replace", "pattern": "*"],
                       ["pane": "left", "mode": "add"], ["pane": "left", "mode": "add", "names": ["a"], "pattern": "*"],
                       ["pane": "left", "mode": "all", "names": ["a"]], ["pane": "left", "mode": "none", "pattern": "*"],
                       ["pane": "left", "mode": "replace", "names": []], ["pane": "left", "mode": "replace", "names": ["a/b"]],
                       ["pane": "left", "mode": "replace", "names": [".."]], ["pane": "left", "mode": "toggle", "names": ["a"]]] as [JSONValue] {
            let result = await call(.paneSelect, params)
            XCTAssertEqual(result.errorCode, .invalidParams, params.serializedString)
        }

        _ = await call(.tabClose, ["pane": "left", "index": 2])
        _ = await call(.tabSelect, ["pane": "right", "index": 1])
        _ = await call(.tabOpen, ["pane": "left", "location": local(fixture.right)])
        XCTAssertTrue(host.calls.contains("closeTab:left:2"))
        XCTAssertTrue(host.calls.contains("selectTab:right:1"))
        XCTAssertTrue(host.calls.contains("openTab:left"))
        let negative = await call(.tabSelect, ["pane": "left", "index": -1])
        XCTAssertEqual(negative.errorCode, .invalidParams)
    }

    // MARK: Operations

    func testCopyAndMoveQueueAPaneOperationWithTheirConflictPolicy() async throws {
        let copied = try unwrapped(await call(.operationCopy, ["sources": [local(fixture.file)], "destination": local(fixture.right),
                                                               "name": "renamed.txt", "onConflict": "keepBoth"]).value)
        guard case .pane(let copy)? = host.submissions.last?.submission else { return XCTFail("expected a pane operation") }
        XCTAssertEqual(copy.kind, .copy)
        XCTAssertEqual(copy.sources, [.local(URL(fileURLWithPath: fixture.file.path))])
        XCTAssertEqual(copy.destination.map(AutomationPath.json), local(fixture.right))
        XCTAssertEqual(copy.name, "renamed.txt")
        XCTAssertEqual(copy.conflictPolicy, .keepBoth)
        XCTAssertNil(host.submissions.last?.confirmation)
        XCTAssertEqual(host.submissions.last?.client, "pid 4242")
        XCTAssertEqual(copied["operationId"]?.stringValue, copy.id.uuidString)
        XCTAssertEqual(copied["state"], "queued")
        XCTAssertEqual(copied["origin"], "api")
        XCTAssertEqual(copied["kind"], "copy")
        XCTAssertNil(copied["items"])

        _ = await call(.operationMove, ["sources": [local(fixture.file)], "destination": local(fixture.right)])
        guard case .pane(let move)? = host.submissions.last?.submission else { return XCTFail("expected a pane operation") }
        XCTAssertEqual(move.kind, .move)
        XCTAssertEqual(move.conflictPolicy, .ask, "the app's conflict sheet is the default")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.right.appendingPathComponent("a.txt").path),
                       "the dispatcher never touches files itself")
    }

    func testOverwritePoliciesNeedTheUnattendedDestructivePermission() async throws {
        let base: [String: JSONValue] = ["sources": [local(fixture.file)], "destination": local(fixture.right)]
        let packBase: [String: JSONValue] = ["sources": [local(fixture.file)], "destination": local(fixture.right), "name": "o"]
        let extractBase: [String: JSONValue] = ["archives": [local(fixture.archive)], "destination": local(fixture.right)]
        for policy in ["overwrite", "overwriteOlder"] {
            for (method, params) in [(AutomationMethod.operationCopy, base), (.operationMove, base),
                                     (.operationPack, packBase), (.operationExtract, extractBase)] {
                let result = await call(method, merging(.object(params), ["onConflict": .string(policy)]))
                XCTAssertEqual(result.errorCode, .destructiveNotAllowed, "\(method.rawValue) \(policy)")
                guard case .failure(let error) = result else { continue }
                XCTAssertEqual(error.path, "params.onConflict")
            }
        }
        XCTAssertTrue(host.submissions.isEmpty)
        for policy in ["ask", "skip", "keepBoth"] {
            let result = await call(.operationCopy, merging(.object(base), ["onConflict": .string(policy)]))
            XCTAssertNotNil(result.value, policy)
        }
        let unknown = await call(.operationCopy, merging(.object(base), ["onConflict": "replace"]))
        XCTAssertEqual(unknown.errorCode, .invalidParams)

        permissions.set(AutomationPermissions(mutations: true, unattendedDestructive: true))
        let allowed = await call(.operationCopy, merging(.object(base), ["onConflict": "overwriteOlder"]))
        XCTAssertNotNil(allowed.value)
        guard case .pane(let operation)? = host.submissions.last?.submission else { return XCTFail("expected a pane operation") }
        XCTAssertEqual(operation.conflictPolicy, .overwriteOlder)
    }

    func testTrashAndDeleteWaitForTheUsersConfirmationUnlessUnattended() async throws {
        let trashed = try unwrapped(await call(.operationTrash, ["paths": [local(fixture.file)]]).value)
        XCTAssertEqual(host.submissions.last?.confirmation, .trash)
        guard case .trash(let trashID, let urls, _)? = host.submissions.last?.submission else { return XCTFail("expected a trash submission") }
        XCTAssertEqual(urls.map(\.path), [fixture.file.path])
        XCTAssertEqual(trashed["state"], "awaitingConfirmation")
        XCTAssertEqual(trashed["operationId"]?.stringValue, trashID.uuidString)

        host.submissions.last?.events.declined()
        let declined = try unwrapped(await call(.operationStatus, ["operationId": .string(trashID.uuidString)]).value)
        XCTAssertEqual(declined["state"], "declined")

        let deleted = try unwrapped(await call(.operationDelete, ["paths": [local(fixture.file)]]).value)
        XCTAssertEqual(host.submissions.last?.confirmation, .delete)
        XCTAssertEqual(deleted["state"], "awaitingConfirmation")
        guard case .pane(let operation)? = host.submissions.last?.submission else { return XCTFail("expected a pane operation") }
        XCTAssertEqual(operation.kind, .delete)
        let events = try XCTUnwrap(host.submissions.last?.events)
        events.confirmed()
        host.enqueue(operation.id, state: .running)
        let running = try unwrapped(await call(.operationStatus, ["operationId": .string(operation.id.uuidString)]).value)
        XCTAssertEqual(running["state"], "running")
        events.finished(.pane(PaneOperationReport(items: [
            PaneOperationItemResult(source: operation.sources[0], destination: nil, outcome: .failed("Permission denied"))
        ], wasCancelled: false)))
        let finished = try unwrapped(await call(.operationStatus, ["operationId": .string(operation.id.uuidString)]).value)
        XCTAssertEqual(finished["state"], "failed")
        XCTAssertEqual(finished["items"], [["source": local(fixture.file), "outcome": "failed", "message": "Permission denied"]])
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.file.path))

        permissions.set(AutomationPermissions(mutations: true, unattendedDestructive: true))
        _ = await call(.operationTrash, ["paths": [local(fixture.file)]])
        XCTAssertNil(host.submissions.last?.confirmation)
        _ = await call(.operationDelete, ["paths": [local(fixture.file)]])
        XCTAssertNil(host.submissions.last?.confirmation)
    }

    func testOperationsAreCheckedBeforeTheyReachTheQueue() async throws {
        let missing = local(fixture.left.appendingPathComponent("nope.txt"))
        let file = local(fixture.file), right = local(fixture.right)
        let inArchive: JSONValue = ["type": "archive", "archive": .string(fixture.archive.path), "path": "x.txt"]
        let remote: JSONValue = ["type": "remote", "profile": "srv", "path": "/x"]
        host.profiles = [AutomationRemoteProfile(id: "srv", protocolName: "ftp", host: "h", port: 21, username: "u", isConnected: true)]
        let home = local(fixture.root)
        let cases: [(AutomationMethod, JSONValue, AutomationErrorCode)] = [
            (.operationCopy, ["sources": [missing], "destination": right], .notFound),
            (.operationCopy, ["sources": [file], "destination": local(fixture.root.appendingPathComponent("nope"))], .notFound),
            (.operationCopy, ["sources": [file], "destination": file], .invalidParams),
            (.operationCopy, ["sources": [], "destination": right], .invalidParams),
            (.operationCopy, ["sources": [file, local(fixture.archive)], "destination": right, "name": "one"], .invalidParams),
            (.operationCopy, ["sources": [file], "destination": right, "name": "a/b"], .invalidParams),
            (.operationCopy, ["sources": [file, inArchive], "destination": right], .invalidParams),
            (.operationCopy, ["sources": [remote], "destination": ["type": "remote", "profile": "srv", "path": "/y"]], .unsupportedLocation),
            (.operationCopy, ["sources": [["type": "archive", "archive": .string(fixture.left.appendingPathComponent("no.zip").path), "path": "x"]],
                              "destination": right], .notFound),
            (.operationMove, ["sources": [home], "destination": right], .unsupportedLocation),
            (.operationMove, ["sources": [["type": "local", "path": "/Users"]], "destination": right], .unsupportedLocation),
            (.operationRename, ["path": missing, "newName": "b.txt"], .notFound),
            (.operationRename, ["path": file, "newName": "b/c"], .invalidParams),
            (.operationRename, ["path": home, "newName": "elsewhere"], .unsupportedLocation),
            (.operationMkdir, ["parent": file, "name": "new"], .invalidParams),
            (.operationMkdir, ["parent": local(fixture.left), "name": ".."], .invalidParams),
            (.operationPack, ["sources": [inArchive], "destination": right, "name": "o"], .unsupportedLocation),
            (.operationPack, ["sources": [file], "destination": remote, "name": "o"], .unsupportedLocation),
            (.operationPack, ["sources": [file], "destination": right, "name": "o", "format": "rar"], .invalidParams),
            (.operationExtract, ["archives": [local(fixture.left)], "destination": right], .invalidParams),
            (.operationExtract, ["archives": [inArchive], "destination": right], .unsupportedLocation),
            (.operationTrash, ["paths": [inArchive]], .unsupportedLocation),
            (.operationTrash, ["paths": [missing]], .notFound),
            (.operationTrash, ["paths": [home]], .unsupportedLocation),
            (.operationTrash, ["paths": [["type": "local", "path": "/"]]], .unsupportedLocation),
            (.operationDelete, ["paths": [["type": "local", "path": "/Volumes/wsc-no-such-volume"]]], .notFound),
            (.operationDelete, ["paths": [home]], .unsupportedLocation),
            (.operationDelete, ["paths": []], .invalidParams)
        ]
        for (method, params, expected) in cases {
            let result = await call(method, params)
            XCTAssertEqual(result.errorCode, expected, "\(method.rawValue) \(params.serializedString): \(String(describing: result.errorMessage))")
        }
        XCTAssertTrue(host.submissions.isEmpty, "nothing invalid may reach the queue")
    }

    func testPackExtractRenameAndMkdirBuildTheExpectedOperations() async throws {
        _ = await call(.operationPack, ["sources": [local(fixture.file)], "destination": local(fixture.right), "name": "bundle.zip",
                                        "format": "tarGzip", "compression": "store"])
        guard case .pane(let pack)? = host.submissions.last?.submission else { return XCTFail("expected pack") }
        XCTAssertEqual(pack.kind, .pack)
        XCTAssertEqual(pack.name, "bundle.tar.gz")
        XCTAssertEqual(pack.packOptions.format, .tarGzip)
        XCTAssertFalse(pack.packOptions.moveSources, "packing through the API keeps its sources")

        _ = await call(.operationExtract, ["archives": [local(fixture.archive)], "destination": local(fixture.right),
                                           "separateSubdirectories": true, "fileMask": "*.md", "onConflict": "skip"])
        guard case .pane(let extract)? = host.submissions.last?.submission else { return XCTFail("expected extract") }
        XCTAssertEqual(extract.kind, .extractFromArchive)
        XCTAssertEqual(extract.sources, [.archive(archiveURL: URL(fileURLWithPath: fixture.archive.path), path: "")])
        XCTAssertTrue(extract.unpackOptions.separateSubdirectories)
        XCTAssertEqual(extract.unpackOptions.fileMask, "*.md")
        XCTAssertEqual(extract.conflictPolicy, .skip)

        _ = await call(.operationRename, ["path": local(fixture.file), "newName": "b.txt"])
        guard case .pane(let rename)? = host.submissions.last?.submission else { return XCTFail("expected rename") }
        XCTAssertEqual(rename.kind, .rename)
        XCTAssertEqual(rename.name, "b.txt")

        _ = await call(.operationMkdir, ["parent": local(fixture.left), "name": "New Folder"])
        guard case .pane(let mkdir)? = host.submissions.last?.submission else { return XCTFail("expected mkdir") }
        XCTAssertEqual(mkdir.kind, .createDirectory)
        XCTAssertEqual(mkdir.name, "New Folder")
        XCTAssertEqual(mkdir.destination.map(AutomationPath.json), local(fixture.left))
    }

    func testOperationStatusMergesTheQueueWithApiSubmissions() async throws {
        let userID = UUID()
        host.enqueue(userID, state: .paused)
        let copy = try unwrapped(await call(.operationCopy, ["sources": [local(fixture.file)], "destination": local(fixture.right)]).value)
        let copyID = try XCTUnwrap(copy["operationId"]?.stringValue)
        let listed = try unwrapped(await call(.operationList).value?["operations"]?.arrayValue)
        XCTAssertEqual(listed.map { $0["origin"]?.stringValue }, ["user", "api"])
        XCTAssertEqual(listed[0]["state"], "paused")
        XCTAssertEqual(listed[0]["operationId"]?.stringValue, userID.uuidString)
        XCTAssertNil(listed[0]["client"])

        host.live.removeAll { $0.id.uuidString == copyID }
        let removed = try unwrapped(await call(.operationStatus, ["operationId": .string(copyID)]).value)
        XCTAssertEqual(removed["state"], "removed", "a queued submission whose row is gone was removed by the user")

        let items = (0..<(AutomationOperationLedger.maximumReportedItems + 5)).map { index in
            PaneOperationItemResult(source: .local(URL(fileURLWithPath: "/tmp/f\(index)")), destination: nil, outcome: .completed)
        }
        host.submissions.last?.events.finished(.pane(PaneOperationReport(items: items, wasCancelled: false)))
        let finished = try unwrapped(await call(.operationStatus, ["operationId": .string(copyID)]).value)
        XCTAssertEqual(finished["state"], "completed")
        XCTAssertEqual(finished["items"]?.arrayValue?.count, AutomationOperationLedger.maximumReportedItems)
        XCTAssertEqual(finished["itemsTruncated"], true)

        let unknown = await call(.operationStatus, ["operationId": .string(UUID().uuidString)])
        XCTAssertEqual(unknown.errorCode, .notFound)
        let malformed = await call(.operationStatus, ["operationId": "not-an-id-not-an-id-not-an-id-not-an"])
        XCTAssertEqual(malformed.errorCode, .invalidParams)

        // The user's row is read, not controlled; an API submission is controlled.
        let userControl = await call(.operationControl, ["operationId": .string(userID.uuidString), "action": "cancel"])
        XCTAssertEqual(userControl.errorCode, .permissionDenied)
        XCTAssertFalse(host.calls.contains("control:cancel"))
        host.enqueue(try XCTUnwrap(UUID(uuidString: copyID)))
        let controlled = try unwrapped(await call(.operationControl, ["operationId": .string(copyID), "action": "cancel"]).value)
        XCTAssertEqual(controlled["accepted"], true)
        XCTAssertEqual(controlled["operation"]?["origin"], "api")
        XCTAssertTrue(host.calls.contains("control:cancel"))
        let unknownControl = await call(.operationControl, ["operationId": .string(UUID().uuidString), "action": "cancel"])
        XCTAssertEqual(unknownControl.errorCode, .notFound)
        let badAction = await call(.operationControl, ["operationId": .string(userID.uuidString), "action": "restart"])
        XCTAssertEqual(badAction.errorCode, .invalidParams)
    }

    func testOperationReportsMapOutcomesAndTerminalStates() {
        let url = URL(fileURLWithPath: "/tmp/x")
        let file = AutomationOperationReport.file(FileOperationReport(items: [
            FileOperationItemResult(source: url, destination: url, outcome: .completed),
            FileOperationItemResult(source: url, destination: nil, outcome: .partialOutput(url, "half"))
        ], wasCancelled: false))
        XCTAssertEqual(file.state, "failed")
        XCTAssertEqual(file.items.map(\.outcome), ["completed", "partial"])
        XCTAssertEqual(file.items[1].message, "half")
        XCTAssertEqual(AutomationOperationReport.pane(PaneOperationReport(items: [
            PaneOperationItemResult(source: .local(url), destination: nil, outcome: .skipped)
        ], wasCancelled: false)).state, "completed")
        XCTAssertEqual(AutomationOperationReport.pane(PaneOperationReport(items: [], wasCancelled: true)).state, "cancelled")
        XCTAssertEqual(AutomationOperationReport.pane(PaneOperationReport(items: [
            PaneOperationItemResult(source: .local(url), destination: nil, outcome: .unsupported("no"))
        ], wasCancelled: false)).state, "failed")

        let ledger = AutomationOperationLedger(capacity: 2)
        let ids = (0..<3).map { _ in UUID() }
        for id in ids {
            ledger.register(id: id, kind: "copy", title: "copy", client: "c", itemCount: 1, awaitingConfirmation: false)
            ledger.finish(id, report: .pane(PaneOperationReport(items: [], wasCancelled: true)))
        }
        XCTAssertNil(ledger.status(of: ids[0], live: []), "the oldest finished record is dropped at capacity")
        XCTAssertNotNil(ledger.status(of: ids[2], live: []))
    }

    // MARK: Commands

    func testCommandPolicyClassifiesEveryBuiltInCommandExactlyOnce() {
        let allowed = AutomationCommandPolicy.allowedCommands
        let changing = AutomationCommandPolicy.fileChangingCommands, other = AutomationCommandPolicy.otherDeniedCommands
        XCTAssertTrue(allowed.isDisjoint(with: changing) && allowed.isDisjoint(with: other) && changing.isDisjoint(with: other))
        let registered = Set(BuiltInCommands.definitions.map(\.id.rawValue))
        let classified = allowed.union(AutomationCommandPolicy.deniedCommands)
        XCTAssertEqual(registered.subtracting(classified), [], "classify new commands in AutomationCommandPolicy")
        XCTAssertEqual(classified.subtracting(registered), [], "the policy names commands that no longer exist")
        // A command is allowed only by being on the allow-list: one that nobody classified is denied.
        XCTAssertEqual(AutomationCommandPolicy.policy(for: "brand.new"), .denied, "unlisted commands are denied")
        for definition in BuiltInCommands.definitions {
            XCTAssertEqual(AutomationCommandPolicy.policy(for: definition.id), allowed.contains(definition.id.rawValue) ? .view : .denied,
                           definition.id.rawValue)
        }
        for id in ["pane.open", "file.trash", "file.deletePermanently", "commandLine.execute", "commandPalette.execute",
                   "application.quit", "file.openTerminal", "file.edit", "file.inspect", "userCommandEditor.save",
                   "remote.connect", "window.close"] {
            XCTAssertEqual(AutomationCommandPolicy.policy(for: CommandID(id)), .denied, id)
        }
        XCTAssertEqual(AutomationCommandPolicy.policy(for: "navigation.refresh"), .view)
        // Nothing that can change a file is on the allow-list: no transfer, archive, clipboard,
        // or utility command, and nothing from the File, Edit, and Utilities categories but
        // tabs and selection.
        for definition in BuiltInCommands.definitions where allowed.contains(definition.id.rawValue) {
            let id = definition.id.rawValue
            XCTAssertFalse(id.hasPrefix("file.") || id.hasPrefix("archive.") || id.hasPrefix("utility.") || id.hasPrefix("edit."), id)
            XCTAssertNotEqual(definition.category, .utilities, id)
            XCTAssertNotEqual(definition.category, .file, id)
            XCTAssertNotEqual(definition.category, .remote, id)
        }
        for id in ["file.copy", "file.move", "file.rename", "file.createFolder", "archive.pack", "archive.unpack",
                   "utility.changeAttributes", "utility.createSymbolicLink", "utility.createHardLink",
                   "utility.synchronizeDirectories", "utility.findDuplicates", "utility.createChecksums",
                   "utility.uninstallApplication", "utility.safeCleaner",
                   "mark.saveSelection", "file.pasteClipboard"] {
            XCTAssertEqual(AutomationCommandPolicy.policy(for: CommandID(id)), .denied, id)
        }
        for (command, tool) in AutomationCommandPolicy.dedicatedTools {
            XCTAssertTrue(registered.contains(command), command)
            let method = String(tool.prefix { $0 != " " })
            XCTAssertNotNil(AutomationMethod(rawValue: method), "\(command) names a method that does not exist: \(tool)")
        }
    }

    func testRunCommandFollowsThePolicyWhateverThePermission() async throws {
        permissions.set(AutomationPermissions(mutations: false, unattendedDestructive: false))
        let view = await call(.commandRun, ["id": "navigation.refresh"])
        XCTAssertEqual(view.value, ["invoked": true])
        XCTAssertEqual(audit.entries.last?.tier, "view")
        let copy = await call(.commandRun, ["id": "file.copy"])
        XCTAssertEqual(copy.errorCode, .commandUnavailable)
        XCTAssertTrue(copy.errorMessage?.contains("operation.copy") == true, copy.errorMessage ?? "")
        XCTAssertEqual(audit.entries.last?.tier, "denied")
        let trash = await call(.commandRun, ["id": "file.trash"])
        XCTAssertEqual(trash.errorCode, .commandUnavailable)
        XCTAssertTrue(trash.errorMessage?.contains("operation.trash") == true)
        let open = await call(.commandRun, ["id": "pane.open"])
        XCTAssertEqual(open.errorCode, .commandUnavailable)
        let unknown = await call(.commandRun, ["id": "no.such.command"])
        XCTAssertEqual(unknown.errorCode, .notFound)
        XCTAssertEqual(host.calls.filter { $0.hasPrefix("runCommand") }, ["runCommand:navigation.refresh"])

        permissions.set(AutomationPermissions(mutations: true, unattendedDestructive: true))
        for id in ["file.copy", "file.trash"] {
            let stillDenied = await call(.commandRun, ["id": .string(id)])
            XCTAssertEqual(stillDenied.errorCode, .commandUnavailable, "no permission unlocks a denied command: \(id)")
        }
        XCTAssertEqual(host.calls.filter { $0.hasPrefix("runCommand") }, ["runCommand:navigation.refresh"])

        let listed = try unwrapped(await call(.commandList).value?["commands"]?.arrayValue)
        XCTAssertEqual(listed.map { $0["automation"]?.stringValue }, ["view", "denied", "denied", "denied"])
    }

    /// Split, combine, encode, decode, and batch rename with its undo write files themselves,
    /// outside the operation queue. With every switch on, each is refused and not invoked.
    func testTheUtilitiesThatWriteFilesThemselvesAreRefusedThroughRunCommand() async throws {
        let utilities = ["utility.splitFile", "utility.combineFiles", "utility.encodeFile", "utility.decodeFile",
                         "file.batchRename", "file.undoLastBatchRename"]
        let registered = Set(BuiltInCommands.definitions.map(\.id.rawValue))
        permissions.set(AutomationPermissions(mutations: true, unattendedDestructive: true))
        host.commandIDs += utilities
        for id in utilities {
            XCTAssertTrue(registered.contains(id), "\(id) is not a command any more")
            XCTAssertEqual(AutomationCommandPolicy.policy(for: CommandID(id)), .denied, id)
            let refused = await call(.commandRun, ["id": .string(id)])
            XCTAssertEqual(refused.errorCode, .commandUnavailable, id)
            XCTAssertTrue(refused.errorMessage?.contains("not available through automation") == true, refused.errorMessage ?? id)
            XCTAssertEqual(audit.entries.last?.tier, "denied", id)
        }
        XCTAssertEqual(host.calls.filter { $0.hasPrefix("runCommand") }, [], "a refused utility was invoked")
        let listed = try unwrapped(await call(.commandList).value?["commands"]?.arrayValue)
        for id in utilities {
            XCTAssertEqual(listed.first { $0["id"]?.stringValue == id }?["automation"]?.stringValue, "denied", id)
        }
    }

    // MARK: Errors, identity, audit

    func testErrorsFromTheAppAreMapped() async {
        host.failure = AutomationError(.appNotReady, "no window")
        let notReady = await call(.appState)
        XCTAssertEqual(notReady.errorCode, .appNotReady)
        host.failure = AutomationError(.navigationFailed, "/x: Permission denied")
        let navigation = await call(.paneNavigate, ["pane": "left", "action": "up"])
        XCTAssertEqual(navigation.errorMessage, "/x: Permission denied")
        host.failure = NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))
        let io = await call(.paneList, ["pane": "left"])
        XCTAssertEqual(io.errorCode, .ioError)
        host.failure = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT))
        let missing = await call(.paneList, ["pane": "left"])
        XCTAssertEqual(missing.errorCode, .notFound)
        host.failure = CancellationError()
        let cancelled = await call(.paneList, ["pane": "left"])
        XCTAssertEqual(cancelled.errorCode, .cancelled)
        host.failure = AutomationError(.unsupportedLocation, "read-only archive")
        let submit = await call(.operationCopy, ["sources": [local(fixture.file)], "destination": local(fixture.right)])
        XCTAssertEqual(submit.errorCode, .unsupportedLocation)
        host.failure = nil
        let operations = await call(.operationList)
        XCTAssertEqual(operations.value?["operations"], [], "a submission the app refused leaves no record")
    }

    func testHelloIdentifiesTheClientAndChecksTheApiVersion() async throws {
        XCTAssertEqual(session.clientLabel, "pid 4242")
        let hello = try unwrapped(await call(.hello, ["client": ["name": "Claude\u{7}\nCode", "version": "2.0"], "apiVersion": 1]).value)
        XCTAssertEqual(hello["apiVersion"], 1)
        XCTAssertEqual(hello["app"], ["name": "WS Commander", "version": "9.9", "build": "7"])
        XCTAssertEqual(hello["permissions"], ["mutations": true, "unattendedDestructive": false])
        XCTAssertEqual(session.clientLabel, "ClaudeCode", "control characters cannot reach the indicator")
        let newer = await call(.hello, ["apiVersion": 2])
        XCTAssertEqual(newer.errorCode, .unsupportedVersion)
        let empty = await call(.hello, ["client": ["name": ""]])
        XCTAssertEqual(empty.errorCode, .invalidParams)

        let methods = try unwrapped(await call(.methods).value?["methods"]?.arrayValue)
        XCTAssertEqual(methods.count, AutomationMethod.allCases.count)
        XCTAssertEqual(methods.first { $0["name"] == "operation.trash" }?["destructive"], true)
        XCTAssertEqual(methods.first { $0["name"] == "pane.list" }?["tool"], "list_directory")
    }

    func testAuditLogRecordsCallsWithTargetsAndOutcomesButNoContents() async throws {
        _ = await call(.hello, ["client": ["name": "Agent"]])
        _ = await call(.searchStart, ["roots": [local(fixture.left)], "content": "secret needle"])
        permissions.set(AutomationPermissions(mutations: false, unattendedDestructive: false))
        _ = await call(.operationTrash, ["paths": [local(fixture.file), local(fixture.archive)]])
        let entries = audit.entries
        XCTAssertEqual(entries.map(\.method), ["api.hello", "search.start", "operation.trash"])
        XCTAssertEqual(entries.map(\.outcome), ["ok", "ok", "permissionDenied"])
        XCTAssertEqual(entries.map(\.tier), ["read", "read", "mutating"])
        XCTAssertEqual(entries[1].client, "Agent")
        XCTAssertEqual(entries[1].processID, 4242)
        XCTAssertEqual(entries[1].target, "roots=\(fixture.left.path)")
        XCTAssertFalse(entries.contains { $0.target.contains("needle") })
        XCTAssertEqual(entries[2].target, "paths=\(fixture.file.path), \(fixture.archive.path)")

        XCTAssertEqual(AutomationAuditLog.target(of: ["path": ["type": "archive", "archive": "/a.zip", "path": "in/x"], "newName": "y"]),
                       "newName=y path=/a.zip!/in/x")
        XCTAssertEqual(AutomationAuditLog.target(of: ["location": ["type": "remote", "profile": "srv", "path": "/d"], "pane": "left"]),
                       "location=remote:srv:/d pane=left")
        XCTAssertEqual(AutomationAuditLog.target(of: ["names": ["a", "b", "c", "d", "e"]]), "names=a, b, c (+2 more)")
    }

    func testResumingDuringDecodeDoesNotAdmitAPausedWrite() async throws {
        let copy: JSONValue = ["sources": [local(fixture.file)], "destination": local(fixture.right)]
        let line = AutomationRequest(id: .int(1), method: "operation.copy", params: copy).line
        let replies = ReplyCollector()
        dispatcher.setWritesPaused(true)
        let receive = session.receiverForBatch(reply: replies.add)
        dispatcher.setWritesPaused(false)
        receive(line)
        let reply = try await replies.next()
        XCTAssertEqual(reply["error"]?["data"]?["code"], "permissionDenied")
        XCTAssertTrue(host.submissions.isEmpty)
        let fresh = await call(.operationCopy, copy)
        XCTAssertNotNil(fresh.value)
    }

    func testResumeDuringFirstReplyCannotAuthorizeBatchedOrFragmentedWrites() async throws {
        let copy: JSONValue = ["sources": [local(fixture.file)], "destination": local(fixture.right)]
        func line(_ id: Int64) -> Data {
            AutomationRequest(id: .int(id), method: "operation.copy", params: copy).line + Data([0x0a])
        }
        let replies = ReplyCollector()
        let handler: any AutomationConnectionHandling = session
        let dispatcher = self.dispatcher!
        var buffer = AutomationLineBuffer(maximumBytes: AutomationAPI.maximumMessageBytes)
        dispatcher.setWritesPaused(true)
        let first = handler.receiverForBatch { response in
            // A malformed first line replies synchronously, before the next line is decoded.
            dispatcher.setWritesPaused(false)
            replies.add(response)
        }
        let fragmented = line(2)
        XCTAssertFalse(buffer.deliver(Data("{oops\n".utf8) + line(1) + fragmented.prefix(10), to: first))
        let second = handler.receiverForBatch(reply: replies.add)
        XCTAssertFalse(buffer.deliver(fragmented.dropFirst(10) + line(3), to: second))
        let malformed = try await replies.next()
        XCTAssertEqual(malformed["error"]?["data"]?["code"], "parseError")
        var rejected = Set<Int>()
        for _ in 0..<3 {
            let reply = try await replies.next()
            let id = try XCTUnwrap(reply["id"]?.intValue)
            if id == 3 {
                XCTAssertNotNil(reply["result"])
            } else {
                XCTAssertEqual(reply["error"]?["data"]?["code"], "permissionDenied")
                rejected.insert(id)
            }
        }
        XCTAssertEqual(rejected, [1, 2])
        XCTAssertEqual(host.submissions.count, 1)
    }

    func testClientNameIsStableAcrossReidentificationDuringSubmission() async throws {
        _ = await call(.hello, ["client": ["name": "Original"]])
        let gate = DispatchSemaphore(value: 0)
        host.gates["submit"] = gate
        defer { gate.signal() }
        let replies = ReplyCollector()
        let copy: JSONValue = ["sources": [local(fixture.file)], "destination": local(fixture.right)]
        session.receive(AutomationRequest(id: .int(2), method: "operation.copy", params: copy).line, reply: replies.add)
        try await waitUntil { self.host.calls.contains("submit") }
        _ = await call(.hello, ["client": ["name": "New Name"]])
        XCTAssertEqual(dispatcher.activeRequests.map(\.client), ["Original"])
        XCTAssertEqual(session.clientLabel, "New Name")
        gate.signal()
        let reply = try await replies.next()
        XCTAssertNotNil(reply["result"])
        XCTAssertEqual(host.submissions.first?.client, "Original")
        XCTAssertEqual(audit.entries.last?.method, "operation.copy")
        XCTAssertEqual(audit.entries.last?.client, "Original")
        _ = await call(.appState)
        XCTAssertEqual(audit.entries.last?.client, "New Name")
    }

    func testShutdownBeforeValidationOmitsUntrustedTargets() async throws {
        dispatcher.shutdown()
        let reply = await call(.appState, ["path": "INVALID_FIELD_SENTINEL"])
        XCTAssertEqual(reply.errorCode, .cancelled)
        XCTAssertEqual(audit.entries.last?.outcome, "cancelled")
        XCTAssertEqual(audit.entries.last?.target, "")
    }

    func testPauseRevokesInFlightAndConfirmedWritesAcrossResume() async throws {
        let copy: JSONValue = ["sources": [local(fixture.file)], "destination": local(fixture.right)]
        _ = await call(.operationCopy, copy)
        _ = await call(.operationTrash, ["paths": [local(fixture.file)]])
        let queued = try XCTUnwrap(host.submissions.first?.events)
        let confirmation = try XCTUnwrap(host.submissions.last?.events)
        let gate = DispatchSemaphore(value: 0)
        host.gates["submit"] = gate
        let replies = ReplyCollector()
        session.receive(AutomationRequest(id: .int(3), method: "operation.copy", params: copy).line, reply: replies.add)
        try await waitUntil { self.host.calls.filter { $0 == "submit" }.count == 3 }
        XCTAssertEqual(dispatcher.activeRequests.map(\.method), [.operationCopy])
        dispatcher.setWritesPaused(true)
        let read = await call(.appState)
        XCTAssertEqual(read.value?["permissions"]?["mutations"], false)
        let denied = await call(.operationCopy, copy)
        XCTAssertEqual(denied.errorCode, .permissionDenied)
        dispatcher.setWritesPaused(false)
        gate.signal()
        let reply = try await replies.next()
        XCTAssertEqual(reply["error"]?["data"]?["code"], "permissionDenied")
        XCTAssertTrue(dispatcher.activeRequests.isEmpty)
        XCTAssertFalse(queued.mayStart())
        XCTAssertThrowsError(try queued.authority.requireFileChanges())
        XCTAssertThrowsError(try confirmation.authorize())
        XCTAssertEqual(host.submissions.count, 2)
        host.gates = [:]
        let fresh = await call(.operationCopy, copy)
        XCTAssertNotNil(fresh.value)
        dispatcher.shutdown()
        dispatcher.setWritesPaused(false)
        XCTAssertFalse(try XCTUnwrap(host.submissions.last).events.mayStart())
        let stale = await call(.operationCopy, copy)
        XCTAssertEqual(stale.errorCode, .cancelled)
    }

    func testWaitingWritesCannotCrossPauseAndActiveCallsAreBounded() async throws {
        let gate = DispatchSemaphore(value: 0)
        host.workspaceStateGate = gate
        let replies = ReplyCollector()
        let count = AutomationAPI.maximumRunningRequestsPerConnection
        for id in 0..<count {
            session.receive(AutomationRequest(id: .int(Int64(id)), method: "app.state", params: [:]).line, reply: replies.add)
        }
        try await waitUntil { self.host.calls.filter { $0 == "workspaceState" }.count == count }
        XCTAssertEqual(Set(dispatcher.activeRequests.map(\.id)).count, count)
        let write = AutomationRequest(id: .int(99), method: "operation.trash", params: ["paths": [local(fixture.file)]])
        session.receive(write.line, reply: replies.add)
        dispatcher.setWritesPaused(true)
        dispatcher.setWritesPaused(false)
        for _ in 0..<count { gate.signal() }
        try await waitUntil { replies.count == count + 1 }
        XCTAssertTrue(dispatcher.activeRequests.isEmpty)
        XCTAssertTrue(host.submissions.isEmpty)
        XCTAssertTrue(audit.entries.contains { $0.method == "operation.trash" && $0.outcome == "permissionDenied" })
        XCTAssertTrue(audit.entries.allSatisfy { $0.durationMS >= 0 && $0.json["durationMS"] != nil })
    }

    func testStoppingDuringPaneLookupCannotStartAnOrphanedSearch() async throws {
        host.paneLocation = .local(fixture.left)
        let gate = DispatchSemaphore(value: 0)
        host.workspaceStateGate = gate
        let replies = ReplyCollector()
        session.receive(AutomationRequest(id: .int(1), method: "search.start", params: ["pane": "left"]).line,
                        reply: replies.add)
        try await waitUntil { self.host.calls.contains("workspaceState") }
        dispatcher.shutdown()
        XCTAssertTrue(dispatcher.activeRequests.isEmpty)
        gate.signal()
        let reply = try await replies.next()
        XCTAssertEqual(reply["error"]?["data"]?["code"], "cancelled")
        XCTAssertEqual(dispatcher.searches.activeCount, 0)
    }

    func testActivityDoesNotExposeArbitraryPayloadsOrControlCharacters() async throws {
        _ = await call(.hello, ["client": ["name": "Agent\u{202e}name\u{2028}"]])
        XCTAssertEqual(session.clientLabel, "Agentname")
        _ = await call(.fileReadText, ["token": "secret", "password": "sensitive", "content": "private"])
        XCTAssertEqual(audit.entries.last?.target, "")
        let summary = AutomationAuditLog.target(of: ["path": ["path": .string("/a\n" + String(repeating: "b", count: 1000))]])
        XCTAssertLessThanOrEqual(summary.unicodeScalars.count, 512)
        XCTAssertTrue(summary.hasPrefix("path=/a"))
        XCTAssertFalse(summary.contains("\n"))
    }

    func testAuditLogFileIsOwnerOnlyAppendOnlyAndRotates() throws {
        let url = fixture.root.appendingPathComponent("audit.jsonl")
        let log = AutomationAuditLog(fileURL: url, capacity: 2)
        let changes = expectation(description: "change notifications")
        changes.expectedFulfillmentCount = 5
        log.onChange = { changes.fulfill() }
        for index in 0..<3 {
            log.record(client: "c", processID: 1, method: "m\(index)", tier: "read", target: "t", outcome: "ok")
        }
        XCTAssertEqual(log.entries.map(\.method), ["m1", "m2"], "memory keeps only the newest entries")
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(JSONValue.parse(Data(lines[0].utf8))?["method"], "m0")
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(mode.intValue & 0o777, 0o600)

        try Data(count: AutomationAuditLog.maximumFileBytes).write(to: url)
        log.record(client: "c", processID: 1, method: "after", tier: "read", target: "", outcome: "ok")
        let rotated = url.appendingPathExtension("1")
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: rotated.path)[.size] as? NSNumber)?.intValue,
                       AutomationAuditLog.maximumFileBytes)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8).split(separator: "\n").count, 1)

        let symlinked = fixture.root.appendingPathComponent("link.jsonl")
        try FileManager.default.createSymbolicLink(at: symlinked, withDestinationURL: fixture.file)
        let linkedLog = AutomationAuditLog(fileURL: symlinked)
        linkedLog.record(client: "c", processID: 1, method: "m", tier: "", target: "", outcome: "ok")
        XCTAssertEqual(try String(contentsOf: fixture.file, encoding: .utf8), "alpha\nbeta\n", "the log never writes through a symbolic link")
        linkedLog.clear()
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.file.path), "clearing removes regular log files only")
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: symlinked.path))

        log.clear()
        XCTAssertTrue(log.entries.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: rotated.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.left.path))
        wait(for: [changes], timeout: 5)
    }

    // MARK: Session

    func testSessionAnswersRequestsIgnoresNotificationsAndCancelsOnRequestAndOnClose() async throws {
        let replies = ReplyCollector()
        session.receive(Data(#"{"jsonrpc":"2.0","id":"s1","method":"app.state"}"#.utf8), reply: replies.add)
        let state = try await replies.next()
        XCTAssertEqual(state["id"], "s1")
        XCTAssertEqual(state["result"]?["activePane"], "left")

        session.receive(Data("not json".utf8), reply: replies.add)
        let invalid = try await replies.next()
        XCTAssertEqual(invalid["error"]?["data"]?["code"], "parseError")
        XCTAssertEqual(invalid["id"], .null)

        session.receive(Data(#"{"jsonrpc":"2.0","method":"app.state"}"#.utf8), reply: replies.add)
        let folder = PaneLocation.local(URL(fileURLWithPath: fixture.left.path, isDirectory: true))
        host.listings[FakeAutomationHost.key(folder)] = []
        host.listDelay = 30
        let slow = #"{"jsonrpc":"2.0","id":2,"method":"pane.list","params":{"location":{"type":"local","path":"\#(fixture.left.path)"}}}"#
        session.receive(Data(slow.utf8), reply: replies.add)
        try await waitUntil { self.host.calls.contains { $0.hasPrefix("list:") } }
        session.receive(Data(#"{"jsonrpc":"2.0","method":"api.cancel","params":{"id":2}}"#.utf8), reply: replies.add)
        let cancelled = try await replies.next()
        XCTAssertTrue(dispatcher.activeRequests.isEmpty)
        XCTAssertEqual(cancelled["id"], 2)
        XCTAssertEqual(cancelled["error"]?["data"]?["code"], "cancelled")
        XCTAssertEqual(cancelled["error"]?["code"], .int(Int64(AutomationErrorCode.cancelled.rpcCode)))

        let before = host.calls.filter { $0.hasPrefix("list:") }.count
        session.receive(Data(slow.replacingOccurrences(of: #""id":2"#, with: #""id":3"#).utf8), reply: replies.add)
        try await waitUntil { self.host.calls.filter { $0.hasPrefix("list:") }.count > before }
        session.closed()
        let closed = try await replies.next()
        XCTAssertTrue(dispatcher.activeRequests.isEmpty)
        XCTAssertEqual(closed["error"]?["data"]?["code"], "cancelled")
        XCTAssertEqual(replies.count, 4, "the notification without an id got no reply")
    }

    private func waitUntil(_ condition: @escaping () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition())
    }
}

/// Collects reply lines delivered on arbitrary threads.
final class ReplyCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [JSONValue] = []
    private var delivered = 0

    var add: @Sendable (Data) -> Void {
        { [self] data in
            lock.lock()
            replies.append(JSONValue.parse(data) ?? .null)
            lock.unlock()
        }
    }

    var count: Int { lock.lock(); defer { lock.unlock() }; return replies.count }

    private func take() -> JSONValue? {
        lock.lock()
        defer { lock.unlock() }
        guard delivered < replies.count else { return nil }
        delivered += 1
        return replies[delivered - 1]
    }

    func next(timeout: TimeInterval = 10) async throws -> JSONValue {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let reply = take() { return reply }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        throw AutomationSocketError.timedOut
    }
}
