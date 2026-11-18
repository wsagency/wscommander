import Darwin
import Foundation
import XCTest
@testable import WscommanderCore

/// The reviewed cases of the eleventh review, written against the API both commits have, so
/// that the same file can be run at d764c1c and at the fixed commit. Which of them fail at
/// d764c1c is said at each test.
final class EleventhReviewCasesTests: XCTestCase {
    private var root: URL!
    private let old = Data("OLD".utf8), upload = Data("UPLOAD".utf8), theirs = Data("OTHER CLIENT".utf8)

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: "/tmp/wsc-r11-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDown() {
        guard root.path.hasPrefix("/tmp/wsc-r11-") else { return }
        try? FileManager.default.removeItem(at: root)
    }

    private func file(_ name: String, _ data: Data) throws -> URL {
        let url = root.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private func reason(_ outcome: PaneOperationOutcome?) -> String {
        switch outcome {
        case .failed(let reason)?, .unsupported(let reason)?: return reason
        default: return ""
        }
    }

    private func names(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    /// What an operation of an automation API client runs under: every switch on.
    private func automationAuthority() -> OperationAuthority {
        OperationAuthority(permissions: { AutomationPermissions(mutations: true, unattendedDestructive: true) })
    }

    private func operations() -> PaneFileOperations { PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [])) }

    /// Runs the operation as the queue runs one that a client asked for, or as the user's.
    private func perform(_ operation: PaneOperation, automated: Bool) async -> PaneOperationReport {
        guard automated else { return await operations().perform(operation) }
        return await OperationAuthority.$current.withValue(automationAuthority()) { await operations().perform(operation) }
    }

    private func run(_ executable: String, _ arguments: [String]) throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: executable), "Missing tool: \(executable)")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "\(executable) \(arguments) failed")
    }

    /// A folder `docs` with two files, to pack.
    private func documents() throws -> URL {
        let docs = try folder("docs")
        try Data(repeating: 65, count: 70_000).write(to: docs.appendingPathComponent("a.bin"))
        try Data(repeating: 66, count: 3).write(to: docs.appendingPathComponent("b.txt"))
        return docs
    }

    // MARK: Finding 2. The SFTP fallback compares the staged upload again after the set-aside

    /// The reviewer's case (`sftp-gap.swift`), against the real `sftp-server` with
    /// `posix-rename@openssh.com` hidden. The upload replaces a file, so the old file is renamed
    /// aside first. When the server has carried that rename out, and before its answer reaches
    /// the client, another client moves the verified staged upload away and puts its own file
    /// under the staged name. At d764c1c the next request renamed that file to the final name.
    func testFinding2TheSFTPFallbackDoesNotPublishAFileThatTookTheStagedNameWhileTheSetAsideWasAnswered() async throws {
        let served = try folder("served"), source = try file("final", upload), final = served.appendingPathComponent("final")
        try old.write(to: final)
        let executable = URL(fileURLWithPath: "/usr/libexec/sftp-server")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: executable.path))
        let swapped = SwapRecord()
        let transport = SetAsideGapTransport(base: SFTPProcessTransport(executableURL: executable, arguments: ["-d", served.path]),
                                             served: served, upload: upload, theirs: theirs, record: swapped)
        let profile = RemoteConnectionProfile(id: "r", host: "127.0.0.1", username: "fixture", protocolKind: .sftp, initialPath: served.path)
        let client = SFTPClient(profile: profile, transport: transport)
        let operations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in client }))

        let report = await operations.perform(.move([.local(source)], to: .remote(profileID: "r", path: served.path)).withConflictPolicy(.overwrite))
        await client.disconnect()

        let stage = try XCTUnwrap(swapped.stage, "the staged upload was never swapped: \(report.items)")
        XCTAssertNotEqual(try? Data(contentsOf: final), theirs, "another client's file was published under the final name: \(report.items)")
        XCTAssertEqual(try? Data(contentsOf: source), upload, "the local source of the move was removed: \(report.items)")
        // Everything is kept: the other client's file under the staged name, the upload where
        // that client moved it, and the old file, under its own name or its backup name.
        XCTAssertEqual(try? Data(contentsOf: served.appendingPathComponent(stage)), theirs, "\(report.items)")
        XCTAssertEqual(try? Data(contentsOf: served.appendingPathComponent("saved-upload")), upload)
        let holdsOld = names(in: served).filter { (try? Data(contentsOf: served.appendingPathComponent($0))) == old }
        XCTAssertEqual(holdsOld.count, 1, "the old file is gone: \(names(in: served)) \(report.items)")
        let failure = reason(report.items.first?.outcome)
        XCTAssertFalse(failure.isEmpty, "the move reported success: \(report.items)")
        if let kept = holdsOld.first, kept != "final" {
            XCTAssertTrue(failure.contains(kept), "the name the old file was left under is not given: \(failure)")
        }
    }

    // MARK: Decision A. run_command is an allow-list of commands that cannot change files

    /// What `run_command` may invoke, by command id: navigation, view, selection, tab, sorting,
    /// and window commands. Reviewed by hand; a command is added here only when it cannot
    /// create, change, move, rename, link, trash, or delete anything. Since the twelfth review
    /// it also must not hand a file to WebKit or Quick Look (`TwelfthReviewCasesTests`), which
    /// took `lister.modeWeb`, `lister.modePreview`, `view.quickLook`, and `view.quickViewPane` off.
    private static let invocable: Set<String> = [
        "application.about", "navigation.openLocation", "search.find",
        "pane.newTab", "pane.closeTab", "pane.selectAll", "pane.selectGroup", "pane.unselectGroup",
        "navigation.back", "navigation.forward", "navigation.goParent", "navigation.goHome", "navigation.refresh",
        "pane.swap", "pane.targetEqualsSource", "pane.nextTab", "pane.previousTab",
        "pane.openDirectoryInNewTab", "pane.openDirectoryInOtherPaneTab",
        "view.toggleHiddenFiles", "view.toggleDirectoryTree", "view.toggleCommandOutput",
        "view.chooseDirectoryFromTree", "view.toggleUserCommandBar", "view.modeFull", "view.modeBrief",
        "view.modeThumbnails", "view.branch", "view.branchSelectedDirectories", "view.cancelBranchListing",
        "pane.cursorLeft", "pane.cursorRight", "pane.cursorUp", "pane.cursorDown",
        "view.sortAscending", "view.sortDescending",
        "mark.loadSelection", "mark.restoreClipboardSelection", "mark.compareDirectories",
        "mark.showOnlySelected", "mark.restoreView",
        "pane.switch", "pane.focusTabs", "pane.markCurrent", "pane.invertSelection", "pane.quickSearch",
        "window.showOperations", "commandLine.focus",
        "lister.close", "lister.nextFile", "lister.previousFile", "lister.toggleWrap", "lister.find",
        "lister.findNext", "lister.findPrevious", "lister.goToOffset", "lister.pageDown", "lister.pageUp",
        "lister.modeText", "lister.modeHex", "lister.modeImage",
        "lister.imageActualSize", "lister.imageFit", "lister.imageZoomIn", "lister.imageZoomOut",
        "lister.fontIncrease", "lister.fontDecrease", "lister.fontReset", "lister.reload"
    ]

    private func dispatcher(commands: [String]) -> (AutomationDispatcher, FakeAutomationHost, AutomationSession) {
        let host = FakeAutomationHost()
        host.commandIDs = commands
        let dispatcher = AutomationDispatcher(host: host, permissions: { AutomationPermissions(mutations: true, unattendedDestructive: true) },
                                              auditLog: AutomationAuditLog(fileURL: nil), homeDirectory: root.path)
        return (dispatcher, host, AutomationSession(dispatcher: dispatcher, processID: 4242))
    }

    private func runCommand(_ id: String, _ dispatcher: AutomationDispatcher, _ session: AutomationSession) async -> Result<JSONValue, AutomationError> {
        await dispatcher.perform(AutomationRequest(id: .int(1), method: "command.run", params: ["id": .string(id)]), session: session)
    }

    /// With every switch on, `file.move`, every utility, and every other command that can
    /// change a file is refused with "not available through automation", and is not invoked.
    /// At d764c1c `file.move` and 23 others were invoked as the user's own work, outside the
    /// request's permission.
    func testDecisionAFileMoveAndEveryCommandThatChangesFilesIsRefusedThroughRunCommand() async throws {
        let changing = ["file.copy", "file.move", "file.downloadNow", "file.removeDownload", "archive.pack", "archive.unpack",
                        "file.rename", "file.renameInPlace", "file.batchRename", "file.undoLastBatchRename",
                        "file.createFolder", "file.newTextFile", "file.trash", "file.deletePermanently",
                        "file.cutClipboard", "file.copyClipboard", "file.pasteClipboard", "file.pasteMove",
                        "mark.saveSelection", "edit.undo", "edit.redo"]
        let utilities = BuiltInCommands.definitions.map(\.id.rawValue).filter { $0.hasPrefix("utility.") }
        XCTAssertEqual(utilities.count, 12, "the utilities changed: \(utilities)")
        let registered = Set(BuiltInCommands.definitions.map(\.id.rawValue))
        let (dispatcher, host, session) = dispatcher(commands: changing + utilities)
        defer { dispatcher.shutdown() }

        for id in changing + utilities {
            XCTAssertTrue(registered.contains(id), "\(id) is not a command any more")
            let reply = await runCommand(id, dispatcher, session)
            XCTAssertEqual(reply.errorCode, .commandUnavailable, id)
            XCTAssertTrue(reply.errorMessage?.contains("not available through automation") == true, "\(id): \(reply.errorMessage ?? "invoked")")
        }
        XCTAssertEqual(host.calls.filter { $0.hasPrefix("runCommand") }, [], "a command that changes files was invoked")
        let move = await runCommand("file.move", dispatcher, session)
        XCTAssertTrue(move.errorMessage?.contains("operation.move") == true, "the dedicated tool is not named: \(move.errorMessage ?? "")")
    }

    /// Every command of the registry is asked for with every switch on. What is invoked is
    /// exactly the reviewed list above; everything else is refused. A command that is added to
    /// the registry is therefore refused until it is added to the allow-list and to this list.
    /// At d764c1c 24 commands outside the list were invoked.
    func testDecisionAOnlyTheReviewedCommandsOfTheRegistryAreInvoked() async throws {
        let registered = BuiltInCommands.definitions.filter { !$0.isMenuGroup }.map(\.id.rawValue)
        XCTAssertEqual(Self.invocable.subtracting(registered), [], "the list names commands that no longer exist")
        let (dispatcher, host, session) = dispatcher(commands: registered + ["brand.new"])
        defer { dispatcher.shutdown() }

        var refused: Set<String> = []
        for id in registered + ["brand.new"] {
            let reply = await runCommand(id, dispatcher, session)
            if reply.errorCode == .commandUnavailable { refused.insert(id) } else { XCTAssertNotNil(reply.value, "\(id): \(reply)") }
        }
        let invoked = Set(host.calls.filter { $0.hasPrefix("runCommand:") }.map { String($0.dropFirst("runCommand:".count)) })
        XCTAssertEqual(invoked.subtracting(Self.invocable).sorted(), [], "invoked although they are not on the reviewed list")
        XCTAssertEqual(Self.invocable.subtracting(invoked).sorted(), [], "on the reviewed list and not invoked")
        XCTAssertEqual(refused, Set(registered + ["brand.new"]).subtracting(Self.invocable))
    }

    // MARK: Decision B. An API operation starts no program that writes by path

    /// A fake external archiver that lists one entry and, asked to extract, writes it by path
    /// into the folder it is given, leaving a marker that it ran.
    private func externalArchive() throws -> (backend: ExternalArchiveBackend, ran: URL) {
        let tool = root.appendingPathComponent("archiver"), archive = try file("a.fake", Data("ARCHIVE".utf8))
        let ran = root.appendingPathComponent("extraction-ran")
        let script = """
        #!/bin/sh
        if [ "$1" = list ]; then printf '%s' '{"lsarContents":[{"XADFileName":"entry","XADFileSize":7}]}'; exit 0; fi
        : > "$3"
        printf '%s' 'CREATED' > "$2/entry"
        """
        try Data(script.utf8).write(to: tool)
        XCTAssertEqual(chmod(tool.path, 0o700), 0)
        let arguments = ["extract", "{destination}", ran.path]
        let definition = ExternalArchiverDefinition(id: "probe", displayName: "Probe", extensions: ["fake"], executable: tool.path,
                                                    templates: .init(list: ["list"], extractAll: arguments, extractEntries: arguments),
                                                    listParser: .init(kind: .lsarJSON))
        return (try ExternalArchiveBackend(archiveURL: archive, definition: definition, executablePath: tool.path), ran)
    }

    /// An extraction that needs an external archiver is refused for an API operation, before
    /// the archiver is started, and is unchanged for the user. At d764c1c the archiver ran
    /// for the API operation as well, and what was under its outputs' names when it exited
    /// was handed over (the reviewer's `path-tool.swift`).
    func testDecisionBAnExternalArchiverIsNotStartedToExtractForAnAutomationOperation() throws {
        let (backend, ran) = try externalArchive()
        let refusedOutput = root.appendingPathComponent("api-output"), output = root.appendingPathComponent("user-output")

        var failure: String?
        do {
            _ = try OperationAuthority.$current.withValue(automationAuthority()) {
                try backend.extract(paths: ["entry"], to: refusedOutput, conflict: .fail, progress: nil)
            }
        } catch { failure = error.localizedDescription }
        XCTAssertTrue(failure?.contains("automation") == true, "the extraction was not refused: \(failure ?? "completed")")
        XCTAssertFalse(FileManager.default.fileExists(atPath: ran.path), "the external archiver was started for an API operation")
        XCTAssertFalse(FileManager.default.fileExists(atPath: refusedOutput.appendingPathComponent("entry").path))

        // The same extraction for the user, as before.
        let result = try backend.extract(paths: ["entry"], to: output, conflict: .fail, progress: nil)
        XCTAssertEqual(result.extracted, ["entry"])
        XCTAssertEqual(try String(contentsOf: output.appendingPathComponent("entry"), encoding: .utf8), "CREATED")
        XCTAssertTrue(FileManager.default.fileExists(atPath: ran.path))
    }

    /// A TAR whose names are not UTF-8 is extracted by bsdtar, as a whole, and everything in
    /// the extraction's folder when bsdtar exits is taken for its output. An API operation is
    /// refused instead, and nothing reaches the destination; for the user it works as before.
    /// At d764c1c the API operation completed the same way.
    func testDecisionBANonUTF8TarIsNotExtractedByBsdtarForAnAutomationOperation() async throws {
        let archive = root.appendingPathComponent("latin1.tar"), payload = Data("raw Latin-1 member bytes".utf8)
        try Self.writeRawUstarArchive(at: archive, name: [0x63, 0x61, 0x66, 0xe9, 0x2e, 0x74, 0x78, 0x74], payload: payload)
        let before = try Data(contentsOf: archive)
        let source = PaneEntryReference.archive(archiveURL: archive, path: "")

        let apiDestination = try folder("api-out")
        let refused = await perform(.copy([source], to: .local(apiDestination)), automated: true)
        XCTAssertTrue(reason(refused.items.first?.outcome).contains("automation"), "the extraction was not refused: \(refused.items)")
        XCTAssertEqual(names(in: apiDestination), [], "something reached the destination, or a temporary folder stayed")

        let extractDestination = try folder("api-extract")
        let refusedExtract = await perform(.extract([source], to: .local(extractDestination)), automated: true)
        XCTAssertTrue(reason(refusedExtract.items.first?.outcome).contains("automation"), "\(refusedExtract.items)")
        XCTAssertEqual(names(in: extractDestination), [])
        XCTAssertEqual(try Data(contentsOf: archive), before)

        // The same copy for the user, as before.
        let userDestination = try folder("user-out")
        let report = await perform(.copy([source], to: .local(userDestination)), automated: false)
        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        let extracted = names(in: userDestination)
        XCTAssertEqual(extracted.count, 1, "\(extracted)")
        XCTAssertEqual(try Data(contentsOf: userDestination.appendingPathComponent(try XCTUnwrap(extracted.first))), payload)
    }

    /// A format that only bsdtar unpacks (here cpio) is refused for an API operation and
    /// extracted for the user. At d764c1c the API operation extracted it with bsdtar.
    func testDecisionBAFormatOnlyBsdtarUnpacksIsRefusedForAnAutomationOperation() async throws {
        let docs = try documents(), archive = root.appendingPathComponent("docs.cpio")
        try run("/usr/bin/tar", ["--disable-copyfile", "-cf", archive.path, "--format=cpio", "-C", root.path, "docs"])
        let source = PaneEntryReference.archive(archiveURL: archive, path: "docs")

        let apiDestination = try folder("api-out")
        let refused = await perform(.copy([source], to: .local(apiDestination)), automated: true)
        XCTAssertTrue(reason(refused.items.first?.outcome).contains("automation"), "the extraction was not refused: \(refused.items)")
        XCTAssertEqual(names(in: apiDestination), [])

        let userDestination = try folder("user-out")
        let report = await perform(.copy([source], to: .local(userDestination)), automated: false)
        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(try Data(contentsOf: userDestination.appendingPathComponent("docs/a.bin")), try Data(contentsOf: docs.appendingPathComponent("a.bin")))
    }

    /// A compressed TAR is changed by extracting it with bsdtar and packing the folder again,
    /// both by path. An API operation that adds to one, or deletes from one, is refused and
    /// the archive stays as it was; for the user both work as before. At d764c1c the API
    /// operation rewrote the archive that way.
    func testDecisionBACompressedTarIsNotRewrittenForAnAutomationOperation() async throws {
        let docs = try documents(), addition = try file("added.txt", Data("ADDED".utf8))
        for format in [ArchiveFormat.tarGzip, .tarBzip2, .tarXZ] {
            let archive = root.appendingPathComponent("docs-\(format.rawValue).\(format.filenameExtension)")
            do { _ = try BsdtarArchiveWriter.create(from: [docs], at: archive, options: ArchivePackOptions(format: format), progress: nil) }
            catch { throw XCTSkip("bsdtar does not write \(format.rawValue) here: \(error.localizedDescription)") }
            let before = try Data(contentsOf: archive)

            let add = PaneOperation.copy([.local(addition)], to: .archive(archiveURL: archive, innerPath: "docs"))
            let delete = PaneOperation.delete([.archive(archiveURL: archive, path: "docs/b.txt")])
            // A move out of the archive would remove the entry afterwards: it extracts nothing.
            let moved = try folder("moved-\(format.rawValue)")
            let moveOut = PaneOperation.move([.archive(archiveURL: archive, path: "docs/b.txt")], to: .local(moved))
            for operation in [add, delete, moveOut] {
                let refused = await perform(operation, automated: true)
                XCTAssertTrue(reason(refused.items.first?.outcome).contains("automation"), "\(format): not refused: \(refused.items)")
                XCTAssertEqual(try Data(contentsOf: archive), before, "\(format): the archive was rewritten for an API operation")
            }
            XCTAssertEqual(names(in: moved), [], "\(format): a move that cannot remove its source extracted it")
            XCTAssertEqual(names(in: root).filter { $0.hasPrefix(".wscommander-modify-") }, [], "\(format): a work folder stayed")

            // The same for the user, as before.
            let report = await perform(add, automated: false)
            XCTAssertEqual(report.items.map(\.outcome), [.completed], "\(format)")
            let entries = try BsdtarArchiveReader(url: archive, format: format).entries.map(\.path)
            XCTAssertTrue(entries.contains("docs/added.txt"), "\(format): \(entries)")
        }
    }

    /// What stays available to an API operation: ZIP and TAR are read and changed by this
    /// process, a compressed TAR is extracted without bsdtar writing by path, and a new
    /// compressed TAR is written by bsdtar to a file this process holds. This passes at
    /// d764c1c too, where the compressed TAR was extracted by bsdtar.
    func testDecisionBTheFormatsThisProcessReadsStayAvailableToAnAutomationOperation() async throws {
        let docs = try documents(), addition = try file("added.txt", Data("ADDED".utf8))
        let a = try Data(contentsOf: docs.appendingPathComponent("a.bin"))
        // gzip, bzip2, and xz are written by the system's bsdtar on every supported macOS.
        for format in [ArchiveFormat.zip, .tar, .tarGzip, .tarBzip2, .tarXZ] {
            XCTAssertTrue(BsdtarCapabilityProbe.writableFormats.contains(format), "\(format)")
            let packed = await perform(.pack([.local(docs)], named: "packed-\(format.rawValue)", into: .local(root), options: ArchivePackOptions(format: format)),
                                       automated: true)
            let archive = root.appendingPathComponent("packed-\(format.rawValue).\(format.filenameExtension)")
            XCTAssertEqual(packed.items.map(\.outcome), [.completed], "\(format): \(packed.items)")

            // A folder, a single file, and the whole archive.
            let folderDestination = try folder("out-folder-\(format.rawValue)")
            let folderReport = await perform(.copy([.archive(archiveURL: archive, path: "docs")], to: .local(folderDestination)), automated: true)
            XCTAssertEqual(folderReport.items.map(\.outcome), [.completed], "\(format): \(folderReport.items)")
            XCTAssertEqual(try? Data(contentsOf: folderDestination.appendingPathComponent("docs/a.bin")), a, "\(format)")
            XCTAssertEqual(names(in: folderDestination.appendingPathComponent("docs")), ["a.bin", "b.txt"], "\(format)")

            let fileDestination = try folder("out-file-\(format.rawValue)")
            let fileReport = await perform(.copy([.archive(archiveURL: archive, path: "docs/b.txt")], to: .local(fileDestination)), automated: true)
            XCTAssertEqual(fileReport.items.map(\.outcome), [.completed], "\(format): \(fileReport.items)")
            XCTAssertEqual(names(in: fileDestination), ["b.txt"], "\(format)")

            let wholeDestination = try folder("out-whole-\(format.rawValue)")
            let wholeReport = await perform(.extract([.archive(archiveURL: archive, path: "")], to: .local(wholeDestination)), automated: true)
            XCTAssertEqual(wholeReport.items.map(\.outcome), [.completed], "\(format): \(wholeReport.items)")
            XCTAssertEqual(try? Data(contentsOf: wholeDestination.appendingPathComponent("docs/a.bin")), a, "\(format)")
            XCTAssertEqual(names(in: wholeDestination), ["docs"], "\(format)")

            guard format == .zip || format == .tar else { continue }
            let added = await perform(.copy([.local(addition)], to: .archive(archiveURL: archive, innerPath: "docs")), automated: true)
            XCTAssertEqual(added.items.map(\.outcome), [.completed], "\(format): \(added.items)")
        }
        XCTAssertEqual(names(in: FileManager.default.temporaryDirectory).filter { $0.hasPrefix("wscommander-untar-") }, [],
                       "a decompressed archive stayed in the temporary folder")
    }

    /// A ustar archive with one member whose name is given as raw bytes.
    private static func writeRawUstarArchive(at url: URL, name: [UInt8], payload: Data) throws {
        precondition(name.count < 100)
        var header = Data(repeating: 0, count: 512)
        header.replaceSubrange(0..<name.count, with: Data(name))
        func putOctal(_ value: UInt64, offset: Int, length: Int) {
            let text = String(format: "%0*llo", length - 1, value)
            header.replaceSubrange(offset..<(offset + length - 1), with: Data(text.utf8.suffix(length - 1)))
            header[offset + length - 1] = 0
        }
        putOctal(0o644, offset: 100, length: 8)
        putOctal(0, offset: 108, length: 8)
        putOctal(0, offset: 116, length: 8)
        putOctal(UInt64(payload.count), offset: 124, length: 12)
        putOctal(0, offset: 136, length: 12)
        for index in 148..<156 { header[index] = 32 }
        header[156] = 48
        header.replaceSubrange(257..<263, with: Data([117, 115, 116, 97, 114, 0]))
        header.replaceSubrange(263..<265, with: Data("00".utf8))
        let checksum = header.reduce(UInt64(0)) { $0 + UInt64($1) }
        header.replaceSubrange(148..<154, with: Data(String(format: "%06o", checksum).utf8))
        header[154] = 0
        header[155] = 32
        var archive = header
        archive.append(payload)
        archive.append(Data(repeating: 0, count: (512 - payload.count % 512) % 512 + 1024))
        try archive.write(to: url)
    }
}

private final class SwapRecord: @unchecked Sendable {
    private let lock = NSLock()
    private var name: String?
    var stage: String? { lock.lock(); defer { lock.unlock() }; return name }
    func set(_ stage: String) { lock.lock(); name = stage; lock.unlock() }
}

/// The real `sftp-server` with `posix-rename@openssh.com` hidden. When the answer to the first
/// rename (the one that sets the old file aside) comes back, and before the client sees it,
/// the staged upload is moved away and another file is put under its name.
private actor SetAsideGapTransport: SFTPByteTransport {
    private let base: SFTPProcessTransport
    private let served: URL, upload: Data, theirs: Data
    private let record: SwapRecord
    private var renames = 0
    nonisolated var stderrText: String { "" }

    init(base: SFTPProcessTransport, served: URL, upload: Data, theirs: Data, record: SwapRecord) {
        self.base = base
        self.served = served
        self.upload = upload
        self.theirs = theirs
        self.record = record
    }

    func start() async throws { try await base.start() }
    func close() async { await base.close() }

    func writePacket(_ packet: Data) async throws {
        // length (4), type (1). SSH_FXP_RENAME is 18.
        if packet.count >= 5, packet[packet.startIndex + 4] == 18 { renames += 1 }
        try await base.writePacket(packet)
    }

    func readPacket() async throws -> SFTPPacket {
        let packet = try await base.readPacket()
        // SSH_FXP_VERSION is 2. The name keeps its length, so the packet stays well-formed.
        if packet.type == 2, let name = packet.payload.range(of: Data("posix-rename@openssh.com".utf8)) {
            var payload = packet.payload
            payload.replaceSubrange(name, with: Data("posix-hidden@openssh.com".utf8))
            return SFTPPacket(type: packet.type, id: packet.id, payload: payload)
        }
        // SSH_FXP_STATUS is 101: the answer to the rename that set the old file aside.
        if packet.type == 101, renames == 1, record.stage == nil,
           let stage = (try? FileManager.default.contentsOfDirectory(at: served, includingPropertiesForKeys: nil))?
            .first(where: { (try? Data(contentsOf: $0)) == upload }),
           (try? FileManager.default.moveItem(at: stage, to: served.appendingPathComponent("saved-upload"))) != nil,
           (try? theirs.write(to: stage)) != nil {
            record.set(stage.lastPathComponent)
        }
        return packet
    }
}
