import Darwin
import AppKit
import AppIntents
import QuickLookUI
import WebKit
import Foundation
import WscommanderCore
import PDFKit

private let directCopySmokeButtonID = UUID(uuidString: "0A84EA4D-B802-46CE-A2B3-909F05EC3C63")!

private enum SmokePhase: String {
    case paneSources = "pane-sources"
    case utilityDialogs = "utility-dialogs"
    case search = "search"
    case paneStatus = "pane-status"
    case paneInteractions = "pane-interactions"
    case quickFilter = "quick-filter"
    case paneViewModes = "pane-view-modes"
    case paneColumns = "pane-columns"
    case appIntents = "app-intents"
    case helpSystem = "help-system"
    case settings = "settings"
    case listerSearch = "lister-search"
    case listerFormats = "lister-formats"
    case networkConnect = "network-connect"
    case deleteNoTrash = "delete-no-trash"
    case transferControls = "transfer-controls"
    case contextMenu = "context-menu"
    case textEditor = "text-editor"
    case fileOpenRouting = "file-open-routing"
    case transferConflicts = "transfer-conflicts"
    case transferDestination = "transfer-destination"
    case transferHandoff = "transfer-handoff"
    case transferSheets = "transfer-sheets"
    case interactiveRename = "interactive-rename"
    case api = "api"
}

private struct OwnedSmokeHome {
    let path: String
    private let device: dev_t
    private let inode: ino_t
    private let createdAt = Date()

    static func create() -> OwnedSmokeHome? {
        let inheritedHome = getenv("HOME").map { String(cString: $0) }
        let inheritedFixedHome = getenv("CFFIXED_USER_HOME").map { String(cString: $0) }
        let suppliedPath = getenv("WSCOMMANDER_SMOKE_HOME").map { String(cString: $0) }
        let path: String
        let createdHere: Bool
        if let suppliedPath {
            path = suppliedPath
            createdHere = false
        } else {
            var template = Array("/Users/Shared/wscommander-smoke.XXXXXX".utf8CString)
            let creation = template.withUnsafeMutableBufferPointer { buffer -> (String?, Int32) in
                guard let baseAddress = buffer.baseAddress else { return (nil, EINVAL) }
                guard let created = mkdtemp(baseAddress) else { return (nil, errno) }
                return (String(cString: created), 0)
            }
            guard let created = creation.0 else {
                let code = creation.1
                fputs("SMOKE FAIL: could not create an owned home under /Users/Shared: \(String(cString: strerror(code))) (errno \(code)).\n", stderr)
                return nil
            }
            path = created
            createdHere = true
        }
        var directory = stat()
        let locationMatches = path.hasPrefix("/Users/Shared/wscommander-smoke.")
            && URL(fileURLWithPath: path).deletingLastPathComponent().path == "/Users/Shared"
        let differsFromOriginalHome = path != "/" && path != inheritedHome && path != inheritedFixedHome
        let isNonRoot = geteuid() != 0
        let lstatStatus = lstat(path, &directory)
        let lstatError = lstatStatus == 0 ? 0 : errno
        let isDirectory = lstatStatus == 0 && (directory.st_mode & S_IFMT) == S_IFDIR
        let isOwnedByCurrentUser = isDirectory && directory.st_uid == geteuid() && directory.st_uid != 0
        guard locationMatches, differsFromOriginalHome, isNonRoot, isOwnedByCurrentUser else {
            if createdHere { _ = rmdir(path) }
            let parent = URL(fileURLWithPath: path).deletingLastPathComponent().path
            fputs("SMOKE FAIL: owned-home validation failed (path=\(path.debugDescription), supplied=\(suppliedPath != nil), createdHere=\(createdHere), parent=\(parent), prefix=\(path.hasPrefix("/Users/Shared/wscommander-smoke.")), originalHome=\(differsFromOriginalHome), nonRoot=\(isNonRoot), directory=\(isDirectory), owner=\(isOwnedByCurrentUser), lstatErrno=\(lstatError)).\n", stderr)
            return nil
        }
        guard setenv("HOME", path, 1) == 0 else {
            let code = errno
            if createdHere { _ = rmdir(path) }
            fputs("SMOKE FAIL: could not set HOME for the owned smoke home: \(String(cString: strerror(code))) (errno \(code)).\n", stderr)
            return nil
        }
        guard setenv("CFFIXED_USER_HOME", path, 1) == 0 else {
            let code = errno
            if createdHere { _ = rmdir(path) }
            fputs("SMOKE FAIL: could not set CFFIXED_USER_HOME for the owned smoke home: \(String(cString: strerror(code))) (errno \(code)).\n", stderr)
            return nil
        }
        guard getenv("HOME").map({ String(cString: $0) }) == path,
              getenv("CFFIXED_USER_HOME").map({ String(cString: $0) }) == path else {
            if createdHere { _ = rmdir(path) }
            fputs("SMOKE FAIL: the owned HOME environment did not remain installed.\n", stderr)
            return nil
        }
        print("SMOKE_OWNED_HOME=\(path)")
        fflush(stdout)
        return OwnedSmokeHome(path: path, device: directory.st_dev, inode: directory.st_ino)
    }
    var canonicalURL: URL {
        guard let resolved = realpath(path, nil) else { return URL(fileURLWithPath: path, isDirectory: true) }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
    }

    func remove(using fileManager: FileManager) {
        var current = stat()
        guard lstat(path, &current) == 0,
              (current.st_mode & S_IFMT) == S_IFDIR,
              current.st_dev == device,
              current.st_ino == inode,
              current.st_uid == geteuid()
        else {
            fputs("SMOKE FAIL: owned home identity changed before cleanup.\n", stderr)
            return
        }
        let inventoryStartedAt = Date()
        var fileCount = 0
        var totalBytes: Int64 = 0
        if let enumerator = fileManager.enumerator(at: URL(fileURLWithPath: path),
                                                   includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) {
            for case let url as URL in enumerator {
                guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      values.isRegularFile == true else { continue }
                fileCount += 1
                totalBytes += Int64(values.fileSize ?? 0)
            }
        }
        print("SMOKE_TEARDOWN_INVENTORY files=\(fileCount) bytes=\(totalBytes) inventory_s=\(Date().timeIntervalSince(inventoryStartedAt))")
        fflush(stdout)
        let removalStartedAt = Date()
        do {
            try fileManager.removeItem(atPath: path)
            print("SMOKE_TEARDOWN_REMOVED elapsed_s=\(Date().timeIntervalSince(removalStartedAt))")
            fflush(stdout)
        } catch {
            fputs("SMOKE FAIL: owned home cleanup failed.\n", stderr)
        }
        print("SMOKE_TOTAL_RUNTIME seconds=\(String(format: "%.3f", Date().timeIntervalSince(createdAt)))")
        fflush(stdout)
    }
}

@MainActor
@main
enum WscommanderAppSmoke {
    static func main() {
        let exitStatus = run()
        if exitStatus != 0 { Darwin.exit(exitStatus) }
    }

    private static func run() -> Int32 {
        let smokeRunStartedAt = Date()
        let arguments = Array(CommandLine.arguments.dropFirst())
        let requestedPhase: SmokePhase?
        if arguments.isEmpty {
            requestedPhase = nil
        } else if arguments.count == 2, arguments[0] == "--phase",
                  let phase = SmokePhase(rawValue: arguments[1]) {
            requestedPhase = phase
        } else {
            fputs("usage: WscommanderAppSmoke [--phase pane-sources|pane-status|pane-interactions|quick-filter|pane-view-modes|pane-columns|transfer-controls|transfer-destination|transfer-handoff|transfer-sheets|interactive-rename|search|utility-dialogs|app-intents|help-system|settings|lister-search|lister-formats|network-connect|delete-no-trash|context-menu|text-editor|file-open-routing|transfer-conflicts|api]\n", stderr)
            return 2
        }
        let temporaryDirectory = FileManager.default.temporaryDirectory
        let initialCommandFiles = Set(((try? FileManager.default.contentsOfDirectory(at: temporaryDirectory,
                                                                                     includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("wscommander-command-") && $0.pathExtension == "command" })
        func hasNoNewCommandFiles() -> Bool {
            let currentCommandFiles = Set(((try? FileManager.default.contentsOfDirectory(at: temporaryDirectory,
                                                                                          includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.lastPathComponent.hasPrefix("wscommander-command-") && $0.pathExtension == "command" })
            return currentCommandFiles.isSubset(of: initialCommandFiles)
        }
        guard let ownedHome = OwnedSmokeHome.create() else {
            fputs("SMOKE FAIL: unable to create and verify an owned temporary home.\n", stderr)
            return 2
        }
        defer { ownedHome.remove(using: FileManager.default) }
        do {
            let home = ownedHome.canonicalURL
            if requestedPhase == .transferSheets {
                try runTransferSheetsSmoke(home: home)
                print("SMOKE PHASE PASS: transfer-sheets destination validation, keyboard routing and foreground progress lifecycle")
                return 0
            }
            if requestedPhase == .networkConnect {
                let application = NSApplication.shared
                application.setActivationPolicy(.regular)
                try runNetworkConnectSmoke(home: home)
                try runNetworkVolumesSmoke(home: home)
                print("SMOKE PHASE PASS: network-connect")
                return 0
            }
            let fixture = home.appendingPathComponent("Fixtures", isDirectory: true)
            let leftLocation = fixture.appendingPathComponent("left", isDirectory: true)
            let rightLocation = fixture.appendingPathComponent("right", isDirectory: true)
            let targetLocation = fixture.appendingPathComponent("target", isDirectory: true)
            for location in [leftLocation, rightLocation, targetLocation] {
                try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
            }
            try FileManager.default.createDirectory(at: leftLocation.appendingPathComponent("Projects", isDirectory: true), withIntermediateDirectories: false)
            try Data("left fixture".utf8).write(to: leftLocation.appendingPathComponent("left-marker.txt"))
            try Data("Project notes for visual review".utf8).write(to: leftLocation.appendingPathComponent("notes.md"))
            try Data("right fixture".utf8).write(to: rightLocation.appendingPathComponent("right-marker.txt"))
            try Data("target fixture".utf8).write(to: targetLocation.appendingPathComponent("target-marker.txt"))
            let application = NSApplication.shared
            if requestedPhase != .interactiveRename && requestedPhase != .transferHandoff {
                var setupPhaseStartedAt = Date()
                try runRemoteProfileStoreSmoke(home: home)
                print("SMOKE_SETUP_PHASE_DURATION name=remote-profiles seconds=\(String(format: "%.3f", Date().timeIntervalSince(setupPhaseStartedAt)))")
                setupPhaseStartedAt = Date()
                try runRemoteConnectionSecuritySmoke()
                print("SMOKE_SETUP_PHASE_DURATION name=remote-security seconds=\(String(format: "%.3f", Date().timeIntervalSince(setupPhaseStartedAt)))")
                setupPhaseStartedAt = Date()
                try runExternalArchiverPaneSmoke(home: home)
                print("SMOKE_SETUP_PHASE_DURATION name=external-archiver seconds=\(String(format: "%.3f", Date().timeIntervalSince(setupPhaseStartedAt)))")
                if requestedPhase != .paneColumns {
                    setupPhaseStartedAt = Date()
                    try runSearchCriteriaSmoke(home: home)
                    print("SMOKE_SETUP_PHASE_DURATION name=search-criteria seconds=\(String(format: "%.3f", Date().timeIntervalSince(setupPhaseStartedAt)))")
                }
                setupPhaseStartedAt = Date()
                try runWorkspacePersistenceCoordinatorSmoke(home: home)
                try runPaneRestoreFallbackSmoke(home: home)
                if requestedPhase == nil || requestedPhase == .paneStatus {
                    try runBackgroundListingStatusSmoke(home: home)
                }
                try runOperationPresentationCoordinatorSmoke()
                print("SMOKE_SETUP_PHASE_DURATION name=coordinators seconds=\(String(format: "%.3f", Date().timeIntervalSince(setupPhaseStartedAt)))")
            }

            fflush(stdout)
            let archiveSource = home.appendingPathComponent("archive-source", isDirectory: true)
            try FileManager.default.createDirectory(at: archiveSource, withIntermediateDirectories: false)
            try Data("archive smoke payload".utf8).write(to: archiveSource.appendingPathComponent("archive-payload.txt"))
            let nestedArchiveSource = home.appendingPathComponent("nested-archive-source", isDirectory: true)
            try FileManager.default.createDirectory(at: nestedArchiveSource, withIntermediateDirectories: false)
            try Data("nested archive smoke payload".utf8).write(to: nestedArchiveSource.appendingPathComponent("inside.txt"))
            let nestedArchiveURL = archiveSource.appendingPathComponent("nested.zip")
            _ = try ZipArchiveWriter.create(from: [nestedArchiveSource], at: nestedArchiveURL)
            let archiveURL = targetLocation.appendingPathComponent("typed-smoke.zip")
            _ = try ZipArchiveWriter.create(from: [archiveSource], at: archiveURL, method: .deflate)
            let tarGzipArchiveURL = targetLocation.appendingPathComponent("typed-smoke.tar.gz")
            let cpioArchiveURL = targetLocation.appendingPathComponent("typed-smoke.cpio")
            try runArchiveTool("/usr/bin/tar", ["-czf", tarGzipArchiveURL.path, "--disable-copyfile",
                                                "-C", home.path, "archive-source"])
            try runArchiveTool("/usr/bin/tar", ["-cf", cpioArchiveURL.path, "--format=cpio",
                                                "--disable-copyfile", "-C", home.path, "archive-source"])
            let remoteRoot = home.appendingPathComponent("sftp-server", isDirectory: true)
            try FileManager.default.createDirectory(at: remoteRoot, withIntermediateDirectories: false)
            let remoteProfile = RemoteConnectionProfile(id: "smoke-sftp", host: "127.0.0.1", username: "smoke",
                                                        protocolKind: .sftp, initialPath: remoteRoot.path)
            let ftpProfile = RemoteConnectionProfile(id: "smoke-rename-ftp", host: "127.0.0.1", username: "smoke",
                                                     protocolKind: .ftp, initialPath: "/folder",
                                                     tlsMode: .none, allowsInsecureFTP: true)
            let renameTransferGate = requestedPhase == .interactiveRename ? SmokeAsyncGate() : nil
            let ftpFixture = UnvouchedRenameFileSystem(names: ["ftp-old.txt", "ftp-taken.txt"])
            let uploadSource = targetLocation.appendingPathComponent("upload-source", isDirectory: true)
            let downloadTarget = targetLocation.appendingPathComponent("download-target", isDirectory: true)
            let smokeOutput = targetLocation.appendingPathComponent("smoke-output", isDirectory: true)
            let tarGzipOutput = targetLocation.appendingPathComponent("tar-gzip-output", isDirectory: true)
            let unpackTarget = targetLocation.appendingPathComponent("unpack-target", isDirectory: true)
            for folder in [uploadSource, downloadTarget, smokeOutput, tarGzipOutput, unpackTarget] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            }
            let revealFolder = uploadSource.appendingPathComponent("search-nested", isDirectory: true)
            try FileManager.default.createDirectory(at: revealFolder, withIntermediateDirectories: false)
            try Data("search reveal target".utf8).write(to: revealFolder.appendingPathComponent("reveal-marker.txt"))
            try Data("byte-identical remote transfer".utf8).write(to: uploadSource.appendingPathComponent("remote-upload.txt"))
            let packCancellationDirectory = home.appendingPathComponent("PackCancellation", isDirectory: true)
            try FileManager.default.createDirectory(at: packCancellationDirectory, withIntermediateDirectories: false)
            try writePackCancellationFixture(to: packCancellationDirectory.appendingPathComponent("pack-cancel-source.bin"), size: 16 * 1_024 * 1_024)

            let appSupport = home.appendingPathComponent("Library/Application Support/Wscommander", isDirectory: true)
            let workspace = WorkspaceStore(fileURL: appSupport.appendingPathComponent("workspace.json"))
            try workspace.save(WorkspaceState(leftLocation: .local(leftLocation), rightLocation: .local(rightLocation), windowWidth: 1100, windowHeight: 680))
            let profiles = requestedPhase == .interactiveRename ? [remoteProfile, ftpProfile] : [remoteProfile]
            try JSONEncoder().encode(profiles).write(to: appSupport.appendingPathComponent("remote-profiles.json"))
            var smokeSettings = ApplicationSettings.default
            smokeSettings.viewerEditorTerminal.inspectorBehavior = .internalLister
            smokeSettings.viewerEditorTerminal.externalViewerBundleIdentifier = "com.apple.TextEdit"
            smokeSettings.viewerEditorTerminal.editorBehavior = .externalApplication
            smokeSettings.viewerEditorTerminal.editorBundleIdentifier = "com.apple.TextEdit"
            smokeSettings.viewerEditorTerminal.terminalBundleIdentifier = "com.apple.TextEdit"
            // Most smoke flows use the direct transfer. FIFO scenarios open the destination sheet and press F2.
            smokeSettings.operations.confirmTransferDestination = requestedPhase == .transferDestination
                || requestedPhase == .transferControls || requestedPhase == .transferHandoff
            smokeSettings.operations.verifyCopiesWithChecksum = requestedPhase == .transferDestination
            try SettingsStore(url: appSupport.appendingPathComponent("settings.json")).save(smokeSettings)


            let appDelegate = AppDelegate()
            if requestedPhase == .transferDestination {
                let route = home.appendingPathComponent("direct-copy.json")
                try JSONSerialization.data(withJSONObject: [
                    "schemaVersion": 1, "sshAlias": "source-mac", "sourceMount": leftLocation.path,
                    "destinationMount": rightLocation.path, "sourceShare": "//source.local/Source",
                    "destinationShare": "//nas.local/Destination", "sourceMacDestinationShare": "//nas.test/Destination",
                    "sourceMacFolder": "/Users/test/Source", "sourceMacDestinationMount": "/Volumes/Destination"
                ]).write(to: route)
                let button = UserCommandEntry(id: directCopySmokeButtonID, title: "Direct Copy fixture", symbolName: "arrow.right",
                                              kind: .directSMBCopy(routePath: route.path))
                try UserCommandsStore(url: appSupport.appendingPathComponent("usercommands.json"))
                    .save(UserCommands(entries: [button]))
                let helper = home.appendingPathComponent("direct-copy-fixture.pl")
                try Data(#"""
                    use strict;
                    use warnings;
                    use File::Basename;
                    die "Missing Direct Copy verification flag" unless shift @ARGV eq '--verify-sha256';
                    my ($route, $from, $to, $item) = @ARGV;
                    die "Missing Direct Copy fixture arguments" unless @ARGV == 4 && -f $route && -d $from && -f $item;
                    open(my $output, '>', "$to/" . basename($item)) or die $!;
                    print $output 'Direct Copy fixture';
                    close($output) or die $!;
                    print "WSC-DIRECT-PROGRESS 19 19\n";
                    """#.utf8).write(to: helper)
                appDelegate.directCopyHelper = helper
            }
            appDelegate.trashCapabilityProvider = SmokeTrashCapabilityProvider(
                noTrashRoot: targetLocation.appendingPathComponent("delete-no-trash", isDirectory: true)
            )
            appDelegate.networkNearbyBrowserFactory = { FakeNearbyServiceBrowser() }
            appDelegate.applicationLauncher = RecordingApplicationLauncher()
            appDelegate.remoteFileSystemFactory = { profile -> any RemoteFileSystem in
                if profile.id == ftpProfile.id { return ftpFixture }
                return SFTPClient(profile: profile, transport: SmokeSFTPTransport(root: remoteRoot, readGate: renameTransferGate))
            }
            application.delegate = appDelegate
            application.setActivationPolicy(.regular)
            if requestedPhase == nil { try runBatchRenameEndToEndSmoke(home: home) }
            let smoke = AppKitSmoke(application: application, appDelegate: appDelegate, leftPath: leftLocation,
                                    rightPath: rightLocation, targetPath: targetLocation,
                                    archiveURL: archiveURL, tarGzipArchiveURL: tarGzipArchiveURL,
                                    cpioArchiveURL: cpioArchiveURL, remoteRoot: remoteRoot,
                                    remoteProfile: remoteProfile, requestedPhase: requestedPhase,
                                    renameTransferGate: renameTransferGate)
            smoke.start()
            print("SMOKE_SETUP_DURATION seconds=\(String(format: "%.3f", Date().timeIntervalSince(smokeRunStartedAt)))")
            fflush(stdout)
            let appKitStartedAt = Date()
            application.run()
            print("SMOKE_APPKIT_DURATION seconds=\(String(format: "%.3f", Date().timeIntervalSince(appKitStartedAt)))")
            print("SMOKE_RUNTIME_BEFORE_TEARDOWN seconds=\(String(format: "%.3f", Date().timeIntervalSince(smokeRunStartedAt)))")
            fflush(stdout)
            if smoke.succeeded, requestedPhase == nil || requestedPhase == .contextMenu {
                try runPaneContextMenuSmoke(appDelegate: appDelegate, home: home)
                print("SMOKE PHASE PASS: context-menu (row, marked-selection, folder, mixed-selection, empty-area, Brief, Copy Path, Open With)")
            }
            if requestedPhase != .deleteNoTrash {
                try runAccessibilityAuditSmoke(home: home, appDelegate: appDelegate)
            }
            if smoke.succeeded {
                try autoreleasepool {
                    try verifyWorkspacePersistenceAfterClose(
                        appDelegate: appDelegate,
                        store: workspace,
                        defaultLocation: .local(leftLocation)
                    )
                }
                try verifyUpdateRelaunchDoesNotDeadlockMainActor(appDelegate: appDelegate)
                try verifyWorkspacePersistenceOnQuit(
                    appDelegate: appDelegate,
                    store: workspace,
                    defaultLocation: .local(leftLocation)
                )
            }
            guard hasNoNewCommandFiles() else {
                fputs("SMOKE FAIL: a wscommander-command-*.command file was created in the temporary directory.\n", stderr)
                return 1
            }
            return smoke.succeeded ? 0 : 1
        } catch {
            fputs("SMOKE FAIL: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }
    private static func writePackCancellationFixture(to url: URL, size: Int) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw NSError(domain: "WscommanderAppSmoke", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not create Pack cancellation fixture."])
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        let chunkSize = 1 * 1_024 * 1_024
        var bytes = [UInt8](repeating: 0, count: chunkSize)
        var remaining = size
        while remaining > 0 {
            let count = min(remaining, chunkSize)
            bytes.withUnsafeMutableBytes { buffer in
                arc4random_buf(buffer.baseAddress!, count)
            }
            try handle.write(contentsOf: Data(bytes[0..<count]))
            remaining -= count
        }
    }
    private static func runArchiveTool(_ executable: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let errors = Pipe()
        process.standardError = errors
        try process.run()
        let errorData = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = String(decoding: errorData, as: UTF8.self)
            throw NSError(domain: "WscommanderAppSmoke", code: Int(process.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
    }
}
private func verifyUtilityEnginePaths(in root: URL) async throws {
    let manager = FileManager.default
    let work = root.appendingPathComponent("utility-engine-smoke", isDirectory: true)
    try manager.createDirectory(at: work, withIntermediateDirectories: true)
    let original = Data("Utility engine round-trip fixture\nsecond line\n".utf8)
    let source = work.appendingPathComponent("source.txt")
    try original.write(to: source)

    let parts = work.appendingPathComponent("parts", isDirectory: true)
    let combined = work.appendingPathComponent("combined", isDirectory: true)
    try manager.createDirectory(at: parts, withIntermediateDirectories: true)
    try manager.createDirectory(at: combined, withIntermediateDirectories: true)
    _ = try FileUtilities.split(source, partSize: 12, to: parts)
    let combinedFile = combined.appendingPathComponent("source.txt")
    _ = try FileUtilities.combine(firstPart: parts.appendingPathComponent("source.txt.001"), to: combinedFile)
    guard try Data(contentsOf: combinedFile) == original else { throw NSError(domain: "UtilitySmoke", code: 1, userInfo: [NSLocalizedDescriptionKey: "Split/combine round trip failed."]) }

    let checksumFile = work.appendingPathComponent("checksums.sha256")
    try FileChecksums.write([source], algorithm: .sha256, to: checksumFile, relativeTo: work)
    let checksums = try FileChecksums.verify(checksumFile)
    guard checksums.entries.count == 1, checksums.entries[0].status == .ok, checksums.malformedLines.isEmpty else {
        throw NSError(domain: "UtilitySmoke", code: 2, userInfo: [NSLocalizedDescriptionKey: "Checksum create/verify failed."])
    }
    let blake3File = work.appendingPathComponent("checksums.blake3")
    try FileChecksums.write([source], algorithm: .blake3, to: blake3File, relativeTo: work)
    let blake3Verification = try FileChecksums.verify(blake3File)
    guard blake3Verification.entries.count == 1, blake3Verification.entries[0].status == .ok,
          blake3Verification.malformedLines.isEmpty else {
        throw NSError(domain: "UtilitySmoke", code: 3, userInfo: [NSLocalizedDescriptionKey: "BLAKE3 create/verify failed."])
    }
    let textCopy = work.appendingPathComponent("text-copy.txt")
    try Data("Utility engine round-trip fixture\nchanged line\n".utf8).write(to: textCopy)
    guard try FileComparison.text(source, textCopy).contains(where: { $0.kind != .equal }) else {
        throw NSError(domain: "UtilitySmoke", code: 3, userInfo: [NSLocalizedDescriptionKey: "Text comparison did not report a difference."])
    }

    let left = work.appendingPathComponent("sync-left", isDirectory: true)
    let right = work.appendingPathComponent("sync-right", isDirectory: true)
    try manager.createDirectory(at: left, withIntermediateDirectories: true)
    try manager.createDirectory(at: right, withIntermediateDirectories: true)
    try Data("sync fixture".utf8).write(to: left.appendingPathComponent("left-only.txt"))
    let sync = DirectorySync()
    let comparison = try sync.compare(left: left, right: right)
    let plan = sync.plan(comparisons: comparison.comparisons, leftRoot: left, rightRoot: right, direction: .leftToRight)
    let report = await sync.execute(plan)
    guard !report.wasCancelled, try Data(contentsOf: right.appendingPathComponent("left-only.txt")) == Data("sync fixture".utf8) else {
        throw NSError(domain: "UtilitySmoke", code: 4, userInfo: [NSLocalizedDescriptionKey: "Directory synchronization execution failed."])
    }

    let duplicateA = work.appendingPathComponent("duplicate-a", isDirectory: true)
    let duplicateB = work.appendingPathComponent("duplicate-b", isDirectory: true)
    try manager.createDirectory(at: duplicateA, withIntermediateDirectories: true)
    try manager.createDirectory(at: duplicateB, withIntermediateDirectories: true)
    try original.write(to: duplicateA.appendingPathComponent("a.txt"))
    try original.write(to: duplicateB.appendingPathComponent("b.txt"))
    guard try DuplicateFinder.find(in: [duplicateA, duplicateB]).groups.count == 1 else {
        throw NSError(domain: "UtilitySmoke", code: 5, userInfo: [NSLocalizedDescriptionKey: "Duplicate Finder did not group identical fixtures."])
    }

    let hiddenFile = work.appendingPathComponent("hidden-fixture.txt")
    try original.write(to: hiddenFile)
    _ = try FileAttributesEditing.apply(to: [hiddenFile], changes: FileAttributeChanges(hidden: true))
    guard try FileAttributesEditing.read(hiddenFile).isHidden else {
        throw NSError(domain: "UtilitySmoke", code: 6, userInfo: [NSLocalizedDescriptionKey: "Hidden attribute was not applied."])
    }

    let link = work.appendingPathComponent("source-link")
    _ = try LinkCreation.symbolicLink(to: source, named: link.lastPathComponent, in: work, targetStyle: .relative)
    guard manager.fileExists(atPath: link.path) else { throw NSError(domain: "UtilitySmoke", code: 7, userInfo: [NSLocalizedDescriptionKey: "Symbolic link was not created."]) }

    let base64 = work.appendingPathComponent("source.base64")
    let decoded = work.appendingPathComponent("source.decoded")
    try FileEncoding.encodeBase64(from: source, to: base64)
    try FileEncoding.decodeBase64(from: base64, to: decoded)
    guard try Data(contentsOf: decoded) == original else { throw NSError(domain: "UtilitySmoke", code: 8, userInfo: [NSLocalizedDescriptionKey: "Base64 round trip failed."]) }
    let uue = work.appendingPathComponent("source.uue")
    let uueDecoded = work.appendingPathComponent("source.uue-decoded")
    try FileEncoding.encodeUU(from: source, to: uue)
    try FileEncoding.decodeUU(from: uue, to: uueDecoded)
    guard try Data(contentsOf: uueDecoded) == original else { throw NSError(domain: "UtilitySmoke", code: 9, userInfo: [NSLocalizedDescriptionKey: "UUE round trip failed."]) }
}
private struct SlowProgressFileOperations: FileOperations {
    let base: any FileOperations
    let delay: TimeInterval
    let startupDelay: TimeInterval

    func perform(
        _ operation: FileOperation,
        resolveConflict: @escaping @Sendable (FileConflict) async -> ConflictResolution,
        progress: @escaping @Sendable (FileOperationProgress) -> Void
    ) async -> FileOperationReport {
        do {
            try await Task.sleep(nanoseconds: UInt64(startupDelay * 1_000_000_000))
        } catch {
            return FileOperationReport(items: [], wasCancelled: true)
        }
        return await base.perform(operation, resolveConflict: resolveConflict) { update in
            Thread.sleep(forTimeInterval: delay)
            progress(update)
        }
    }
}

private struct GatedTransferSmokeOperations: FileOperations {
    let gates: [String: SmokeAsyncGate]

    func perform(
        _ operation: FileOperation,
        resolveConflict: @escaping @Sendable (FileConflict) async -> ConflictResolution,
        progress: @escaping @Sendable (FileOperationProgress) -> Void
    ) async -> FileOperationReport {
        let source: URL?
        switch operation {
        case .copy(let sources, _), .move(let sources, _): source = sources.first
        case .copyItem(let url, _), .moveItem(let url, _): source = url
        default: source = nil
        }
        if let source, source.lastPathComponent == "queued-move.txt", case .copy = operation {
            return FileOperationReport(items: [
                .init(source: source, destination: nil, outcome: .failed("The smoke fixture refused this copy."))
            ], wasCancelled: false)
        }
        if let gate = source.flatMap({ gates[$0.lastPathComponent] }) {
            await withTaskCancellationHandler { await gate.wait() } onCancel: { gate.open() }
        }
        return await LocalFileOperations().perform(operation, resolveConflict: resolveConflict, progress: progress)
    }
}

@MainActor
private func sendTransferSmokeKey(_ code: UInt16, _ characters: String, to window: NSWindow,
                                  modifiers: NSEvent.ModifierFlags = []) {
    for type: NSEvent.EventType in [.keyDown, .keyUp] {
        let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil, characters: characters,
                                     charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        NSApp.sendEvent(event)
    }
}

@MainActor
private func setTransferSmokeConfirmation(_ confirmed: Bool, app: AppDelegate) throws {
    var settings = app.settingsCoordinator.settings
    settings.operations.confirmTransferDestination = confirmed
    try app.settingsCoordinator.replace(with: settings, changedKeys: [.operations])
}

@MainActor
private func runTransferHandoffSmoke(app: AppDelegate, window: NSWindow, left: URL, right: URL, other: URL) async throws {
    let presenter = app.operationPresenter
    let pane = app.rightPane!
    let first = "a-handoff.txt", second = "b-handoff.txt", third = "c-handoff.txt"
    let moving = "queued-move.txt", concurrent = "concurrent.txt", conflict = "conflict.txt", later = "later.txt"
    let parkedFirst = "parked-a.txt", parkedNext = "parked-b.txt"
    let rename = "rename-before.txt"
    let gatedNames = [second, moving, concurrent, conflict, later, parkedFirst, parkedNext]
    let gates = Dictionary(uniqueKeysWithValues: gatedNames.map { ($0, SmokeAsyncGate()) })
    defer { gates.values.forEach { $0.open() } }
    let names = [first, second, third, moving, concurrent, conflict, later, parkedFirst, parkedNext, rename]
    let payloads: [String: Data] = [
        first: Data(repeating: 0xa1, count: 1_024),
        second: Data(repeating: 0xb2, count: 65_536),
        third: Data(repeating: 0xc3, count: 16_384),
        moving: Data(repeating: 0xd4, count: 1_048_576)
    ]
    func payload(_ name: String) -> Data { payloads[name] ?? Data(name.utf8) }
    for name in names { try payload(name).write(to: right.appendingPathComponent(name)) }
    let existing = left.appendingPathComponent(conflict)
    try Data("existing".utf8).write(to: existing)
    await presenter.updatePaneExecutor(PaneFileOperations(
        local: GatedTransferSmokeOperations(gates: gates), remote: RemotePaneLocationProvider(profiles: [])
    ))
    pane.refresh()
    presenter.toggleOperations(in: window)

    func check(_ condition: Bool, _ message: String) throws {
        guard condition else { throw smokeError(message) }
    }
    func wait(_ description: String, until condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(8)
        while !condition() && Date() < deadline { try await Task.sleep(nanoseconds: 15_000_000) }
        try check(condition(), "Timed out waiting for \(description).")
    }
    func view<T: NSView>(_ id: String, in root: NSView?, as type: T.Type) -> T? {
        guard let root else { return nil }
        if let control = root as? T, root.accessibilityIdentifier() == id { return control }
        return root.subviews.lazy.compactMap { view(id, in: $0, as: type) }.first
    }
    func sheetButton(_ id: String) -> NSButton? { view(id, in: window.attachedSheet?.contentView, as: NSButton.self) }
    func containsText(_ text: String, in root: NSView?) -> Bool {
        guard let root else { return false }
        if let field = root as? NSTextField, field.stringValue.contains(text) { return true }
        return root.subviews.contains { containsText(text, in: $0) }
    }
    func waitForSheet(_ id: String) async throws -> NSWindow {
        try await wait(id) { sheetButton(id) != nil }
        return window.attachedSheet!
    }
    func dismissSummary() async throws {
        _ = try await waitForSheet("operation-summary-acknowledge")
        sheetButton("operation-summary-acknowledge")?.performClick(nil)
        try await wait("the summary to detach") { window.attachedSheet == nil }
    }
    let operations = NSApp.windows.first { $0.title == String(localized: "Operations") }!.contentView!
    let table = view("operation-queue-table", in: operations, as: NSTableView.self)!
    let completedTable = view("operation-completed-table", in: operations, as: NSTableView.self)!
    let pause = view("operation-queue-pause", in: operations, as: NSButton.self)!
    let resume = view("operation-queue-resume", in: operations, as: NSButton.self)!
    let cancelActive = view("operation-queue-cancel-active", in: operations, as: NSButton.self)!
    let aggregate = view("operation-queue-progress", in: operations, as: OperationProgressIndicator.self)!
    func toolbarOperationsProgress() -> OperationProgressIndicator? {
        let item = window.toolbar?.items.first { $0.itemIdentifier.rawValue == "window.showOperations" }
        return view("toolbar-operations-indicator", in: item?.view, as: OperationProgressIndicator.self)
    }
    func toolbarOperationsButton() -> NSButton? {
        let item = window.toolbar?.items.first { $0.itemIdentifier.rawValue == "window.showOperations" }
        return view("toolbar-operations-button", in: item?.view, as: NSButton.self)
    }
    func sheetProgress(_ sheet: NSWindow) -> OperationProgressIndicator? {
        view("transfer-progress-indicator", in: sheet.contentView, as: OperationProgressIndicator.self)
    }
    func row(_ name: String, verb: String = "Copy") -> AutomationLiveOperation? {
        presenter.automationOperations.first { $0.title.hasPrefix(verb + " " + name) }
    }
    func locateRow(_ id: UUID) -> (table: NSTableView, index: Int)? {
        guard let title = presenter.automationOperations.first(where: { $0.id == id })?.title else { return nil }
        for target in [table, completedTable] {
            for idx in 0..<target.numberOfRows {
                if let cell = target.view(atColumn: 3, row: idx, makeIfNecessary: true),
                   view("operation-\(id.uuidString)-cancel", in: cell, as: NSButton.self) != nil
                    || view("operation-\(id.uuidString)-open", in: cell, as: NSButton.self) != nil {
                    return (target, idx)
                }
            }
        }
        for target in [table, completedTable] {
            for idx in 0..<target.numberOfRows {
                if (target.view(atColumn: 0, row: idx, makeIfNecessary: true) as? NSTextField)?.stringValue == title {
                    return (target, idx)
                }
            }
        }
        return nil
    }
    func state(_ id: UUID) -> String? {
        guard let located = locateRow(id) else { return nil }
        return (located.table.view(atColumn: 1, row: located.index, makeIfNecessary: true) as? NSTextField)?.stringValue
    }
    func progressText(_ id: UUID) -> String? {
        guard let located = locateRow(id), located.table === table else { return nil }
        return (table.view(atColumn: 2, row: located.index, makeIfNecessary: true) as? NSTextField)?.stringValue
    }
    func control(_ id: UUID, _ action: String) -> NSButton? {
        guard let located = locateRow(id), located.table === table,
              let cell = table.view(atColumn: 3, row: located.index, makeIfNecessary: true) else { return nil }
        return view("operation-\(id.uuidString)-\(action)", in: cell, as: NSButton.self)
    }
    func select(_ names: [String], in sourcePane: PaneViewController) async throws {
        try await wait("the source pane to settle for \(names)") {
            !sourcePane.isListingInProgress
                && names.allSatisfy { name in sourcePane.listingSnapshot.entries.contains { $0.name == name } }
        }
        sourcePane.onActivate?()
        sourcePane.focusTable()
        try check(sourcePane.selectEntries(named: Set(names)).isEmpty, "Could not select \(names).")
    }
    func invoke(_ names: [String], key: UInt16, characters: String, from sourcePane: PaneViewController? = nil) async throws {
        try await select(names, in: sourcePane ?? pane)
        sendTransferSmokeKey(key, characters, to: window, modifiers: .function)
    }
    func bytes(_ folder: URL, _ name: String) -> Data? { try? Data(contentsOf: folder.appendingPathComponent(name)) }

    pause.performClick(nil)
    try await invoke([moving], key: 97, characters: "\u{f709}")
    var destinationSheet = try await waitForSheet("transfer-destination-queue")
    let field = view("transfer-destination-field", in: destinationSheet.contentView, as: NSTextField.self)!
    let edited = left.appendingPathComponent("queued-move-edited.txt")
    field.currentEditor()?.string = edited.path
    sendTransferSmokeKey(120, "\u{f705}", to: destinationSheet)
    try await wait("F2 from the destination to queue the edited Move") {
        window.attachedSheet == nil && row(moving, verb: "Move")?.state == .queued
    }
    let moveID = row(moving, verb: "Move")!.id
    try check(row(moving, verb: "Move")!.title.hasSuffix(edited.path) && !gates[moving]!.hasWaiter,
              "F2 did not capture the edited destination or ran while paused.")

    try await invoke([first, second, third], key: 96, characters: "\u{f708}")
    destinationSheet = try await waitForSheet("transfer-destination-confirm")
    sendTransferSmokeKey(36, "\r", to: destinationSheet)
    let progress = try await waitForSheet("transfer-progress-queue")
    try await wait("the first file and the second item's checkpoint") {
        gates[second]!.hasWaiter && row(first)?.progress.completedBytes == Int64(payload(first).count)
    }
    let beforeHandoff = row(first)!
    let handoffID = beforeHandoff.id
    let handoffSize = [first, second, third].reduce(0) { $0 + payload($1).count }
    let firstFraction = Double(payload(first).count) / Double(handoffSize)
    try check(sheetProgress(progress).map { !$0.isIndeterminate && abs($0.doubleValue - firstFraction) < 0.0001 } == true
              && !aggregate.isIndeterminate && abs(aggregate.doubleValue - firstFraction) < 0.0001
              && progressText(handoffID)?.hasPrefix("1%") == true,
              "Completing the smallest file did not advance every progress surface by its byte fraction.")
    try check(state(handoffID) == "Foreground" && !cancelActive.isEnabled && control(handoffID, "pause")?.isEnabled == false,
              "The paused FIFO owned the foreground transfer.")
    sendTransferSmokeKey(120, "\u{f705}", to: progress)
    try await wait("F2 to close progress and finish the current item by the same ID") {
        window.attachedSheet == nil && state(handoffID) == "Finishing current item…"
    }
    let handedOff = row(first)
    try check(handedOff?.id == handoffID && handedOff?.progress.completedBytes == beforeHandoff.progress.completedBytes
              && handedOff?.progress.bytesCopied == beforeHandoff.progress.bytesCopied,
              "Handoff changed the operation ID or lost its progress.")
    gates[second]!.open()
    try await wait("the handed-off task to park after its second item") {
        state(handoffID) == "Queued" && row(first)?.progress.completedItems == 2
    }
    try check(control(handoffID, "cancel")?.isEnabled == true && control(handoffID, "remove")?.isEnabled == false
              && bytes(left, second) == payload(second) && bytes(left, third) == nil,
              "A parked task lost completed bytes, advanced, or exposed the wrong controls.")
    control(handoffID, "pause")?.performClick(nil)
    resume.performClick(nil)
    try await wait("the earlier Move to own the background slot") {
        gates[moving]!.hasWaiter && state(moveID) == "Running"
    }
    try setTransferSmokeConfirmation(false, app: app)

    try await invoke([moving], key: 96, characters: "\u{f708}")
    let blocked = try await waitForSheet("transfer-blocked-queue")
    try check(containsText("Another file operation", in: blocked.contentView) && row(moving) == nil,
              "Overlap did not explain which resource was busy or admitted the transfer without consent (\(pane.currentStatusText)).")
    sheetButton("transfer-blocked-queue")?.performClick(nil)
    try await wait("the explicitly queued overlapping copy") { window.attachedSheet == nil && row(moving)?.state == .queued }
    let retryID = row(moving)!.id

    try await invoke([concurrent], key: 96, characters: "\u{f708}")
    _ = try await waitForSheet("transfer-progress-cancel")
    try await wait("disjoint foreground and background work together") {
        gates[concurrent]!.hasWaiter && gates[moving]!.hasWaiter && row(concurrent)?.state == .running
    }
    pause.performClick(nil)
    try await wait("global Pause to affect the background Move alone") {
        state(moveID) == "Paused" && row(concurrent)?.state == .running && cancelActive.isEnabled
    }
    cancelActive.performClick(nil)
    try await wait("Cancel Active to cancel only the background Move") { state(moveID) == "Cancelled" }
    try check(bytes(right, moving) == payload(moving) && gates[concurrent]!.hasWaiter && sheetButton("transfer-progress-cancel") != nil,
              "Cancel Active changed the foreground slot or moved the cancelled source.")
    gates[concurrent]!.open()
    try await dismissSummary()
    resume.performClick(nil)
    try check(state(handoffID) == "Queued" && control(handoffID, "pause")?.title == "Resume",
              "Global Resume cleared the parked row's own Pause.")
    control(handoffID, "pause")?.performClick(nil)
    try await wait("handed-off completion and the queued failure") {
        state(handoffID) == "Completed" && state(retryID) == "Operation failed"
    }
    try check(row(first)?.id == handoffID && row(first)?.progress.completedBytes == Int64(handoffSize)
              && bytes(left, first) == payload(first) && bytes(left, third) == payload(third) && window.attachedSheet == nil,
              "The handed-off copy restarted, lost bytes, or opened a completion sheet.")
    func resultText(for id: UUID) -> String {
        guard let located = locateRow(id) else { return "" }
        located.table.selectRowIndexes(IndexSet(integer: located.index), byExtendingSelection: false)
        return view("operation-queue-result", in: operations, as: NSTextView.self)?.string ?? ""
    }
    try check(resultText(for: retryID).contains("The smoke fixture refused this copy."),
              "The queued result did not show the item's failure.")
    print("SMOKE ASSERT PASS: Enter started foreground work, F2 preserved the ID and bytes, and Operations handled the queued failure")

    pause.performClick(nil)
    try await invoke([parkedFirst, parkedNext], key: 96, characters: "\u{f708}")
    let parkedProgress = try await waitForSheet("transfer-progress-queue")
    try await wait("the first item of the second handoff") { gates[parkedFirst]!.hasWaiter }
    let parkedID = row(parkedFirst)!.id
    sendTransferSmokeKey(120, "\u{f705}", to: parkedProgress)
    try await wait("the second progress sheet to detach") { window.attachedSheet == nil }
    gates[parkedFirst]!.open()
    try await wait("the second handoff to park") { state(parkedID) == "Queued" }
    control(parkedID, "cancel")?.performClick(nil)
    try await wait("the parked row to cancel by ID") { state(parkedID) == "Cancelled" }
    resume.performClick(nil)
    try check(bytes(left, parkedFirst) == Data(parkedFirst.utf8) && bytes(left, parkedNext) == nil
              && window.attachedSheet == nil, "Cancel did not preserve the parked transfer's completed item.")

    try await invoke([conflict, later], key: 96, characters: "\u{f708}")
    let originalProgress = try await waitForSheet("transfer-progress-cancel")
    gates[conflict]!.open()
    _ = try await waitForSheet("operation-conflict-skip")
    app.run(PaneOperation.createDirectory(named: "handoff-summary", in: .local(other)))
    try await wait("a background summary waiting behind the conflict") {
        row("handoff-summary", verb: "Create folder")?.state == .completed
    }
    try check(originalProgress.sheetParent == nil && sheetButton("operation-conflict-skip") != nil,
              "Progress or a summary covered the conflict.")
    sheetButton("operation-conflict-skip")?.performClick(nil)
    _ = try await waitForSheet("operation-summary-acknowledge")
    sheetButton("operation-summary-acknowledge")?.performClick(nil)
    let resumedProgress = try await waitForSheet("transfer-progress-cancel")
    try check(resumedProgress === originalProgress, "Progress was not re-presented after the conflict and summary.")
    sheetButton("transfer-progress-cancel")?.performClick(nil)
    try await dismissSummary()
    try check(row(conflict)?.state == .cancelled && bytes(left, conflict) == Data("existing".utf8) && bytes(left, later) == nil,
              "Foreground Cancel changed the skipped file or ran the remaining item.")

    try await invoke([rename], key: 120, characters: "\u{f705}")
    let renameSheet = try await waitForSheet("transfer-destination-confirm")
    let nameField = view("transfer-destination-field", in: renameSheet.contentView, as: NSTextField.self)!
    nameField.currentEditor()?.string = "../invalid.txt"
    sendTransferSmokeKey(36, "\r", to: renameSheet)
    try check(window.attachedSheet === renameSheet && sheetButton("transfer-destination-queue") == nil
              && view("transfer-destination-error", in: renameSheet.contentView, as: NSTextField.self)?.isHidden == false,
              "F2 Rename did not keep its same-parent validation and rename controls.")
    nameField.currentEditor()?.string = "rename-after.txt"
    sendTransferSmokeKey(36, "\r", to: renameSheet)
    try await dismissSummary()
    try check(bytes(right, "rename-after.txt") == Data(rename.utf8) && bytes(right, rename) == nil
              && row(rename, verb: "Rename") == nil, "Interactive F2 Rename changed bytes or acquired a queue row.")

    let uploadGate = SmokeAsyncGate()
    let downloadGate = SmokeAsyncGate()
    defer { uploadGate.open(); downloadGate.open() }
    let unknownName = "unknown-download.bin"
    let remoteFS = NoReplaceUploadFileSystem(names: [unknownName], uploadGate: uploadGate, unknownDownload: (unknownName, downloadGate))
    let profile = RemoteConnectionProfile(id: "handoff-sftp", host: "example.invalid", username: "smoke", protocolKind: .sftp)
    let remote = RemotePaneLocationProvider(profiles: [profile], factory: { _ in remoteFS })
    try await remote.connect(profileID: profile.id)
    await presenter.updatePaneExecutor(PaneFileOperations(remote: remote))
    let targetPane = app.leftPane!
    let originalRouter = targetPane.router
    let remoteLocation = PaneLocation.remote(profileID: profile.id, path: "/")
    targetPane.router = PaneLocationRouter(remote: remote)
    targetPane.goToLocation(remoteLocation)
    try await wait("the injected remote destination") {
        targetPane.navigation.location == remoteLocation && !targetPane.isListingInProgress
    }
    try setTransferSmokeConfirmation(true, app: app)
    let priorIDs = Set(presenter.automationOperations.map(\.id))
    try await invoke([moving], key: 97, characters: "\u{f709}")
    let remoteProgress = try await waitForSheet("transfer-progress-queue")
    try await wait("a quarter of the large file to reach the remote") {
        uploadGate.hasWaiter
            && presenter.automationOperations.first { !priorIDs.contains($0.id) }?.progress.bytesCopied == Int64(payload(moving).count / 4)
    }
    let uploadRow = presenter.automationOperations.first { !priorIDs.contains($0.id) }!
    let uploadID = uploadRow.id
    try check(uploadRow.progress.completedItems == 0 && sheetProgress(remoteProgress)?.doubleValue == 0.25
              && !aggregate.isIndeterminate && aggregate.doubleValue == 0.25 && progressText(uploadID)?.hasPrefix("25%") == true,
              "The sheet, Operations row, or queue bar stalled during a one-file move.")
    guard let toolbar = toolbarOperationsProgress(), let toolbarButton = toolbarOperationsButton() else {
        throw smokeError("Missing transfer progress in the Operations toolbar item.")
    }
    try check(!toolbar.isHidden && !toolbar.isIndeterminate && toolbar.doubleValue == 0.25
              && toolbarButton.title.contains("25%"),
              "The Operations toolbar button did not display determinate bytes at the same fraction (title=\(toolbarButton.title)).")
    sendTransferSmokeKey(120, "\u{f705}", to: remoteProgress)
    try await wait("the remote move to take the empty background slot") {
        window.attachedSheet == nil && state(uploadID) == "Running" && aggregate.doubleValue == 0.25
    }
    uploadGate.open()
    try await wait("the handed-off remote move to finish as copied") { state(uploadID) == "Completed" }
    let remoteNames = await remoteFS.names
    try check(remoteNames == [moving, unknownName] && bytes(right, moving) == payload(moving)
              && resultText(for: uploadID).contains("its source was kept") && window.attachedSheet == nil,
              "The handed-off remote move did not report its copied result and kept source in Operations.")
    print("SMOKE ASSERT PASS: parked and foreground cancellation, serialized conflict and summary sheets, interactive rename, and copied results")

    let copiedIDs = Set(presenter.automationOperations.map(\.id))
    try await invoke([unknownName], key: 96, characters: "\u{f708}", from: targetPane)
    let unknownSheet = try await waitForSheet("transfer-progress-queue")
    try await wait("the direct download with an unknown total") {
        downloadGate.hasWaiter && row(unknownName)?.progress.bytesCopied == 4_096
    }
    let unknownID = row(unknownName)!.id
    let allowsMotion = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let transferredText = ByteCountFormatter.string(fromByteCount: 4_096, countStyle: .file)
    try check(!copiedIDs.contains(unknownID) && sheetProgress(unknownSheet)?.isIndeterminate == true
              && sheetProgress(unknownSheet)?.isAnimatingProgress == allowsMotion
              && aggregate.isIndeterminate && aggregate.isAnimatingProgress == allowsMotion
              && progressText(unknownID)?.hasPrefix(transferredText) == true && progressText(unknownID)?.contains("%") == false,
              "Unknown-size work did not preserve real bytes or displayed a file-count percentage.")
    sendTransferSmokeKey(120, "\u{f705}", to: unknownSheet)
    try await wait("the unknown-size download to hand off") { window.attachedSheet == nil && state(unknownID) == "Running" }
    pause.performClick(nil)
    try await wait("Pause to stop indeterminate animation") {
        state(unknownID) == "Paused" && aggregate.isIndeterminate && !aggregate.isAnimatingProgress
            && toolbarOperationsProgress()?.isHidden == true && toolbarOperationsButton()?.title.isEmpty == true
    }
    resume.performClick(nil)
    try await wait("Resume to restore active indeterminate progress according to Reduce Motion") {
        state(unknownID) == "Running" && aggregate.isAnimatingProgress == allowsMotion
            && toolbarOperationsProgress()?.isAnimatingProgress == allowsMotion
    }
    cancelActive.performClick(nil)
    try await wait("the download to cancel and clear progress") {
        state(unknownID) == "Cancelled" && !aggregate.isAnimatingProgress
            && toolbarOperationsProgress()?.isHidden == true && toolbarOperationsButton()?.title.isEmpty == true
    }
    try check(bytes(right, unknownName) == nil && window.attachedSheet == nil,
              "Cancelling the unknown download left output or a completion sheet.")
    print("SMOKE ASSERT PASS: uneven file sizes and one-file byte progress, known and unknown indicators, Pause and Resume")

    try setTransferSmokeConfirmation(false, app: app)
    targetPane.router = originalRouter
    targetPane.goToLocation(.local(left))
    try await wait("the local destination to return") {
        targetPane.navigation.location == .local(left) && !targetPane.isListingInProgress
    }
    await presenter.updatePaneExecutor(PaneFileOperations(local: GatedTransferSmokeOperations(gates: gates), remote: remote))
    try await invoke([parkedNext], key: 96, characters: "\u{f708}")
    try await wait("a foreground transfer waiting during quit") { gates[parkedNext]!.hasWaiter }
    let foregroundAtQuit = row(parkedNext)!.id
    try Data("keep on quit".utf8).write(to: other.appendingPathComponent(conflict))
    let backgroundAtQuit = UUID()
    presenter.run(.copy(sources: [right.appendingPathComponent(conflict)], destinationDirectory: other),
                  id: backgroundAtQuit, in: window) { _ in }
    _ = try await waitForSheet("operation-conflict-skip")
    let queuedAtQuit = PaneOperation.createDirectory(named: "quit-must-not-start", in: .local(other))
    presenter.run(queuedAtQuit, in: window) { _ in }
    var drained = false
    presenter.cancelOperationsForTermination(in: window) { drained = true }
    try await wait("quit to dismiss prompts and drain the foreground and both queues") { drained }
    try check(window.attachedSheet == nil && state(foregroundAtQuit) == "Cancelled" && state(backgroundAtQuit) == "Cancelled"
              && state(queuedAtQuit.id) == "Cancelled" && bytes(left, parkedNext) == nil
              && bytes(other, conflict) == Data("keep on quit".utf8)
              && !FileManager.default.fileExists(atPath: other.appendingPathComponent("quit-must-not-start").path),
              "Quit returned before cleanup or allowed queued work to start.")
    print("SMOKE ASSERT PASS: quit froze admission, dismissed the conflict, and drained both queues")
}

@MainActor
private final class AppKitSmoke {
    private let application: NSApplication
    private let appDelegate: AppDelegate
    private let leftPath: URL
    private let rightPath: URL
    private let targetPath: URL
    private let archiveURL: URL
    private let tarGzipArchiveURL: URL
    private let cpioArchiveURL: URL
    private let remoteRoot: URL
    private let remoteProfile: RemoteConnectionProfile
    private let requestedPhase: SmokePhase?
    private let renameTransferGate: SmokeAsyncGate?
    private var smokeOutput: URL { targetPath.appendingPathComponent("smoke-output", isDirectory: true) }
    private var tarGzipOutput: URL { targetPath.appendingPathComponent("tar-gzip-output", isDirectory: true) }
    private var uploadSource: URL { targetPath.appendingPathComponent("upload-source", isDirectory: true) }
    private var downloadTarget: URL { targetPath.appendingPathComponent("download-target", isDirectory: true) }
    private var unpackTarget: URL { targetPath.appendingPathComponent("unpack-target", isDirectory: true) }
    private var packCancellationSource: URL {
        targetPath.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("PackCancellation", isDirectory: true)
            .appendingPathComponent("pack-cancel-source.bin")
    }
    private var cancelledPackArchive: URL { smokeOutput.appendingPathComponent("cancelled-pack.zip") }
    private var cancelledPackStagingFiles: [URL] {
        ((try? FileManager.default.contentsOfDirectory(
            at: smokeOutput,
            includingPropertiesForKeys: nil
        )) ?? []).filter { $0.lastPathComponent.hasPrefix(".wscommander-pack-") }
    }
    private var advancedCommandDirectory: URL { targetPath.appendingPathComponent("advanced-command-fixture", isDirectory: true) }
    private var advancedCommandSubdirectory: URL { advancedCommandDirectory.appendingPathComponent("sub", isDirectory: true) }
    private let advancedMaliciousFilename = "safe; touch injected-marker; #.txt"
    private var advancedTerminalMarker: URL { targetPath.appendingPathComponent("terminal-command-marker.txt") }
    private let deadline = Date().addingTimeInterval(895)
    private var panePerformanceStage = 0
    private var panePerformancePane: PaneViewController?
    private var panePerformanceWindow: NSWindow?
    private var panePerformanceStartedAt: Date?
    private var paneViewsStage = 0
    private var paneViewFixture: URL?
    private var paneViewCopyDestination: URL?
    private var paneViewPreviewURL: URL?
    private var paneViewOriginalLeftLocation: PaneLocation?
    private var paneViewOriginalRightLocation: PaneLocation?
    private var paneViewOriginalLeftMode: PaneViewMode?
    private var paneViewOriginalRightMode: PaneViewMode?
    private var paneViewOriginalPanes: [PaneViewController]?
    private var paneViewOriginalLeftTabCount: Int?
    private var paneViewOriginalLeftTabIndex: Int?
    private var paneViewStageStartedAt: Date?
    private var timer: Timer?
    private var didSwitchPane = false
    private var didCheckTrancheOneUI = false
    private var didPrepareTrancheOneUI = false
    private var richPaneStatusDeadline: Date?
    private var didRequestSelectGroupPrompt = false
    private var selectGroupPromptRequestedAt: Date?
    private var didCompleteSelectGroupPrompt = false
    private var didStartF7Prompt = false
    private var didRequestF7Prompt = false
    private var f7PromptRequestedAt: Date?
    private var f7CapabilityWaitStartedAt: Date?
    private var didConfirmF7Prompt = false
    private var didVerifyF7Folder = false
    private var didVerifyHomeVolumeSelection = false
    private var didStartHomeSelection = false
    private var didRequestHomeRestore = false
    private var didObserveHomeSelection = false
    private var didPrepareCollision = false
    private var didStartCollisionPrompt = false
    private var didConfirmCollisionPrompt = false
    private var didRequestCollisionGoUp = false
    private var collisionGoUpStartedAt: Date?
    private var didFinishCollisionCheck = false
    private var didCreatePaneTab = false
    private var didVerifyActiveTabClick = false
    private var didNavigatePaneTab = false
    private var didReturnToOriginalTab = false
    private var didVerifyOriginalBack = false
    private var didVerifyOriginalForward = false
    private var didClosePaneTab = false
    private var paneTabRowsWaitStartedAt: Date?
    private var didSubmitPath = false
    private var didOpenSearch = false
    private var didCheckUtilityMenuItems = false
    private var isRunningPaneInteractionSmoke = false
    private var didCompleteUtilityEngineChecks = false
    private var utilityEngineFailure: String?
    private var didStartUtilityComparison = false
    private var didVerifyUtilityComparison = false
    private var didSubmitSearch = false
    private var searchRequestedAt: Date?
    private var searchCompletionGenerationBeforeSubmit: UInt64 = 0
    private var didStartUtilityAttributes = false
    private var didRevealSearchResult = false
    private var searchRevealRequestedAt: Date?
    private var didRestoreSearchPane = false
    private var searchRestoreRequestedAt: Date?
    private var didOpenQuickLook = false
    private var didCloseQuickLook = false
    private var utilityDialogScenarioStarted = false
    private var utilityDialogScenarioStage = 0
    private var utilityDialogActionLaunched = false
    private var utilityLeftDirectory: URL?
    private var utilityRightDirectory: URL?
    private var utilitySyncLeft: URL?
    private var utilitySyncRight: URL?
    private var utilitySyncExecuted = false
    private var utilityLaunchWaitStartedAt: Date?
    private var utilityAdvanceCount = 0
    private var didCompleteIndexedSearch = false
    private var indexedSearchWindow: SearchWindowController?
    private var didSubmitIndexedSearch = false
    private var indexedProbeStartedAt: Date?
    private var indexedSearchGenerationBeforeSubmit: UInt64 = 0
    private var indexedSearchResultCount: Int?
    private var phaseSearchController: SearchWindowController?
    private var phaseSearchObserver: UUID?
    private var phaseSearchGeneration: UInt64 = 0
    private var phaseSearchStartedAt: Date?
    private var phaseSearchResult: SearchReadinessSnapshot?
    private var paneStatusGeneration: UInt64 = 0
    private var paneStatusStartedAt: Date?
    private var paneInteractionsStartedAt: Date?
    private var settingsPhaseStartedAt: Date?
    private var didOpenBatchRename = false
    private var didSetBatchPrefix = false
    private var didRepeatBatchOpen = false
    private var initialBatchWindowNumber: Int?
    private var didOpenInspector = false
    private var didStartDigest = false
    private var didStartVerify = false
    private var didPreviewInspectorText = false
    private var didRunListerSearchSmoke = false
    private var isRunningListerSearchSmoke = false
    private var isRunningTransferControlsSmoke = false
    private var isRunningAutomationAPISmoke = false
    private var isRunningTransferConflictsSmoke = false
    private var isRunningTransferDestinationSmoke = false
    private var isRunningTransferHandoffSmoke = false
    private var didStartF5Copy = false
    private var didDismissOperationSummary = false
    private var waitingForOperationSummaryDismissal = false
    private var copySettledAt: Date?
    private var didStartExternalFileCreation = false
    private var didCreateExternalFile = false
    private var didCreateQueueSources = false
    private var didOpenOperationsPanel = false
    private var didPauseQueue = false
    private var didStartFirstQueuedCopy = false
    private var didStartSecondQueuedCopy = false
    private var didCheckPausedDestinations = false
    private var didResumeQueue = false
    private var didVerifyQueuedCopies = false
    private var didVerifyExternalFSEvents = false
    private var paneSourcesPhase = 0
    private var paneSourcesTerminalGeneration: UInt64 = 0
    private var uploadTerminalGeneration: UInt64 = 0
    private var downloadTerminalGeneration: UInt64 = 0
    private var downloadDestinationListingGeneration: UInt64 = 0
    private var downloadDestinationNavigationGeneration: UInt64 = 0
    private var didRequestDownloadDestinationNavigation = false
    private var didRequestArchiveEntryDelete = false
    private var didRefreshArchiveBeforeDelete = false
    private var didConfirmArchiveEntryDelete = false
    private var didCompletePaneSourcesSmoke = false
    private var advancedComponentsStage = 0
    private var advancedStageStartedAt: Date?
    private var didCompleteAdvancedComponentsSmoke = false
    private var archiveSearchStage = 0
    private var archiveSearchRequestedAt: Date?
    private var didCompleteArchiveSearchSmoke = false
    private var advancedCommandID = ""
    private var advancedInternalCommandID = ""
    private var advancedUserCommandStatus = ""
    private var paneSourcesPhaseStartedAt: Date?
    private var paneSourcesRestoreNotBefore: Date?
    private var didCompleteSupersededFailureRegression = false
    private var didCreateCancelConflict = false
    private var didStartCancelConflict = false
    private var didClickCancelActive = false
    private var didVerifyCancelledTransfer = false
    private var didCreateTerminationConflict = false
    private var didStartTerminationConflict = false
    private var cancelConflictCreatedAt: Date?
    private var cancelConflictOperationStartedAt: Date?
    private var terminationConflictStartedAt: Date?
    private var didRequestTermination = false
    private var terminationOperationTable: NSTableView?
    private(set) var succeeded = false
    private var isRunningTextEditorSmoke = false
    private var isRunningDeleteNoTrashSmoke = false
    private var utilityModalAutomationTimer: Timer?
    private var utilityPromptAnswers: [String] = []
    private var externalOpenStage = 0
    private var externalOpenStartedAt: Date?
    private var didCompleteExternalOpenSmoke = false
    private var appIntentsSmokeStarted = false
    private var appIntentsSmokeCompleted = false
    private var appIntentsSmokeStartedAt: Date?
    private var isRunningHelpSystemSmoke = false
    private var contextMenuPhaseStartedAt: Date?
    private var externalURLBeforePaths: [String?]?
    private var networkVolumeSmokeStage = 0
    private var didCompleteNetworkVolumeSmoke = false
    private var networkVolumeSheetWaitStartedAt: Date?
    private var activeSmokePhaseName: String?
    private var activeSmokePhaseStartedAt: Date?

    private func recordSmokePhase(_ name: String) {
        if activeSmokePhaseName == name { return }
        finishSmokePhase()
        activeSmokePhaseName = name
        activeSmokePhaseStartedAt = Date()
    }
    private func finishSmokePhase() {
        guard let name = activeSmokePhaseName, let startedAt = activeSmokePhaseStartedAt else { return }
        print("SMOKE_PHASE_DURATION name=\(name) seconds=\(String(format: "%.3f", Date().timeIntervalSince(startedAt)))")
        fflush(stdout)
        activeSmokePhaseName = nil
        activeSmokePhaseStartedAt = nil
    }
    private var currentFullSmokePhase: String {
        if paneViewsStage == 0 { return "startup-and-initial-workflows" }
        if paneViewsStage != 10 { return "pane-view-modes-\(paneViewsStage)" }
        if !didCompleteNetworkVolumeSmoke { return "network-volume-\(networkVolumeSmokeStage)" }
        if !didCompleteAdvancedComponentsSmoke { return "advanced-components-\(advancedComponentsStage)" }
        if didRevealSearchResult && !didRestoreSearchPane { return "search-result-restore" }
        if !didCompleteArchiveSearchSmoke { return "archive-search-\(archiveSearchStage)" }
        if !didCompleteExternalOpenSmoke { return "external-open-\(externalOpenStage)" }
        if !didCheckUtilityMenuItems { return "utility-menu-check" }
        if !didCompleteUtilityEngineChecks { return "utility-engine" }
        if utilityDialogScenarioStarted { return "utility-dialogs-\(utilityDialogScenarioStage)" }
        if !didCompleteSupersededFailureRegression { return "stale-listing-regression" }
        if !didCompletePaneSourcesSmoke { return "pane-sources-\(paneSourcesPhase)" }
        if didVerifyQueuedCopies { return "conflict-cancellation" }
        return "navigation-and-file-operations"
    }
    init(application: NSApplication, appDelegate: AppDelegate, leftPath: URL, rightPath: URL,
         targetPath: URL, archiveURL: URL, tarGzipArchiveURL: URL, cpioArchiveURL: URL,
         remoteRoot: URL, remoteProfile: RemoteConnectionProfile, requestedPhase: SmokePhase?,
         renameTransferGate: SmokeAsyncGate? = nil) {
        self.application = application
        self.appDelegate = appDelegate
        self.leftPath = leftPath
        self.rightPath = rightPath
        self.targetPath = targetPath
        self.archiveURL = archiveURL
        self.tarGzipArchiveURL = tarGzipArchiveURL
        self.cpioArchiveURL = cpioArchiveURL
        self.remoteRoot = remoteRoot
        self.remoteProfile = remoteProfile
        self.requestedPhase = requestedPhase
        self.renameTransferGate = renameTransferGate
    }
    func start() {
        let mainTimer = Timer(timeInterval: 0.05, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            MainActor.assumeIsolated { self.advance(timer) }
        }
        timer = mainTimer
        RunLoop.main.add(mainTimer, forMode: .common)
        RunLoop.main.add(mainTimer, forMode: .modalPanel)
        RunLoop.main.add(mainTimer, forMode: .eventTracking)
        let modalTimer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated { self.automateUtilityModal() }
        }
        utilityModalAutomationTimer = modalTimer
        RunLoop.main.add(modalTimer, forMode: .common)
        RunLoop.main.add(modalTimer, forMode: .modalPanel)
        if requestedPhase == nil {
            let fixtureRoot = leftPath.deletingLastPathComponent()
            let engineTask = Task.detached { try await verifyUtilityEnginePaths(in: fixtureRoot) }
            Task { @MainActor [weak self] in
                do {
                    try await engineTask.value
                    self?.didCompleteUtilityEngineChecks = true
                } catch {
                    self?.utilityEngineFailure = error.localizedDescription
                }
            }
            startSupersededFailureRegression()
            return
        }
        if requestedPhase != .paneViewModes { paneViewsStage = 10 }
        didCompleteNetworkVolumeSmoke = true
        didCompleteAdvancedComponentsSmoke = true
        didCompleteExternalOpenSmoke = true
        didCheckUtilityMenuItems = true
        didCompleteUtilityEngineChecks = true
        didCompleteSupersededFailureRegression = true
        if requestedPhase == .utilityDialogs {
            didCompletePaneSourcesSmoke = true
            // Archive search restores the right pane to the target folder, which would replace the utility fixture pane.
            didCompleteArchiveSearchSmoke = true
        } else if requestedPhase == .search || requestedPhase == .paneStatus || requestedPhase == .paneInteractions || requestedPhase == .quickFilter || requestedPhase == .listerSearch {
            didCompletePaneSourcesSmoke = true
        }

    }
    private func runTextShortcutSmoke() throws {
        let window = appDelegate.window!
        let dispatcher = appDelegate.commandDispatcher!
        let pane = appDelegate.leftPane!
        guard let content = window.contentView, let editMenu = menu(named: "Edit"),
              let path = findView(content, identifier: "pane-left-path", as: NSTextField.self),
              let command = findView(content, identifier: "command-line-input", as: NSTextField.self) else {
            throw smokeFailure("Missing Edit menu or workspace text fields.")
        }
        let board = NSPasteboard.general
        let savedItems = board.pasteboardItems?.map { item -> NSPasteboardItem in
            let copy = NSPasteboardItem()
            for type in item.types { if let data = item.data(forType: type) { copy.setData(data, forType: type) } }
            return copy
        } ?? []
        let originalKeyWindow = dispatcher.menuKeyWindow
        defer {
            dispatcher.menuKeyWindow = originalKeyWindow
            board.clearContents()
            if !savedItems.isEmpty { board.writeObjects(savedItems) }
        }

        func press(_ key: String, _ code: UInt16, in window: NSWindow, modifiers: NSEvent.ModifierFlags = .command) {
            let characters = modifiers.contains(.shift) ? key.uppercased() : key
            application.sendEvent(functionMenuEvent(characters, keyCode: code, modifiers: modifiers, window: window))
        }
        func click(_ id: String, enabled: Bool = true) throws {
            editMenu.update()
            let index = editMenu.indexOfItem(withRepresentedObject: id)
            guard index >= 0, let item = editMenu.item(at: index), item.isEnabled == enabled else {
                throw smokeFailure("Edit item \(id) did not validate for the current responder.")
            }
            // Even a direct invocation of a disabled item must leave a read-only responder alone.
            editMenu.performActionForItem(at: index)
        }
        func checkEditable(_ editor: NSTextView, in target: NSWindow, name: String) throws {
            dispatcher.menuKeyWindow = { target }
            let original = editor.string
            defer { editor.string = original }
            editor.string = "alpha bravo"
            editor.setSelectedRange(NSRange(location: 0, length: 5))
            press("c", 8, in: target)
            guard board.string(forType: .string) == "alpha" else { throw smokeFailure("⌘C did not copy from \(name).") }
            editor.setSelectedRange(NSRange(location: 6, length: 5))
            press("v", 9, in: target)
            guard editor.string == "alpha alpha" else { throw smokeFailure("⌘V did not replace text in \(name).") }
            press("a", 0, in: target)
            guard editor.selectedRange() == NSRange(location: 0, length: 11) else {
                throw smokeFailure("⌘A did not select text in \(name).")
            }
            press("x", 7, in: target)
            guard editor.string.isEmpty, board.string(forType: .string) == "alpha alpha" else {
                throw smokeFailure("⌘X did not cut text in \(name).")
            }
            try click("file.pasteClipboard")
            try click("pane.selectAll")
            board.clearContents()
            try click("file.copyClipboard")
            guard board.string(forType: .string) == "alpha alpha" else {
                throw smokeFailure("Edit > Copy did not copy the selected text in \(name).")
            }
            try click("file.cutClipboard")
            guard editor.string.isEmpty, board.string(forType: .string) == "alpha alpha" else {
                throw smokeFailure("Edit menu actions did not act on \(name).")
            }
        }
        func checkField(_ field: NSTextField, in target: NSWindow, name: String) throws {
            target.makeKeyAndOrderFront(nil)
            field.selectText(nil)
            guard let editor = field.currentEditor() as? NSTextView,
                  target.firstResponder === editor, editor.isFieldEditor else {
                throw smokeFailure("\(name) did not use an AppKit field editor.")
            }
            try checkEditable(editor, in: target, name: name)
        }
        func waitFor<Value>(_ name: String, _ ready: () -> Value?) throws -> Value {
            let deadline = Date().addingTimeInterval(8)
            repeat {
                if let value = ready() { return value }
                _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
            } while Date() < deadline
            throw smokeFailure("Timed out waiting for \(name).")
        }

        _ = try waitFor("initial pane listing") { pane.listingSnapshot.entries.first { $0.name == "left-marker.txt" } }
        guard pane.selectEntries(named: ["left-marker.txt"]).isEmpty else { throw smokeFailure("Missing pane selection fixture.") }
        pane.onActivate?()
        let initialSelection = pane.selectedEntries.map(\.id)
        let initialOperations = appDelegate.operationTerminalSnapshot.generation
        try checkField(path, in: window, name: "pane path")
        try checkField(command, in: window, name: "command line")
        appDelegate.showSettings()
        guard let settings = application.windows.first(where: { $0.windowController is SettingsWindowController }),
              let settingsSearch = settings.contentView.flatMap({ findView($0, identifier: "settings-search", as: NSSearchField.self) }) else {
            throw smokeFailure("Could not open Settings for its text shortcut check.")
        }
        try checkField(settingsSearch, in: settings, name: "Settings search")
        settings.close()
        let search = SearchWindowController(root: leftPath, commandDispatcher: dispatcher)
        search.showWindow(nil)
        guard let searchWindow = search.window,
              let query = searchWindow.contentView.flatMap({ findView($0, identifier: "search-query-field", as: NSSearchField.self) }) else {
            throw smokeFailure("Could not open Find Files for its text shortcut check.")
        }
        try checkField(query, in: searchWindow, name: "Find Files query")
        search.close()

        let fixture = leftPath.appendingPathComponent("left-marker.txt")
        let editors = appDelegate.textEditors
        editors.open(fixture, parent: window) { _ in }
        let editor = try waitFor("the built-in editor") { editors.controller(for: fixture) }
        guard let editorWindow = editor.window, editorWindow.firstResponder === editor.textView else {
            throw smokeFailure("The built-in editor didn't focus its text view.")
        }
        try checkEditable(editor.textView, in: editorWindow, name: "built-in editor")
        // A registry invocation carries its pane meaning even while the editor is focused.
        let editorSelection = editor.textView.selectedRange()
        guard dispatcher.invokeForAutomation("pane.selectAll"), editor.textView.selectedRange() == editorSelection,
              pane.selectedEntries.count == pane.listingSnapshot.entries.filter({ $0.name != ".." }).count else {
            throw smokeFailure("Automation Select All was redirected to the built-in editor.")
        }
        _ = pane.selectEntries(named: ["left-marker.txt"])
        editor.close()

        let lister = FileInspectorWindowController(url: leftPath.appendingPathComponent("notes.md"), commandDispatcher: dispatcher)
        lister.showWindow(nil)
        guard let listerWindow = lister.window, let listerContent = listerWindow.contentView else {
            throw smokeFailure("Could not open the Lister.")
        }
        dispatcher.menuKeyWindow = { listerWindow }
        func checkReadOnly(_ identifier: String, expected: String) throws {
            let text = try waitFor(identifier) { () -> NSTextView? in
                guard let view = findView(listerContent, identifier: identifier, as: NSTextView.self),
                      view.string.hasPrefix(expected) else { return nil }
                return view
            }
            guard !text.isEditable, listerWindow.makeFirstResponder(text) else {
                throw smokeFailure("Lister didn't focus the expected read-only view.")
            }
            let original = text.string
            text.setSelectedRange(NSRange(location: 0, length: 4))
            press("c", 8, in: listerWindow)
            guard board.string(forType: .string) == String(expected.prefix(4)) else {
                throw smokeFailure("⌘C did not copy the Lister selection.")
            }
            press("a", 0, in: listerWindow)
            guard text.selectedRange().length == (original as NSString).length else {
                throw smokeFailure("⌘A did not select the Lister text.")
            }
            text.setSelectedRange(NSRange(location: 0, length: 0))
            try click("pane.selectAll")
            try click("file.copyClipboard")
            guard board.string(forType: .string) == original else { throw smokeFailure("Edit menu did not copy the Lister text.") }

            board.clearContents()
            guard board.writeObjects([rightPath.appendingPathComponent("right-marker.txt") as NSURL]) else {
                throw smokeFailure("Could not seed a file URL on the clipboard.")
            }
            let clipboardGeneration = board.changeCount
            press("x", 7, in: listerWindow)
            press("v", 9, in: listerWindow)
            press("v", 9, in: listerWindow, modifiers: [.command, .option])
            try click("file.cutClipboard", enabled: false)
            try click("file.pasteClipboard", enabled: false)
            try click("file.pasteMove", enabled: false)
            guard board.changeCount == clipboardGeneration, text.string == original else {
                throw smokeFailure("A cut or paste escaped the read-only Lister responder.")
            }
        }
        try checkReadOnly("inspector-markdown-view", expected: "Project notes")
        lister.inspect(fixture)
        try checkReadOnly("inspector-text-view", expected: "left fixture")

        lister.inspect(fixture, initialFormat: .hex)
        let hex = try waitFor("Lister Hex rows") { () -> NSTableView? in
            guard let table = findView(listerContent, identifier: "inspector-hex-table", as: NSTableView.self),
                  table.numberOfRows == 1 else { return nil }
            return table
        }
        guard listerWindow.makeFirstResponder(hex) else { throw smokeFailure("Could not focus the Hex table.") }
        hex.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        press("c", 8, in: listerWindow)
        let expectedRow = PagedFileReader.formatHexRow(try Data(contentsOf: fixture), offset: 0)
        _ = try waitFor("the copied Hex row") { board.string(forType: .string) == expectedRow ? true : nil }

        let html = targetPath.appendingPathComponent("read-only-clipboard.html")
        let webSelection = "Read-only Web selection"
        try Data("<input id='selection' readonly value='\(webSelection)'>".utf8).write(to: html)
        defer { try? FileManager.default.removeItem(at: html) }
        lister.inspect(html)
        let web = try waitFor("the Lister's read-only Web input") { () -> WKWebView? in
            guard let web = findView(listerContent, identifier: "inspector-web-view", as: WKWebView.self),
                  web.url == html, !web.isLoading else { return nil }
            return web
        }
        guard listerWindow.makeFirstResponder(web) else { throw smokeFailure("Could not focus the Web view.") }
        var selectedWebText = false
        web.evaluateJavaScript("const input = document.getElementById('selection'); input.focus(); input.select(); input.selectionEnd") { value, _ in
            selectedWebText = (value as? Int) == webSelection.count
        }
        _ = try waitFor("the Web input's text selection") { selectedWebText ? true : nil }
        try click("file.copyClipboard")
        _ = try waitFor("the copied Web selection") { board.string(forType: .string) == webSelection ? true : nil }
        board.clearContents()
        board.writeObjects([rightPath.appendingPathComponent("right-marker.txt") as NSURL])
        let webClipboardGeneration = board.changeCount
        press("x", 7, in: listerWindow)
        press("v", 9, in: listerWindow)
        try click("file.cutClipboard", enabled: false)
        try click("file.pasteClipboard", enabled: false)
        guard board.changeCount == webClipboardGeneration else {
            throw smokeFailure("A read-only Web shortcut reached the pane clipboard.")
        }
        guard pane.selectedEntries.map(\.id) == initialSelection,
              !appDelegate.operationPresenter.hasPendingOperations,
              appDelegate.operationTerminalSnapshot.generation == initialOperations else {
            throw smokeFailure("Text shortcuts changed the workspace selection or started a file operation.")
        }
        lister.closeInspector()
        print("SMOKE ASSERT PASS: AppKit key equivalents and Edit menu actions follow text fields, editor and Lister in Text, Markdown, Hex and Web")

        let originalBindings = appDelegate.settingsCoordinator.settings.keyboard.bindings
        defer { _ = try? appDelegate.settingsCoordinator.update(.setBindings(originalBindings)) }
        var bindings = originalBindings
        bindings["file.copyClipboard"] = [KeyBinding(key: .character("c"), modifiers: [.command, .shift], scope: .pane)]
        bindings["pane.selectAll"] = [KeyBinding(key: .character("c"), modifiers: .command, scope: .pane)]
        _ = try appDelegate.settingsCoordinator.update(.setBindings(bindings))
        try checkField(command, in: window, name: "command line with customized pane shortcuts")
        let clipboardGeneration = board.changeCount
        press("c", 8, in: window, modifiers: [.command, .shift])
        guard pane.selectedEntries.map(\.id) == initialSelection, board.changeCount == clipboardGeneration else {
            throw smokeFailure("A custom file copy binding acted during text editing.")
        }
        pane.focusTable()
        press("c", 8, in: window, modifiers: [.command, .shift])
        guard board.string(forType: .string) == "left-marker.txt" else { throw smokeFailure("The custom file copy shortcut was lost on pane focus.") }
        press("c", 8, in: window)
        guard pane.selectedEntries.count == pane.listingSnapshot.entries.filter({ $0.name != ".." }).count else {
            let item = editMenu.items.first { ($0.representedObject as? String) == "pane.selectAll" }
            throw smokeFailure("The pane could not reclaim a native text shortcut for a custom command. Selected \(pane.selectedEntries.count) of \(pane.displayedEntries.count), menu key \(item?.keyEquivalent.debugDescription ?? "missing"), first responder \(window.firstResponder.map { type(of: $0) } as Any).")
        }
        print("SMOKE ASSERT PASS: standard text shortcuts take priority and custom pane bindings resume on pane focus")

        _ = try appDelegate.settingsCoordinator.update(.setBindings(originalBindings))
        guard pane.selectEntries(named: ["left-marker.txt"]).isEmpty else { throw smokeFailure("Pane clipboard fixture disappeared.") }
        press("c", 8, in: window)
        let fileURLs = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        guard fileURLs == [fixture] else { throw smokeFailure("⌘C did not copy the selected pane file URL.") }
        try click("file.cutClipboard")
        appDelegate.rightPane.onActivate?()
        appDelegate.rightPane.focusTable()
        let movedFixture = rightPath.appendingPathComponent(fixture.lastPathComponent)
        let generation = appDelegate.operationTerminalSnapshot.generation
        press("v", 9, in: window)
        guard awaitOperation(after: generation, titleContaining: fixture.lastPathComponent),
              !FileManager.default.fileExists(atPath: fixture.path),
              try Data(contentsOf: movedFixture) == Data("left fixture".utf8),
              drainAttachedSheets(in: window, before: "restoring pane clipboard fixture") else {
            throw smokeFailure("Edit > Cut Files and ⌘V did not move the selected pane file.")
        }
        try FileManager.default.moveItem(at: movedFixture, to: fixture)
        pane.onActivate?()
        pane.focusTable()
        print("SMOKE ASSERT PASS: key equivalents and the Edit menu still perform file clipboard actions with pane focus")
    }

    private func runTextEditorSmoke() throws {
        guard let window = application.windows.first(where: { $0.title == "WS Commander" }),
              let pane = appDelegate.leftPane,
              let content = window.contentView,
              let table = findView(content, identifier: "left-pane-table", as: CommanderTableView.self) else {
            throw smokeFailure("Main window, left pane, or file table was unavailable.")
        }
        var settings = appDelegate.settingsCoordinator.settings
        settings.viewerEditorTerminal.editorBehavior = .builtInEditor
        _ = try appDelegate.settingsCoordinator.replace(with: settings, changedKeys: [.viewerEditorTerminal])

        let directory = targetPath.appendingPathComponent("text-editor", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let legacyURL = directory.appendingPathComponent("legacy-crlf.txt")
        guard let legacyBytes = "Café crème\r\nnaïve €5\r\nline three\r\n".data(using: .windowsCP1252),
              let savedBytes = "Café crème\r\nnaïve €5\r\nline three\r\nañadido\r\n".data(using: .windowsCP1252) else {
            throw smokeFailure("Could not encode the Windows-1252 fixture.")
        }
        try legacyBytes.write(to: legacyURL)
        guard chmod(legacyURL.path, 0o640) == 0 else { throw smokeFailure("Could not set fixture permissions.") }
        let scriptURL = directory.appendingPathComponent("run-me.command")
        let scriptMarker = directory.appendingPathComponent("run-me.ran")
        try Data("#!/bin/sh\necho executed > \"\(scriptMarker.path)\"\n".utf8).write(to: scriptURL)
        guard chmod(scriptURL.path, 0o755) == 0 else { throw smokeFailure("Could not make the script fixture executable.") }
        let makefileURL = directory.appendingPathComponent("Makefile")
        try Data("all:\n\techo ok\n".utf8).write(to: makefileURL)
        let binaryURL = directory.appendingPathComponent("blob.bin")
        try Data([0x00, 0x01, 0x02, 0xFF, 0x00, 0x00, 0x41, 0x00]).write(to: binaryURL)
        let mixedURL = directory.appendingPathComponent("mixed-endings.txt")
        let mixedBytes = Data("a\r\nb\r\nc\nd\r".utf8)
        try mixedBytes.write(to: mixedURL)
        let recording = appDelegate.applicationLauncher as? RecordingApplicationLauncher
        let launchRequestsBefore = recording?.requests.count ?? 0
        let editors = appDelegate.textEditors

        func waitFor(_ description: String, timeout: TimeInterval = 8, condition: () -> Bool) throws {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if condition() { return }
                _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
            }
            throw smokeFailure("Timed out waiting for \(description).")
        }
        func select(_ name: String) throws {
            window.makeKeyAndOrderFront(nil)
            if pane.navigation.location != .local(directory) || rowIndex(named: name, in: table) == nil {
                let generation = pane.listingSnapshot.generation
                pane.goToLocation(.local(directory))
                guard awaitListing(pane, after: generation, timeout: 8,
                                   matching: { $0.location == .local(directory) && $0.entries.contains { $0.name == name } }) != nil else {
                    throw smokeFailure("Pane did not list \(name).")
                }
            }
            guard let row = rowIndex(named: name, in: table) else { throw smokeFailure("Fixture \(name) did not appear in the pane.") }
            pane.onActivate?()
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            pane.selectEntries(named: [name])
            window.makeFirstResponder(table)
            guard pane.selectedEntries.contains(where: { $0.name == name }) else { throw smokeFailure("Fixture \(name) could not be selected.") }
        }
        func pressF4(_ modifiers: NSEvent.ModifierFlags = []) {
            table.keyDown(with: functionMenuEvent("\u{F707}", keyCode: 118, modifiers: modifiers, window: window))
        }
        func openEditor(_ name: String, url: URL) throws -> TextEditorWindowController {
            try select(name)
            pressF4()
            try waitFor("editor window for \(name)") { editors.controller(for: url)?.window?.isVisible == true }
            guard let editor = editors.controller(for: url) else { throw smokeFailure("No editor for \(name).") }
            return editor
        }
        func send(_ characters: String, keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags, to target: NSWindow) {
            target.makeKeyAndOrderFront(nil)
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                               windowNumber: target.windowNumber, context: nil, characters: characters,
                                               charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode) else { return }
            application.sendEvent(event)
        }
        func sheetButton(_ title: String, on target: NSWindow, message: String) throws -> NSButton {
            try waitFor("sheet “\(message)”") { target.attachedSheet.map { containsLabel(message, in: $0.contentView) } == true }
            guard let button = target.attachedSheet?.contentView.flatMap({ findButton($0, title: title) }) else {
                throw smokeFailure("Sheet “\(message)” has no \(title) button.")
            }
            return button
        }

        // F4 opens a CRLF Windows-1252 file in the built-in editor with its format detected.
        let editor = try openEditor("legacy-crlf.txt", url: legacyURL)
        guard let editorWindow = editor.window else { throw smokeFailure("The editor has no window.") }
        try waitFor("editor key focus") { editorWindow.firstResponder === editor.textView }
        guard editor.textView.string == "Café crème\nnaïve €5\nline three\n",
              editor.format == TextDocumentFormat(encoding: .windowsCP1252, includesByteOrderMark: false, lineEnding: .crlf),
              editorWindow.title == "legacy-crlf.txt", editorWindow.representedURL == legacyURL,
              !editor.hasUnsavedChanges, !editorWindow.isDocumentEdited,
              findView(editorWindow.contentView!, identifier: "text-editor-encoding", as: NSPopUpButton.self)?.titleOfSelectedItem == "Windows-1252",
              findView(editorWindow.contentView!, identifier: "text-editor-line-endings", as: NSPopUpButton.self)?.indexOfSelectedItem == 1 else {
            throw smokeFailure("F4 did not open the CRLF Windows-1252 fixture with detected format: \(editor.format)")
        }
        print("SMOKE ASSERT PASS: F4 opened a CRLF Windows-1252 file in the built-in editor")

        // Function keys and Space typed in the editor never reach pane menu commands.
        let length = (editor.textView.string as NSString).length
        editor.textView.setSelectedRange(NSRange(location: length, length: 0))
        // The smoke runs inside one run-loop pass, so group the typed key explicitly instead of by event.
        let undoManager = editor.textView.undoManager
        undoManager?.groupsByEvent = false
        undoManager?.beginUndoGrouping()
        send("\u{F70B}", keyCode: 100, [], to: editorWindow)
        send(" ", keyCode: 49, [], to: editorWindow)
        undoManager?.endUndoGrouping()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        guard FileManager.default.fileExists(atPath: legacyURL.path), window.attachedSheet == nil,
              !appDelegate.operationPresenter.hasPendingOperations, editor.textView.string.hasSuffix("three\n "),
              editor.hasUnsavedChanges, editorWindow.isDocumentEdited else {
            throw smokeFailure("Typing in the editor triggered pane commands or did not reach the text view: \(editor.textView.string.debugDescription)")
        }
        send("z", keyCode: 6, [.command], to: editorWindow)
        undoManager?.groupsByEvent = true
        guard editor.textView.string.hasSuffix("three\n") else { throw smokeFailure("⌘Z did not undo editor typing.") }
        print("SMOKE ASSERT PASS: editor typing, F8 isolation, and ⌘Z routing")

        // Edit, then ⌘S through the application's key-equivalent routing preserves encoding, CRLF and mode.
        editor.textView.setSelectedRange(NSRange(location: (editor.textView.string as NSString).length, length: 0))
        editor.textView.insertText("añadido\n", replacementRange: editor.textView.selectedRange())
        send("s", keyCode: 1, [.command], to: editorWindow)
        try waitFor("⌘S save") { !editor.hasUnsavedChanges }
        let written = try Data(contentsOf: legacyURL)
        var info = stat()
        guard written == savedBytes, stat(legacyURL.path, &info) == 0, info.st_mode & 0o7777 == 0o640,
              !editorWindow.isDocumentEdited else {
            throw smokeFailure("Saved bytes or permissions differ: \(written as NSData)")
        }
        print("SMOKE ASSERT PASS: ⌘S kept Windows-1252, CRLF line endings, and file permissions")

        // F4 on an already open file focuses its window instead of opening another.
        try select("legacy-crlf.txt")
        pressF4()
        try waitFor("existing editor focus") { editorWindow.isVisible && application.windows.filter { $0 is TextEditorWindow && $0.isVisible }.count == 1 }
        guard editors.controllers.count == 1, editors.controller(for: legacyURL) === editor else {
            throw smokeFailure("F4 opened a second editor for an already open file.")
        }

        // An external change offers reload.
        try Data("external\r\n".utf8).write(to: legacyURL)
        editor.checkForExternalChanges()
        try sheetButton("Reload", on: editorWindow, message: "“legacy-crlf.txt” was changed by another application.").performClick(nil)
        try waitFor("reload after external change") { editor.textView.string == "external\n" && editorWindow.attachedSheet == nil }
        try savedBytes.write(to: legacyURL)
        editor.reload()
        print("SMOKE ASSERT PASS: external modification offered reload")

        // Keep Editing stops the reload prompt for that change, but Save still asks before replacing it.
        editor.textView.insertText("local-", replacementRange: NSRange(location: 0, length: 0))
        let externalBytes = Data("external-important\r\n".utf8)
        try externalBytes.write(to: legacyURL)
        editor.checkForExternalChanges()
        try sheetButton("Keep Editing", on: editorWindow, message: "“legacy-crlf.txt” was changed by another application.").performClick(nil)
        try waitFor("Keep Editing dismissal") { editorWindow.attachedSheet == nil }
        editor.checkForExternalChanges()
        guard editorWindow.attachedSheet == nil, editor.textView.string.hasPrefix("local-Café"), editor.hasUnsavedChanges else {
            throw smokeFailure("Keep Editing asked again or changed the editor text.")
        }
        let overwritePrompt = "“legacy-crlf.txt” was changed by another application since it was opened."
        send("s", keyCode: 1, [.command], to: editorWindow)
        try sheetButton("Cancel", on: editorWindow, message: overwritePrompt).performClick(nil)
        try waitFor("overwrite cancellation") { editorWindow.attachedSheet == nil }
        guard try Data(contentsOf: legacyURL) == externalBytes, editor.hasUnsavedChanges else {
            throw smokeFailure("Save after Keep Editing replaced the external change without confirmation.")
        }
        send("s", keyCode: 1, [.command], to: editorWindow)
        try sheetButton("Overwrite", on: editorWindow, message: overwritePrompt).performClick(nil)
        try waitFor("confirmed overwrite") { !editor.hasUnsavedChanges && editorWindow.attachedSheet == nil }
        guard let overwrittenBytes = "local-Café crème\r\nnaïve €5\r\nline three\r\nañadido\r\n".data(using: .windowsCP1252),
              try Data(contentsOf: legacyURL) == overwrittenBytes else {
            throw smokeFailure("Confirmed overwrite did not save the editor text.")
        }
        try savedBytes.write(to: legacyURL)
        editor.reload()
        print("SMOKE ASSERT PASS: Save after Keep Editing confirmed before replacing the external change")

        // The inactive smoke app injects the key window for ordinary menu actions.
        let dispatcher = appDelegate.commandDispatcher!
        let originalKeyWindow = dispatcher.menuKeyWindow
        dispatcher.menuKeyWindow = { editorWindow }
        defer { dispatcher.menuKeyWindow = originalKeyWindow }
        guard let editMenu = menu(named: "Edit") else { throw smokeFailure("Edit menu is missing.") }
        let selectAllIndex = editMenu.indexOfItem(withRepresentedObject: "pane.selectAll")
        guard selectAllIndex >= 0 else { throw smokeFailure("Edit > Select All is missing.") }
        let markedBefore = pane.selectedEntries.map(\.name)
        editMenu.performActionForItem(at: selectAllIndex)
        guard editor.textView.selectedRange() == NSRange(location: 0, length: (editor.textView.string as NSString).length),
              pane.selectedEntries.map(\.name) == markedBefore, markedBefore.count < pane.listingSnapshot.entries.filter({ $0.name != ".." }).count else {
            throw smokeFailure("Edit > Select All did not act on the key editor.")
        }
        editor.textView.setSelectedRange(NSRange(location: 0, length: 0))
        dispatcher.menuKeyWindow = { window }
        editMenu.performActionForItem(at: selectAllIndex)
        guard editor.textView.selectedRange().length == 0,
              pane.selectedEntries.count == pane.listingSnapshot.entries.filter({ $0.name != ".." }).count else {
            throw smokeFailure("Edit > Select All did not fall back to the pane when the main window is key.")
        }
        _ = pane.selectEntries(named: [])
        dispatcher.menuKeyWindow = originalKeyWindow
        print("SMOKE ASSERT PASS: Edit menu commands target the key editor")

        // Closing with unsaved changes asks first; Cancel keeps the window, Don’t Save discards.
        editor.textView.insertText("unsaved", replacementRange: NSRange(location: 0, length: 0))
        let closePrompt = "Do you want to save the changes made to “legacy-crlf.txt”?"
        send("w", keyCode: 13, [.command], to: editorWindow)
        try sheetButton("Cancel", on: editorWindow, message: closePrompt).performClick(nil)
        try waitFor("close cancellation") { editorWindow.attachedSheet == nil }
        guard editorWindow.isVisible, editor.hasUnsavedChanges else { throw smokeFailure("Cancel closed the dirty editor.") }
        guard appDelegate.applicationShouldTerminate(application) == .terminateCancel else {
            throw smokeFailure("Quit did not stop for an editor with unsaved changes.")
        }
        try sheetButton("Cancel", on: editorWindow, message: closePrompt).performClick(nil)
        try waitFor("quit review cancellation") { editorWindow.attachedSheet == nil }
        guard editorWindow.isVisible, editor.hasUnsavedChanges else { throw smokeFailure("Cancelling the quit review closed the editor.") }
        editorWindow.performClose(nil)
        try sheetButton("Don’t Save", on: editorWindow, message: closePrompt).performClick(nil)
        try waitFor("discarding close") { !editorWindow.isVisible && editors.controller(for: legacyURL) == nil }
        guard try Data(contentsOf: legacyURL) == savedBytes else { throw smokeFailure("Don’t Save changed the file.") }
        print("SMOKE ASSERT PASS: dirty close and quit prompts (Cancel, Don’t Save)")

        // Extensionless and executable files open as text and are never run or handed to another app.
        let makefileEditor = try openEditor("Makefile", url: makefileURL)
        let scriptEditor = try openEditor("run-me.command", url: scriptURL)
        guard makefileEditor.textView.string == "all:\n\techo ok\n", scriptEditor.textView.string.hasPrefix("#!/bin/sh"),
              !FileManager.default.fileExists(atPath: scriptMarker.path),
              (recording?.requests.count ?? 0) == launchRequestsBefore else {
            throw smokeFailure("Makefile or .command did not open in the built-in editor without launching anything.")
        }
        print("SMOKE ASSERT PASS: Makefile and .command opened in the editor without execution")

        // Save As keeps the editor in unsaved-change review under its new path, and refuses a file
        // already open in another editor so neither window drops out of tracking.
        guard let makefileWindow = makefileEditor.window else { throw smokeFailure("The Makefile editor has no window.") }
        let scriptBytes = try Data(contentsOf: scriptURL)
        makefileEditor.textView.insertText("# edited\n", replacementRange: NSRange(location: 0, length: 0))
        var refusedResult: Bool?
        makefileEditor.saveAs(to: scriptURL) { refusedResult = $0 }
        try sheetButton("OK", on: makefileWindow, message: "“run-me.command” is open in another editor window.").performClick(nil)
        try waitFor("Save As refusal") { refusedResult == false && makefileWindow.attachedSheet == nil }
        guard try Data(contentsOf: scriptURL) == scriptBytes, editors.controllers.count == 2,
              editors.controller(for: makefileURL) === makefileEditor, editors.controller(for: scriptURL) === scriptEditor,
              editors.hasUnsavedChanges else {
            throw smokeFailure("Save As onto a file open in another editor was not refused.")
        }
        let savedAsURL = directory.appendingPathComponent("Makefile-copy")
        var savedAsResult: Bool?
        makefileEditor.saveAs(to: savedAsURL) { savedAsResult = $0 }
        try waitFor("Save As") { savedAsResult == true }
        guard editors.controller(for: savedAsURL) === makefileEditor, editors.controller(for: makefileURL) == nil,
              makefileWindow.title == "Makefile-copy", !makefileEditor.hasUnsavedChanges,
              try Data(contentsOf: savedAsURL) == Data("# edited\nall:\n\techo ok\n".utf8) else {
            throw smokeFailure("Save As did not re-key the editor to its new path.")
        }
        scriptEditor.textView.insertText("# dirty\n", replacementRange: NSRange(location: 0, length: 0))
        guard editors.hasUnsavedChanges, appDelegate.applicationShouldTerminate(application) == .terminateCancel else {
            throw smokeFailure("Quit did not stop for a dirty editor after another editor used Save As.")
        }
        let scriptPrompt = "Do you want to save the changes made to “run-me.command”?"
        guard let scriptWindow = scriptEditor.window else { throw smokeFailure("The script editor has no window.") }
        try sheetButton("Cancel", on: scriptWindow, message: scriptPrompt).performClick(nil)
        try waitFor("quit review cancellation") { scriptWindow.attachedSheet == nil }
        scriptWindow.performClose(nil)
        try sheetButton("Don’t Save", on: scriptWindow, message: scriptPrompt).performClick(nil)
        try waitFor("discarding the dirty editor") { !scriptWindow.isVisible && editors.controllers.count == 1 }
        guard try Data(contentsOf: scriptURL) == scriptBytes else { throw smokeFailure("Don’t Save changed the script.") }
        makefileEditor.close()
        print("SMOKE ASSERT PASS: Save As re-keys editors and refuses files open in another editor")

        // Mixed line endings are shown as such, and the first save asks before converting them.
        let mixedEditor = try openEditor("mixed-endings.txt", url: mixedURL)
        guard let mixedWindow = mixedEditor.window,
              let endingsPopup = findView(mixedWindow.contentView!, identifier: "text-editor-line-endings", as: NSPopUpButton.self),
              mixedEditor.hasMixedLineEndings, endingsPopup.titleOfSelectedItem == "Mixed (saves as CRLF)" else {
            throw smokeFailure("Mixed line endings were not shown in the line-ending menu.")
        }
        let mixedPrompt = "“mixed-endings.txt” has mixed line endings."
        send("s", keyCode: 1, [.command], to: mixedWindow)
        try sheetButton("Cancel", on: mixedWindow, message: mixedPrompt).performClick(nil)
        try waitFor("mixed-ending save cancellation") { mixedWindow.attachedSheet == nil }
        guard try Data(contentsOf: mixedURL) == mixedBytes, mixedEditor.hasMixedLineEndings else {
            throw smokeFailure("Cancelling the mixed line-ending prompt changed the file.")
        }
        send("s", keyCode: 1, [.command], to: mixedWindow)
        try sheetButton("Convert and Save", on: mixedWindow, message: mixedPrompt).performClick(nil)
        try waitFor("mixed-ending conversion") { (try? Data(contentsOf: mixedURL)) == Data("a\r\nb\r\nc\r\nd\r\n".utf8) }
        guard !mixedEditor.hasMixedLineEndings, endingsPopup.indexOfSelectedItem == 1, endingsPopup.numberOfItems == 3 else {
            throw smokeFailure("The line-ending menu still shows mixed endings after converting.")
        }
        mixedEditor.close()
        print("SMOKE ASSERT PASS: mixed line endings require confirmation before conversion")

        // Binary files are explained instead of opened.
        try select("blob.bin")
        pressF4()
        try sheetButton("Cancel", on: window, message: "“blob.bin” cannot be opened as text.").performClick(nil)
        try waitFor("binary sheet dismissal") { window.attachedSheet == nil }
        guard editors.controller(for: binaryURL) == nil, (recording?.requests.count ?? 0) == launchRequestsBefore else {
            throw smokeFailure("A binary file opened in the editor or launched another application.")
        }
        print("SMOKE ASSERT PASS: binary file guard")

        var supersededReadErrors = 0
        var readErrors: [(URL, TextDocumentError)] = []
        var readStatus: [String] = []
        editors.open(binaryURL, parent: window, onOpenFailure: { _, _ in
            supersededReadErrors += 1
            return true
        }) { readStatus.append($0) }
        editors.open(binaryURL, parent: window, onOpenFailure: { url, error in
            readErrors.append((url, error))
            return true
        }) { readStatus.append($0) }
        let oversizeURL = directory.appendingPathComponent("oversize.md")
        try Data().write(to: oversizeURL)
        let oversize = try FileHandle(forWritingTo: oversizeURL)
        let editorLimit = TextDocumentCodec.maximumEditableFileSize
        try oversize.truncate(atOffset: editorLimit + 1)
        try oversize.close()
        editors.open(oversizeURL, parent: window, onOpenFailure: { url, error in
            readErrors.append((url, error))
            return true
        }) { readStatus.append($0) }
        try waitFor("binary and oversized editor fallback requests") { !editors.isOpening }
        guard readErrors.count == 2, supersededReadErrors == 0, readStatus.isEmpty, window.attachedSheet == nil,
              readErrors.contains(where: { $0.0 == binaryURL && $0.1 == .binaryContent }),
              readErrors.contains(where: { $0.0 == oversizeURL && $0.1 == .tooLarge(size: editorLimit + 1, limit: editorLimit) }),
              editors.controller(for: binaryURL) == nil, editors.controller(for: oversizeURL) == nil else {
            throw smokeFailure("An editor read failure lost its URL/error, affected a newer request, or showed the default sheet after handoff.")
        }
        print("SMOKE ASSERT PASS: binary and oversized editor reads call only the active request's fallback")

        let replacementURL = directory.appendingPathComponent("replacement.txt")
        try Data([0, 1, 0xff]).write(to: replacementURL)
        let didReadOldFile = DispatchSemaphore(value: 0)
        let finishOldRead = DispatchSemaphore(value: 0)
        defer { finishOldRead.signal() }
        let overlappingEditor = TextEditorCoordinator(actions: .init(
            fontSize: { 12 }, wordWrap: { true }, externalEditorConfigured: { false },
            viewInLister: { _, _ in }, openExternally: { _ in }, openWithDefaultApplication: { _ in }
        ), loadDocument: { url in
            do { return try TextDocumentFile.load(from: url) }
            catch {
                didReadOldFile.signal()
                _ = finishOldRead.wait(timeout: .now() + 8)
                throw error
            }
        })
        var overlappingFailures = 0
        func openReplacement() {
            overlappingEditor.open(replacementURL, parent: window, onOpenFailure: { _, _ in
                overlappingFailures += 1
                return true
            }) { readStatus.append($0) }
        }
        openReplacement()
        guard didReadOldFile.wait(timeout: .now() + 5) == .success else {
            throw smokeFailure("The editor did not read the original file.")
        }
        let replacementText = "A newer text file.\n"
        try Data(replacementText.utf8).write(to: replacementURL, options: .atomic)
        openReplacement()
        finishOldRead.signal()
        try waitFor("a new editor loading the replacement file") {
            overlappingEditor.controller(for: replacementURL)?.textView.string == replacementText
        }
        guard overlappingFailures == 0, readStatus.isEmpty else {
            throw smokeFailure("The superseded editor read was reported to the new request.")
        }
        overlappingEditor.controller(for: replacementURL)?.close()
        print("SMOKE ASSERT PASS: a repeated editor open reads the replacement file")

        var markdownSettings = appDelegate.settingsCoordinator.settings
        markdownSettings.viewerEditorTerminal.markdownLoadLocalImages = false
        markdownSettings.viewerEditorTerminal.markdownLoadRemoteImages = false
        markdownSettings.viewerEditorTerminal.syntaxHighlightingEnabled = true
        _ = try appDelegate.settingsCoordinator.replace(with: markdownSettings, changedKeys: [.viewerEditorTerminal])
        defer {
            var restored = appDelegate.settingsCoordinator.settings
            restored.viewerEditorTerminal.markdownLoadLocalImages = true
            restored.viewerEditorTerminal.markdownLoadRemoteImages = true
            restored.viewerEditorTerminal.syntaxHighlightingEnabled = true
            _ = try? appDelegate.settingsCoordinator.replace(with: restored, changedKeys: [.viewerEditorTerminal])
        }

        try smokePNGData(width: 48, height: 24).write(to: directory.appendingPathComponent("local.png"))
        let markdownURL = directory.appendingPathComponent("notes.MD")
        let markdownFixture = try SmokeMarkdownHTTPFixture(remotePNG: try smokePNGData(width: 64, height: 32))
        defer { markdownFixture.stop() }
        let markdownSource = markdownFixture.source
        let markdownFormat = TextDocumentFormat(encoding: .utf8, includesByteOrderMark: true, lineEnding: .crlf)
        let originalMarkdown = try TextDocumentCodec.encode(markdownSource, format: markdownFormat)
        try originalMarkdown.write(to: markdownURL)
        guard chmod(markdownURL.path, 0o640) == 0 else { throw smokeFailure("Could not set Markdown fixture mode.") }
        let markdownEditor = try openEditor("notes.MD", url: markdownURL)
        guard let markdownWindow = markdownEditor.window, let markdownContent = markdownWindow.contentView,
              let toggle = findView(markdownContent, identifier: "text-editor-markdown-toggle", as: NSButton.self),
              !toggle.isHidden, markdownEditor.textView.string == markdownSource else {
            throw smokeFailure("The Markdown editor did not open its original editable source and preview toggle.")
        }
        toggle.performClick(nil)
        func markdownPreview() -> NSTextView? { findView(markdownContent, identifier: "text-editor-markdown-view", as: NSTextView.self) }
        try waitFor("inert Markdown editor preview") { isInertSmokeMarkdown(markdownPreview()) }
        guard markdownFixture.recordedPaths().isEmpty else {
            throw smokeFailure("The Markdown editor preview requested a network resource while image loading was disabled.")
        }
        markdownSettings.viewerEditorTerminal.markdownLoadLocalImages = true
        markdownSettings.viewerEditorTerminal.markdownLoadRemoteImages = true
        _ = try appDelegate.settingsCoordinator.replace(with: markdownSettings, changedKeys: [.viewerEditorTerminal])
        try waitFor("Markdown editor images loaded") {
            let preview = markdownPreview()
            return smokeMarkdownAttachmentImages(in: preview).count == 2
                && !smokeMarkdownHasLinks(in: preview)
                && (preview.map(smokeStorageHasMultipleColors) ?? false)
        }
        let editorPaths = markdownFixture.recordedPaths()
        guard !editorPaths.isEmpty, editorPaths.allSatisfy({ $0 == "/remote.png" }) else {
            throw smokeFailure("Markdown editor preview made unexpected HTTP requests: \(editorPaths)")
        }
        guard let preview = markdownPreview(), preview.frame.width > 0, markdownEditor.textView.frame.width > 0,
              !markdownEditor.hasUnsavedChanges, markdownEditor.format == markdownFormat,
              try Data(contentsOf: markdownURL) == originalMarkdown else {
            throw smokeFailure("Showing Markdown preview changed the file, format, or source editing area.")
        }
        let marker = "\n\n## New paragraph\n"
        let end = (markdownEditor.textView.string as NSString).length
        markdownEditor.textView.insertText(marker, replacementRange: NSRange(location: end, length: 0))
        try waitFor("preview of unsaved Markdown edits") { markdownPreview()?.string.contains("New paragraph") == true }
        guard markdownEditor.textView.string == markdownSource + marker, markdownEditor.hasUnsavedChanges,
              try Data(contentsOf: markdownURL) == originalMarkdown else {
            throw smokeFailure("The Markdown preview altered editing or saved new text automatically.")
        }
        markdownWindow.performClose(nil)
        try sheetButton("Cancel", on: markdownWindow, message: "Do you want to save the changes made to “notes.MD”?").performClick(nil)
        try waitFor("Markdown dirty-close cancellation") { markdownWindow.attachedSheet == nil && markdownWindow.isVisible }
        markdownEditor.saveDocument(nil)
        let expectedMarkdown = try TextDocumentCodec.encode(markdownSource + marker, format: markdownFormat)
        guard try Data(contentsOf: markdownURL) == expectedMarkdown,
              stat(markdownURL.path, &info) == 0, info.st_mode & 0o7777 == 0o640, !markdownEditor.hasUnsavedChanges else {
            throw smokeFailure("Saving with Markdown preview open changed its BOM, CRLF or mode.")
        }
        toggle.performClick(nil)
        let pathsBeforeClose = markdownFixture.recordedPaths()
        guard markdownPreview() == nil, pathsBeforeClose.allSatisfy({ $0 == "/remote.png" }) else {
            throw smokeFailure("The editor left a hidden Markdown preview mounted or requested unsafe HTML/link assets.")
        }
        markdownEditor.close()
        print("SMOKE ASSERT PASS: Markdown editor preview loads local/remote images safely, follows edits, and preserves BOM, CRLF, mode, and inert mode when disabled")

        // Syntax highlighting in the built-in editor keeps plain-text semantics, undo, and exact text.
        let swiftURL = directory.appendingPathComponent("sample.swift")
        let swiftSource = "// comment\nstruct Box {\n    let count = 42\n}\n"
        try Data(swiftSource.utf8).write(to: swiftURL)
        let swiftEditor = try openEditor("sample.swift", url: swiftURL)
        guard !swiftEditor.textView.isRichText,
              swiftEditor.textView.string == swiftSource,
              !swiftEditor.hasUnsavedChanges,
              smokeEditorHasSyntaxHighlighting(in: swiftEditor.textView) else {
            throw smokeFailure("The built-in editor did not apply non-destructive syntax highlighting.")
        }
        swiftEditor.textView.insertText("let extra = \"hi\"\n", replacementRange: NSRange(location: (swiftSource as NSString).length, length: 0))
        swiftEditor.textView.undoManager?.undo()
        guard swiftEditor.textView.string == swiftSource, !swiftEditor.textView.isRichText else {
            throw smokeFailure("Editor syntax highlighting interfered with plain-text undo.")
        }
        swiftEditor.textView.undoManager?.removeAllActions()
        swiftEditor.close()
        print("SMOKE ASSERT PASS: Built-in editor applies syntax highlighting without breaking plain text or undo")

        // Shift+F4 creates a file in the active pane and opens it in the editor.
        try select("Makefile")
        pressF4(.shift)
        let continueButton = try sheetButton("Continue", on: window, message: "New Text File")
        guard let nameField = findEditableTextField(window.attachedSheet?.contentView) else { throw smokeFailure("New Text File has no name field.") }
        nameField.stringValue = "created.txt"
        continueButton.performClick(nil)
        let createdURL = directory.appendingPathComponent("created.txt")
        try waitFor("new file editor") { editors.controller(for: createdURL)?.window?.isVisible == true }
        guard let created = editors.controller(for: createdURL), created.format == .newFile, created.textView.string.isEmpty else {
            throw smokeFailure("Shift+F4 did not open the new file in the editor.")
        }
        created.textView.insertText("hello\n", replacementRange: NSRange(location: 0, length: 0))
        created.saveDocument(nil)
        guard try Data(contentsOf: createdURL) == Data("hello\n".utf8), !created.hasUnsavedChanges else {
            throw smokeFailure("The new file was not saved as UTF-8 with LF.")
        }
        created.close()
        guard !editors.hasUnsavedChanges, (recording?.requests.count ?? 0) == launchRequestsBefore else {
            throw smokeFailure("Editors remained dirty or something was launched.")
        }
        print("SMOKE ASSERT PASS: Shift+F4 created and edited a new file")
    }
    private func runDeleteNoTrashSmoke(timer: Timer) throws {
        guard let window = application.windows.first(where: { $0.title == "WS Commander" }),
              let pane = appDelegate.leftPane,
              let content = window.contentView,
              let table = findView(content, identifier: "left-pane-table", as: CommanderTableView.self) else {
            throw smokeFailure("Main window, left pane, or file table was unavailable.")
        }
        let noTrashDirectory = targetPath.appendingPathComponent("delete-no-trash", isDirectory: true)
        let noTrashFile = noTrashDirectory.appendingPathComponent("fixture-no-trash.txt")
        let normalFile = targetPath.appendingPathComponent("fixture-permanent.txt")
        try FileManager.default.createDirectory(at: noTrashDirectory, withIntermediateDirectories: true)
        try Data("no trash fixture".utf8).write(to: noTrashFile)
        try Data("permanent fixture".utf8).write(to: normalFile)
        defer {
            try? FileManager.default.removeItem(at: noTrashDirectory)
            try? FileManager.default.removeItem(at: normalFile)
        }

        func waitFor(_ description: String, timeout: TimeInterval = 8,
                     condition: () -> Bool) throws {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if condition() { return }
                _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
                _ = RunLoop.main.run(mode: .modalPanel, before: Date().addingTimeInterval(0.05))
            }
            throw smokeFailure("Timed out waiting for \(description).")
        }
        func select(_ name: String, in directory: URL) throws {
            let generation = pane.listingSnapshot.generation
            pane.goToLocation(.local(directory))
            guard awaitListing(pane, after: generation, timeout: 8,
                               matching: { $0.location == .local(directory) }) != nil else {
                throw smokeFailure("Pane did not load \(directory.lastPathComponent).")
            }
            guard let row = rowIndex(named: name, in: table) else {
                throw smokeFailure("Fixture \(name) did not appear in the pane.")
            }
            pane.onActivate?()
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            pane.selectEntries(named: [name])
            window.makeFirstResponder(table)
            guard pane.selectedEntries.contains(where: { $0.name == name }) else {
                throw smokeFailure("Fixture \(name) could not be selected.")
            }
        }
        func sendF8(_ modifiers: NSEvent.ModifierFlags = []) {
            table.keyDown(with: functionMenuEvent("\u{F70B}", keyCode: 100, modifiers: modifiers, window: window))
        }
        func confirmationSheet(for name: String) throws -> NSWindow {
            try waitFor("Delete \(name) confirmation sheet") {
                guard let sheet = window.attachedSheet, let view = sheet.contentView else { return false }
                return containsLabel("Delete “\(name)” immediately?", in: view)
            }
            guard let sheet = window.attachedSheet, let view = sheet.contentView,
                  let delete = findButton(view, title: "Delete"),
                  let cancel = findButton(view, title: "Cancel"),
                  delete.hasDestructiveAction,
                  cancel.keyEquivalent == "\u{1b}" else {
                throw smokeFailure("Delete \(name) sheet did not expose destructive Delete and Escape Cancel buttons.")
            }
            return sheet
        }
        func resultSummary(for name: String) throws -> (NSWindow, String) {
            try waitFor("operation result for \(name)", timeout: 20) {
                window.attachedSheet?.contentView != nil
            }
            guard let sheet = window.attachedSheet, let view = sheet.contentView else {
                throw smokeFailure("Operation summary sheet disappeared before it could be inspected.")
            }
            func labels(in view: NSView) -> [String] {
                let ownLabels = (view as? NSTextField).map { [$0.stringValue] } ?? []
                return ownLabels + view.subviews.flatMap(labels(in:))
            }
            let text = labels(in: view).joined(separator: "\n")
            guard containsLabel("Operation complete", in: view)
                    || containsLabel("Operation finished with issues", in: view) else {
                throw smokeFailure("Expected an operation result sheet for \(name); got \(text)")
            }
            let occurrences = text.components(separatedBy: name).count - 1
            guard occurrences == 1 else {
                throw smokeFailure("Result line named \(name) \(occurrences) times; expected exactly once: \(text)")
            }
            return (sheet, text)
        }
        func dismissSummary(_ sheet: NSWindow) throws {
            guard let view = sheet.contentView,
                  let acknowledge = findView(view, identifier: "operation-summary-acknowledge", as: NSButton.self) else {
                throw smokeFailure("Operation summary did not expose its acknowledgement button.")
            }
            acknowledge.performClick(nil)
            try waitFor("operation summary dismissal") { window.attachedSheet == nil }
        }
        func isInTrash(_ name: String, appropriateFor item: URL) -> Bool {
            guard let trash = try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask,
                                                           appropriateFor: item, create: false),
                  let enumerator = FileManager.default.enumerator(at: trash, includingPropertiesForKeys: nil) else {
                return false
            }
            return enumerator.compactMap { $0 as? URL }.contains { $0.lastPathComponent == name }
        }

        try select(noTrashFile.lastPathComponent, in: noTrashDirectory)
        sendF8()
        let cancelledSheet = try confirmationSheet(for: noTrashFile.lastPathComponent)
        findButton(cancelledSheet.contentView!, title: "Cancel")?.performClick(nil)
        try waitFor("Cancel to dismiss the no-Trash confirmation") { window.attachedSheet == nil }
        guard FileManager.default.fileExists(atPath: noTrashFile.path) else {
            throw smokeFailure("Cancel removed the no-Trash fixture.")
        }
        print("SMOKE ASSERT PASS: F8 Cancel kept the no-Trash fixture.")

        try select(noTrashFile.lastPathComponent, in: noTrashDirectory)
        sendF8()
        let noTrashSheet = try confirmationSheet(for: noTrashFile.lastPathComponent)
        findButton(noTrashSheet.contentView!, title: "Delete")?.performClick(nil)
        try waitFor("permanent deletion of the no-Trash fixture") {
            !FileManager.default.fileExists(atPath: noTrashFile.path)
        }
        let noTrashSummary = try resultSummary(for: noTrashFile.lastPathComponent)
        guard !isInTrash(noTrashFile.lastPathComponent, appropriateFor: noTrashFile) else {
            throw smokeFailure("The no-Trash fixture appeared in the Trash.")
        }
        print("SMOKE ASSERT PASS: F8 Delete removed the no-Trash fixture permanently.")
        print("SMOKE RESULT LINE: \(noTrashSummary.1.replacingOccurrences(of: "\n", with: " | "))")
        try dismissSummary(noTrashSummary.0)

        try select(normalFile.lastPathComponent, in: targetPath)
        sendF8([.shift])
        let permanentSheet = try confirmationSheet(for: normalFile.lastPathComponent)
        findButton(permanentSheet.contentView!, title: "Delete")?.performClick(nil)
        try waitFor("Shift+F8 permanent deletion of a normal-volume fixture") {
            !FileManager.default.fileExists(atPath: normalFile.path)
        }
        let normalSummary = try resultSummary(for: normalFile.lastPathComponent)
        guard !isInTrash(normalFile.lastPathComponent, appropriateFor: normalFile) else {
            throw smokeFailure("Shift+F8 moved the normal-volume fixture to the Trash.")
        }
        print("SMOKE ASSERT PASS: Shift+F8 confirmed and deleted the normal-volume fixture permanently.")
        print("SMOKE RESULT LINE: \(normalSummary.1.replacingOccurrences(of: "\n", with: " | "))")
        try dismissSummary(normalSummary.0)

        func sendKey(_ keyCode: UInt16, characters: String, modifiers: NSEvent.ModifierFlags = [], to target: NSWindow) {
            let down = functionMenuEvent(characters, keyCode: keyCode, modifiers: modifiers, window: target)
            application.sendEvent(down)
            if let up = NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                         windowNumber: target.windowNumber, context: nil, characters: characters,
                                         charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode) {
                application.sendEvent(up)
            }
        }

        // Verify keyboard navigation (Left/Right/Tab/Return/Escape), default-button setting,
        // automation-requester safety, post-delete next/previous cursor, and post-mkdir cursor + focus.
        let cursorDir = targetPath.appendingPathComponent("keyboard-delete-cursor", isDirectory: true)
        try FileManager.default.createDirectory(at: cursorDir, withIntermediateDirectories: true)
        let fileA = cursorDir.appendingPathComponent("a.txt")
        let fileB = cursorDir.appendingPathComponent("b.txt")
        let fileC = cursorDir.appendingPathComponent("c.txt")
        try Data("a".utf8).write(to: fileA)
        try Data("b".utf8).write(to: fileB)
        try Data("c".utf8).write(to: fileC)

        // 1. Default Delete: Left arrow -> Cancel, Return cancels and keeps b.txt.
        try select("b.txt", in: cursorDir)
        sendF8([.shift])
        let sheet1 = try confirmationSheet(for: "b.txt")
        guard findButton(sheet1.contentView!, title: "Delete")?.keyEquivalent == "\r" else {
            throw smokeFailure("Default Delete button did not carry Return keyEquivalent.")
        }
        sendKey(123, characters: "\u{F702}", modifiers: [.numericPad, .function], to: sheet1)
        guard findButton(sheet1.contentView!, title: "Cancel")?.keyEquivalent == "\r",
              findButton(sheet1.contentView!, title: "Delete")?.keyEquivalent == "" else {
            throw smokeFailure("Left arrow did not move selection to Cancel on delete sheet.")
        }
        sendKey(36, characters: "\r", to: sheet1)
        try waitFor("Left+Return to cancel delete") { window.attachedSheet == nil }
        guard FileManager.default.fileExists(atPath: fileB.path) else {
            throw smokeFailure("Left+Return deleted b.txt instead of cancelling.")
        }
        try waitFor("focus restored to pane table after cancel") { window.firstResponder === table }

        // 2. Left -> Right -> Return deletes b.txt, and cursor lands on next item c.txt.
        sendF8([.shift])
        let sheet2 = try confirmationSheet(for: "b.txt")
        sendKey(123, characters: "\u{F702}", modifiers: [.numericPad, .function], to: sheet2)
        sendKey(124, characters: "\u{F703}", modifiers: [.numericPad, .function], to: sheet2)
        guard findButton(sheet2.contentView!, title: "Delete")?.keyEquivalent == "\r" else {
            throw smokeFailure("Right arrow did not move selection back to Delete.")
        }
        sendKey(36, characters: "\r", to: sheet2)
        try waitFor("Right+Return deletion of b.txt") { !FileManager.default.fileExists(atPath: fileB.path) }
        let summaryB = try resultSummary(for: "b.txt")
        try dismissSummary(summaryB.0)
        try waitFor("post-delete cursor on next item c.txt") {
            !pane.isListingInProgress
                && pane.cursorEntry?.name == "c.txt"
                && pane.selectedEntries.map(\.name) == ["c.txt"]
                && window.firstResponder === table
        }
        print("SMOKE ASSERT PASS: Delete confirmation arrows + Return work and cursor advanced to next item c.txt.")

        // 3. Setting default button to Cancel: Return cancels, Escape cancels, Tab+Return deletes last item c.txt -> cursor moves to previous item a.txt.
        var cancelDefaultSettings = appDelegate.settingsCoordinator.settings
        cancelDefaultSettings.operations.deleteConfirmationDefault = .cancel
        _ = try appDelegate.settingsCoordinator.replace(with: cancelDefaultSettings, changedKeys: [.operations])
        defer {
            var restored = appDelegate.settingsCoordinator.settings
            restored.operations.deleteConfirmationDefault = .delete
            _ = try? appDelegate.settingsCoordinator.replace(with: restored, changedKeys: [.operations])
        }

        sendF8([.shift])
        try waitFor("Cancel-default delete confirmation for c.txt") {
            guard let sheet = window.attachedSheet, let view = sheet.contentView else { return false }
            return containsLabel("Delete “c.txt” immediately?", in: view)
        }
        let sheet3 = window.attachedSheet!
        guard findButton(sheet3.contentView!, title: "Cancel")?.keyEquivalent == "\r",
              findButton(sheet3.contentView!, title: "Delete")?.keyEquivalent == "" else {
            throw smokeFailure("Cancel-default setting did not select Cancel initially.")
        }
        sendKey(36, characters: "\r", to: sheet3)
        try waitFor("Return on Cancel-default sheet to cancel") { window.attachedSheet == nil }
        guard FileManager.default.fileExists(atPath: fileC.path) else {
            throw smokeFailure("Return on Cancel-default sheet deleted c.txt.")
        }

        sendF8([.shift])
        try waitFor("Escape test delete confirmation for c.txt") { window.attachedSheet != nil }
        let sheet4 = window.attachedSheet!
        sendKey(53, characters: "\u{1b}", to: sheet4)
        try waitFor("Escape on Cancel-default sheet to cancel") { window.attachedSheet == nil }
        guard FileManager.default.fileExists(atPath: fileC.path) else {
            throw smokeFailure("Escape deleted c.txt.")
        }

        sendF8([.shift])
        try waitFor("Tab+Return delete confirmation for c.txt") { window.attachedSheet != nil }
        let sheet5 = window.attachedSheet!
        sendKey(48, characters: "\t", to: sheet5)
        guard findButton(sheet5.contentView!, title: "Delete")?.keyEquivalent == "\r" else {
            throw smokeFailure("Tab did not toggle selection to Delete.")
        }
        sendKey(36, characters: "\r", to: sheet5)
        try waitFor("Tab+Return deletion of last item c.txt") { !FileManager.default.fileExists(atPath: fileC.path) }
        let summaryC = try resultSummary(for: "c.txt")
        try dismissSummary(summaryC.0)
        try waitFor("post-delete cursor on previous item a.txt") {
            !pane.isListingInProgress
                && pane.cursorEntry?.name == "a.txt"
                && pane.selectedEntries.map(\.name) == ["a.txt"]
                && window.firstResponder === table
        }
        print("SMOKE ASSERT PASS: Cancel-default setting, Escape, Tab+Return work and cursor moved to previous item a.txt.")

        // 4. Restore default Delete, delete last remaining item a.txt directly with Return -> cursor lands on "..".
        var deleteDefaultSettings = appDelegate.settingsCoordinator.settings
        deleteDefaultSettings.operations.deleteConfirmationDefault = .delete
        _ = try appDelegate.settingsCoordinator.replace(with: deleteDefaultSettings, changedKeys: [.operations])

        sendF8([.shift])
        let sheet6 = try confirmationSheet(for: "a.txt")
        sendKey(36, characters: "\r", to: sheet6)
        try waitFor("Return deletion of a.txt") { !FileManager.default.fileExists(atPath: fileA.path) }
        let summaryA = try resultSummary(for: "a.txt")
        try dismissSummary(summaryA.0)
        try waitFor("post-delete cursor on .. when folder becomes empty") {
            !pane.isListingInProgress
                && pane.cursorEntry?.name == ".."
                && pane.selectedEntries.isEmpty
                && window.firstResponder === table
        }

        // 5. Automation requester confirmations always default safely to Cancel even when user default is Delete.
        var automationCancelled = false
        var automationDeleted = false
        _ = appDelegate.confirmImmediateDeletion(
            [.local(cursorDir.appendingPathComponent("ghost.txt"))],
            volumeNames: [],
            requester: "smoke-automation",
            onCancel: { automationCancelled = true },
            onDelete: { automationDeleted = true }
        )
        try waitFor("automation delete confirmation sheet") { window.attachedSheet != nil }
        let autoSheet = window.attachedSheet!
        guard findButton(autoSheet.contentView!, title: "Cancel")?.keyEquivalent == "\r" else {
            throw smokeFailure("Automation-initiated delete confirmation did not default safely to Cancel.")
        }
        sendKey(36, characters: "\r", to: autoSheet)
        try waitFor("automation confirmation cancel via Return") { window.attachedSheet == nil && automationCancelled }
        guard !automationDeleted else { throw smokeFailure("Automation-initiated delete confirmation triggered delete on Return.") }
        print("SMOKE ASSERT PASS: Automation delete confirmation safely defaulted to Cancel.")

        // 6. New Folder (F7) positions cursor on newly created folder with table focus so Return enters it.
        appDelegate.createFolder()
        try waitFor("New Folder prompt sheet") {
            guard let sheet = window.attachedSheet, let view = sheet.contentView else { return false }
            return containsLabel("New Folder", in: view)
        }
        let mkdirSheet = window.attachedSheet!
        guard let mkdirField = findEditableTextField(mkdirSheet.contentView!),
              let mkdirContinue = findButton(mkdirSheet.contentView!, title: "Continue") else {
            throw smokeFailure("New Folder prompt did not expose its text field and Continue button.")
        }
        mkdirField.stringValue = "created-focus-dir"
        mkdirContinue.performClick(nil)
        let createdDir = cursorDir.appendingPathComponent("created-focus-dir", isDirectory: true)
        try waitFor("New Folder creation on disk") { FileManager.default.fileExists(atPath: createdDir.path) }
        let mkdirSummary = try resultSummary(for: "created-focus-dir")
        try dismissSummary(mkdirSummary.0)
        try waitFor("cursor and focus on created-focus-dir") {
            !pane.isListingInProgress
                && pane.cursorEntry?.name == "created-focus-dir"
                && pane.selectedEntries.map(\.name) == ["created-focus-dir"]
                && window.firstResponder === table
        }
        table.keyDown(with: returnEvent(for: window))
        try waitFor("Return enters newly created folder") {
            pane.navigation.location == .local(createdDir.standardizedFileURL)
        }
        print("SMOKE ASSERT PASS: New Folder positioned cursor with focus and Return entered created-focus-dir.")

        // 7. Ctrl-D Directory Hotlist anchors below the active pane's top-left volume dropdown (left or right).
        guard let leftVolume = findView(window.contentView!, identifier: "pane-left-volume-menu", as: NSPopUpButton.self),
              let rightVolume = findView(window.contentView!, identifier: "pane-right-volume-menu", as: NSPopUpButton.self) else {
            throw smokeFailure("Pane volume dropdown controls were not found for hotlist anchor check.")
        }
        appDelegate.leftPane.onActivate?()
        guard let leftAnchor = appDelegate.hotlistPopupAnchor(), leftAnchor.view === leftVolume else {
            throw smokeFailure("Ctrl-D did not anchor to the left pane's volume dropdown when left pane was active.")
        }
        let leftAnchorInWindow = leftAnchor.view.convert(leftAnchor.point, to: nil)
        let leftVolumeFrame = leftVolume.convert(leftVolume.bounds, to: nil)
        guard abs(leftAnchorInWindow.x - leftVolumeFrame.minX) <= 1,
              abs(leftAnchorInWindow.y - (leftVolumeFrame.minY - 2)) <= 1 else {
            throw smokeFailure("Left hotlist anchor \(leftAnchorInWindow) did not sit below left volume dropdown \(leftVolumeFrame).")
        }
        appDelegate.rightPane.onActivate?()
        guard let rightAnchor = appDelegate.hotlistPopupAnchor(), rightAnchor.view === rightVolume else {
            throw smokeFailure("Ctrl-D did not anchor to the right pane's volume dropdown when right pane was active.")
        }
        let rightAnchorInWindow = rightAnchor.view.convert(rightAnchor.point, to: nil)
        let rightVolumeFrame = rightVolume.convert(rightVolume.bounds, to: nil)
        guard abs(rightAnchorInWindow.x - rightVolumeFrame.minX) <= 1,
              abs(rightAnchorInWindow.y - (rightVolumeFrame.minY - 2)) <= 1,
              rightAnchorInWindow.x > leftAnchorInWindow.x else {
            throw smokeFailure("Right hotlist anchor \(rightAnchorInWindow) did not sit below right volume dropdown \(rightVolumeFrame).")
        }
        print("SMOKE ASSERT PASS: Ctrl-D Directory Hotlist anchors below the active pane's volume dropdown (left and right).")

        // 8. Path field autocomplete: typing "/" from table focuses path field and shows suggestions;
        // deleting trailing "/" shrinks cleanly without clipping; Tab completes; Enter navigates and restores focus to table.
        let pathRoot = targetPath.appendingPathComponent("path-autocomplete-smoke", isDirectory: true)
        let alphaDir = pathRoot.appendingPathComponent("AlphaFolder", isDirectory: true)
        let betaDir = pathRoot.appendingPathComponent("BetaFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: alphaDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: betaDir, withIntermediateDirectories: true)
        guard let leftPathField = findView(window.contentView!, identifier: "pane-left-path", as: NSTextField.self) else {
            throw smokeFailure("pane-left-path was unavailable for path autocomplete smoke.")
        }
        appDelegate.leftPane.onActivate?()
        appDelegate.leftPane.beginPathEntry(prefilledWith: pathRoot.path + "/")
        try waitFor("path autocomplete popup to list AlphaFolder and BetaFolder") {
            application.windows.contains { win in
                guard win.isVisible,
                      let suggestions = win.contentView.flatMap({
                          self.findView($0, identifier: "pane-left-path-suggestions", as: NSTableView.self)
                      }) else { return false }
                return suggestions.numberOfRows == 2
            }
        }
        leftPathField.stringValue = pathRoot.path
        if let editor = leftPathField.currentEditor() as? NSTextView {
            editor.string = pathRoot.path
            editor.selectedRange = NSRange(location: (pathRoot.path as NSString).length, length: 0)
        }
        appDelegate.leftPane.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: leftPathField))
        try waitFor("path autocomplete after deleting slash to shrink cleanly to 1 unclipped row") {
            application.windows.contains { win in
                guard win.isVisible,
                      let suggestions = win.contentView.flatMap({
                          self.findView($0, identifier: "pane-left-path-suggestions", as: NSTableView.self)
                      }) else { return false }
                let row0 = suggestions.rect(ofRow: 0)
                return suggestions.numberOfRows == 1
                    && suggestions.style == .plain
                    && abs(row0.minY) <= 0.5
                    && suggestions.visibleRect.contains(row0)
            }
        }
        appDelegate.leftPane.beginPathEntry(prefilledWith: pathRoot.path + "/alp")
        try waitFor("path autocomplete popup to list AlphaFolder") {
            application.windows.contains { win in
                guard win.isVisible,
                      let suggestions = win.contentView.flatMap({
                          self.findView($0, identifier: "pane-left-path-suggestions", as: NSTableView.self)
                      }) else { return false }
                return suggestions.numberOfRows == 1
            }
        }
        let pathEditor = (leftPathField.currentEditor() as? NSTextView)
            ?? (window.fieldEditor(true, for: leftPathField) as? NSTextView)
        if let editor = pathEditor {
            _ = appDelegate.leftPane.control(leftPathField, textView: editor, doCommandBy: #selector(NSResponder.insertTab(_:)))
        }
        try waitFor("Tab completion to fill AlphaFolder/") {
            leftPathField.stringValue == pathRoot.path + "/AlphaFolder/"
        }
        if let editor = (leftPathField.currentEditor() as? NSTextView) ?? pathEditor {
            _ = appDelegate.leftPane.control(leftPathField, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        }
        try waitFor("Enter in path field to navigate to AlphaFolder and return focus to table") {
            appDelegate.leftPane.navigation.location == .local(alphaDir.standardizedFileURL)
                && window.firstResponder === table
        }
        print("SMOKE ASSERT PASS: Path field autocomplete unclipped after slash deletion, completed with Tab, navigated on Enter, and returned focus.")

        // 9. Searchable volume/recent location dropdown: typing filters rows and Enter navigates.
        _ = appDelegate.commandDispatcher.invoke("pane.leftVolumeMenu")
        var pickerWindow: NSWindow?
        var pickerSearch: NSSearchField?
        var pickerList: NSTableView?
        try waitFor("searchable volume dropdown to appear") {
            for win in application.windows where win.isVisible {
                if let content = win.contentView,
                   let search = self.findView(content, identifier: "pane-left-volume-search", as: NSSearchField.self),
                   let list = self.findView(content, identifier: "pane-left-volume-list", as: NSTableView.self) {
                    pickerWindow = win
                    pickerSearch = search
                    pickerList = list
                    return list.numberOfRows > 2
                }
            }
            return false
        }
        let volumeSearch = pickerSearch!
        let volumeList = pickerList!
        let unfilteredRows = volumeList.numberOfRows
        volumeSearch.stringValue = "Home"
        (volumeSearch.delegate as? NSControlTextEditingDelegate)?.controlTextDidChange?(
            Notification(name: NSControl.textDidChangeNotification, object: volumeSearch)
        )
        try waitFor("volume search to filter locations to Home") {
            volumeList.numberOfRows >= 1
                && volumeList.numberOfRows < unfilteredRows
                && volumeList.selectedRow >= 0
        }
        if let pickerDelegate = volumeSearch.delegate,
           let editor = (volumeSearch.currentEditor() as? NSTextView)
            ?? (pickerWindow?.fieldEditor(true, for: volumeSearch) as? NSTextView) {
            _ = pickerDelegate.control?(volumeSearch, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        }
        let expectedHome = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        try waitFor("volume search Return to dismiss picker, navigate to Home, and restore focus") {
            !pane.isVolumeMenuVisible
                && pane.navigation.location.localStandardizedURL == expectedHome
                && window.firstResponder === table
        }
        print("SMOKE ASSERT PASS: Searchable location dropdown filtered on typing and navigated on Return.")

        // 10. Single-click tab switching succeeds on first click even with slight pointer movement (sub-threshold jitter).
        pane.createTab(at: .local(pathRoot))
        try waitFor("left pane to have 2 tabs with tab 1 active") {
            pane.tabs.navigations.count == 2 && pane.tabs.activeIndex == 1
        }
        guard let tab0 = findView(window.contentView!, identifier: "pane-left-tab-0", as: NSButton.self) else {
            throw smokeFailure("pane-left-tab-0 was unavailable for single-click jitter smoke.")
        }
        let tab0Center = tab0.convert(NSPoint(x: tab0.bounds.midX, y: tab0.bounds.midY), to: nil)
        let jitterPoint = NSPoint(x: tab0Center.x + 3, y: tab0Center.y + 1)
        let downEvent = NSEvent.mouseEvent(
            with: .leftMouseDown, location: tab0Center, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        )!
        let dragEvent = NSEvent.mouseEvent(
            with: .leftMouseDragged, location: jitterPoint, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime + 0.01, windowNumber: window.windowNumber,
            context: nil, eventNumber: 2, clickCount: 1, pressure: 1
        )!
        let upEvent = NSEvent.mouseEvent(
            with: .leftMouseUp, location: jitterPoint, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime + 0.02, windowNumber: window.windowNumber,
            context: nil, eventNumber: 3, clickCount: 1, pressure: 0
        )!
        application.postEvent(dragEvent, atStart: false)
        application.postEvent(upEvent, atStart: false)
        tab0.mouseDown(with: downEvent)
        try waitFor("single click with sub-threshold jitter to switch to tab 0 on click 1") {
            pane.tabs.activeIndex == 0 && pane.navigation.location.localStandardizedURL == expectedHome
        }
        pane.selectTab(at: 1)
        pane.closeTab()
        try waitFor("restored single tab after tab jitter check") {
            pane.tabs.navigations.count == 1
        }
        print("SMOKE ASSERT PASS: Tab switched on first click even with sub-threshold pointer jitter.")

        _ = timer
    }

    private func smokeFailure(_ message: String) -> NSError {
        NSError(domain: "WscommanderAppSmoke.DeleteNoTrash", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message])
    }

    private func beginPaneStatusReadinessPhase() {
        let pane = appDelegate.leftPane!
        paneStatusGeneration = pane.listingSnapshot.generation
        paneStatusStartedAt = Date()
        pane.refresh()
    }
    private func beginSearchReadinessPhase(timer: Timer) {
        appDelegate.rightPane.onActivate?()
        appDelegate.find(nil)
        guard let controller = application.windows.compactMap({ $0.windowController as? SearchWindowController })
            .first(where: { $0.window?.isVisible == true }) else {
            fail("Find Files did not open.", timer: timer)
            return
        }
        controller.setRoot(uploadSource)
        phaseSearchController = controller
        controller.showWindow(self)
        phaseSearchGeneration = controller.completedSearchGeneration
        phaseSearchStartedAt = Date()
        phaseSearchObserver = controller.observeReadiness { [weak self] snapshot in
            guard let self, snapshot.completedGeneration > self.phaseSearchGeneration else { return }
            self.phaseSearchResult = snapshot
        }
        guard let window = controller.window,
              let content = window.contentView,
              let query = findView(content, identifier: "search-query-field", as: NSSearchField.self),
              let tabs = findView(content, identifier: "search-tabs", as: NSTabView.self),
              let advanced = tabs.tabViewItems.first(where: { $0.label == "Advanced" })?.view,
              let filesOnly = findButton(advanced, title: "Files only"),
              let action = query.action else {
            fail("Isolated search phase did not expose its query field/action and Files only filter.", timer: timer)
            return
        }
        query.stringValue = "*marker*"
        filesOnly.state = .on
        window.makeFirstResponder(query)
        guard application.sendAction(action, to: query.target, from: query) else {
            fail("Isolated search phase could not submit its query.", timer: timer)
            return
        }
    }
    private func automateUtilityModal() {
        var modalWindows = application.windows.filter(\.isVisible).flatMap { window in
            [window, window.attachedSheet].compactMap { $0 }.filter(\.isVisible)
        }
        if let modalWindow = application.modalWindow, modalWindow.isVisible,
           !modalWindows.contains(where: { $0 === modalWindow }) {
            modalWindows.append(modalWindow)
        }
        for window in modalWindows {
            guard let content = window.contentView else { continue }
            if advancedComponentsStage != 6, window.title == "Choose Directory from Tree",
               let outline = findView(content, identifier: "directory-tree-outline", as: NSOutlineView.self),
               let choose = findButton(content, title: "Choose") {
                let row = outline.row(forItem: advancedCommandSubdirectory.path)
                guard row >= 0 else { continue }
                outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                choose.performClick(nil)
                return
            }
            if let field = findView(content, identifier: "utility-prompt-field", as: NSTextField.self),
               !utilityPromptAnswers.isEmpty,
               let accept = findView(content, identifier: "utility-prompt-accept", as: NSButton.self) {
                let answer = utilityPromptAnswers.removeFirst()
                field.stringValue = answer
                accept.performClick(nil)
                return
            }
            if let _ = window as? NSOpenPanel,
               !utilityPromptAnswers.isEmpty,
               let open = findButton(content, title: "Open") {
                let answer = utilityPromptAnswers[0]
                guard selectOpenPanelFile(answer, in: content) else { continue }
                utilityPromptAnswers.removeFirst()
                open.performClick(nil)
                return
            }
            if let leftToRight = findView(content, identifier: "utility-sync-direction-left", as: NSButton.self) {
                leftToRight.performClick(nil)
                return
            }
            if let hidden = findView(content, identifier: "utility-attribute-hidden", as: NSButton.self),
               let apply = findView(content, identifier: "utility-attribute-apply", as: NSButton.self) {
                hidden.state = .on
                apply.performClick(nil)
                return
            }
            if let confirmTrash = findView(content, identifier: "utility-duplicate-trash-confirm", as: NSButton.self) {
                confirmTrash.performClick(nil)
                return
            }
            if let acknowledgement = findView(content, identifier: "utility-alert-ok", as: NSButton.self) {
                acknowledgement.performClick(nil)
                return
            }
            if utilityDialogScenarioStarted || isRunningPaneInteractionSmoke || (paneSourcesPhase > 0 && paneSourcesPhase < 42),
               let acknowledgement = findView(content, identifier: "operation-summary-acknowledge", as: NSButton.self) {
                acknowledgement.performClick(nil)
                return
            }
        }
    }
    private func runInteractiveRenameSmoke() async throws {
        guard let mainWindow = application.windows.first(where: { $0.title == "WS Commander" }),
              let pane = appDelegate.leftPane, let other = appDelegate.rightPane,
              let table = findView(pane.view, identifier: "left-pane-table", as: CommanderTableView.self),
              let readGate = renameTransferGate else {
            throw smokeFailure("The rename fixture's pane and table were unavailable.")
        }
        let files = FileManager.default
        let payload = Data("interactive rename fixture".utf8)
        let app = appDelegate
        defer { readGate.open() }
        func wait(_ description: String, until condition: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(6)
            while !condition(), Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
            guard condition() else { throw smokeFailure("Timed out waiting for \(description).") }
        }
        func button(_ identifier: String, in window: NSWindow?) -> NSButton? {
            window?.contentView.flatMap { findView($0, identifier: identifier, as: NSButton.self) }
        }
        func field(_ identifier: String) -> NSTextField? {
            mainWindow.attachedSheet?.contentView.flatMap { findView($0, identifier: identifier, as: NSTextField.self) }
        }
        func containsText(_ text: String, in view: NSView) -> Bool {
            (view as? NSTextField)?.stringValue.contains(text) == true
                || view.subviews.contains { containsText(text, in: $0) }
        }
        func openRename(_ name: String, shift: Bool) async throws -> NSTextField {
            try await wait("\(name) to be listed") { !pane.isListingInProgress && pane.displayedEntries.contains { $0.name == name } }
            pane.onActivate?()
            guard pane.selectEntries(named: [name]).isEmpty,
                  pane.selectedEntries.map(\.name) == [name] else { throw smokeFailure("Could not select \(name).") }
            let event = functionMenuEvent(shift ? "\u{F709}" : "\u{F705}", keyCode: shift ? 97 : 120,
                                          modifiers: shift ? [.shift, .function] : [.function], window: mainWindow)
            if pane.viewMode == .brief && !pane.isBranchViewActive,
               let collection = findView(pane.view, identifier: "pane-left-collection-view", as: NSCollectionView.self) {
                collection.keyDown(with: event)
            } else {
                table.keyDown(with: event)
            }
            try await wait("the native rename sheet for \(name)") { field("transfer-destination-field") != nil }
            guard let editor = field("transfer-destination-field"), editor.stringValue == name,
                  editor.currentEditor()?.selectedRange == TransferDestinationResolver.editableNameRange(name, isDirectory: false) else {
                throw smokeFailure("Rename did not prefill and select the base name of \(name).")
            }
            return editor
        }
        func confirm(_ field: NSTextField, with name: String) throws {
            guard let apply = button("transfer-destination-confirm", in: mainWindow.attachedSheet) else {
                throw smokeFailure("The rename confirmation was unavailable.")
            }
            field.stringValue = name
            apply.performClick(nil)
        }
        func acknowledgeRename(containing expected: String) async throws {
            try await wait("rename result containing \(expected)") { button("operation-summary-acknowledge", in: mainWindow.attachedSheet) != nil }
            guard let content = mainWindow.attachedSheet?.contentView,
                  containsText(expected, in: content) else {
                throw smokeFailure("Rename result did not contain “\(expected)”.")
            }
            button("operation-summary-acknowledge", in: mainWindow.attachedSheet)?.performClick(nil)
            try await wait("the rename result to close") { mainWindow.attachedSheet == nil }
        }
        func rename(_ name: String, to newName: String, shift: Bool) async throws {
            try confirm(try await openRename(name, shift: shift), with: newName)
        }
        func navigate(_ location: PaneLocation) async throws {
            pane.goToLocation(location)
            try await wait("the origin pane to display \(location)") { pane.navigation.location == location && !pane.isListingInProgress }
        }
        appDelegate.operationPresenter.toggleOperations(in: mainWindow)
        let panel = application.windows.first { $0.title == "Operations" }
        defer { panel?.orderOut(nil) }
        guard let pause = button("operation-queue-pause", in: panel),
              let resume = button("operation-queue-resume", in: panel),
              let queue = panel?.contentView.flatMap({ findView($0, identifier: "operation-queue-table", as: NSTableView.self) }),
              let completedQueue = panel?.contentView.flatMap({ findView($0, identifier: "operation-completed-table", as: NSTableView.self) }) else {
            throw smokeFailure("The transfer queue controls were unavailable.")
        }
        pause.performClick(nil)
        let transferSource = rightPath.appendingPathComponent("right-marker.txt")
        let transferOutput = targetPath.appendingPathComponent(transferSource.lastPathComponent)
        app.run(.copy([.local(transferSource)], to: .local(targetPath)), presentsSummary: false)
        let generation = appDelegate.operationTerminalSnapshot.generation
        _ = try app.settingsCoordinator.update(.setKeyboardPreset(.macOSStandard))
        pane.setViewMode(.brief)
        try await rename("left-marker.txt", to: "marker-f2.txt", shift: false)
        try await acknowledgeRename(containing: "left-marker.txt — Completed")
        guard (try? Data(contentsOf: leftPath.appendingPathComponent("marker-f2.txt"))) == Data("left fixture".utf8),
              !files.fileExists(atPath: leftPath.appendingPathComponent("left-marker.txt").path) else {
            throw smokeFailure("F2 in macOS Standard / Brief did not rename the local file.")
        }
        print("SMOKE ASSERT PASS: macOS Standard F2 used the native Brief responder while unrelated Copy stayed paused")

        _ = try app.settingsCoordinator.update(.setKeyboardPreset(.totalCommander))
        pane.setViewMode(.full)
        let nested = leftPath.appendingPathComponent("z-branch", isDirectory: true)
        try files.createDirectory(at: nested, withIntermediateDirectories: false)
        let old = nested.appendingPathComponent("branch.Å.txt")
        let new = nested.appendingPathComponent("new-branch.txt")
        let duplicate = leftPath.appendingPathComponent(new.lastPathComponent)
        try payload.write(to: old)
        try Data("other folder".utf8).write(to: duplicate)
        pane.toggleBranchView(selectedOnly: false)
        try await rename(old.lastPathComponent, to: old.lastPathComponent, shift: true)
        try await wait("the unchanged name sheet to close") { mainWindow.attachedSheet == nil }
        guard try Data(contentsOf: old) == payload, queue.numberOfRows == 1,
              !files.fileExists(atPath: leftPath.appendingPathComponent(old.lastPathComponent).path) else {
            throw smokeFailure("Confirming an unchanged name moved a nested Branch View item.")
        }
        let branchField = try await openRename(old.lastPathComponent, shift: true)
        for invalid in ["/new-branch.txt", "../new-branch.txt", "another/new-branch.txt", ".."] {
            try confirm(branchField, with: invalid)
            guard let error = field("transfer-destination-error"), !error.isHidden else {
                throw smokeFailure("The rename sheet accepted a path: \(invalid).")
            }
        }
        try confirm(branchField, with: new.lastPathComponent)
        try await acknowledgeRename(containing: "branch.Å.txt — Completed")
        try await wait("the renamed branch entry to be selected by path") {
            pane.isBranchViewActive && !pane.canCancelBranchListing
                && pane.selectedEntries.map(\.id) == [.local(new.standardizedFileURL.path)]
        }
        guard pane.navigation.location.localStandardizedURL == leftPath.standardizedFileURL,
              (try? Data(contentsOf: new)) == payload, !files.fileExists(atPath: old.path),
              (try? Data(contentsOf: duplicate)) == Data("other folder".utf8) else {
            throw smokeFailure("Shift+F6 moved the nested branch item or selected/changed the same name in another folder.")
        }
        print("SMOKE ASSERT PASS: Total Commander Shift+F6 rejected paths, retained Branch View, and selected the renamed nested file by path")
        pane.toggleBranchView(selectedOnly: false)

        let sourceChanged = leftPath.appendingPathComponent("changed-in-sheet.txt")
        try payload.write(to: sourceChanged)
        pane.refresh()
        let changedField = try await openRename(sourceChanged.lastPathComponent, shift: false)
        let replacement = Data("replacement while sheet is open".utf8)
        try replacement.write(to: sourceChanged, options: .atomic)
        try confirm(changedField, with: "must-stay-missing.txt")
        try await acknowledgeRename(containing: String(localized: "The item changed while the rename was open. Select it again to rename it."))
        guard try Data(contentsOf: sourceChanged) == replacement,
              !files.fileExists(atPath: leftPath.appendingPathComponent("must-stay-missing.txt").path) else {
            throw smokeFailure("Rename moved a replacement that arrived while the name sheet was open.")
        }

        let servedRename = remoteRoot.appendingPathComponent("sftp-old.txt")
        let servedNew = remoteRoot.appendingPathComponent("sftp-new.txt")
        let servedCopy = remoteRoot.appendingPathComponent("blocked-sftp.txt")
        for path in [servedRename, servedCopy] { try payload.write(to: path) }
        let sftp = PaneLocation.remote(profileID: remoteProfile.id, path: remoteRoot.path)
        try await pane.router.remote.connect(profileID: remoteProfile.id)
        try await navigate(sftp)
        _ = try app.settingsCoordinator.update(.setKeyboardPreset(.macOSStandard))
        try await rename(servedRename.lastPathComponent, to: servedNew.lastPathComponent, shift: true)
        try await acknowledgeRename(containing: "sftp-old.txt — Completed")
        guard (try? Data(contentsOf: servedNew)) == payload, !files.fileExists(atPath: servedRename.path),
              !files.fileExists(atPath: transferOutput.path), queue.numberOfRows == 1,
              appDelegate.operationTerminalSnapshot.generation == generation else {
            throw smokeFailure("A rename used the transfer list or resumed the paused copy.")
        }
        print("SMOKE ASSERT PASS: SFTP rename used RENAME while the unrelated copy remained queued")
        resume.performClick(nil)
        try await wait("the resumed transfer and its refresh to finish") {
            !app.operationPresenter.hasPendingOperations && !pane.isListingInProgress
        }

        // Keep the real app's SFTP client in a download at its first READ packet.
        app.run(.copy([.remote(profileID: remoteProfile.id, path: servedCopy.path)], to: .local(targetPath)), presentsSummary: false)
        try await wait("the SFTP download to reach READ") { readGate.hasWaiter }
        try await rename(servedNew.lastPathComponent, to: "remote-while-busy.txt", shift: false)
        try await acknowledgeRename(containing: String(localized: "The remote connection is busy. Finish or cancel its current operation and try again."))
        guard (try? Data(contentsOf: servedNew)) == payload else { throw smokeFailure("Rename changed the busy SFTP profile.") }

        try await navigate(.local(leftPath))
        try await rename("marker-f2.txt", to: "while-sftp-reads.txt", shift: true)
        try await acknowledgeRename(containing: "marker-f2.txt — Completed")
        guard files.fileExists(atPath: leftPath.appendingPathComponent("while-sftp-reads.txt").path) else {
            throw smokeFailure("A disjoint local rename waited for the SFTP download.")
        }
        try await navigate(.local(targetPath))
        try await rename("target-marker.txt", to: "while-target-busy.txt", shift: false)
        try await acknowledgeRename(containing: String(localized: "An active file operation uses this item or its destination. Finish or cancel that operation and try again."))
        guard files.fileExists(atPath: targetPath.appendingPathComponent("target-marker.txt").path),
              !files.fileExists(atPath: targetPath.appendingPathComponent("while-target-busy.txt").path) else {
            throw smokeFailure("The rename mutated the running transfer's destination tree.")
        }
        print("SMOKE ASSERT PASS: blocked SFTP refused its busy session and overlapping local destination, while disjoint local rename completed")

        let ftpID = "smoke-rename-ftp"
        let ftp = PaneLocation.remote(profileID: ftpID, path: "/folder")
        try await pane.router.remote.connect(profileID: ftpID)
        try await navigate(ftp)
        let ftpField = try await openRename("ftp-old.txt", shift: false)
        try confirm(ftpField, with: "..\\ftp-taken.txt")
        guard let error = field("transfer-destination-error"), !error.isHidden else {
            throw smokeFailure("The FTP rename sheet accepted a path with a backslash.")
        }
        try confirm(ftpField, with: "ftp-taken.txt")
        try await wait("the FTP name conflict") { button("operation-conflict-skip", in: mainWindow.attachedSheet) != nil }
        guard button("operation-conflict-overwrite", in: mainWindow.attachedSheet) == nil else {
            throw smokeFailure("FTP offered to overwrite a known occupied name.")
        }
        button("operation-conflict-skip", in: mainWindow.attachedSheet)?.performClick(nil)
        try await acknowledgeRename(containing: "ftp-old.txt — Skipped")
        try await rename("ftp-old.txt", to: "ftp-new.txt", shift: true)
        try await wait("the FTP unconfirmed-name warning") { button("operation-unconfirmed-name-continue", in: mainWindow.attachedSheet) != nil }
        let otherSelection = other.selectedEntries.map(\.id)
        other.onActivate?()
        button("operation-unconfirmed-name-continue", in: mainWindow.attachedSheet)?.performClick(nil)
        try await acknowledgeRename(containing: "ftp-old.txt — Completed")
        try await wait("FTP rename to select the new name in the origin pane") {
            pane.selectedEntries.map(\.id) == [.remote(ftpID, "/folder/ftp-new.txt")]
        }
        guard pane.navigation.location == ftp, other.selectedEntries.map(\.id) == otherSelection,
              !pane.displayedEntries.contains(where: { $0.name == "ftp-old.txt" }),
              pane.displayedEntries.contains(where: { $0.name == "ftp-taken.txt" }),
              (queue.numberOfRows + completedQueue.numberOfRows) == 2,
              readGate.hasWaiter else { throw smokeFailure("FTP rename damaged another item, used the queue, or followed the active pane.") }
        print("SMOKE ASSERT PASS: FTP conflict and warning were preserved, and a different active pane did not take the selection")
        readGate.open()
        try await wait("the blocked SFTP transfer to finish") { !self.appDelegate.operationPresenter.hasPendingOperations }
        guard try Data(contentsOf: targetPath.appendingPathComponent(servedCopy.lastPathComponent)) == payload else {
            throw smokeFailure("The disjoint renames changed the downloaded bytes.")
        }
        try await navigate(.local(leftPath))

        // A transfer submitted during a conflicting rename must also honor the reservation.
        let renameSource = leftPath.appendingPathComponent("while-sftp-reads.txt")
        let reservedCopy = targetPath.appendingPathComponent(renameSource.lastPathComponent)
        try await rename(renameSource.lastPathComponent, to: "new-branch.txt", shift: false)
        try await wait("the local name conflict") { button("operation-conflict-skip", in: mainWindow.attachedSheet) != nil }
        app.run(.copy([.local(renameSource)], to: .local(targetPath)), presentsSummary: false)
        let overlappingRow = queue.numberOfRows - 1
        try await Task.sleep(nanoseconds: 300_000_000)
        guard (queue.view(atColumn: 1, row: overlappingRow, makeIfNecessary: true) as? NSTextField)?.stringValue == String(localized: "Queued"),
              !files.fileExists(atPath: reservedCopy.path) else {
            throw smokeFailure("Copy started over a source with a rename decision pending.")
        }
        button("operation-conflict-skip", in: mainWindow.attachedSheet)?.performClick(nil)
        try await acknowledgeRename(containing: "while-sftp-reads.txt — Skipped")
        try await wait("the newly admitted transfer to finish") { !app.operationPresenter.hasPendingOperations }
        guard try Data(contentsOf: reservedCopy) == Data("left fixture".utf8),
              try Data(contentsOf: duplicate) == Data("other folder".utf8) else {
            throw smokeFailure("An overlapping copy did not resume, or Skip changed an existing file.")
        }
        print("SMOKE ASSERT PASS: a new overlapping transfer stayed queued until the rename decision finished")

        let readOnly = leftPath.appendingPathComponent("rename-read-only", isDirectory: true)
        try files.createDirectory(at: readOnly, withIntermediateDirectories: false)
        let protectedFile = readOnly.appendingPathComponent("no-write.txt")
        try payload.write(to: protectedFile)
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnly.path)
        defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: readOnly.path) }
        try await navigate(.local(readOnly))
        try await rename(protectedFile.lastPathComponent, to: "forbidden.txt", shift: true)
        try await acknowledgeRename(containing: "no-write.txt — Failed")
        guard try Data(contentsOf: protectedFile) == payload,
              !files.fileExists(atPath: readOnly.appendingPathComponent("forbidden.txt").path) else {
            throw smokeFailure("Rename bypassed the mounted/local filesystem permission check.")
        }
        print("SMOKE ASSERT PASS: an unwritable local directory refused rename and kept the bytes")
        try await navigate(.local(leftPath))

        // The inactive search pane must follow the renamed source, never the
        // displaced destination's mark. Exercise the real rename and clipboard routes.
        for reverse in [false, true] {
            for markWinner in [false, true] {
                let tag = "\(reverse)-\(markWinner)"
                let a = leftPath.appendingPathComponent("source-\(tag).txt")
                let b = leftPath.appendingPathComponent("overwritten-\(tag).txt")
                let c = targetPath.appendingPathComponent("survivor-\(tag).txt")
                try payload.write(to: a)
                try Data("discard".utf8).write(to: b)
                try Data("keep".utf8).write(to: c)
                pane.refresh()
                let feed = SearchPaneResults(query: "*", roots: [leftPath, targetPath], urls: reverse ? [b, a, c] : [a, b, c])
                guard other.showSearchResults(feed) else { throw smokeFailure("Could not feed the inactive pane.") }
                try await wait("the three search hits") { !other.isListingInProgress && other.displayedEntries.count == 3 }
                let marked = markWinner ? a : b
                other.markEntries(named: [marked.lastPathComponent, c.lastPathComponent])
                try await wait("the two original marks") {
                    Set(other.markedEntries.map(\.id)) == [.local(marked.path), .local(c.path)]
                }
                try await rename(a.lastPathComponent, to: b.lastPathComponent, shift: false)
                try await wait("the overwrite conflict") { button("operation-conflict-overwrite", in: mainWindow.attachedSheet) != nil }
                button("operation-conflict-overwrite", in: mainWindow.attachedSheet)?.performClick(nil)
                try await acknowledgeRename(containing: "\(a.lastPathComponent) — Completed")
                try await wait("the inactive search pane to refresh") {
                    !other.isListingInProgress && other.displayedEntries.count == 2
                }
                let expected = Set(markWinner ? [b.path, c.path] : [c.path])
                other.onActivate?()
                guard Set(other.markedEntries.map(\.id)) == Set(expected.map(PaneEntryID.local)),
                      app.commandDispatcher.invoke("file.copyClipboard"),
                      let copied = NSPasteboard.general.readObjects(forClasses: [NSURL.self],
                          options: [.urlReadingFileURLsOnly: true]) as? [URL],
                      Set(copied.map(\.path)) == expected, try Data(contentsOf: b) == payload else {
                    throw smokeFailure("Overwrite transferred a displaced mark or lost a surviving mark (\(tag)).")
                }
            }
        }
        print("SMOKE ASSERT PASS: search marks and clipboard followed overwrite winners in both row orders")

        // Deliver an overwrite while the listing has committed but the pane is
        // still placing its cursor. This needs no timing assumptions or test hooks.
        let first = leftPath.appendingPathComponent("pending-first.txt")
        let replaced = leftPath.appendingPathComponent("pending-replaced.txt")
        let survivor = targetPath.appendingPathComponent("pending-survivor.txt")
        for url in [first, replaced, survivor] { try Data(url.lastPathComponent.utf8).write(to: url) }
        let pending = SearchPaneResults(query: "*", roots: [leftPath, targetPath], urls: [first, replaced, survivor])
        guard other.showSearchResults(pending) else { throw smokeFailure("Missing pending results.") }
        try await wait("the pending rename fixture") { !other.isListingInProgress && other.displayedEntries.count == 3 }
        other.markEntries(named: [replaced.lastPathComponent, survivor.lastPathComponent])
        let previous = other.onCursorChanged
        defer { other.onCursorChanged = previous }
        var delivered = false
        other.onCursorChanged = {
            previous?()
            guard !delivered, other.isListingInProgress, other.cursorEntry?.id == .local(survivor.path),
                  Darwin.rename(first.path, replaced.path) == 0 else { return }
            delivered = true
            other.recordSearchRenames([first.path: replaced])
        }
        other.refreshAfterRename(selecting: .local(survivor))
        try await wait("the listing after a concurrent rename") { delivered && !other.isListingInProgress }
        guard Set(other.displayedEntries.map(\.id)) == [.local(replaced.path), .local(survivor.path)],
              other.markedEntries.map(\.id) == [.local(survivor.path)] else {
            throw smokeFailure("A pending listing published stale rows or marks after an overwrite.")
        }
        print("SMOKE ASSERT PASS: a rename during publication invalidated the previous search rows and marks")
    }

    private func runTransferDestinationSmoke() async throws {
        guard let mainWindow = application.windows.first(where: { $0.title == "WS Commander" }),
              let content = mainWindow.contentView,
              let leftPane = appDelegate.leftPane,
              let table = findView(content, identifier: "left-pane-table", as: CommanderTableView.self) else {
            throw smokeFailure("Main window, left pane, or file table was unavailable.")
        }
        let source = leftPath.appendingPathComponent("destination-source.txt")
        let payload = Data("transfer destination payload".utf8)
        try payload.write(to: source)
        func wait(_ description: String, timeout: TimeInterval = 15, _ condition: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline && !condition() {
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            guard condition() else { throw smokeFailure("Timed out waiting for \(description).") }
        }
        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
        func select(_ name: String) async throws {
            leftPane.refresh()
            try await wait("\(name) to appear in the left pane") {
                !leftPane.isListingInProgress && leftPane.listingSnapshot.entries.contains { $0.name == name }
            }
            leftPane.onActivate?()
            guard leftPane.selectEntries(named: [name]).isEmpty,
                  leftPane.selectedEntries.map(\.name) == [name] else {
                throw smokeFailure("Could not select \(name) in the left pane.")
            }
        }
        func sheetText(_ view: NSView?) -> [String] {
            guard let view else { return [] }
            let own = (view as? NSTextField).map { [$0.stringValue] } ?? []
            return own + view.subviews.flatMap(sheetText)
        }
        func openSheet(keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) async throws -> NSWindow {
            table.keyDown(with: functionEvent(keyCode, modifiers: modifiers, window: mainWindow))
            let sheetDetails = { "sheet=\(mainWindow.attachedSheet.map { String(describing: type(of: $0)) } ?? "none"), sheetText=\(sheetText(mainWindow.attachedSheet?.contentView)), selected=\(leftPane.selectedEntries.map(\.name)), status=\(leftPane.currentStatusText), windows=\(self.application.windows.map { "\(type(of: $0)):\($0.isVisible):\($0.sheetParent != nil)" }), firstResponder=\(String(describing: mainWindow.firstResponder))" }
            try await wait("the transfer destination sheet after key code \(keyCode) (\(sheetDetails()))") {
                mainWindow.attachedSheet?.contentView.flatMap {
                    findView($0, identifier: "transfer-destination-field", as: NSTextField.self)
                } != nil
            }
            return mainWindow.attachedSheet!
        }
        func control<T: NSView>(_ sheet: NSWindow, _ identifier: String, as type: T.Type) throws -> T {
            guard let view = sheet.contentView.flatMap({ findView($0, identifier: identifier, as: type) }) else {
                throw smokeFailure("The transfer destination sheet is missing \(identifier).")
            }
            return view
        }
        func press(_ key: String, keyCode: UInt16, in sheet: NSWindow) throws {
            let event = functionMenuEvent(key, keyCode: keyCode, modifiers: [], window: sheet)
            guard sheet.performKeyEquivalent(with: event) else {
                throw smokeFailure("The transfer destination sheet did not handle key code \(keyCode).")
            }
        }
        func waitForSheetToClose() async throws {
            try await wait("the transfer destination sheet to close") {
                mainWindow.attachedSheet?.contentView.flatMap {
                    findView($0, identifier: "transfer-destination-field", as: NSTextField.self)
                } == nil
            }
        }
        func acknowledgeSummary(after generation: UInt64?, expecting line: String,
                                headline: String = "Operation complete") async throws {
            func acknowledge() -> NSButton? {
                mainWindow.attachedSheet?.contentView.flatMap {
                    findView($0, identifier: "operation-summary-acknowledge", as: NSButton.self)
                }
            }
            try await wait("the operation summary showing \(line)") {
                (generation.map { self.appDelegate.operationTerminalSnapshot.generation > $0 } ?? true) && acknowledge() != nil
            }
            let text = sheetText(mainWindow.attachedSheet?.contentView)
            guard text.contains(headline), text.joined(separator: "\n").contains(line) else {
                throw smokeFailure("Expected a “\(headline)” summary with \(line); got \(text).")
            }
            acknowledge()?.performClick(nil)
            try await wait("the operation summary to close") { mainWindow.attachedSheet == nil }
        }
        var terminalGeneration: UInt64 { appDelegate.operationTerminalSnapshot.generation }

        // F5 prefills the other pane; a relative new name copies within the source folder.
        try await select(source.lastPathComponent)
        var sheet = try await openSheet(keyCode: 96)
        let field = try control(sheet, "transfer-destination-field", as: NSTextField.self)
        guard field.stringValue == rightPath.path + "/" else {
            throw smokeFailure("F5 prefilled \(field.stringValue) instead of the other pane folder.")
        }
        field.stringValue = "destination-copy.txt"
        var generation = terminalGeneration
        try control(sheet, "transfer-destination-confirm", as: NSButton.self).performClick(nil)
        try await waitForSheetToClose()
        let copy = leftPath.appendingPathComponent("destination-copy.txt")
        try await acknowledgeSummary(after: generation, expecting: "\(source.lastPathComponent) — Completed")
        guard (try? Data(contentsOf: copy)) == payload, exists(source) else {
            throw smokeFailure("F5 did not copy \(source.lastPathComponent) to destination-copy.txt in its own folder.")
        }
        print("SMOKE ASSERT PASS: F5 copied a file under a new name in its own folder")

        // An invalid destination keeps the sheet open with an error; Escape then cancels without changes.
        try await select(source.lastPathComponent)
        sheet = try await openSheet(keyCode: 96)
        try control(sheet, "transfer-destination-field", as: NSTextField.self).stringValue = String(repeating: "n", count: 256)
        try control(sheet, "transfer-destination-confirm", as: NSButton.self).performClick(nil)
        guard mainWindow.attachedSheet === sheet,
              !(try control(sheet, "transfer-destination-error", as: NSTextField.self)).isHidden else {
            throw smokeFailure("An overlong name did not keep the sheet open with an error.")
        }
        print("SMOKE ASSERT PASS: an overlong name is rejected while the sheet stays open")
        try control(sheet, "transfer-destination-field", as: NSTextField.self).stringValue = "missing-folder/"
        try control(sheet, "transfer-destination-confirm", as: NSButton.self).performClick(nil)
        let error = try control(sheet, "transfer-destination-error", as: NSTextField.self)
        guard mainWindow.attachedSheet === sheet, !error.isHidden, !error.stringValue.isEmpty else {
            throw smokeFailure("An invalid destination did not keep the sheet open with an error.")
        }
        let beforeCancel = try FileManager.default.contentsOfDirectory(atPath: leftPath.path).sorted()
        try press("\u{1b}", keyCode: 53, in: sheet)
        try await waitForSheetToClose()
        try await Task.sleep(nanoseconds: 300_000_000)
        guard try FileManager.default.contentsOfDirectory(atPath: leftPath.path).sorted() == beforeCancel,
              try FileManager.default.contentsOfDirectory(atPath: rightPath.path).contains(source.lastPathComponent) == false else {
            throw smokeFailure("Escape on the transfer destination sheet changed the filesystem.")
        }
        print("SMOKE ASSERT PASS: invalid destination reported in place; Escape cancelled with no change")

        // Shift+F6 renames in place with the base name selected; Return confirms.
        try await select(copy.lastPathComponent)
        sheet = try await openSheet(keyCode: 97, modifiers: [.shift])
        let renameField = try control(sheet, "transfer-destination-field", as: NSTextField.self)
        let selected = renameField.currentEditor()?.selectedRange
        guard renameField.stringValue == copy.lastPathComponent,
              selected == NSRange(location: 0, length: ("destination-copy" as NSString).length) else {
            throw smokeFailure("Shift+F6 prefilled \(renameField.stringValue) with selection \(String(describing: selected)).")
        }
        // Return during an input-method composition commits it and keeps the sheet open, whether the key
        // reaches the field editor directly or through the sheet window's event dispatch.
        guard let imeEditor = renameField.currentEditor() as? NSTextView else {
            throw smokeFailure("The rename field is not being edited.")
        }
        for route in ["field editor", "window"] {
            imeEditor.setMarkedText("\u{3042}", selectedRange: NSRange(location: 1, length: 0),
                                    replacementRange: NSRange(location: NSNotFound, length: 0))
            guard imeEditor.hasMarkedText() else { throw smokeFailure("Could not start an input-method composition.") }
            let returnKey = functionMenuEvent("\r", keyCode: 36, modifiers: [], window: sheet)
            if route == "window" { sheet.sendEvent(returnKey) } else { imeEditor.keyDown(with: returnKey) }
            try await Task.sleep(nanoseconds: 300_000_000)
            guard mainWindow.attachedSheet === sheet, !imeEditor.hasMarkedText(),
                  imeEditor.string.contains("\u{3042}"), exists(copy) else {
                throw smokeFailure("Return during a composition via the \(route) submitted or did not commit the composition (sheet open: \(mainWindow.attachedSheet === sheet), marked: \(imeEditor.hasMarkedText()), text: \(imeEditor.string)).")
            }
        }
        print("SMOKE ASSERT PASS: Return during an input-method composition commits it without confirming")
        renameField.stringValue = "destination-renamed.txt"
        guard let editor = renameField.currentEditor() else { throw smokeFailure("The rename field is not being edited.") }
        editor.keyDown(with: functionMenuEvent("\r", keyCode: 36, modifiers: [], window: sheet))
        try await waitForSheetToClose()
        let renamed = leftPath.appendingPathComponent("destination-renamed.txt")
        try await acknowledgeSummary(after: nil, expecting: "\(copy.lastPathComponent) — Completed")
        guard exists(renamed), !exists(copy) else {
            throw smokeFailure("Shift+F6 did not rename \(copy.lastPathComponent) to \(renamed.lastPathComponent).")
        }
        print("SMOKE ASSERT PASS: Shift+F6 renamed in place with the base name selected")

        // Renaming onto an existing name asks first; Skip leaves both files untouched.
        let occupied = leftPath.appendingPathComponent("destination-occupied.txt")
        let occupiedPayload = Data("occupied".utf8)
        try occupiedPayload.write(to: occupied)
        try await select(renamed.lastPathComponent)
        sheet = try await openSheet(keyCode: 97, modifiers: [.shift])
        try control(sheet, "transfer-destination-field", as: NSTextField.self).stringValue = occupied.lastPathComponent
        try control(sheet, "transfer-destination-confirm", as: NSButton.self).performClick(nil)
        try await wait("the rename conflict sheet") {
            mainWindow.attachedSheet?.contentView.flatMap {
                findView($0, identifier: "operation-conflict-skip", as: NSButton.self)
            } != nil
        }
        guard let skip = mainWindow.attachedSheet?.contentView.flatMap({
            findView($0, identifier: "operation-conflict-skip", as: NSButton.self)
        }) else { throw smokeFailure("The rename conflict sheet has no Skip button.") }
        skip.performClick(nil)
        try await acknowledgeSummary(after: nil, expecting: "\(renamed.lastPathComponent) — Skipped")
        guard (try? Data(contentsOf: occupied)) == occupiedPayload, (try? Data(contentsOf: renamed)) == payload else {
            throw smokeFailure("Renaming onto an existing name changed a file without a conflict decision.")
        }
        print("SMOKE ASSERT PASS: renaming onto an existing name asked first and Skip kept both files")

        // F2 of a folder onto an existing folder asks too, offers no Overwrite, and never merges the two.
        let renameFolder = leftPath.appendingPathComponent("destination-folder-a", isDirectory: true)
        let occupiedFolder = leftPath.appendingPathComponent("destination-folder-b", isDirectory: true)
        for (folder, child) in [(renameFolder, "a.txt"), (occupiedFolder, "b.txt")] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try Data(child.utf8).write(to: folder.appendingPathComponent(child))
        }
        func conflictButton(_ identifier: String) -> NSButton? {
            mainWindow.attachedSheet?.contentView.flatMap { findView($0, identifier: identifier, as: NSButton.self) }
        }
        try await select(renameFolder.lastPathComponent)
        sheet = try await openSheet(keyCode: 120)
        let nameField = try control(sheet, "transfer-destination-field", as: NSTextField.self)
        let confirmName = try control(sheet, "transfer-destination-confirm", as: NSButton.self)
        nameField.stringValue = occupiedFolder.lastPathComponent
        confirmName.performClick(nil)
        try await wait("the folder rename conflict sheet") { conflictButton("operation-conflict-skip") != nil }
        guard conflictButton("operation-conflict-overwrite") == nil, conflictButton("operation-conflict-overwrite-older") == nil,
              conflictButton("operation-conflict-keep-both") != nil, let skipFolder = conflictButton("operation-conflict-skip") else {
            throw smokeFailure("Renaming a folder onto an existing folder offered Overwrite, or no Keep Both: \(sheetText(mainWindow.attachedSheet?.contentView)).")
        }
        skipFolder.performClick(nil)
        try await acknowledgeSummary(after: nil, expecting: "\(renameFolder.lastPathComponent) — Skipped")
        guard (try? FileManager.default.contentsOfDirectory(atPath: renameFolder.path)) == ["a.txt"],
              (try? FileManager.default.contentsOfDirectory(atPath: occupiedFolder.path)) == ["b.txt"] else {
            throw smokeFailure("Renaming a folder onto an existing folder merged or changed the folders.")
        }
        print("SMOKE ASSERT PASS: F2 of a folder onto an existing folder asked without Overwrite and Skip kept the folders apart")

        // F6 to an edited path moves into the other pane under a new name.
        try await select(renamed.lastPathComponent)
        sheet = try await openSheet(keyCode: 97)
        let moveField = try control(sheet, "transfer-destination-field", as: NSTextField.self)
        guard moveField.stringValue == rightPath.path + "/" else {
            throw smokeFailure("F6 prefilled \(moveField.stringValue) instead of the other pane folder.")
        }
        let moved = rightPath.appendingPathComponent("destination-moved.txt")
        moveField.stringValue = moved.path
        generation = terminalGeneration
        try control(sheet, "transfer-destination-confirm", as: NSButton.self).performClick(nil)
        try await waitForSheetToClose()
        try await acknowledgeSummary(after: generation, expecting: "\(renamed.lastPathComponent) — Completed")
        guard (try? Data(contentsOf: moved)) == payload, !exists(renamed) else {
            throw smokeFailure("F6 did not move \(renamed.lastPathComponent) to \(moved.path).")
        }
        print("SMOKE ASSERT PASS: F6 moved a file into the other pane under a new name")

        let editedFolder = rightPath.appendingPathComponent("direct-edited", isDirectory: true)
        try FileManager.default.createDirectory(at: editedFolder, withIntermediateDirectories: false)
        try await select(source.lastPathComponent)
        sheet = try await openSheet(keyCode: 96)
        let editedField = try control(sheet, "transfer-destination-field", as: NSTextField.self)
        editedField.stringValue = editedFolder.path + "/"
        guard let editedFieldEditor = editedField.currentEditor() else {
            throw smokeFailure("The F5 destination field is not being edited.")
        }
        generation = terminalGeneration
        editedFieldEditor.keyDown(with: functionMenuEvent("\r", keyCode: 36, modifiers: [], window: sheet))
        try await acknowledgeSummary(after: generation, expecting: editedFolder.path, headline: "Direct Copy complete")
        let workerPayload = Data("Direct Copy fixture".utf8)
        let editedOutput = editedFolder.appendingPathComponent(source.lastPathComponent)
        let oppositeOutput = rightPath.appendingPathComponent(source.lastPathComponent)
        guard try Data(contentsOf: editedOutput) == workerPayload, !exists(oppositeOutput) else {
            throw smokeFailure("F5 did not use Direct Copy at the edited folder.")
        }

        try await select(source.lastPathComponent)
        sheet = try await openSheet(keyCode: 96)
        let namedOutput = editedFolder.appendingPathComponent("unsupported-new-name.txt")
        try control(sheet, "transfer-destination-field", as: NSTextField.self).stringValue = namedOutput.path
        generation = terminalGeneration
        try control(sheet, "transfer-destination-confirm", as: NSButton.self).performClick(nil)
        try await acknowledgeSummary(after: generation, expecting: "Direct Copy keeps the original name", headline: "Direct Copy failed")
        guard !exists(namedOutput) else { throw smokeFailure("A named copy on a matched route fell back to a local copy.") }

        try setTransferSmokeConfirmation(false, app: appDelegate)
        try await select(source.lastPathComponent)
        let helper = appDelegate.directCopyHelper
        appDelegate.directCopyHelper = nil
        generation = terminalGeneration
        table.keyDown(with: functionEvent(96, modifiers: [], window: mainWindow))
        try await acknowledgeSummary(after: generation, expecting: "The bundled Direct Copy helper is missing", headline: "Direct Copy failed")
        guard !exists(oppositeOutput) else { throw smokeFailure("A missing Direct Copy helper fell back to a local copy.") }

        appDelegate.directCopyHelper = helper
        try await select(source.lastPathComponent)
        generation = terminalGeneration
        table.keyDown(with: functionEvent(96, modifiers: [], window: mainWindow))
        try await acknowledgeSummary(after: generation, expecting: rightPath.path, headline: "Direct Copy complete")
        guard try Data(contentsOf: oppositeOutput) == workerPayload else {
            throw smokeFailure("F5 with confirmation disabled did not use Direct Copy.")
        }
        print("SMOKE ASSERT PASS: F5 chose the edited Direct Copy destination, refused a new name and missing helper, and routed with confirmation disabled")

        try FileManager.default.removeItem(at: oppositeOutput)
        try await select(source.lastPathComponent)
        guard let button = findView(content, identifier: "user-command-\(directCopySmokeButtonID.uuidString)", as: NSButton.self) else {
            throw smokeFailure("The configured Direct Copy button was unavailable.")
        }
        generation = terminalGeneration
        button.performClick(nil)
        try await acknowledgeSummary(after: generation, expecting: rightPath.path, headline: "Direct Copy complete")
        guard try Data(contentsOf: oppositeOutput) == workerPayload else {
            throw smokeFailure("The configured button did not use the Direct Copy transfer operation.")
        }
        print("SMOKE ASSERT PASS: the configured Direct Copy button used the shared transfer operation")

        let routeLookup = SmokeAsyncGate()
        let earlierFolder = editedFolder.appendingPathComponent("ordered-first", isDirectory: true)
        let laterFolder = editedFolder.appendingPathComponent("ordered-second", isDirectory: true)
        for folder in [earlierFolder, laterFolder] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        let earlier = PaneOperation.copy([.local(source)], to: .local(earlierFolder))
            .withSettings(.init(verifyCopiesWithChecksum: true))
        let later = PaneOperation.copy([.local(source)], to: .local(laterFolder))
        var preparing = false
        var completionOrder: [UUID] = []
        appDelegate.operationPresenter.runUserTransfer(earlier, action: .queue, in: mainWindow, prepare: { copy in
            preparing = true
            await routeLookup.wait()
            guard copy.settings.verifyCopiesWithChecksum, copy.sources == earlier.sources, copy.destination == earlier.destination else {
                throw self.smokeFailure("The reserved copy changed its submitted settings or endpoints.")
            }
            return copy
        }, onStatus: { _ in }) { report, _, _ in
            if report.succeeded { completionOrder.append(earlier.id) }
        }
        appDelegate.operationPresenter.run(later, in: mainWindow) { report in
            if report.succeeded { completionOrder.append(later.id) }
        }
        defer { routeLookup.open() }
        try await wait("the earlier copy to begin route lookup") { preparing }
        guard completionOrder.isEmpty, !exists(laterFolder.appendingPathComponent(source.lastPathComponent)) else {
            throw smokeFailure("A later transfer passed the reserved submission during route lookup.")
        }
        routeLookup.open()
        try await wait("both sequenced transfers to complete") { completionOrder.count == 2 }
        guard completionOrder == [earlier.id, later.id] else { throw smokeFailure("Transfers completed out of FIFO order.") }
        print("SMOKE ASSERT PASS: asynchronous transfer preparation preserved settings, endpoints and shared queue order")

        let removalLookup = SmokeAsyncGate()
        defer { removalLookup.open() }
        let removedFolder = editedFolder.appendingPathComponent("removed-during-lookup", isDirectory: true)
        try FileManager.default.createDirectory(at: removedFolder, withIntermediateDirectories: false)
        let removed = PaneOperation.copy([.local(source)], to: .local(removedFolder))
        var preparingRemoval = false
        var removedCompleted = false
        appDelegate.operationPresenter.runUserTransfer(removed, action: .queue, in: mainWindow, prepare: { copy in
            preparingRemoval = true
            await removalLookup.wait()
            return copy
        }, onStatus: { _ in }) { _, _, _ in removedCompleted = true }
        try await wait("the removable copy to enter route lookup") { preparingRemoval }
        let removeButton = NSButton()
        removeButton.identifier = NSUserInterfaceItemIdentifier(removed.id.uuidString)
        guard NSApp.sendAction(NSSelectorFromString("removeQueuedOperation:"), to: appDelegate.operationPresenter, from: removeButton) else {
            throw smokeFailure("The queued copy Remove action was unavailable.")
        }
        try await wait("the copy to be removed before route lookup resolves") {
            !appDelegate.operationPresenter.automationOperations.contains { $0.id == removed.id }
        }
        let sentinelFolder = editedFolder.appendingPathComponent("after-removal", isDirectory: true)
        try FileManager.default.createDirectory(at: sentinelFolder, withIntermediateDirectories: false)
        var sentinelCompleted = false
        appDelegate.operationPresenter.run(.copy([.local(source)], to: .local(sentinelFolder)), in: mainWindow) { report in
            sentinelCompleted = report.succeeded
        }
        removalLookup.open()
        try await wait("a later transfer to finish after removal") { sentinelCompleted }
        guard !removedCompleted, !exists(removedFolder.appendingPathComponent(source.lastPathComponent)) else {
            throw smokeFailure("A transfer removed during route lookup still started.")
        }
        print("SMOKE ASSERT PASS: Remove prevented enqueue while Direct Copy route lookup was pending")
    }
    private func runTransferControlsSmoke() async throws {
        let fixtureNames = ["transfer-pane-cancel", "transfer-fifo-one", "transfer-fifo-two", "transfer-row-cancel",
                            "transfer-legacy-a", "transfer-legacy-b", "transfer-legacy-c"]
        for name in fixtureNames {
            let source = rightPath.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
            for index in 0..<64 {
                try Data("fixture-\(name)-\(index)".utf8)
                    .write(to: source.appendingPathComponent(String(format: "part-%04d.bin", index)))
            }
        }
        let slowExecutor = PaneFileOperations(
            local: SlowProgressFileOperations(base: LocalFileOperations(), delay: 0.01, startupDelay: 1.0),
            remote: RemotePaneLocationProvider(profiles: [])
        )
        await appDelegate.operationPresenter.updatePaneExecutor(slowExecutor)
        let rightPane = appDelegate.rightPane!
        if rightPane.navigation.location != .local(rightPath) {
            rightPane.goToLocation(.local(rightPath))
        }
        rightPane.refresh()
        func wait(_ description: String, timeout: TimeInterval = 15,
                  _ condition: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline && !condition() {
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            guard condition() else { throw smokeFailure("Timed out waiting for \(description).") }
        }
        try await wait("transfer fixtures to appear in the right pane") {
            fixtureNames.allSatisfy { name in rightPane.listingSnapshot.entries.contains { $0.name == name } }
        }

        guard let mainWindow = application.windows.first(where: { $0.title == "WS Commander" }) else {
            throw smokeFailure("The main application window was unavailable.")
        }
        guard let showOperations = findMenuItem(title: "Show/Hide Operations", in: application.mainMenu),
              let showAction = showOperations.action,
              application.sendAction(showAction, to: showOperations.target, from: showOperations) else {
            throw smokeFailure("The Operations window command could not be delivered.")
        }
        try await wait("Operations window to become visible") {
            application.windows.contains { $0.title == "Operations" && $0.isVisible }
        }
        guard let operationsWindow = application.windows.first(where: { $0.title == "Operations" && $0.isVisible }),
              let content = operationsWindow.contentView,
              let table = findView(content, identifier: "operation-queue-table", as: NSTableView.self),
              let completedTable = findView(content, identifier: "operation-completed-table", as: NSTableView.self) else {
            throw smokeFailure("The Operations In Progress or Completed table was unavailable.")
        }
        let toolbarIDs = Set((mainWindow.toolbar?.items ?? []).map(\.itemIdentifier.rawValue))
        guard !toolbarIDs.contains("file.copy"), !toolbarIDs.contains("file.move"),
              toolbarIDs.contains("window.showOperations") else {
            throw smokeFailure("Toolbar still contained redundant file.copy/file.move items or lacked window.showOperations: \(toolbarIDs)")
        }
        guard let nameColumn = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == "operation-name" }),
              let progressColumn = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == "operation-progress" }),
              let optionsColumn = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == "operation-options" }) else {
            throw smokeFailure("The Operations table is missing a required column.")
        }
        func row(named name: String) -> Int? {
            (0..<table.numberOfRows).first { index in
                (table.view(atColumn: nameColumn, row: index, makeIfNecessary: true) as? NSTextField)?
                    .stringValue.contains(name) == true
            }
        }
        func completedRow(named name: String) -> Int? {
            (0..<completedTable.numberOfRows).first { index in
                (completedTable.view(atColumn: 0, row: index, makeIfNecessary: true) as? NSTextField)?
                    .stringValue.contains(name) == true
            }
        }
        func rowControl(_ index: Int, _ suffix: String) -> NSButton? {
            guard (0..<table.numberOfRows).contains(index),
                  let stack = table.view(atColumn: optionsColumn, row: index, makeIfNecessary: true) as? NSStackView else { return nil }
            return stack.views.compactMap { $0 as? NSButton }
                .first { $0.identifier?.rawValue.hasSuffix(":\(suffix)") == true }
        }
        func cell(_ column: Int, row index: Int) -> String {
            (table.view(atColumn: column, row: index, makeIfNecessary: true) as? NSTextField)?.stringValue ?? ""
        }
        func completedCell(_ column: Int, row index: Int) -> String {
            (completedTable.view(atColumn: column, row: index, makeIfNecessary: true) as? NSTextField)?.stringValue ?? ""
        }
        func copy(_ name: String) async throws {
            rightPane.onActivate?()
            guard rightPane.selectEntries(named: [name]).isEmpty,
                  rightPane.selectedEntries.contains(where: { $0.name == name }) else {
                throw smokeFailure("Could not select transfer source \(name).")
            }
            appDelegate.copySelection()
            try await wait("the editable destination for \(name)") {
                mainWindow.attachedSheet?.contentView.flatMap {
                    findView($0, identifier: "transfer-destination-queue", as: NSButton.self)
                } != nil
            }
            sendTransferSmokeKey(120, "\u{f705}", to: mainWindow.attachedSheet!)
        }
        func dismissSummaryIfPresent() {
            guard let sheet = mainWindow.attachedSheet, let sheetContent = sheet.contentView,
                  let acknowledge = findView(sheetContent, identifier: "operation-summary-acknowledge", as: NSButton.self) else { return }
            acknowledge.performClick(nil)
        }
        func operationsToolbarIndicator() -> NSProgressIndicator? {
            guard let item = mainWindow.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == "window.showOperations" }),
                  let itemView = item.view else { return nil }
            return findView(itemView, identifier: "toolbar-operations-indicator", as: NSProgressIndicator.self)
        }
        func operationsToolbarButton() -> NSButton? {
            guard let item = mainWindow.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == "window.showOperations" }),
                  let itemView = item.view else { return nil }
            return findView(itemView, identifier: "toolbar-operations-button", as: NSButton.self)
        }

        // A pane-targeted transfer exercises the row controls, live speed, expanding Operations toolbar pill and pane cluster.
        try await copy(fixtureNames[0])
        do {
            try await wait("pane-targeted operation row and live speed", timeout: 60) {
                guard let index = row(named: fixtureNames[0]),
                      let indicator = operationsToolbarIndicator(),
                      let toolbarButton = operationsToolbarButton() else { return false }
                let status = cell(1, row: index)
                let progress = cell(progressColumn, row: index)
                let pause = rowControl(index, "pause")
                let cancel = rowControl(index, "cancel")
                return pause?.isEnabled == true && cancel?.isEnabled == true
                    && status == String(localized: "Running")
                    && progress.contains("/s")
                    && !indicator.isHidden
                    && !toolbarButton.title.isEmpty
                    && toolbarButton.title.contains("/s")
                    && toolbarButton.frame.width >= 176
            }
        } catch {
            let rows = (0..<table.numberOfRows).map { cell(nameColumn, row: $0) }
            let rowIndex = row(named: fixtureNames[0])
            let details = "rows=\(rows), matchingState=\(rowIndex.map { cell(1, row: $0) } ?? "missing"), progress=\(rowIndex.map { cell(progressColumn, row: $0) } ?? "missing"), selected=\(rightPane.selectedEntries.map(\.name)), indicatorHidden=\(operationsToolbarIndicator()?.isHidden.description ?? "missing"), toolbarTitle=\(operationsToolbarButton()?.title ?? "missing")"
            throw smokeFailure("Pane transfer controls never reached running state: \(details); \(error.localizedDescription)")
        }
        guard let firstIndex = row(named: fixtureNames[0]),
              let firstPause = rowControl(firstIndex, "pause"),
              let firstCancel = rowControl(firstIndex, "cancel"),
              let firstProgress = operationsToolbarIndicator(),
              let firstToolbarButton = operationsToolbarButton() else {
            throw smokeFailure("The transfer row or Operations toolbar indicators were unavailable.")
        }
        guard firstPause.isEnabled, firstCancel.isEnabled,
              firstPause.accessibilityIdentifier().contains("-pause"),
              firstCancel.accessibilityIdentifier().contains("-cancel"),
              !firstProgress.isHidden, !firstToolbarButton.title.isEmpty, firstToolbarButton.title.contains("/s"),
              firstToolbarButton.frame.width >= 176 else {
            throw smokeFailure("The transfer row buttons or Operations toolbar progress pill were not active while transferring.")
        }
        print("SMOKE ASSERT PASS: transfer row exposes Pause and Cancel with a live /s rate; Operations toolbar pill shows live % and /s")
        guard let panePause = findView(mainWindow.contentView!, identifier: "pane-left-transfer-pause", as: NSButton.self),
              let paneCancel = findView(mainWindow.contentView!, identifier: "pane-left-transfer-cancel", as: NSButton.self),
              !panePause.isHidden, !paneCancel.isHidden else {
            throw smokeFailure("The destination pane did not expose its transfer controls.")
        }
        firstPause.performClick(nil)
        try await wait("per-row Resume control after Pause") {
            guard let index = row(named: fixtureNames[0]), let button = rowControl(index, "pause") else { return false }
            return button.title == String(localized: "Resume")
        }
        // Connect updates the provider even if another operation is paused. Its row still owns the task.
        await appDelegate.operationPresenter.updatePaneExecutor(slowExecutor)
        rowControl(row(named: fixtureNames[0])!, "pause")?.performClick(nil)
        try await wait("per-row Pause control after Resume") {
            guard let index = row(named: fixtureNames[0]), let button = rowControl(index, "pause") else { return false }
            return button.title == String(localized: "Pause")
        }
        panePause.performClick(nil)
        try await wait("destination-pane Resume label after Pause") {
            panePause.accessibilityLabel() == String(localized: "Resume transfers to this pane")
        }
        panePause.performClick(nil)
        try await wait("destination-pane Pause label after Resume") {
            panePause.accessibilityLabel() == String(localized: "Pause transfers to this pane")
        }
        paneCancel.performClick(nil)
        try await wait("destination-pane cancel to stop the transfer") {
            guard row(named: fixtureNames[0]) == nil,
                  let completedIndex = completedRow(named: fixtureNames[0]) else { return false }
            return completedCell(1, row: completedIndex) == String(localized: "Cancelled")
                && panePause.isHidden && paneCancel.isHidden && firstProgress.isHidden
                && firstToolbarButton.title.isEmpty
                && firstToolbarButton.frame.width <= 40
                && !appDelegate.operationPresenter.hasPendingOperations
        }
        dismissSummaryIfPresent()
        print("SMOKE ASSERT PASS: destination pane Pause/Resume and Cancel stopped its targeted transfer and moved it to Completed")

        // Removing the queued B must leave C's own progress and completion on its row.
        let legacyNames = ["transfer-legacy-a", "transfer-legacy-b", "transfer-legacy-c"]
        func enqueueLegacy(_ name: String) {
            appDelegate.run(.copy(
                sources: [rightPath.appendingPathComponent(name, isDirectory: true)],
                destinationDirectory: leftPath
            ))
        }
        guard let globalPause = findView(content, identifier: "operation-queue-pause", as: NSButton.self),
              let globalResume = findView(content, identifier: "operation-queue-resume", as: NSButton.self) else {
            throw smokeFailure("Aggregate queue Pause/Resume controls were unavailable.")
        }
        globalPause.performClick(nil)
        try await wait("aggregate queue to pause before enqueuing A/B/C") { globalResume.isEnabled }
        enqueueLegacy(legacyNames[0])
        try await wait("legacy transfer A to stay queued under aggregate Pause") {
            guard let index = row(named: legacyNames[0]) else { return false }
            return cell(1, row: index) == String(localized: "Queued")
        }
        // Remove B in the same main-actor turn that shows its row; B's enqueue task cannot begin before
        // this turn ends, so the click must take the drop-before-enqueue path.
        enqueueLegacy(legacyNames[1])
        guard let legacyBIndex = row(named: legacyNames[1]),
              cell(1, row: legacyBIndex) == String(localized: "Queued"),
              let removeLegacyB = rowControl(legacyBIndex, "remove"), removeLegacyB.isEnabled else {
            throw smokeFailure("Queued legacy transfer B did not expose Remove.")
        }
        removeLegacyB.performClick(nil)
        // Only the drop-before-enqueue path removes the row inside the click; removal from the queue is asynchronous.
        guard row(named: legacyNames[1]) == nil else {
            throw smokeFailure("Remove did not drop legacy transfer B before its enqueue.")
        }
        enqueueLegacy(legacyNames[2])
        try await wait("legacy transfer C to queue behind A") {
            guard let index = row(named: legacyNames[2]) else { return false }
            return cell(1, row: index) == String(localized: "Queued")
        }
        globalResume.performClick(nil)
        try await wait("legacy transfer A to complete") {
            guard let index = completedRow(named: legacyNames[0]) else { return false }
            return completedCell(1, row: index) == String(localized: "Completed")
                && FileManager.default.fileExists(atPath: leftPath.appendingPathComponent(legacyNames[0]).path)
        }
        dismissSummaryIfPresent()
        try await wait("legacy transfer C to complete on its own row") {
            guard let index = completedRow(named: legacyNames[2]) else { return false }
            return completedCell(1, row: index) == String(localized: "Completed")
                && FileManager.default.fileExists(atPath: leftPath.appendingPathComponent(legacyNames[2]).path)
        }
        let legacyBOutput = leftPath.appendingPathComponent(legacyNames[1], isDirectory: true)
        guard !FileManager.default.fileExists(atPath: legacyBOutput.path) else {
            throw smokeFailure("Removed legacy transfer B unexpectedly ran.")
        }
        try await wait("legacy transfer summaries to clear") {
            dismissSummaryIfPresent()
            return mainWindow.attachedSheet == nil
        }

        // Clicking a completed operation's destination link opens it in the active pane; New Tab opens a new tab there.
        if let completedA = completedRow(named: legacyNames[0]),
           let destButton = completedTable.view(atColumn: 2, row: completedA, makeIfNecessary: true) as? NSButton,
           let actionStack = completedTable.view(atColumn: 3, row: completedA, makeIfNecessary: true) as? NSStackView,
           let newTabButton = actionStack.views.compactMap({ $0 as? NSButton }).first(where: { $0.identifier?.rawValue.hasSuffix(":open-tab") == true }) {
            rightPane.onActivate?()
            let initialRightTabs = rightPane.tabs.navigations.count
            destButton.performClick(nil)
            try await wait("Completed destination link to open leftPath in active rightPane") {
                rightPane.navigation.location == .local(leftPath.standardizedFileURL)
            }
            newTabButton.performClick(nil)
            try await wait("Completed New Tab button to open leftPath in a new tab of active rightPane") {
                rightPane.tabs.navigations.count == initialRightTabs + 1
                    && rightPane.navigation.location == .local(leftPath.standardizedFileURL)
            }
            rightPane.closeTab()
            rightPane.goToLocation(.local(rightPath))
            try await wait("rightPane restored to rightPath") {
                dismissSummaryIfPresent()
                return rightPane.navigation.location == .local(rightPath.standardizedFileURL)
                    && !rightPane.isListingInProgress
                    && rightPane.listingSnapshot.entries.contains { $0.name == fixtureNames[3] }
                    && mainWindow.attachedSheet == nil
            }
            print("SMOKE ASSERT PASS: Completed destination link opened in active pane and New Tab opened in a new tab")
        } else {
            throw smokeFailure("Completed operation row did not expose clickable destination link and New Tab button.")
        }
        print("SMOKE ASSERT PASS: Remove clicked before B was enqueued skipped B; A and C completed with correct per-row progress tracking")

        // Per-row Cancel is distinct from pane Cancel and must stop this specific operation.
        try await copy(fixtureNames[3])
        try await wait("specific-cancel transfer row to become active") {
            guard let index = row(named: fixtureNames[3]) else { return false }
            return cell(1, row: index) == String(localized: "Running")
                && rowControl(index, "cancel")?.isEnabled == true
                && cell(progressColumn, row: index).contains("/s")
        }
        guard let cancelIndex = row(named: fixtureNames[3]), let cancelButton = rowControl(cancelIndex, "cancel") else {
            throw smokeFailure("The active row Cancel control was missing.")
        }
        cancelButton.performClick(nil)
        try await wait("specific row Cancel to stop the transfer") {
            guard row(named: fixtureNames[3]) == nil,
                  let completedIndex = completedRow(named: fixtureNames[3]) else { return false }
            let state = completedCell(1, row: completedIndex)
            return state == String(localized: "Cancelled")
                && operationsToolbarIndicator()?.isHidden == true
                && operationsToolbarButton()?.title.isEmpty == true
        }
        dismissSummaryIfPresent()
        print("SMOKE ASSERT PASS: per-row Cancel stopped only its selected operation; Operations toolbar pill cleared at idle")

        let fileManager = FileManager.default
        func rows(containing text: String) -> [Int] {
            (0..<table.numberOfRows).filter { cell(nameColumn, row: $0).contains(text) }
                + (0..<completedTable.numberOfRows).filter { completedCell(0, row: $0).contains(text) }
        }

        // Move to Trash uses its own queue but still starts after the earlier copy of its source.
        let orderSource = rightPath.appendingPathComponent("transfer-order-source.txt")
        let orderCopy = leftPath.appendingPathComponent("transfer-order-source.txt")
        try Data("copied before trash".utf8).write(to: orderSource)
        var trashedOrderSource: URL?
        defer {
            try? fileManager.removeItem(at: orderCopy)
            try? fileManager.removeItem(at: orderSource)
            if let trashedOrderSource, trashedOrderSource.lastPathComponent.hasPrefix("transfer-order-source") {
                try? fileManager.removeItem(at: trashedOrderSource)
            }
        }
        globalPause.performClick(nil)
        try await wait("aggregate queue to pause before copy-then-trash") { globalResume.isEnabled }
        var orderCopyReport: PaneOperationReport?
        var orderTrashReport: FileOperationReport?
        appDelegate.operationPresenter.run(PaneOperation.copy([.local(orderSource)], to: .local(leftPath)), in: mainWindow) {
            orderCopyReport = $0
        }
        appDelegate.operationPresenter.run(.trash(sources: [orderSource]), in: mainWindow) { orderTrashReport = $0 }
        try await wait("copy and Trash rows to queue under aggregate Pause") {
            let queued = rows(containing: "transfer-order-source.txt")
            return queued.count == 2 && queued.allSatisfy { cell(1, row: $0) == String(localized: "Queued") }
        }
        globalResume.performClick(nil)
        try await wait("copy and Trash to finish", timeout: 30) { orderCopyReport != nil && orderTrashReport != nil }
        trashedOrderSource = orderTrashReport?.items.first?.destination
        guard orderCopyReport?.items.map(\.outcome) == [.completed],
              orderTrashReport?.items.map(\.outcome) == [.completed],
              (try? String(contentsOf: orderCopy, encoding: .utf8)) == "copied before trash",
              !fileManager.fileExists(atPath: orderSource.path) else {
            throw smokeFailure("Trash overtook the earlier copy of its source: copy=\(String(describing: orderCopyReport)), trash=\(String(describing: orderTrashReport)).")
        }
        print("SMOKE ASSERT PASS: a queued Trash ran after the earlier queued copy of its source")

        // Two queued operations that each raise a conflict get one sheet at a time, in order, and both finish.
        let conflictFolder = leftPath.appendingPathComponent("transfer-two-conflicts", isDirectory: true)
        try fileManager.createDirectory(at: conflictFolder, withIntermediateDirectories: true)
        let renameSource = conflictFolder.appendingPathComponent("rename-source.txt")
        let renameTarget = conflictFolder.appendingPathComponent("rename-target.txt")
        let copySource = rightPath.appendingPathComponent("transfer-conflict-copy.txt")
        let copyTarget = conflictFolder.appendingPathComponent("copy-target.txt")
        defer {
            try? fileManager.removeItem(at: conflictFolder)
            try? fileManager.removeItem(at: copySource)
        }
        for (url, text) in [(renameSource, "rename source"), (renameTarget, "rename target"),
                            (copySource, "copy source"), (copyTarget, "copy target")] {
            try Data(text.utf8).write(to: url)
        }
        func containsText(_ fragment: String, in view: NSView) -> Bool {
            if let field = view as? NSTextField, field.stringValue.contains(fragment) { return true }
            return view.subviews.contains { containsText(fragment, in: $0) }
        }
        func conflictSheet(naming name: String) -> NSWindow? {
            guard let sheet = mainWindow.attachedSheet, let content = sheet.contentView,
                  containsLabel("An item already exists", in: content),
                  containsText("“\(name)”", in: content) else { return nil }
            return sheet
        }
        func answer(_ sheet: NSWindow, with identifier: String) throws {
            guard let content = sheet.contentView,
                  let button = findView(content, identifier: identifier, as: NSButton.self) else {
                throw smokeFailure("The conflict sheet had no \(identifier) button.")
            }
            button.performClick(nil)
        }
        globalPause.performClick(nil)
        try await wait("aggregate queue to pause before two conflicting operations") { globalResume.isEnabled }
        var renameReport: FileOperationReport?
        var conflictCopyReport: PaneOperationReport?
        appDelegate.operationPresenter.run(.rename(source: renameSource, destination: renameTarget), in: mainWindow) {
            renameReport = $0
        }
        appDelegate.operationPresenter.run(PaneOperation.copy([.local(copySource)], to: .local(conflictFolder),
                                                              named: copyTarget.lastPathComponent), in: mainWindow) {
            conflictCopyReport = $0
        }
        try await wait("both conflicting operations to queue") {
            rows(containing: "rename-source.txt").count == 1 && rows(containing: "transfer-conflict-copy.txt").count == 1
        }
        globalResume.performClick(nil)
        try await wait("the earlier rename's conflict sheet", timeout: 30) { conflictSheet(naming: "rename-target.txt") != nil }
        try answer(conflictSheet(naming: "rename-target.txt")!, with: "operation-conflict-skip")
        try await wait("the later copy's conflict sheet", timeout: 30) { conflictSheet(naming: "copy-target.txt") != nil }
        try answer(conflictSheet(naming: "copy-target.txt")!, with: "operation-conflict-overwrite")
        try await wait("both conflicting operations to finish", timeout: 30) {
            renameReport != nil && conflictCopyReport != nil && !appDelegate.operationPresenter.hasPendingOperations
        }
        guard renameReport?.wasCancelled == false, conflictCopyReport?.wasCancelled == false,
              (try? String(contentsOf: renameTarget, encoding: .utf8)) == "rename target",
              fileManager.fileExists(atPath: renameSource.path),
              (try? String(contentsOf: copyTarget, encoding: .utf8)) == "copy source",
              mainWindow.attachedSheet == nil else {
            throw smokeFailure("Two queued conflicts did not each get their own answer: rename=\(String(describing: renameReport)), copy=\(String(describing: conflictCopyReport)).")
        }
        print("SMOKE ASSERT PASS: two queued conflicts were shown one at a time in order; Skip and Overwrite each applied and both operations finished")

        // Queued Run Now starts a disjoint Create folder immediately in parallel while a slow transfer holds the FIFO slot.
        let runNowFolder = leftPath.appendingPathComponent("run-now-folder", isDirectory: true)
        let parallelTransferCopy = leftPath.appendingPathComponent(fixtureNames[1], isDirectory: true)
        defer {
            try? fileManager.removeItem(at: runNowFolder)
            try? fileManager.removeItem(at: parallelTransferCopy)
        }
        try await copy(fixtureNames[1])
        try await wait("slow transfer row to become active before queuing Run Now folder", timeout: 30) {
            guard let index = row(named: fixtureNames[1]) else { return false }
            return cell(1, row: index) == String(localized: "Running")
                && rowControl(index, "run-now")?.isEnabled == false
        }
        appDelegate.run(PaneOperation.createDirectory(named: "run-now-folder", in: .local(leftPath)), presentsSummary: false)
        try await wait("Create folder row to queue with an enabled Run Now button") {
            guard let index = row(named: "run-now-folder") else { return false }
            guard let runNow = rowControl(index, "run-now") else { return false }
            return cell(1, row: index) == String(localized: "Queued")
                && runNow.isEnabled
                && runNow.accessibilityIdentifier().contains("-run-now")
        }
        guard let folderRowIndex = row(named: "run-now-folder"),
              let runNowButton = rowControl(folderRowIndex, "run-now") else {
            throw smokeFailure("The queued Create folder row did not expose an enabled Run Now button.")
        }
        runNowButton.performClick(nil)
        try await wait("Create folder Run Now to finish in parallel while slow transfer is still active") {
            var isDirectory: ObjCBool = false
            let created = fileManager.fileExists(atPath: runNowFolder.path, isDirectory: &isDirectory) && isDirectory.boolValue
            guard created, row(named: "run-now-folder") == nil,
                  let completedIndex = completedRow(named: "run-now-folder") else { return false }
            return completedCell(1, row: completedIndex) == String(localized: "Completed")
                && row(named: fixtureNames[1]) != nil
        }
        if let activeCopyIndex = row(named: fixtureNames[1]) {
            rowControl(activeCopyIndex, "cancel")?.performClick(nil)
        }
        try await wait("parallel slow transfer to stop after Run Now check") {
            dismissSummaryIfPresent()
            return !appDelegate.operationPresenter.hasPendingOperations && mainWindow.attachedSheet == nil
        }
        print("SMOKE ASSERT PASS: Run Now started queued Create folder in parallel while slow transfer stayed active")
    }
    /// Copies a folder onto an existing folder through the queued presenter and answers
    /// the conflict sheet, asserting the merge keeps destination-only files.
    private func runTransferConflictsSmoke() async throws {
        guard let window = application.windows.first(where: { $0.title == "WS Commander" }) else {
            throw smokeFailure("The main application window was unavailable.")
        }
        let fileManager = FileManager.default
        let sourceAlbum = rightPath.appendingPathComponent("conflict-merge-album", isDirectory: true)
        let destinationAlbum = leftPath.appendingPathComponent("conflict-merge-album", isDirectory: true)
        let clashing = ["one.txt", "two.txt", "three.txt"]
        try fileManager.createDirectory(at: sourceAlbum, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: destinationAlbum, withIntermediateDirectories: true)
        for name in clashing {
            try Data("incoming \(name)".utf8).write(to: sourceAlbum.appendingPathComponent(name))
            try Data("old".utf8).write(to: destinationAlbum.appendingPathComponent(name))
        }
        try Data("fresh".utf8).write(to: sourceAlbum.appendingPathComponent("fresh.txt"))
        try Data("destination only".utf8).write(to: destinationAlbum.appendingPathComponent("destination-only.txt"))
        let keepSource = rightPath.appendingPathComponent("conflict-keep.txt")
        let keepDestination = leftPath.appendingPathComponent("conflict-keep.txt")
        try Data("incoming keep".utf8).write(to: keepSource)
        try Data("original keep".utf8).write(to: keepDestination)
        let kindSource = rightPath.appendingPathComponent("conflict-kind")
        let kindDestination = leftPath.appendingPathComponent("conflict-kind", isDirectory: true)
        try Data("a file".utf8).write(to: kindSource)
        try fileManager.createDirectory(at: kindDestination, withIntermediateDirectories: true)
        try Data("inside folder".utf8).write(to: kindDestination.appendingPathComponent("inner.txt"))
        defer {
            for url in [sourceAlbum, destinationAlbum, keepSource, keepDestination, kindSource, kindDestination,
                        leftPath.appendingPathComponent("conflict-keep (2).txt")] {
                try? fileManager.removeItem(at: url)
            }
        }

        func wait(_ description: String, timeout: TimeInterval = 15, _ condition: () throws -> Bool) async throws {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if try condition() { return }
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            throw smokeFailure("Timed out waiting for \(description).")
        }
        func conflictSheet() -> NSWindow? {
            guard let sheet = window.attachedSheet, containsLabel("An item already exists", in: sheet.contentView) else { return nil }
            return sheet
        }
        func button(_ identifier: String, in sheet: NSWindow) -> NSButton? {
            sheet.contentView.flatMap { findView($0, identifier: identifier, as: NSButton.self) }
        }
        func copy(_ source: URL) -> () -> PaneOperationReport? {
            var report: PaneOperationReport?
            appDelegate.operationPresenter.run(PaneOperation.copy([.local(source)], to: .local(leftPath)), in: window) {
                report = $0
            }
            return { report }
        }

        // 1. Folder onto folder: one sheet with size/date, Overwrite + apply to all, destination-only file survives.
        let albumReport = copy(sourceAlbum)
        try await wait("the first merge conflict sheet") { conflictSheet() != nil }
        guard let sheet = conflictSheet() else { throw smokeFailure("The merge conflict sheet disappeared.") }
        let expectedControls = ["operation-conflict-source-details", "operation-conflict-destination-details",
                                "operation-conflict-apply-to-all", "operation-conflict-overwrite", "operation-conflict-skip",
                                "operation-conflict-keep-both", "operation-conflict-overwrite-older", "operation-conflict-cancel"]
        let missingControls = expectedControls.filter { identifier in
            sheet.contentView.flatMap { findView($0, identifier: identifier, as: NSView.self) } == nil
        }
        guard missingControls.isEmpty else {
            throw smokeFailure("The conflict sheet is missing \(missingControls.joined(separator: ", ")).")
        }
        guard let content = sheet.contentView,
              let sourceDetails = findView(content, identifier: "operation-conflict-source-details", as: NSTextField.self),
              let destinationDetails = findView(content, identifier: "operation-conflict-destination-details", as: NSTextField.self),
              let applyToAll = button("operation-conflict-apply-to-all", in: sheet),
              let overwrite = button("operation-conflict-overwrite", in: sheet),
              button("operation-conflict-skip", in: sheet) != nil,
              button("operation-conflict-keep-both", in: sheet) != nil,
              button("operation-conflict-overwrite-older", in: sheet) != nil,
              let cancel = button("operation-conflict-cancel", in: sheet) else {
            throw smokeFailure("The conflict sheet did not expose details, apply-to-all, and every decision button.")
        }
        guard cancel.keyEquivalent == "\u{1b}",
              !sourceDetails.stringValue.isEmpty, !destinationDetails.stringValue.isEmpty,
              sourceDetails.stringValue != destinationDetails.stringValue else {
            throw smokeFailure("Conflict details were not distinct (source=\(sourceDetails.stringValue), destination=\(destinationDetails.stringValue)) or Cancel lacked Escape.")
        }
        print("SMOKE CONFLICT DETAILS: source=\(sourceDetails.stringValue) destination=\(destinationDetails.stringValue)")
        applyToAll.performClick(nil)
        guard applyToAll.state == .on else { throw smokeFailure("Apply to all did not toggle on.") }
        overwrite.performClick(nil)
        var extraSheets = 0
        try await wait("the merge copy to finish") {
            if let next = conflictSheet(), next !== sheet { extraSheets += 1 }
            return albumReport() != nil
        }
        guard extraSheets == 0, conflictSheet() == nil else {
            throw smokeFailure("Overwrite with apply-to-all still presented another conflict sheet.")
        }
        guard albumReport()?.items.map(\.outcome) == [.completed] else {
            throw smokeFailure("Folder merge did not complete: \(String(describing: albumReport()))")
        }
        for name in clashing {
            guard (try? Data(contentsOf: destinationAlbum.appendingPathComponent(name))) == Data("incoming \(name)".utf8) else {
                throw smokeFailure("Overwrite all did not replace \(name).")
            }
        }
        guard (try? Data(contentsOf: destinationAlbum.appendingPathComponent("destination-only.txt"))) == Data("destination only".utf8),
              (try? Data(contentsOf: destinationAlbum.appendingPathComponent("fresh.txt"))) == Data("fresh".utf8) else {
            throw smokeFailure("Folder merge lost the destination-only file or missed the new file.")
        }
        print("SMOKE ASSERT PASS: folder copy merged, kept the destination-only file, and Overwrite + apply-to-all answered three clashes once")

        // 2. Keep Both writes the next free name and leaves the original.
        let keepReport = copy(keepSource)
        try await wait("the keep-both conflict sheet") { conflictSheet() != nil }
        guard let keepSheet = conflictSheet(), let keepBoth = button("operation-conflict-keep-both", in: keepSheet) else {
            throw smokeFailure("The keep-both conflict sheet was unavailable.")
        }
        keepBoth.performClick(nil)
        try await wait("the keep-both copy to finish") { keepReport() != nil }
        guard (try? Data(contentsOf: keepDestination)) == Data("original keep".utf8),
              (try? Data(contentsOf: leftPath.appendingPathComponent("conflict-keep (2).txt"))) == Data("incoming keep".utf8) else {
            throw smokeFailure("Keep Both did not preserve the original and write conflict-keep (2).txt.")
        }
        print("SMOKE ASSERT PASS: Keep Both wrote conflict-keep (2).txt beside the original")

        // 3. A file onto a folder offers no Overwrite; Skip leaves the folder intact.
        let kindReport = copy(kindSource)
        try await wait("the type-clash conflict sheet") { conflictSheet() != nil }
        guard let kindSheet = conflictSheet(), let skip = button("operation-conflict-skip", in: kindSheet) else {
            throw smokeFailure("The type-clash conflict sheet was unavailable.")
        }
        guard button("operation-conflict-overwrite", in: kindSheet) == nil,
              button("operation-conflict-overwrite-older", in: kindSheet) == nil else {
            throw smokeFailure("A file/folder type clash offered Overwrite.")
        }
        skip.performClick(nil)
        try await wait("the type-clash copy to finish") { kindReport() != nil }
        guard kindReport()?.items.map(\.outcome) == [.skipped],
              (try? Data(contentsOf: kindDestination.appendingPathComponent("inner.txt"))) == Data("inside folder".utf8) else {
            throw smokeFailure("Skipping a type clash changed the destination folder: \(String(describing: kindReport()))")
        }
        print("SMOKE ASSERT PASS: type clash offered Skip/Keep Both/Cancel only and Skip kept the folder")
    }

    /// Drives the automation API through its real Unix socket: off by default, navigation, listing,
    /// selection, refused mutations, a queued copy, conflict policy, Trash confirmation,
    /// cancellation, the Lister and the Quick View pane under a client's cursor, and the audit log.
    private func runAutomationAPISmoke() async throws {
        func wait(_ description: String, timeout: TimeInterval = 20, _ condition: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline && !condition() { try await Task.sleep(nanoseconds: 25_000_000) }
            guard condition() else { throw smokeFailure("Timed out waiting for \(description).") }
        }
        guard let controller = appDelegate.automationController, let window = appDelegate.window,
              let leftPane = appDelegate.leftPane, let rightPane = appDelegate.rightPane else {
            throw smokeFailure("The automation controller or the main window was unavailable.")
        }
        try await wait("committed initial pane listings") {
            leftPane.listingSnapshot.generation > 0 && rightPane.listingSnapshot.generation > 0
                && !leftPane.isListingInProgress && !rightPane.isListingInProgress
        }
        func mode(_ path: String) -> Int {
            var info = stat()
            return lstat(path, &info) == 0 ? Int(info.st_mode & 0o777) : -1
        }
        func setAutomation(_ change: (inout AutomationSettings) -> Void) throws {
            var updated = appDelegate.settingsCoordinator.settings
            change(&updated.automation)
            _ = try appDelegate.settingsCoordinator.replace(with: updated, changedKeys: [.automation])
        }
        func local(_ url: URL) -> JSONValue { ["type": "local", "path": .string(url.path)] }

        // 1. Off by default; enabling creates a private endpoint inside the owned smoke home.
        let socketURL = controller.socketURL
        let ownedHome = targetPath.deletingLastPathComponent().deletingLastPathComponent().path
        guard socketURL.path.hasPrefix(ownedHome + "/"), socketURL.path.hasSuffix("/Wscommander/ipc/api.sock") else {
            throw smokeFailure("The automation socket is not inside the owned smoke home: \(socketURL.path)")
        }
        guard !appDelegate.settingsCoordinator.settings.automation.enabled, !controller.isListening,
              !FileManager.default.fileExists(atPath: socketURL.path) else {
            throw smokeFailure("The automation endpoint exists although the API is off by default.")
        }
        try setAutomation { $0.enabled = true }
        try await wait("the automation endpoint to listen") { controller.isListening }
        guard mode(socketURL.path) == 0o600, mode(socketURL.deletingLastPathComponent().path) == 0o700 else {
            throw smokeFailure("The automation socket or its folder is not owner-only.")
        }
        print("SMOKE ASSERT PASS: API is off by default; enabling it creates a 0600 socket in a 0700 folder")

        let client = try AutomationSocketClient(socketURL: socketURL)
        func call(_ method: String, _ params: JSONValue = [:]) async throws -> Result<JSONValue, AutomationError> {
            try await Task.detached { try client.call(method, params, timeout: 30) }.value
        }
        func value(_ method: String, _ params: JSONValue = [:]) async throws -> JSONValue {
            switch try await call(method, params) {
            case .success(let value): return value
            case .failure(let error): throw smokeFailure("\(method) failed with \(error.code.rawValue): \(error.message)")
            }
        }
        func refusal(_ method: String, _ params: JSONValue, _ expected: AutomationErrorCode) async throws {
            let outcome = try await call(method, params)
            guard case .failure(let error) = outcome, error.code == expected else {
                throw smokeFailure("\(method) was not refused with \(expected.rawValue): \(outcome)")
            }
        }
        func finished(_ id: String) async throws -> JSONValue {
            let deadline = Date().addingTimeInterval(30)
            while Date() < deadline {
                let status = try await value("operation.status", ["operationId": .string(id)])
                if let state = status["state"]?.stringValue,
                   ["completed", "failed", "cancelled", "declined", "removed"].contains(state) { return status }
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            throw smokeFailure("Operation \(id) did not reach a terminal state.")
        }

        // 2. The client is named in the window and in Settings' client list.
        let hello = try await value("api.hello", ["client": ["name": "api-smoke", "version": "1"], "apiVersion": 1])
        guard hello["apiVersion"] == 1, hello["permissions"]?["mutations"] == false else {
            throw smokeFailure("api.hello reported unexpected permissions: \(hello.serializedString)")
        }
        try await wait("the connected-client indicator") {
            window.subtitle.contains("api-smoke") && controller.clients.contains { $0.name == "api-smoke" }
        }
        print("SMOKE ASSERT PASS: connected client is shown in the main window: \(window.subtitle)")

        // 3. State, navigation (including a failed one), listing, and selection.
        let state = try await value("app.state")
        guard state["panes"]?["left"]?["location"]?["path"]?.stringValue
                .map({ URL(fileURLWithPath: $0).standardizedFileURL }) == leftPath.standardizedFileURL else {
            throw smokeFailure("app.state did not report the left pane location: \(state.serializedString)")
        }
        let navigated = try await value("pane.navigate", ["pane": "right", "location": local(targetPath)])
        guard navigated["changed"] == true, !rightPane.isListingInProgress,
              rightPane.navigation.location.localStandardizedURL == targetPath.standardizedFileURL else {
            throw smokeFailure("pane.navigate did not move the right pane to the target folder.")
        }
        try await refusal("pane.navigate", ["pane": "right", "location": local(targetPath.appendingPathComponent("api-no-such-folder"))],
                          .navigationFailed)
        guard rightPane.navigation.location.localStandardizedURL == targetPath.standardizedFileURL else {
            throw smokeFailure("A failed navigation changed the pane location.")
        }
        let listed = try await value("pane.list", ["pane": "right"])
        guard listed["entries"]?.arrayValue?.contains(where: { $0["name"] == "target-marker.txt" }) == true else {
            throw smokeFailure("pane.list did not return the right pane's entries.")
        }
        let elsewhere = try await value("pane.list", ["location": local(leftPath)])
        guard elsewhere["entries"]?.arrayValue?.contains(where: { $0["name"] == "left-marker.txt" }) == true,
              rightPane.navigation.location.localStandardizedURL == targetPath.standardizedFileURL else {
            throw smokeFailure("Listing a location failed or moved a pane.")
        }
        let hits = [leftPath.appendingPathComponent("left-marker.txt"), targetPath.appendingPathComponent("left-marker.txt")]
        try Data("different".utf8).write(to: hits[1])
        guard leftPane.showSearchResults(SearchPaneResults(query: "*", roots: [leftPath, targetPath], urls: hits)) else {
            throw smokeFailure("Could not prepare search results for automation.")
        }
        try await wait("search hits") { !leftPane.isListingInProgress && leftPane.displayedEntries.count == 2 }
        let hitList = try await value("pane.list", ["pane": "left"])
        guard Set(hitList["entries"]?.arrayValue?.compactMap { $0["path"]?["path"]?.stringValue } ?? []) == Set(hits.map(\.path)) else {
            throw smokeFailure("pane.list did not preserve the exact paths of same-named results.")
        }
        try await refusal("pane.select", ["pane": "left", "mode": "replace", "names": ["left-marker.txt"]], .invalidParams)
        try await refusal("command.run", ["id": "search.feedToPane"], .commandUnavailable)
        _ = try await value("pane.navigate", ["pane": "left", "location": local(leftPath)])
        try FileManager.default.removeItem(at: hits[1])
        guard !leftPane.isShowingSearchResults else { throw smokeFailure("Navigation did not exit search results.") }
        let selected = try await value("pane.select", ["pane": "left", "mode": "replace", "names": ["left-marker.txt"]])
        guard selected["selected"] == ["left-marker.txt"], leftPane.selectedEntries.map(\.name) == ["left-marker.txt"] else {
            throw smokeFailure("pane.select did not mark left-marker.txt.")
        }
        print("SMOKE ASSERT PASS: state, navigation, failed navigation, listing, and selection through the socket")

        // 4. Without "Allow file changes", mutating and destructive calls are refused and nothing happens.
        let marker = leftPath.appendingPathComponent("left-marker.txt")
        let rowsBefore = appDelegate.operationPresenter.automationOperations.count
        try await refusal("operation.trash", ["paths": [local(marker)]], .permissionDenied)
        try await refusal("operation.delete", ["paths": [local(marker)]], .permissionDenied)
        try await refusal("operation.copy", ["sources": [local(marker)], "destination": local(targetPath)], .permissionDenied)
        try await refusal("command.run", ["id": "file.copy"], .commandUnavailable)
        try await refusal("command.run", ["id": "file.trash"], .commandUnavailable)
        guard FileManager.default.fileExists(atPath: marker.path), window.attachedSheet == nil,
              appDelegate.operationPresenter.automationOperations.count == rowsBefore else {
            throw smokeFailure("A refused call changed a file, opened a sheet, or queued an operation.")
        }
        print("SMOKE ASSERT PASS: trash, delete, and copy are refused while file changes are not allowed")

        // 5. A copy goes through the operation queue and is visible in the Operations window.
        try setAutomation { $0.allowMutations = true }
        // command.run is an allow-list of commands that cannot change files. Everything that
        // can stays with the user, also with "Allow file changes" on: the transfer commands,
        // every utility, attributes, links, sync, duplicates, and the clipboard.
        let rowsBeforeCommands = appDelegate.operationPresenter.automationOperations.count
        for command in ["file.copy", "file.move", "file.rename", "file.createFolder", "archive.pack", "archive.unpack",
                        "file.pasteClipboard", "file.cutClipboard", "mark.saveSelection",
                        "utility.splitFile", "utility.combineFiles", "utility.encodeFile", "utility.decodeFile",
                        "utility.createChecksums", "utility.verifyChecksums", "utility.compareContent",
                        "utility.changeAttributes", "utility.createSymbolicLink", "utility.createHardLink",
                        "utility.synchronizeDirectories", "utility.findDuplicates",
                        "file.batchRename", "file.undoLastBatchRename"] {
            try await refusal("command.run", ["id": .string(command)], .commandUnavailable)
        }
        guard window.attachedSheet == nil, FileManager.default.fileExists(atPath: marker.path),
              appDelegate.operationPresenter.automationOperations.count == rowsBeforeCommands,
              !FileManager.default.fileExists(atPath: targetPath.appendingPathComponent("left-marker.txt").path) else {
            throw smokeFailure("A command that is refused through command.run opened a sheet, queued an operation, or moved a file.")
        }
        let listedCommands = try await value("command.list")["commands"]?.arrayValue ?? []
        guard !listedCommands.isEmpty, listedCommands.allSatisfy({ ["view", "denied"].contains($0["automation"]?.stringValue ?? "") }),
              listedCommands.first(where: { $0["id"] == "file.move" })?["automation"] == "denied",
              listedCommands.first(where: { $0["id"] == "navigation.refresh" })?["automation"] == "view" else {
            throw smokeFailure("command.list does not report the allow-list.")
        }
        print("SMOKE ASSERT PASS: file.move, the utilities, attributes, links, sync, and duplicates are refused through command.run")
        let output = targetPath.appendingPathComponent("api-output", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        _ = try await value("command.run", ["id": "window.showOperations"])
        try await wait("the Operations window opened by command.run") {
            application.windows.contains { $0.isVisible && $0.contentView.flatMap {
                self.findView($0, identifier: "operation-queue-table", as: NSTableView.self) } != nil }
        }
        let copied = try await value("operation.copy", ["sources": [local(marker)], "destination": local(output)])
        guard let copyID = copied["operationId"]?.stringValue, copied["origin"] == "api",
              appDelegate.operationPresenter.automationOperations.contains(where: { $0.id.uuidString == copyID }) else {
            throw smokeFailure("operation.copy did not create an Operations row: \(copied.serializedString)")
        }
        let copyStatus = try await finished(copyID)
        let copiedFile = output.appendingPathComponent("left-marker.txt")
        guard copyStatus["state"] == "completed", copyStatus["items"]?.arrayValue?.first?["outcome"] == "completed",
              (try? Data(contentsOf: copiedFile)) == (try? Data(contentsOf: marker)), window.attachedSheet == nil else {
            throw smokeFailure("The queued copy did not complete cleanly: \(copyStatus.serializedString)")
        }
        print("SMOKE ASSERT PASS: operation.copy ran through the queue with an Operations row and no summary sheet")

        // 5b. An API operation starts no program that writes by path. A format only bsdtar
        // unpacks is refused, a compressed TAR is read without it, and both leave nothing behind.
        let archiveOutput = targetPath.appendingPathComponent("api-archive-output", isDirectory: true)
        try FileManager.default.createDirectory(at: archiveOutput, withIntermediateDirectories: false)
        let refusedExtract = try await value("operation.extract", ["archives": [local(cpioArchiveURL)], "destination": local(archiveOutput)])
        guard let refusedExtractID = refusedExtract["operationId"]?.stringValue else { throw smokeFailure("operation.extract returned no id.") }
        let refusedExtractStatus = try await finished(refusedExtractID)
        guard refusedExtractStatus["state"] == "failed",
              refusedExtractStatus["items"]?.arrayValue?.first?["message"]?.stringValue?.contains("through automation") == true,
              ((try? FileManager.default.contentsOfDirectory(atPath: archiveOutput.path)) ?? ["?"]).isEmpty else {
            throw smokeFailure("An API extraction that needs bsdtar was not refused cleanly: \(refusedExtractStatus.serializedString)")
        }
        let extracted = try await value("operation.extract", ["archives": [local(tarGzipArchiveURL)], "destination": local(archiveOutput)])
        guard let extractedID = extracted["operationId"]?.stringValue else { throw smokeFailure("operation.extract returned no id.") }
        let extractedStatus = try await finished(extractedID)
        guard extractedStatus["state"] == "completed",
              (try? Data(contentsOf: archiveOutput.appendingPathComponent("archive-source/archive-payload.txt"))) == Data("archive smoke payload".utf8),
              (try? FileManager.default.contentsOfDirectory(atPath: archiveOutput.path)) == ["archive-source"], window.attachedSheet == nil else {
            throw smokeFailure("An API extraction of a compressed TAR did not complete cleanly: \(extractedStatus.serializedString)")
        }
        let tarGzipBefore = try Data(contentsOf: tarGzipArchiveURL)
        try await refusal("operation.copy", ["sources": [local(marker)],
                                             "destination": ["type": "archive", "archive": .string(tarGzipArchiveURL.path), "path": ""]],
                          .unsupportedLocation)
        guard (try? Data(contentsOf: tarGzipArchiveURL)) == tarGzipBefore, window.attachedSheet == nil else {
            throw smokeFailure("A refused API change of a compressed TAR changed the archive or opened a sheet.")
        }
        try FileManager.default.removeItem(at: archiveOutput)
        print("SMOKE ASSERT PASS: an API extraction that needs bsdtar is refused, a compressed TAR is extracted without it, and is not rewritten")

        // 6. Overwriting needs the unattended switch; skip answers a conflict without a sheet.
        try await refusal("operation.copy", ["sources": [local(marker)], "destination": local(output), "onConflict": "overwrite"],
                          .destructiveNotAllowed)
        let skipped = try await value("operation.copy", ["sources": [local(marker)], "destination": local(output), "onConflict": "skip"])
        guard let skippedID = skipped["operationId"]?.stringValue else { throw smokeFailure("The skip copy returned no id.") }
        let skippedStatus = try await finished(skippedID)
        guard skippedStatus["items"]?.arrayValue?.first?["outcome"] == "skipped", window.attachedSheet == nil else {
            throw smokeFailure("onConflict skip did not skip silently: \(skippedStatus.serializedString)")
        }

        // 6b. A rename onto a taken name is a conflict, and Home is protected under every name for it.
        let taken = output.appendingPathComponent("api-taken.txt")
        try Data("taken".utf8).write(to: taken)
        try await refusal("operation.rename", ["path": local(copiedFile), "newName": "api-taken.txt", "onConflict": "overwrite"],
                          .destructiveNotAllowed)
        let renamed = try await value("operation.rename", ["path": local(copiedFile), "newName": "api-taken.txt", "onConflict": "skip"])
        guard let renameID = renamed["operationId"]?.stringValue else { throw smokeFailure("The rename returned no id.") }
        let renameStatus = try await finished(renameID)
        guard renameStatus["items"]?.arrayValue?.first?["outcome"] == "skipped", window.attachedSheet == nil,
              (try? Data(contentsOf: taken)) == Data("taken".utf8), FileManager.default.fileExists(atPath: copiedFile.path) else {
            throw smokeFailure("A rename onto an existing name did not keep both files: \(renameStatus.serializedString)")
        }
        // A folder renamed onto an existing folder is never merged into it: Keep Both gives it a free name.
        let folderA = output.appendingPathComponent("api-folder-a", isDirectory: true)
        let folderB = output.appendingPathComponent("api-folder-b", isDirectory: true)
        for (folder, child) in [(folderA, "a.txt"), (folderB, "b.txt")] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try Data(child.utf8).write(to: folder.appendingPathComponent(child))
        }
        let keptBoth = try await value("operation.rename", ["path": local(folderA), "newName": "api-folder-b", "onConflict": "keepBoth"])
        guard let keptBothID = keptBoth["operationId"]?.stringValue else { throw smokeFailure("The folder rename returned no id.") }
        let keptBothStatus = try await finished(keptBothID)
        guard keptBothStatus["items"]?.arrayValue?.first?["outcome"] == "completed", window.attachedSheet == nil,
              (try? FileManager.default.contentsOfDirectory(atPath: folderB.path)) == ["b.txt"],
              (try? FileManager.default.contentsOfDirectory(atPath: output.appendingPathComponent("api-folder-b (2)").path)) == ["a.txt"],
              !FileManager.default.fileExists(atPath: folderA.path) else {
            throw smokeFailure("A folder renamed onto an existing folder was merged or lost: \(keptBothStatus.serializedString)")
        }
        let homeAlias = output.appendingPathComponent("api-home-alias")
        try FileManager.default.createSymbolicLink(atPath: homeAlias.path,
                                                   withDestinationPath: (ownedHome as NSString).deletingLastPathComponent)
        let aliasedHome = local(homeAlias.appendingPathComponent((ownedHome as NSString).lastPathComponent))
        try await refusal("operation.rename", ["path": aliasedHome, "newName": "api-elsewhere"], .unsupportedLocation)
        try await refusal("operation.trash", ["paths": [aliasedHome]], .unsupportedLocation)
        try await refusal("operation.delete", ["paths": [local(URL(fileURLWithPath: ownedHome))]], .unsupportedLocation)
        // unlink removes the link itself, never what it points at.
        guard unlink(homeAlias.path) == 0, FileManager.default.fileExists(atPath: ownedHome), window.attachedSheet == nil else {
            throw smokeFailure("The home alias could not be removed, or a refused call touched the smoke home.")
        }
        print("SMOKE ASSERT PASS: rename onto a taken name needs a decision (overwrite refused, skip kept both, a folder is not merged); Home is refused through a symlinked path")

        // 7. Trash waits for the user's confirmation, which names the client; Cancel declines it.
        let trash = try await value("operation.trash", ["paths": [local(copiedFile)]])
        guard trash["state"] == "awaitingConfirmation", let trashID = trash["operationId"]?.stringValue else {
            throw smokeFailure("operation.trash did not wait for confirmation: \(trash.serializedString)")
        }
        try await wait("the Trash confirmation sheet") { window.attachedSheet?.contentView != nil }
        func labels(in view: NSView) -> [String] {
            ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(labels(in:))
        }
        guard let sheet = window.attachedSheet, let sheetContent = sheet.contentView,
              labels(in: sheetContent).joined(separator: "\n").contains("api-smoke"),
              let cancel = findButton(sheetContent, title: "Cancel") else {
            throw smokeFailure("The Trash confirmation did not name the automation client or offer Cancel.")
        }
        guard FileManager.default.fileExists(atPath: copiedFile.path) else {
            throw smokeFailure("The file was trashed before the user confirmed.")
        }
        cancel.performClick(nil)
        try await wait("the confirmation sheet to close") { window.attachedSheet == nil }
        guard try await finished(trashID)["state"] == "declined", FileManager.default.fileExists(atPath: copiedFile.path) else {
            throw smokeFailure("Declining the confirmation did not keep the file.")
        }
        print("SMOKE ASSERT PASS: overwrite refused, skip applied without a sheet, Trash waited for confirmation and Cancel kept the file")

        // 7b. command.run is authorized in the main-thread turn that invokes the command. A
        // permission withdrawn in a turn that was already waiting is seen: nothing is invoked,
        // and the caller is told so.
        final class Standing: @unchecked Sendable { var allowed = true }
        let standing = Standing()
        let toggleHidden = CommandID("view.toggleHiddenFiles")
        func showsHidden() -> Bool { appDelegate.settingsCoordinator.settings.general.showHiddenFiles }
        let hiddenBefore = showsHidden()
        RunLoop.main.perform(inModes: [.common]) { standing.allowed = false }
        do {
            try await controller.runCommand(toggleHidden, authorize: {
                guard standing.allowed else { throw AutomationError(.permissionDenied, "revoked before the invoking turn") }
            })
            throw smokeFailure("command.run reported a command as invoked although its permission was withdrawn before the invoking turn.")
        } catch let error as AutomationError where error.code == .permissionDenied {}
        try await Task.sleep(nanoseconds: 200_000_000)
        guard showsHidden() == hiddenBefore else {
            throw smokeFailure("command.run invoked a command after its permission was withdrawn.")
        }
        try await controller.runCommand(toggleHidden, authorize: {})
        guard showsHidden() != hiddenBefore else { throw smokeFailure("An authorized command.run did not invoke its command at once.") }
        try await controller.runCommand(toggleHidden, authorize: {})
        try await wait("the panes to settle after toggling hidden files") {
            showsHidden() == hiddenBefore && !leftPane.isListingInProgress && !rightPane.isListingInProgress
        }
        print("SMOKE ASSERT PASS: command.run authorizes in the turn that invokes; a permission withdrawn before that turn invokes nothing")

        // 7c. A rename whose new name the server cannot show to be unused always asks with a
        // warning, also with the overwriting conflict policy an API client may set. Cancel
        // renames nothing; Continue renames.
        let unvouched = UnvouchedRenameFileSystem(names: ["old.txt"])
        let unvouchedProfile = RemoteConnectionProfile(id: "smoke-unvouched-ftp", host: "127.0.0.1", username: "smoke",
                                                       tlsMode: RemoteTLSMode.none, allowsInsecureFTP: true)
        await appDelegate.operationPresenter.updatePaneExecutor(PaneFileOperations(
            remote: RemotePaneLocationProvider(profiles: [unvouchedProfile], factory: { _ in unvouched })
        ))
        func warningButton(_ identifier: String) -> NSButton? {
            window.attachedSheet?.contentView.flatMap { findView($0, identifier: identifier, as: NSButton.self) }
        }
        for answer in ["operation-unconfirmed-name-cancel", "operation-unconfirmed-name-continue"] {
            let rename = PaneOperation.rename(.remote(profileID: unvouchedProfile.id, path: "/old.txt"), to: "new.txt")
                .withConflictPolicy(.overwrite)
            var renameReport: PaneOperationReport?
            appDelegate.run(rename, presentsSummary: false) { renameReport = $0 }
            try await wait("the unconfirmed-name warning sheet") { warningButton("operation-unconfirmed-name-continue") != nil }
            let namesWhileAsking = await unvouched.names
            guard let sheetContent = window.attachedSheet?.contentView, let button = warningButton(answer),
                  warningButton("operation-unconfirmed-name-cancel") != nil,
                  warningButton("operation-conflict-overwrite") == nil, warningButton("operation-conflict-skip") == nil,
                  warningButton("operation-conflict-keep-both") == nil,
                  labels(in: sheetContent).joined(separator: "\n").contains("“new.txt”"),
                  labels(in: sheetContent).joined(separator: "\n").contains("might replace an existing item"),
                  namesWhileAsking == ["old.txt"] else {
                throw smokeFailure("The unconfirmed-name warning was incomplete, or the rename ran before it was answered.")
            }
            button.performClick(nil)
            try await wait("the rename to end after the warning was answered") { renameReport != nil && window.attachedSheet == nil }
            let names = await unvouched.names
            if answer.hasSuffix("cancel") {
                guard renameReport?.wasCancelled == true, names == ["old.txt"] else {
                    throw smokeFailure("Cancel on the unconfirmed-name warning changed the server or did not cancel: \(String(describing: renameReport))")
                }
            } else {
                guard renameReport?.items.map(\.outcome) == [.completed], names == ["new.txt"] else {
                    throw smokeFailure("Continue on the unconfirmed-name warning did not rename: \(String(describing: renameReport))")
                }
            }
        }
        print("SMOKE ASSERT PASS: an FTP rename the server cannot vouch for warned first; Cancel renamed nothing, Continue renamed")

        // 7d. An upload onto a file on a server that cannot replace a file safely (an SFTP
        // server with neither posix-rename nor a checksum extension): the sheet offers Keep
        // Both, Skip, and Cancel, and no Overwrite. Keep Both uploads under a free name. A
        // client's `overwrite` gets no sheet and fails with the reason.
        let noReplace = NoReplaceUploadFileSystem(names: ["report.txt"])
        let noReplaceProfile = RemoteConnectionProfile(id: "smoke-no-replace-sftp", host: "127.0.0.1", username: "smoke", protocolKind: .sftp)
        await appDelegate.operationPresenter.updatePaneExecutor(PaneFileOperations(
            remote: RemotePaneLocationProvider(profiles: [noReplaceProfile], factory: { _ in noReplace })
        ))
        let noReplaceSource = leftPath.appendingPathComponent("api-no-replace", isDirectory: true)
        try FileManager.default.createDirectory(at: noReplaceSource, withIntermediateDirectories: false)
        try Data("upload".utf8).write(to: noReplaceSource.appendingPathComponent("report.txt"))
        let noReplaceUpload = PaneOperation.copy([.local(noReplaceSource.appendingPathComponent("report.txt"))],
                                                 to: .remote(profileID: noReplaceProfile.id, path: "/"))
        var keptReport: PaneOperationReport?
        appDelegate.run(noReplaceUpload, presentsSummary: false) { keptReport = $0 }
        try await wait("the conflict sheet of an upload the server cannot replace") { warningButton("operation-conflict-keep-both") != nil }
        guard let noReplaceSheet = window.attachedSheet?.contentView, let keepBothUpload = warningButton("operation-conflict-keep-both"),
              warningButton("operation-conflict-overwrite") == nil, warningButton("operation-conflict-overwrite-older") == nil,
              warningButton("operation-conflict-skip") != nil, warningButton("operation-conflict-cancel") != nil,
              labels(in: noReplaceSheet).joined(separator: "\n").contains("“report.txt” already exists, and this server cannot replace a file safely") else {
            throw smokeFailure("The conflict sheet of an upload the server cannot replace offered Overwrite, or lacked Keep Both, Skip, Cancel, or its explanation.")
        }
        keepBothUpload.performClick(nil)
        try await wait("the upload under a free name") { keptReport != nil && window.attachedSheet == nil }
        let namesAfterKeepBoth = await noReplace.names
        guard keptReport?.items.map(\.outcome) == [.completed], namesAfterKeepBoth == ["report (2).txt", "report.txt"],
              await noReplace.replacements == 0 else {
            throw smokeFailure("Keep Both did not upload under a free name: \(String(describing: keptReport)), \(namesAfterKeepBoth)")
        }
        var refusedReport: PaneOperationReport?
        appDelegate.run(noReplaceUpload.withConflictPolicy(.overwrite), presentsSummary: false) { refusedReport = $0 }
        try await wait("the refused overwriting upload to end") { refusedReport != nil }
        guard window.attachedSheet == nil, case .failed(let noReplaceReason)? = refusedReport?.items.first?.outcome,
              noReplaceReason.contains("this server cannot replace a file safely"), await noReplace.replacements == 0,
              await noReplace.names == namesAfterKeepBoth else {
            throw smokeFailure("An overwriting upload to a server that cannot replace was not refused with its reason: \(String(describing: refusedReport))")
        }
        print("SMOKE ASSERT PASS: an upload onto a file on a server that cannot replace offered Keep Both, Skip, Cancel; Keep Both uploaded report (2).txt; an overwrite policy failed with the reason")

        // 8. A pending operation is cancelled through the API.
        let bulk = leftPath.appendingPathComponent("api-bulk", isDirectory: true)
        try FileManager.default.createDirectory(at: bulk, withIntermediateDirectories: false)
        for index in 0..<64 {
            try Data("api-bulk-\(index)".utf8).write(to: bulk.appendingPathComponent(String(format: "part-%04d.bin", index)))
        }
        await appDelegate.operationPresenter.updatePaneExecutor(PaneFileOperations(
            local: SlowProgressFileOperations(base: LocalFileOperations(), delay: 0.02, startupDelay: 1.5),
            remote: RemotePaneLocationProvider(profiles: [])
        ))
        let pending = try await value("operation.copy", ["sources": [local(bulk)], "destination": local(output)])
        guard let pendingID = pending["operationId"]?.stringValue else { throw smokeFailure("The bulk copy returned no id.") }
        // A control whose request loses its standing after the authorized turn, before the
        // control reaches the queue, changes nothing there.
        guard let pendingUUID = UUID(uuidString: pendingID) else { throw smokeFailure("The bulk copy id is not a UUID.") }
        let controlStanding = Standing()
        DispatchQueue.main.async { controlStanding.allowed = false }
        do {
            _ = try await controller.control(pendingUUID, action: .pause, authorize: {
                guard controlStanding.allowed else { throw AutomationError(.permissionDenied, "revoked before the control reached the queue") }
            })
            throw smokeFailure("operation.control paused an operation although its permission was withdrawn before the control reached the queue.")
        } catch let error as AutomationError where error.code == .permissionDenied {}
        let unpaused = try await value("operation.status", ["operationId": .string(pendingID)])
        guard unpaused["state"] == "running" || unpaused["state"] == "queued" else {
            throw smokeFailure("A refused pause left the operation \(unpaused["state"]?.stringValue ?? "?").")
        }
        let control = try await value("operation.control", ["operationId": .string(pendingID), "action": "cancel"])
        guard control["accepted"] == true else { throw smokeFailure("operation.control did not accept the cancellation.") }
        let cancelled = try await finished(pendingID)
        let copiedParts = (try? FileManager.default.contentsOfDirectory(atPath: output.appendingPathComponent("api-bulk").path).count) ?? 0
        guard cancelled["state"] == "cancelled", copiedParts < 64 else {
            throw smokeFailure("The bulk copy was not cancelled: \(cancelled.serializedString), \(copiedParts) parts copied.")
        }
        print("SMOKE ASSERT PASS: a pause withdrawn before it reached the queue was refused; operation.control cancelled a pending copy (\(copiedParts) of 64 parts copied)")

        // 8b. An operation a client queued that has not started is withdrawn when its switch is
        // turned off, and stays withdrawn when the switch is turned on again. The operation that
        // runs stops before its next change, and an operation the user queued is not touched.
        let withdrawOutput = targetPath.appendingPathComponent("api-withdraw-output", isDirectory: true)
        try FileManager.default.createDirectory(at: withdrawOutput, withIntermediateDirectories: false)
        let waitingSource = leftPath.appendingPathComponent("api-withdrawn.txt")
        let userSource = leftPath.appendingPathComponent("api-user-queued.txt")
        try Data("queued by a client".utf8).write(to: waitingSource)
        try Data("queued by the user".utf8).write(to: userSource)
        let runningCopy = try await value("operation.copy", ["sources": [local(bulk)], "destination": local(withdrawOutput)])
        let waitingCopy = try await value("operation.copy", ["sources": [local(waitingSource)], "destination": local(withdrawOutput)])
        guard let runningID = runningCopy["operationId"]?.stringValue, let waitingID = waitingCopy["operationId"]?.stringValue else {
            throw smokeFailure("The copies queued for the withdrawal check returned no id.")
        }
        var userReport: PaneOperationReport?
        let userCopy = PaneOperation.copy([.local(userSource)], to: .local(withdrawOutput))
        appDelegate.run(userCopy, presentsSummary: false) { userReport = $0 }
        var runningState: String?
        try await wait("the first queued copy to start") {
            runningState = appDelegate.operationPresenter.automationOperations
                .first { $0.id.uuidString == runningID }.map { String(describing: $0.state) }
            return runningState == "running"
        }
        try setAutomation { $0.allowMutations = false }
        try setAutomation { $0.allowMutations = true }
        // A client reads the user's operation and controls none of it.
        let userStatus = try await value("operation.status", ["operationId": .string(userCopy.id.uuidString)])
        guard userStatus["origin"] == "user" else {
            throw smokeFailure("The user's queued copy is not reported as the user's: \(userStatus.serializedString)")
        }
        for action in ["pause", "resume", "cancel", "remove"] {
            let outcome = try await call("operation.control", ["operationId": .string(userCopy.id.uuidString), "action": .string(action)])
            guard case .failure(let error) = outcome, error.code == .permissionDenied,
                  error.message.contains("not started through automation") else {
                throw smokeFailure("operation.control \(action) on the user's operation was not refused: \(outcome)")
            }
        }
        let withdrawnCopy = try await finished(waitingID)
        let continuedCopy = try await finished(runningID)
        try await wait("the user's queued copy to finish") { userReport != nil }
        let continuedParts = (try? FileManager.default.contentsOfDirectory(atPath: withdrawOutput.appendingPathComponent("api-bulk").path).count) ?? 0
        guard withdrawnCopy["state"] == "cancelled",
              !FileManager.default.fileExists(atPath: withdrawOutput.appendingPathComponent("api-withdrawn.txt").path) else {
            throw smokeFailure("A copy that was still queued started after its permission was turned off: \(withdrawnCopy.serializedString)")
        }
        guard continuedCopy["state"] == "failed", continuedParts < 64,
              continuedCopy["items"]?.arrayValue?.first?["message"]?.stringValue?.contains("Stopped: permission revoked") == true else {
            throw smokeFailure("The copy that was already running did not stop when file changes were turned off: \(continuedCopy.serializedString), \(continuedParts) parts")
        }
        guard userReport?.items.map(\.outcome) == [.completed],
              FileManager.default.fileExists(atPath: withdrawOutput.appendingPathComponent("api-user-queued.txt").path) else {
            throw smokeFailure("An operation the user queued was affected by the withdrawal: \(String(describing: userReport))")
        }
        print("SMOKE ASSERT PASS: turning file changes off withdrew the client's queued copy for good and stopped its running copy (\(continuedParts) of 64 parts copied); the user's queued copy, which operation.control refused to pause, resume, cancel, or remove, finished")

        // 8c. A running operation with `onConflict: overwrite` loses that answer when "Allow
        // destructive operations without confirmation" is turned off: the conflict it meets
        // afterwards opens the conflict sheet, and nothing is overwritten without the user.
        let revokeOutput = targetPath.appendingPathComponent("api-revoke-output", isDirectory: true)
        try FileManager.default.createDirectory(at: revokeOutput, withIntermediateDirectories: false)
        let revokeFirst = leftPath.appendingPathComponent("api-revoke-first.txt")
        let revokeSecond = leftPath.appendingPathComponent("api-revoke-second.txt")
        let revokeKept = revokeOutput.appendingPathComponent("api-revoke-second.txt")
        try Data("first".utf8).write(to: revokeFirst)
        try Data("incoming".utf8).write(to: revokeSecond)
        try Data("existing".utf8).write(to: revokeKept)
        try setAutomation { $0.allowUnattendedDestructive = true }
        let overwriting = try await value("operation.copy", ["sources": [local(revokeFirst), local(revokeSecond)],
                                                             "destination": local(revokeOutput), "onConflict": "overwrite"])
        guard let overwritingID = overwriting["operationId"]?.stringValue else { throw smokeFailure("The overwriting copy returned no id.") }
        try await wait("the overwriting copy to start") {
            appDelegate.operationPresenter.automationOperations.first { $0.id.uuidString == overwritingID }?.state == .running
        }
        try setAutomation { $0.allowUnattendedDestructive = false }
        try await wait("the conflict sheet of the copy whose overwrite permission was turned off") {
            warningButton("operation-conflict-skip") != nil
        }
        guard (try? Data(contentsOf: revokeKept)) == Data("existing".utf8),
              FileManager.default.fileExists(atPath: revokeOutput.appendingPathComponent("api-revoke-first.txt").path),
              warningButton("operation-conflict-overwrite") != nil, let skipRevoked = warningButton("operation-conflict-skip") else {
            throw smokeFailure("The running copy overwrote a file after its overwrite permission was turned off, or did not finish the file before it.")
        }
        skipRevoked.performClick(nil)
        let revokedStatus = try await finished(overwritingID)
        try await wait("the conflict sheet of the revoked overwrite to close") { window.attachedSheet == nil }
        guard revokedStatus["state"] == "completed",
              revokedStatus["items"]?.arrayValue?.compactMap({ $0["outcome"]?.stringValue }) == ["completed", "skipped"],
              (try? Data(contentsOf: revokeKept)) == Data("existing".utf8) else {
            throw smokeFailure("Skip in the sheet of the revoked overwrite did not keep the file: \(revokedStatus.serializedString)")
        }
        print("SMOKE ASSERT PASS: a running overwrite-policy copy asked through the conflict sheet once the destructive switch was turned off; Skip kept the file")

        // 8d. The Lister through command.run. Next File, Previous File, and Reload stay
        // available, and the file a client chose is shown by WS Commander alone: an HTML sibling
        // as its source, never in WebKit or Quick Look. Web, Preview, Quick Look, and the Quick
        // View pane are refused. The user's own choice of Web mode works as before.
        let listerFolder = targetPath.appendingPathComponent("api-lister", isDirectory: true)
        try FileManager.default.createDirectory(at: listerFolder, withIntermediateDirectories: false)
        try Data("plain text for the lister".utf8).write(to: listerFolder.appendingPathComponent("a.txt"))
        try Data("<!doctype html><html><body><h1>api lister page</h1><script>document.title = 'script ran'</script></body></html>".utf8)
            .write(to: listerFolder.appendingPathComponent("b.html"))
        _ = try await value("pane.navigate", ["pane": "left", "location": local(listerFolder)])
        _ = try await value("pane.activate", ["pane": "left"])
        _ = try await value("pane.select", ["pane": "left", "mode": "replace", "names": ["a.txt"]])
        // The user opens the Lister (F3); a client cannot.
        try await refusal("command.run", ["id": "file.inspect"], .commandUnavailable)
        guard appDelegate.commandDispatcher.invoke("file.inspect"), let lister = appDelegate.fileInspectorWindowController,
              let listerContent = lister.window?.contentView,
              let listerMode = findView(listerContent, identifier: "inspector-mode", as: NSSegmentedControl.self),
              let listerText = findView(listerContent, identifier: "inspector-text-view", as: NSTextView.self) else {
            throw smokeFailure("The Lister did not open for a.txt.")
        }
        func webViewIsMounted() -> Bool { findView(listerContent, identifier: "inspector-web-view", as: WKWebView.self) != nil }
        try await wait("the Lister to show a.txt") { listerMode.selectedSegment == 0 && listerText.string.contains("plain text for the lister") }
        // Whichever way the pane is sorted, one step leads from a.txt to its HTML sibling.
        let listerOrder = leftPane.orderedFileURLs.map(\.lastPathComponent)
        guard let textIndex = listerOrder.firstIndex(of: "a.txt"), let pageIndex = listerOrder.firstIndex(of: "b.html") else {
            throw smokeFailure("The pane does not list the Lister fixtures: \(listerOrder)")
        }
        _ = try await value("command.run", ["id": pageIndex > textIndex ? "lister.nextFile" : "lister.previousFile"])
        try await wait("the HTML sibling a client moved to, shown as its source") {
            lister.window?.title.contains("b.html") == true && listerMode.selectedSegment == 0
                && listerText.string.contains("<h1>api lister page</h1>")
        }
        guard lister.showsAutomationChosenFile, !webViewIsMounted() else {
            throw smokeFailure("The Lister gave an HTML file a client moved to to WebKit.")
        }
        for command in ["lister.modeWeb", "lister.modePreview", "view.quickLook", "view.quickViewPane"] {
            try await refusal("command.run", ["id": .string(command)], .commandUnavailable)
        }
        _ = try await value("command.run", ["id": "lister.reload"])
        try await wait("the HTML file a client reloaded, shown as its source") {
            listerMode.selectedSegment == 0 && listerText.string.contains("<h1>api lister page</h1>")
        }
        guard !webViewIsMounted() else { throw smokeFailure("A client's reload put an HTML file into WebKit.") }
        // The user chooses Web mode: that works as before. A client's reload then leaves it.
        guard appDelegate.commandDispatcher.invoke("lister.modeWeb") else { throw smokeFailure("The user could not choose Web mode.") }
        try await wait("Web mode the user chose") { listerMode.selectedSegment == 4 && webViewIsMounted() && !lister.showsAutomationChosenFile }
        _ = try await value("command.run", ["id": "lister.reload"])
        try await wait("the source again after a client reloaded the page the user had in Web mode") {
            listerMode.selectedSegment == 0 && !webViewIsMounted() && listerText.string.contains("<h1>api lister page</h1>")
        }
        _ = try await value("command.run", ["id": "lister.close"])
        try await wait("the Lister to close") { lister.window?.isVisible != true }

        // 8e. The Quick View pane the user opened follows the user's cursor, not a client's.
        // Quick Look requests what an HTML file refers to, so the file a client puts under the
        // cursor is not handed to it: the pane shows that the preview is paused, also for a
        // cursor that is placed when a client's listing arrives, until the user moves the cursor.
        func quickViewPreview() -> QLPreviewView? {
            findView(window.contentView ?? NSView(), identifier: "quick-view-preview", as: QLPreviewView.self)
        }
        func quickViewMessage() -> NSTextField? {
            findView(window.contentView ?? NSView(), identifier: "quick-view-message", as: NSTextField.self)
        }
        func previewedName() -> String? { quickViewPreview()?.previewItem?.previewItemURL?.lastPathComponent }
        func previewIsPaused() -> Bool {
            previewedName() == nil && quickViewPreview()?.isHidden == true && quickViewMessage()?.isHidden == false
                && quickViewMessage()?.stringValue.hasPrefix("Preview paused") == true
        }
        _ = try await value("pane.select", ["pane": "left", "mode": "replace", "names": ["a.txt"]])
        guard appDelegate.commandDispatcher.invoke("view.quickViewPane") else {
            throw smokeFailure("The user could not open the Quick View pane.")
        }
        try await wait("the Quick View pane the user opened to show a.txt") {
            previewedName() == "a.txt" && quickViewPreview()?.isHidden == false
        }
        _ = try await value("pane.select", ["pane": "left", "mode": "replace", "names": ["b.html"]])
        try await wait("the preview to pause when a client moved the cursor to b.html") {
            leftPane.cursorEntry?.name == "b.html" && previewIsPaused()
        }
        // A listing a client asked for places the cursor when it arrives, in a later turn.
        _ = try await value("pane.navigate", ["pane": "left", "action": "refresh", "select": "b.html"])
        _ = try await value("pane.navigate", ["pane": "left", "location": local(listerFolder), "select": "b.html"])
        try await wait("the cursor a client's listing placed") { !leftPane.isListingInProgress && leftPane.cursorEntry?.name == "b.html" }
        // Longer than the delay before the preview is drawn.
        try await Task.sleep(nanoseconds: 600_000_000)
        guard previewIsPaused() else {
            throw smokeFailure("The Quick View pane followed a cursor a client moved: \(String(describing: previewedName())), message “\(quickViewMessage()?.stringValue ?? "missing")”.")
        }
        // An unrelated key and a background listing can be handled on the same main-loop turn.
        window.makeKeyAndOrderFront(nil)
        leftPane.focusTable()
        guard let unrelatedKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                  windowNumber: window.windowNumber, context: nil, characters: "\u{F716}",
                                                  charactersIgnoringModifiers: "\u{F716}", isARepeat: false, keyCode: 80) else {
            throw smokeFailure("The unrelated key event could not be made.")
        }
        let listingBefore = leftPane.listingSnapshot.generation
        application.sendEvent(unrelatedKey)
        leftPane.reveal(entryNamed: "a.txt", in: .local(listerFolder))
        try await wait("the background listing to place its cursor") {
            leftPane.listingSnapshot.generation > listingBefore && !leftPane.isListingInProgress
                && leftPane.cursorEntry?.name == "a.txt"
        }
        guard leftPane.previewProvenance.isPausedByAutomation else {
            throw smokeFailure("The background listing resumed Quick View after an unrelated key press.")
        }
        _ = try await value("pane.select", ["pane": "left", "mode": "replace", "names": ["b.html"]])
        try await wait("the preview to stay paused before user navigation") { previewIsPaused() }

        // The user presses an arrow key: the cursor is theirs again, and the preview follows it.
        let towardText = pageIndex > textIndex ? ("\u{F700}", UInt16(126)) : ("\u{F701}", UInt16(125))
        guard let arrow = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function], timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, characters: towardText.0,
                                           charactersIgnoringModifiers: towardText.0, isARepeat: false, keyCode: towardText.1) else {
            throw smokeFailure("The arrow key event could not be made.")
        }
        application.sendEvent(arrow)
        try await wait("the preview to follow the cursor the user moved to a.txt") {
            leftPane.cursorEntry?.name == "a.txt" && previewedName() == "a.txt" && quickViewPreview()?.isHidden == false
                && quickViewMessage()?.isHidden == true
        }
        guard appDelegate.commandDispatcher.invoke("view.quickViewPane") else {
            throw smokeFailure("The user could not close the Quick View pane.")
        }
        try await wait("the Quick View pane to close") { quickViewPreview() == nil }
        print("SMOKE ASSERT PASS: Quick View paused after client navigation, stayed paused through a background listing after an unrelated key press, and resumed after the user moved the cursor")
        _ = try await value("pane.navigate", ["pane": "left", "location": local(leftPath)])
        print("SMOKE ASSERT PASS: an HTML file a client moved to or reloaded in the Lister is shown as its source; Web, Preview, and Quick Look are refused through command.run; the user's Web mode is unchanged")

        // 9. Every call is in the audit log; turning the API off removes the endpoint and the indicator.
        let entries = controller.auditLog.entries
        guard entries.contains(where: { $0.method == "operation.trash" && $0.outcome == "permissionDenied" && $0.client == "api-smoke" }),
              entries.contains(where: { $0.method == "operation.copy" && $0.outcome == "ok" && $0.target.contains("left-marker.txt") }),
              let auditURL = controller.auditLog.fileURL, mode(auditURL.path) == 0o600,
              auditURL.path.hasPrefix(ownedHome + "/") else {
            throw smokeFailure("The audit log is missing calls or its file is not owner-only inside the smoke home.")
        }
        try setAutomation { $0.enabled = false }
        try await wait("the endpoint to stop") {
            !controller.isListening && !FileManager.default.fileExists(atPath: socketURL.path) && window.subtitle.isEmpty
        }
        guard (try? await call("app.state")) == nil else {
            throw smokeFailure("The socket still answered after the API was turned off.")
        }
        print("SMOKE ASSERT PASS: audit log recorded the calls; disabling the API removed the socket and the indicator")
    }

    private func advance(_ timer: Timer) {
        guard !isRunningPaneInteractionSmoke else { return }
        if requestedPhase == .interactiveRename {
            recordSmokePhase("interactive-rename")
            guard !isRunningTransferDestinationSmoke,
                  let pane = appDelegate.leftPane, pane.listingSnapshot.generation > 0,
                  !pane.isListingInProgress else { return }
            isRunningTransferDestinationSmoke = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await runInteractiveRenameSmoke()
                    finishSmokePhase()
                    succeeded = true
                    print("SMOKE PHASE PASS: interactive-rename")
                    fflush(stdout)
                    timer.invalidate()
                    stopApplication()
                } catch {
                    fail("Interactive rename phase failed: \(error.localizedDescription)", timer: timer)
                }
            }
            return
        }
        if requestedPhase == .transferDestination {
            recordSmokePhase("transfer-destination")
            guard !isRunningTransferDestinationSmoke,
                  application.windows.contains(where: { $0.title == "WS Commander" }),
                  let leftPane = appDelegate.leftPane, leftPane.listingSnapshot.generation > 0,
                  !leftPane.isListingInProgress else { return }
            isRunningTransferDestinationSmoke = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await runTransferDestinationSmoke()
                    finishSmokePhase()
                    succeeded = true
                    print("SMOKE PHASE PASS: transfer-destination F5 same-folder copy, invalid destination, Escape, Shift+F6 rename, F2 onto an existing folder, and F6 rename into the other pane")
                    fflush(stdout)
                    timer.invalidate()
                    utilityModalAutomationTimer?.invalidate()
                    stopApplication()
                } catch {
                    fail("Transfer-destination phase failed: \(error.localizedDescription)", timer: timer)
                }
            }
            return
        }
        if requestedPhase == .transferHandoff {
            recordSmokePhase("transfer-handoff")
            guard !isRunningTransferHandoffSmoke, let window = appDelegate.window,
                  let leftPane = appDelegate.leftPane, leftPane.listingSnapshot.generation > 0 else { return }
            isRunningTransferHandoffSmoke = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await runTransferHandoffSmoke(app: appDelegate, window: window, left: leftPath,
                                                      right: rightPath, other: targetPath)
                    finishSmokePhase()
                    succeeded = true
                    print("SMOKE PHASE PASS: transfer-handoff")
                    fflush(stdout)
                    timer.invalidate()
                    stopApplication()
                } catch {
                    fail("Transfer-handoff phase failed: \(error.localizedDescription)", timer: timer)
                }
            }
            return
        }
        if requestedPhase == .api {
            recordSmokePhase("api")
            guard !isRunningAutomationAPISmoke else { return }
            isRunningAutomationAPISmoke = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await runAutomationAPISmoke()
                    finishSmokePhase()
                    succeeded = true
                    print("SMOKE PHASE PASS: api off by default, private socket, client indicator, navigation, listing, selection, refused mutations, queued copy, conflict policy, rename conflict, protected Home alias, Trash confirmation, same-turn command authorization, unconfirmed-name warning, cancellation, audit log")
                    fflush(stdout)
                    timer.invalidate()
                    utilityModalAutomationTimer?.invalidate()
                    stopApplication()
                } catch {
                    fail("API phase failed: \(error.localizedDescription)", timer: timer)
                }
            }
            return
        }
        if requestedPhase == .transferControls {
            recordSmokePhase("transfer-controls")
            guard !isRunningTransferControlsSmoke else { return }
            isRunningTransferControlsSmoke = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await runTransferControlsSmoke()
                    finishSmokePhase()
                    succeeded = true
                    print("SMOKE PHASE PASS: transfer-controls row pause/cancel/remove, live speed, toolbar and destination-pane controls, copy-then-Trash order, one conflict sheet at a time")
                    fflush(stdout)
                    timer.invalidate()
                    utilityModalAutomationTimer?.invalidate()
                    stopApplication()
                } catch {
                    fail("Transfer-controls phase failed: \(error.localizedDescription)", timer: timer)
                }
            }
            return
        }
        if requestedPhase == .transferConflicts {
            recordSmokePhase("transfer-conflicts")
            guard !isRunningTransferConflictsSmoke else { return }
            isRunningTransferConflictsSmoke = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await runTransferConflictsSmoke()
                    finishSmokePhase()
                    succeeded = true
                    print("SMOKE PHASE PASS: transfer-conflicts folder merge, size/date sheet, apply-to-all, keep both, type clash")
                    fflush(stdout)
                    timer.invalidate()
                    utilityModalAutomationTimer?.invalidate()
                    stopApplication()
                } catch {
                    fail("Transfer-conflicts phase failed: \(error.localizedDescription)", timer: timer)
                }
            }
            return
        }
        if requestedPhase == .deleteNoTrash {
            recordSmokePhase("delete-no-trash")
            guard !isRunningDeleteNoTrashSmoke else { return }
            isRunningDeleteNoTrashSmoke = true
            do {
                try runDeleteNoTrashSmoke(timer: timer)
                finishSmokePhase()
                succeeded = true
                print("SMOKE PHASE PASS: delete-no-trash confirmation, cancellation, permanent deletion, and result line")
                fflush(stdout)
                timer.invalidate()
                utilityModalAutomationTimer?.invalidate()
                stopApplication()
            } catch {
                fail("Delete-no-trash phase failed: \(error.localizedDescription)", timer: timer)
            }
            return
        }
        if requestedPhase == .fileOpenRouting {
            recordSmokePhase("file-open-routing")
            timer.invalidate()
            do {
                try FileOpenRoutingSmoke.run(app: appDelegate, root: targetPath, archive: archiveURL, remote: remoteProfile)
            } catch {
                fail("File routing phase failed: \(error.localizedDescription)", timer: timer)
                return
            }
            finishSmokePhase()
            succeeded = true
            print("SMOKE PHASE PASS: file-open-routing")
            fflush(stdout)
            utilityModalAutomationTimer?.invalidate()
            stopApplication()
            return
        }
        if requestedPhase == .textEditor {
            recordSmokePhase("text-editor")
            guard !isRunningTextEditorSmoke else { return }
            isRunningTextEditorSmoke = true
            do {
                try runTextShortcutSmoke()
                try runTextEditorSmoke()
            } catch {
                fail("Text editor phase failed: \(error.localizedDescription)", timer: timer)
                return
            }
            finishSmokePhase()
            succeeded = true
            print("SMOKE PHASE PASS: text-editor")
            fflush(stdout)
            timer.invalidate()
            utilityModalAutomationTimer?.invalidate()
            stopApplication()
            return
        }
        if requestedPhase == .listerFormats {
            recordSmokePhase("lister-formats")
            guard let dispatcher = appDelegate.commandDispatcher else { return }
            do {
                try runListerFormatsSmoke(dispatcher: dispatcher, root: targetPath)
            } catch {
                fail("Lister formats phase failed: \(error.localizedDescription)", timer: timer)
                return
            }
            finishSmokePhase()
            succeeded = true
            print("SMOKE PHASE PASS: lister-formats")
            fflush(stdout)
            timer.invalidate()
            utilityModalAutomationTimer?.invalidate()
            stopApplication()
            return
        }
        if requestedPhase == .listerSearch {
            recordSmokePhase("lister-search")
            guard appDelegate.commandDispatcher != nil, !isRunningListerSearchSmoke else { return }
            isRunningListerSearchSmoke = true
            do {
                try runListerSearchNavigationSmoke(appDelegate: appDelegate,
                    fixture: targetPath.deletingLastPathComponent()
                        .appendingPathComponent("lister-search", isDirectory: true)
                        .appendingPathComponent("lister-search-smoke.txt"))
            } catch {
                isRunningListerSearchSmoke = false
                fail("Lister search/navigation smoke failed: \(error.localizedDescription)", timer: timer)
                return
            }
            isRunningListerSearchSmoke = false
            finishSmokePhase()
            succeeded = true
            print("SMOKE PHASE PASS: lister-search")
            fflush(stdout)
            timer.invalidate()
            utilityModalAutomationTimer?.invalidate()
            stopApplication()
            return
        }
        if requestedPhase == .paneColumns {
            recordSmokePhase("pane-columns")
            guard let window = appDelegate.window, let left = appDelegate.leftPane, let right = appDelegate.rightPane,
                  left.listingSnapshot.generation > 0, right.listingSnapshot.generation > 0,
                  !left.isListingInProgress, !right.isListingInProgress else { return }
            isRunningPaneInteractionSmoke = true
            defer { isRunningPaneInteractionSmoke = false }
            do {
                try verifyColumnLayouts(window: window, left: left, right: right)
            } catch {
                fail(error.localizedDescription, timer: timer)
                return
            }
            guard let content = window.contentView,
                  let table = findView(content, identifier: "left-pane-table", as: CommanderTableView.self),
                  verifyMetadataColumnsSmoke(leftPane: left, table: table) else {
                fail("Rich column values, sorting, or header reordering failed.", timer: timer)
                return
            }
            finishSmokePhase()
            succeeded = true
            print("SMOKE PHASE PASS: pane-columns drag resize and reorder, toggles, cross-pane selection, defaults, reset, and reload")
            fflush(stdout)
            timer.invalidate()
            utilityModalAutomationTimer?.invalidate()
            stopApplication()
            return
        }
        if requestedPhase == .settings {
            recordSmokePhase("settings")
            let started = settingsPhaseStartedAt ?? Date()
            settingsPhaseStartedAt = started
            guard let mainWindow = application.windows.first(where: { $0.title == "WS Commander" }),
                  let content = mainWindow.contentView,
                  let leftPane = appDelegate.leftPane, let rightPane = appDelegate.rightPane,
                  let leftTable = findView(content, identifier: "left-pane-table", as: CommanderTableView.self) else {
                if Date().timeIntervalSince(started) > 30 {
                    fail("Settings phase did not expose the main window and both panes within 30 seconds.", timer: timer)
                }
                return
            }
            guard leftPane.listingSnapshot.generation > 0, rightPane.listingSnapshot.generation > 0,
                  !leftPane.isListingInProgress, !rightPane.isListingInProgress,
                  rowIndex(named: "left-marker.txt", in: leftTable) != nil else {
                if Date().timeIntervalSince(started) > 30 {
                    fail("Settings phase timed out waiting for the left-pane deletion fixture.", timer: timer)
                }
                return
            }
            if let failure = verifySettingsWindowSmoke(window: mainWindow, panes: [leftPane, rightPane]) {
                fail(failure, timer: timer)
                return
            }
            finishSmokePhase()
            succeeded = true
            print("SMOKE PHASE PASS: settings behavior and permanent-delete confirmation")
            fflush(stdout)
            timer.invalidate()
            utilityModalAutomationTimer?.invalidate()
            stopApplication()
            return
        }
        if requestedPhase == .quickFilter {
            recordSmokePhase("quick-filter")
            let started = paneInteractionsStartedAt ?? Date()
            paneInteractionsStartedAt = started
            guard let mainWindow = application.windows.first(where: { $0.title == "WS Commander" }),
                  let content = mainWindow.contentView,
                  let pane = appDelegate.leftPane, let rightPane = appDelegate.rightPane,
                  let table = findView(content, identifier: "left-pane-table", as: CommanderTableView.self),
                  pane.listingSnapshot.generation > 0, !pane.isListingInProgress else {
                if Date().timeIntervalSince(started) > 30 { fail("Quick-filter phase timed out waiting for a committed left-pane listing.", timer: timer) }
                return
            }
            let left = invokeVolumeMenuCommand("pane.leftVolumeMenu", on: pane)
            guard left.handled, left.observedOpen, appDelegate.activePane === pane, !pane.isVolumeMenuVisible else {
                fail("Left Drive List did not activate the left pane and open its volume menu (handled=\(left.handled), opened=\(left.observedOpen)).", timer: timer)
                return
            }
            let right = invokeVolumeMenuCommand("pane.rightVolumeMenu", on: rightPane)
            guard right.handled, right.observedOpen, appDelegate.activePane === rightPane, !rightPane.isVolumeMenuVisible else {
                fail("Right Drive List did not activate the right pane and open its volume menu (handled=\(right.handled), opened=\(right.observedOpen)).", timer: timer)
                return
            }
            func filterField(in view: NSView) -> NSSearchField? {
                if let field = view as? NSSearchField, field.accessibilityLabel() == "Filter" { return field }
                for child in view.subviews { if let found = filterField(in: child) { return found } }
                return nil
            }
            guard let filter = filterField(in: content) else { fail("Quick-filter field was not exposed.", timer: timer); return }
            let fixture = targetPath.appendingPathComponent("quick-filter-fixture", isDirectory: true)
            let nestedFolder = fixture.appendingPathComponent("folder", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)

                try FileManager.default.createDirectory(at: nestedFolder, withIntermediateDirectories: true)
                try Data("nested fixture".utf8).write(to: nestedFolder.appendingPathComponent("inside-marker.txt"))
                for index in 0..<8 {
                    let name = index < 2 ? "fi-\(index).txt" : "other-\(index).txt"
                    try Data("owned quick-filter fixture".utf8).write(to: fixture.appendingPathComponent(name))
                }
            } catch { fail("Could not create quick-filter phase fixtures: \(error.localizedDescription)", timer: timer); return }
            defer { try? FileManager.default.removeItem(at: fixture) }
            func send(_ keyCode: UInt16, _ chars: String, _ ignoring: String? = nil,
                      flags: NSEvent.ModifierFlags = []) {
                guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: mainWindow.windowNumber,
                    context: nil, characters: chars, charactersIgnoringModifiers: ignoring ?? chars,
                    isARepeat: false, keyCode: keyCode) else { return }
                mainWindow.sendEvent(event)
            }
            var targetView: NSView = table
            func keyFocusIsInPane() -> Bool { mainWindow.firstResponder === targetView }
            for mode in [PaneViewMode.full, .brief] {
                pane.setViewMode(mode)
                targetView = mode == .brief
                    ? (findView(content, identifier: "pane-left-collection-view", as: NSCollectionView.self) ?? table)
                    : table
                let beforeNavigation = pane.listingSnapshot.generation
                pane.goToLocation(.local(fixture))
                guard awaitListing(pane, after: beforeNavigation, timeout: 10, matching: { $0.location == .local(fixture) }) != nil,
                      table.numberOfRows == 10 else {
                    fail("Quick-filter fixture listing did not settle in \(mode) mode (rows=\(table.numberOfRows)).", timer: timer); return
                }
                let fixtureRefreshGeneration = pane.listingSnapshot.generation
                pane.refresh()
                guard awaitListing(pane, after: fixtureRefreshGeneration, timeout: 10,
                                   matching: { $0.location == .local(fixture) }) != nil else {
                    fail("Initial quick-filter fixture refresh did not settle in \(mode) mode.", timer: timer); return
                }
                mainWindow.makeFirstResponder(targetView)
                for character in "folder" { send(0, String(character)) }
                guard filter.stringValue == "folder", table.numberOfRows == 2 else {
                    fail("Typing a folder filter did not isolate the subfolder row in \(mode) mode.", timer: timer); return
                }
                let nestedGeneration = pane.listingSnapshot.generation
                pane.goToLocation(.local(nestedFolder))
                guard awaitListing(pane, after: nestedGeneration, timeout: 10,
                                   matching: { $0.location == .local(nestedFolder) }) != nil,
                      filter.stringValue.isEmpty, table.numberOfRows == 2,
                      rowIndex(named: "inside-marker.txt", in: table) != nil else {
                    fail("Navigating into a subfolder did not clear the filter and show its rows in \(mode) mode.", timer: timer); return
                }
                mainWindow.makeFirstResponder(targetView)
                for character in "inside" { send(0, String(character)) }
                guard filter.stringValue == "inside" else {
                    fail("Could not type a filter before navigating to the parent in \(mode) mode.", timer: timer); return
                }
                let fixtureGeneration = pane.listingSnapshot.generation
                pane.goUp()
                guard awaitListing(pane, after: fixtureGeneration, timeout: 10,
                                   matching: { $0.location == .local(fixture) }) != nil,
                      filter.stringValue.isEmpty, table.numberOfRows == 10 else {
                    fail("Navigating to the parent did not leave the filter empty in \(mode) mode.", timer: timer); return
                }
                mainWindow.makeFirstResponder(targetView)
                send(0, "f"); send(8, "i")
                guard filter.stringValue == "fi" else {
                    fail("Could not set a filter before refresh in \(mode) mode.", timer: timer); return
                }
                let refreshGeneration = pane.listingSnapshot.generation
                pane.refresh()
                guard awaitListing(pane, after: refreshGeneration, timeout: 10,
                                   matching: { $0.location == .local(fixture) }) != nil,
                      filter.stringValue == "fi", table.numberOfRows == 3 else {
                    fail("Refresh cleared a typed filter in \(mode) mode.", timer: timer); return
                }
                filter.stringValue = ""
                let clearedRefreshGeneration = pane.listingSnapshot.generation
                pane.refresh()
                guard awaitListing(pane, after: clearedRefreshGeneration, timeout: 10,
                                   matching: { $0.location == .local(fixture) }) != nil else {
                    fail("Cleared-filter fixture refresh did not settle in \(mode) mode.", timer: timer); return
                }
                mainWindow.makeFirstResponder(targetView)
                let rows = table.numberOfRows
                let arrowEvents: [(String, UInt16, String, Int)] = [
                    ("Up", 126, "\u{F700}", 4), ("Down", 125, "\u{F701}", 4),
                    ("Home", 115, "\u{F729}", 4), ("End", 119, "\u{F72B}", 4),
                    ("PageDown", 121, "\u{F72D}", 0)
                ]
                for (name, code, chars, row) in arrowEvents {
                    _ = pane.selectEntries(named: [pane.listingSnapshot.entries[min(row, pane.listingSnapshot.entries.count - 1)].name])
                    let cursor = pane.cursorEntry?.name
                    mainWindow.makeFirstResponder(targetView)
                    send(code, chars, flags: [.function, .numericPad])
                    guard filter.stringValue.isEmpty, table.numberOfRows == rows,
                          pane.cursorEntry?.name != cursor else {
                        fail("Quick-filter regression: \(name) failed to move the cursor without changing rows/filter in \(mode) mode.", timer: timer); return
                    }
                }
                mainWindow.makeFirstResponder(targetView)
                send(0, "f"); send(8, "i")
                guard filter.stringValue == "fi", table.numberOfRows == 3 else {
                    fail("Typing fi did not filter the owned fixture rows in \(mode) mode (filter=\(filter.stringValue.debugDescription), rows=\(table.numberOfRows)).", timer: timer); return
                }
                let firstFilteredCursor = pane.cursorEntry?.name
                send(125, "\u{F701}", flags: [.function, .numericPad])
                guard filter.stringValue == "fi", table.numberOfRows == 3,
                      pane.cursorEntry?.name != firstFilteredCursor else {
                    fail("Down did not move within the fi-filtered rows in \(mode) mode.", timer: timer); return
                }
                send(51, "\u{7F}")
                guard filter.stringValue == "f" else { fail("Backspace did not shorten fi to f in \(mode) mode.", timer: timer); return }
                send(51, "\u{7F}")
                guard filter.stringValue.isEmpty, table.numberOfRows == rows else { fail("Backspace did not restore the full listing in \(mode) mode.", timer: timer); return }
                let parentGeneration = pane.listingSnapshot.generation
                send(51, "\u{7F}")
                guard awaitListing(pane, after: parentGeneration, timeout: 10,
                                   matching: { $0.location == .local(self.targetPath) }) != nil else {
                    fail("Backspace on an empty filter did not navigate to the parent in \(mode) mode.", timer: timer); return
                }
                let generation = pane.listingSnapshot.generation
                pane.goToLocation(.local(fixture))
                guard awaitListing(pane, after: generation, timeout: 10, matching: { $0.location == .local(fixture) }) != nil else { fail("Could not restore fixture location after parent navigation.", timer: timer); return }
                filter.stringValue = ""; pane.refresh(); mainWindow.makeFirstResponder(targetView)
                send(0, "f"); send(53, "\u{1B}")
                guard filter.stringValue.isEmpty, keyFocusIsInPane() else { fail("Escape did not clear the filter while returning focus to the pane in \(mode) mode.", timer: timer); return }
                send(0, "č"); send(9, "@", "v", flags: .option)
                guard filter.stringValue == "č@" else { fail("Croatian or Option-produced characters were not appended in \(mode) mode.", timer: timer); return }
                send(7, "x", flags: .command); send(7, "x", flags: .control)
                guard filter.stringValue == "č@" else { fail("Command/Control-modified keys entered the filter in \(mode) mode.", timer: timer); return }
                filter.stringValue = ""; pane.refresh(); mainWindow.makeFirstResponder(targetView)
                send(49, " ")
                guard filter.stringValue.isEmpty else { fail("Space entered an empty filter in \(mode) mode.", timer: timer); return }
                send(0, "f"); send(49, " ")
                guard filter.stringValue == "f " else { fail("Space did not append to a nonempty filter in \(mode) mode.", timer: timer); return }

                // Exercise native field-editor command forwarding after a click-equivalent focus change.
                filter.stringValue = "f"
                let fieldListingGeneration = pane.listingSnapshot.generation
                pane.refresh()
                guard awaitListing(pane, after: fieldListingGeneration, timeout: 10,
                                   matching: { $0.location == .local(fixture) }) != nil else {
                    fail("Filter-field fixture listing did not settle before command forwarding test.", timer: timer); return
                }
                _ = mainWindow.makeFirstResponder(filter)
                let beforeFieldDown = pane.cursorEntry?.name
                send(125, "\u{F701}", flags: [.function, .numericPad])
                guard filter.stringValue == "f", pane.cursorEntry?.name != beforeFieldDown, keyFocusIsInPane() else {
                    fail("Down in the filter field was not forwarded to the pane in \(mode) mode (filter=\(filter.stringValue.debugDescription), before=\(beforeFieldDown ?? "nil"), after=\(pane.cursorEntry?.name ?? "nil"), firstResponder=\(String(describing: mainWindow.firstResponder)), expectedPaneFocus=\(keyFocusIsInPane())).", timer: timer); return
                }
                _ = mainWindow.makeFirstResponder(filter); send(36, "\r")
                guard filter.stringValue == "f" else { fail("Return in the filter field inserted text in \(mode) mode.", timer: timer); return }
                _ = mainWindow.makeFirstResponder(filter); send(53, "\u{1B}")
                guard filter.stringValue.isEmpty, keyFocusIsInPane() else { fail("Escape in the filter field did not clear and return focus in \(mode) mode.", timer: timer); return }
            }
            print("SMOKE FILTER_NAVIGATION PASS: subfolder and parent navigation clear the filter; refresh preserves it")
            guard let item = mainWindow.toolbar?.items.first(where: {
                $0.itemIdentifier.rawValue == BuiltInCommands.toolbarViewModesIdentifier
            }), let control = item.view as? NSSegmentedControl else {
                fail("Pane view-mode toolbar control was not exposed.", timer: timer); return
            }
            let expected = [("Full View", "⌥⌘1"),
                            ("Brief View", "⌥⌘2"),
                            ("Thumbnails", "⌥⌘3")]
            guard control.accessibilityIdentifier() == "pane-view-mode-control",
                  control.accessibilityLabel() == "Active pane view mode" else {
                fail("Pane view-mode toolbar accessibility group label/identifier was missing.", timer: timer); return
            }
            for (index, value) in expected.enumerated() {
                let description = control.image(forSegment: index)?.accessibilityDescription
                let toolTip = control.toolTip(forSegment: index)
                guard description == value.0,
                      toolTip?.contains(value.0) == true,
                      toolTip?.contains(value.1) == true else {
                    fail("View-mode segment \(value.0) failed: imageDescription=\(String(describing: description)), toolTip=\(String(describing: toolTip)).", timer: timer); return
                }
            }
            appDelegate.showCommandPalette()
            guard let palette = application.windows.first(where: { $0.title == String(localized: "Command Palette") }),
                  abs(palette.frame.midX - mainWindow.frame.midX) <= 3,
                  abs(palette.frame.midY - mainWindow.frame.midY) <= 3 else {
                fail("Command Palette was not centered on the main window.", timer: timer); return
            }
            palette.close()
            appDelegate.toggleOperations(nil)
            guard let operations = application.windows.first(where: { $0.title == String(localized: "Operations") && $0.isVisible }),
                  abs(operations.frame.midX - mainWindow.frame.midX) <= 3,
                  abs(operations.frame.midY - mainWindow.frame.midY) <= 3 else {
                fail("Operations panel was not centered on the main window.", timer: timer); return
            }
            appDelegate.toggleOperations(nil)
            finishSmokePhase()
            succeeded = true
            print("SMOKE PHASE PASS: quick-filter navigation clears, refresh preservation, pane icons/tooltips/accessibility, centered palette/Operations")
            fflush(stdout); timer.invalidate(); utilityModalAutomationTimer?.invalidate(); stopApplication()
            return
        }
        if requestedPhase == .paneInteractions {
            recordSmokePhase("pane-interactions")
            let started = paneInteractionsStartedAt ?? Date()
            paneInteractionsStartedAt = started
            guard let mainWindow = application.windows.first(where: { $0.title == "WS Commander" }),
                  let content = mainWindow.contentView,
                  let leftTable = findView(content, identifier: "left-pane-table", as: CommanderTableView.self),
                  let rightTable = findView(content, identifier: "right-pane-table", as: CommanderTableView.self),
                  appDelegate.leftPane != nil, appDelegate.rightPane != nil else {
                if Date().timeIntervalSince(started) > 30 {
                    fail("Pane interaction phase did not expose both panes within 30 seconds.", timer: timer)
                }
                return
            }
            let leftPane = appDelegate.leftPane!
            let rightPane = appDelegate.rightPane!
            guard leftPane.listingSnapshot.generation > 0, rightPane.listingSnapshot.generation > 0,
                  !leftPane.isListingInProgress, !rightPane.isListingInProgress else {
                if Date().timeIntervalSince(started) > 30 {
                    fail("Pane interaction phase timed out waiting for initial listings: left=\(leftPane.listingSnapshot.generation)/\(leftPane.isListingInProgress), right=\(rightPane.listingSnapshot.generation)/\(rightPane.isListingInProgress).", timer: timer)
                }
                return
            }
            fputs("SMOKE_PHASE pane-interactions: entered with committed initial listings.\n", stderr)
            isRunningPaneInteractionSmoke = true
            let interactionSmokePassed = verifyPaneInteractionSmoke(leftPane: leftPane, rightPane: rightPane,
                                                                    leftTable: leftTable, rightTable: rightTable)
            fputs("SMOKE_PHASE pane-interactions: interaction helper returned.\n", stderr)
            if interactionSmokePassed {
                do { try verifySearchPaneInteractions(leftPane, table: leftTable) }
                catch { fail(error.localizedDescription, timer: timer); return }
            }
            isRunningPaneInteractionSmoke = false
            guard interactionSmokePassed else {
                fail("Pane interaction phase failed its clipboard, cursor, selection, or compare assertions.", timer: timer)
                return
            }
            finishSmokePhase()
            succeeded = true
            print("SMOKE PHASE PASS: pane-interactions (selection activation, cursor, clipboard, and compare)")
            fflush(stdout)
            timer.invalidate()
            utilityModalAutomationTimer?.invalidate()
            stopApplication()
            return
        }
        if requestedPhase == .search {
            recordSmokePhase("search")
            if phaseSearchController == nil {
                guard appDelegate.commandDispatcher != nil else { return }
                beginSearchReadinessPhase(timer: timer)
                return
            }
            guard let snapshot = phaseSearchResult else {
                if let phaseSearchStartedAt, Date().timeIntervalSince(phaseSearchStartedAt) > 30 {
                    fail("Search phase timed out: generation=\(phaseSearchController?.readinessSnapshot.completedGeneration ?? 0), expected>\(phaseSearchGeneration), rows=\(phaseSearchController?.readinessSnapshot.resultCount ?? -1), status=\(phaseSearchController?.readinessSnapshot.status ?? "missing").", timer: timer)
                }
                return
            }
            guard snapshot.resultCount == 1, !snapshot.isSearching,
                  snapshot.status.contains("1 results · Complete results") else {
                fail("Search phase returned unexpected terminal results: rows=\(snapshot.resultCount), status=\(snapshot.status).", timer: timer)
                return
            }
            isRunningPaneInteractionSmoke = true
            defer { isRunningPaneInteractionSmoke = false }
            let pane = appDelegate.rightPane!
            let generation = pane.listingSnapshot.generation
            let hit = uploadSource.appendingPathComponent("search-nested/reveal-marker.txt")
            guard let window = phaseSearchController?.window, let content = window.contentView,
                  let feed = findView(content, identifier: "search-feed-to-pane", as: NSButton.self),
                  feed.isEnabled else {
                fail("Completed search has no enabled Feed to Pane button.", timer: timer)
                return
            }
            feed.performClick(nil)
            guard awaitListing(pane, after: generation, matching: { $0.entries.map(\.id) == [.local(hit.path)] }) != nil,
                  pane.isShowingSearchResults, !appDelegate.leftPane.isShowingSearchResults,
                  pane.cursorEntry?.id == .local(hit.path),
                  let table = findView(pane.view, identifier: "right-pane-table", as: CommanderTableView.self),
                  table.tableColumn(withIdentifier: .init("path"))?.isHidden == false,
                  appDelegate.commandDispatcher.invoke("mark.copyPaths"),
                  NSPasteboard.general.string(forType: .string) == hit.path else {
                fail("Feed to Pane did not expose the active pane's exact hit, path column and Copy Paths.", timer: timer)
                return
            }
            let beforeShortcut = pane.listingSnapshot.generation
            window.makeKeyAndOrderFront(nil)
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil,
                                               characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36),
                  window.performKeyEquivalent(with: event), !window.isVisible,
                  awaitListing(pane, after: beforeShortcut, matching: { $0.entries.map(\.id) == [.local(hit.path)] }) != nil else {
                fail("Command-Return did not feed the completed search.", timer: timer)
                return
            }
            // Reuse the same completed search after a refresh dropped the original.
            // A populated directory at that path must never become an operation source.
            do {
                let saved = uploadSource.appendingPathComponent("saved-original")
                let child = hit.appendingPathComponent("unrelated")
                try FileManager.default.moveItem(at: hit, to: saved)
                try FileManager.default.createDirectory(at: hit, withIntermediateDirectories: false)
                try Data("keep".utf8).write(to: child)
                let beforeRefresh = pane.listingSnapshot.generation
                pane.refresh()
                guard awaitListing(pane, after: beforeRefresh, matching: { $0.entries.isEmpty }) != nil else {
                    throw smokeFailure("Refresh retained the replaced search hit.")
                }
                let beforeRepeat = pane.listingSnapshot.generation
                window.makeKeyAndOrderFront(nil)
                feed.performClick(nil)
                guard !window.isVisible,
                      awaitListing(pane, after: beforeRepeat, matching: { $0.entries.isEmpty }) != nil,
                      pane.cursorEntry == nil, pane.markedEntries.isEmpty,
                      try Data(contentsOf: child) == Data("keep".utf8),
                      try Data(contentsOf: saved) == Data("search reveal target".utf8) else {
                    throw smokeFailure("Repeated Feed to Pane adopted a replacement.")
                }
            } catch {
                fail("Search replacement check failed: \(error)", timer: timer)
                return
            }
            let beforeExit = pane.listingSnapshot.generation
            pane.goUp()
            guard awaitListing(pane, after: beforeExit, matching: { $0.location == .local(self.rightPath) }) != nil,
                  !pane.isShowingSearchResults else {
                fail("Going up from results did not restore the original folder.", timer: timer)
                return
            }
            phaseSearchController?.close()
            if let phaseSearchObserver { phaseSearchController?.removeReadinessObserver(phaseSearchObserver) }
            finishSmokePhase()
            succeeded = true
            print("SMOKE PHASE PASS: search results committed with one matching result")
            fflush(stdout)
            timer.invalidate()
            utilityModalAutomationTimer?.invalidate()
            stopApplication()
            return
        }
        if requestedPhase == .paneStatus {
            recordSmokePhase("pane-status")
            if paneStatusStartedAt == nil {
                guard appDelegate.leftPane != nil else { return }
                beginPaneStatusReadinessPhase()
                return
            }
            let pane = appDelegate.leftPane!
            let status = findView(pane.view, identifier: "pane-left-status", as: NSTextField.self)?.stringValue ?? "missing"
            let expectedSummary = "0 of 2 files · 0 of 1 folder"
            if pane.listingSnapshot.generation > paneStatusGeneration && !pane.isListingInProgress {
                pane.updateStatus()
            }
            if status.contains(expectedSummary), !status.contains("Zero KB"),
               let summaryRange = status.range(of: expectedSummary),
               status[summaryRange.upperBound...].contains(" free of ") {
                finishSmokePhase()
                succeeded = true
                print("SMOKE PHASE PASS: pane-status (listing statistics and volume capacity)")
                fflush(stdout)
                timer.invalidate()
                utilityModalAutomationTimer?.invalidate()
                stopApplication()
            } else if let paneStatusStartedAt, Date().timeIntervalSince(paneStatusStartedAt) > 30 {
                fail("Pane status phase did not publish the expected summary and capacity: listingGeneration=\(pane.listingSnapshot.generation), loading=\(pane.isListingInProgress), status=\(status).", timer: timer)
            }
            return
        }
        if requestedPhase == .contextMenu {
            recordSmokePhase("context-menu")
            let started = contextMenuPhaseStartedAt ?? Date()
            contextMenuPhaseStartedAt = started
            guard appDelegate.leftPane != nil, appDelegate.rightPane != nil,
                  appDelegate.leftPane.listingSnapshot.generation > 0,
                  appDelegate.rightPane.listingSnapshot.generation > 0,
                  !appDelegate.leftPane.isListingInProgress,
                  !appDelegate.rightPane.isListingInProgress else {
                if Date().timeIntervalSince(started) > 30 {
                    fail("Context menu phase did not reach committed initial pane listings.", timer: timer)
                }
                return
            }
            // The menu assertions run after the run loop stops, alongside the full smoke's post-run checks.
            finishSmokePhase()
            succeeded = true
            timer.invalidate()
            utilityModalAutomationTimer?.invalidate()
            stopApplication()
            return
        }
        if requestedPhase == .appIntents {
            recordSmokePhase("app-intents")
            let started = appIntentsSmokeStartedAt ?? Date()
            appIntentsSmokeStartedAt = started
            guard appDelegate.leftPane != nil, appDelegate.rightPane != nil,
                  appDelegate.leftPane.listingSnapshot.generation > 0,
                  appDelegate.rightPane.listingSnapshot.generation > 0,
                  !appDelegate.leftPane.isListingInProgress,
                  !appDelegate.rightPane.isListingInProgress,
                  appDelegate.leftPane.navigation.location.localStandardizedURL == leftPath.standardizedFileURL,
                  appDelegate.rightPane.navigation.location.localStandardizedURL == rightPath.standardizedFileURL else {
                if Date().timeIntervalSince(started) > 30 {
                    fail("App Intents phase did not reach committed initial pane listings.", timer: timer)
                }
                return
            }
            if !appIntentsSmokeStarted {
                runCommanderIntentsSmoke(timer: timer)
                return
            }
            if appIntentsSmokeCompleted {
                finishSmokePhase()
                succeeded = true
                print("SMOKE PHASE PASS: app-intents")
                fflush(stdout)
                timer.invalidate()
                utilityModalAutomationTimer?.invalidate()
                stopApplication()
            }
            return
        }
        if requestedPhase == .helpSystem {
            recordSmokePhase("help-system")
            guard !isRunningHelpSystemSmoke,
                  appDelegate.leftPane != nil, appDelegate.rightPane != nil,
                  appDelegate.leftPane.listingSnapshot.generation > 0,
                  appDelegate.rightPane.listingSnapshot.generation > 0,
                  !appDelegate.leftPane.isListingInProgress,
                  !appDelegate.rightPane.isListingInProgress else { return }
            isRunningHelpSystemSmoke = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try runHelpSystemSmoke()
                    finishSmokePhase()
                    succeeded = true
                    print("SMOKE PHASE PASS: help-system")
                    fflush(stdout)
                    timer.invalidate()
                    utilityModalAutomationTimer?.invalidate()
                    stopApplication()
                } catch {
                    fail("Help system smoke failed: \(error.localizedDescription)", timer: timer)
                }
            }
            return
        }
        recordSmokePhase(currentFullSmokePhase)
        guard Date() < deadline else {
            let mainWindow = application.windows.first(where: { $0.title == "WS Commander" })
            let attachedSheetTitle = mainWindow?.attachedSheet?.title ?? "none"
            let leftRows = mainWindow?.contentView.flatMap {
                findView($0, identifier: "left-pane-table", as: CommanderTableView.self)?.numberOfRows
            } ?? -1
            let leftPane = (mainWindow?.contentViewController as? CommanderWorkspaceViewController)?.splitController.splitViewItems.compactMap { $0.viewController as? PaneViewController }.first
            let selectedNames = leftPane?.selectedEntries.map(\.name) ?? []
            let newFolderExists = FileManager.default.fileExists(atPath: leftPath.appendingPathComponent("smoke-created-folder").path)
            let leftStatus = mainWindow?.contentView.flatMap { findView($0, identifier: "pane-left-status", as: NSTextField.self)?.stringValue } ?? "missing"
            let rightTableRows = mainWindow?.contentView.flatMap {
                findView($0, identifier: "right-pane-table", as: CommanderTableView.self)?.numberOfRows
            } ?? -1
            let paneSnapshot = (mainWindow?.contentViewController as? CommanderWorkspaceViewController)?.splitController.splitViewItems.compactMap { $0.viewController as? PaneViewController } ?? []
            let paneLocations = paneSnapshot.map { $0.router.displayString(for: $0.navigation.location) }
            let paneTabs = paneSnapshot.map { "\($0.tabs.activeIndex)/\($0.tabs.navigations.count)" }
            let paneSelections = paneSnapshot.map { $0.selectedEntries.map(\.name) }
            let collisionStatus = mainWindow?.contentView.flatMap { findView($0, identifier: "pane-left-status", as: NSTextField.self)?.stringValue } ?? "missing"
            let markerUnchanged = (try? Data(contentsOf: targetPath.appendingPathComponent("target-marker.txt"))) == Data("target fixture".utf8)
            if utilityDialogScenarioStarted {
                let leftFixtureNames = utilityLeftDirectory.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) } ?? []
                let duplicateRows = application.windows.first(where: { $0.title == "Duplicate Files" }).flatMap { $0.contentView }.flatMap { findView($0, identifier: "utility-duplicate-results-table", as: NSTableView.self)?.numberOfRows } ?? -1
                fputs("UTILITY_SMOKE_STATE stage=\(utilityDialogScenarioStage) advances=\(utilityAdvanceCount) launched=\(utilityDialogActionLaunched) duplicateRows=\(duplicateRows) rowWait=\(String(describing: utilityLaunchWaitStartedAt)) prompts=\(utilityPromptAnswers) selected=\(leftPane?.selectedEntries.map(\.name) ?? []) left=\(utilityLeftDirectory?.path ?? "nil") right=\(utilityRightDirectory?.path ?? "nil") files=\(leftFixtureNames) part=\(utilityRightDirectory.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent("utility-source.txt.001").path) } ?? false) checksum=\(utilityLeftDirectory.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent("checksums.sha256").path) } ?? false) syncDone=\(utilitySyncExecuted)\n", stderr)
            }
            let searchWindow = application.windows.first(where: { $0.title == "Search" })
            let searchRows = searchWindow?.contentView.flatMap { findView($0, identifier: "search-results-table", as: NSTableView.self)?.numberOfRows } ?? -1
            let searchStatus = searchWindow?.contentView.flatMap { findView($0, identifier: "search-status-label", as: NSTextField.self)?.stringValue } ?? "missing"
            let treeController = (mainWindow?.contentViewController as? CommanderWorkspaceViewController)?.splitController.splitViewItems.compactMap { $0.viewController as? DirectoryTreeViewController }.first
            let treeOutline = treeController.flatMap { findView($0.view, identifier: "directory-tree-outline", as: NSOutlineView.self) }
            let treeState = "rows=\(treeOutline?.numberOfRows ?? -1) targetRow=\(treeOutline?.row(forItem: advancedCommandSubdirectory.path) ?? -1) selectedRow=\(treeOutline?.selectedRow ?? -1)"
            fputs("TREE_SMOKE_STATE stage=\(advancedComponentsStage) \(treeState) activePaneLocation=\(paneSnapshot.first.map { $0.router.displayString(for: $0.navigation.location) } ?? "missing")\n", stderr)
            fputs("ADVANCED_COMPONENT_STATE stage=\(advancedComponentsStage) completed=\(didCompleteAdvancedComponentsSmoke) commands=\(menu(named: "Commands") != nil) view=\(menu(named: "View") != nil) controllers=\((application.windows.first(where: { $0.title == "WS Commander" })?.contentViewController as? CommanderWorkspaceViewController)?.children.map { String(describing: type(of: $0)) } ?? [])\n", stderr)
            fputs("SEARCH_STATE submitted=\(didSubmitSearch) revealed=\(didRevealSearchResult) restored=\(didRestoreSearchPane) openedBatch=\(didOpenBatchRename) openedInspector=\(didOpenInspector) visible=\(searchWindow?.isVisible ?? false) rows=\(searchRows) status=\(searchStatus) selections=\(paneSelections) locations=\(paneLocations)\n", stderr)
            let diagnostic = "Timed out in native smoke: tranchePrepared=\(didPrepareTrancheOneUI), groupRequested=\(didRequestSelectGroupPrompt), groupDone=\(didCompleteSelectGroupPrompt), trancheDone=\(didCheckTrancheOneUI), searchSubmitted=\(didSubmitSearch), searchReveal=\(didRevealSearchResult), searchRestore=\(didRestoreSearchPane), paneSelections=\(paneSelections), f7Prompt=\(didStartF7Prompt), f7Confirmed=\(didConfirmF7Prompt), f7Folder=\(didVerifyF7Folder), newFolderExists=\(newFolderExists), selected=\(selectedNames), leftStatus=\(leftStatus), collisionPrepared=\(didPrepareCollision), collisionPrompt=\(didStartCollisionPrompt), collisionConfirmed=\(didConfirmCollisionPrompt), collisionStatus=\(collisionStatus), sentinelUnchanged=\(markerUnchanged), parentRequest=\(didRequestCollisionGoUp), collisionDone=\(didFinishCollisionCheck), homeDone=\(didVerifyHomeVolumeSelection), quickLookOpen=\(didOpenQuickLook), quickLookClosed=\(didCloseQuickLook), indexed=\(didCompleteIndexedSearch), tabCreated=\(didCreatePaneTab), tabClosed=\(didClosePaneTab), paneLocations=\(paneLocations), paneTabs=\(paneTabs), leftRows=\(leftRows), rightRows=\(rightTableRows), sheet=\(attachedSheetTitle)"
            fail(diagnostic, timer: timer)
            return
        }
        if succeeded { return }
        guard let window = application.windows.first(where: { $0.title == "WS Commander" }),
              let workspace = window.contentViewController as? CommanderWorkspaceViewController else { return }
        let split = workspace.splitController
        let panes = split.splitViewItems.compactMap { $0.viewController as? PaneViewController }
        guard let content = window.contentView else { return }
        if paneViewsStage == 8, panes.count == 1,
           let originalPanes = paneViewOriginalPanes {
            guard advancePaneViewModesSmoke(window: window, workspace: workspace, panes: originalPanes, timer: timer) else { return }
            return
        }
        guard panes.count == 2 else { return }
        guard let leftTable = findView(content, identifier: "left-pane-table", as: CommanderTableView.self),
              let rightTable = findView(content, identifier: "right-pane-table", as: CommanderTableView.self) else {
            fail("AppKit smoke could not find the two pane tables in the workspace view.", timer: timer)
            return
        }
        if requestedPhase == .utilityDialogs, !utilityDialogScenarioStarted {
            beginUtilityDialogScenario(leftPane: panes[0], rightPane: panes[1], timer: timer)
            return
        }
        if paneViewsStage != 10 {
            guard advancePaneViewModesSmoke(window: window, workspace: workspace, panes: panes, timer: timer) else { return }
        }
        if !didCompleteNetworkVolumeSmoke {
            advanceNetworkVolumeConnectionSmoke(window: window, timer: timer)
            return
        }
        if !didCompleteAdvancedComponentsSmoke {
            guard advanceAdvancedComponentsSmoke(window: window, workspace: workspace, panes: panes, timer: timer) else { return }
            didCompleteAdvancedComponentsSmoke = true
        }
        if didRevealSearchResult && !didRestoreSearchPane {
            let revealFolder = targetPath.appendingPathComponent("upload-source", isDirectory: true)
                .appendingPathComponent("search-nested", isDirectory: true)
            guard let currentURL = panes[1].navigation.location.localStandardizedURL,
                  currentURL.path == revealFolder.standardizedFileURL.path,
                  panes[1].selectedEntries.contains(where: { $0.name == "reveal-marker.txt" }) else { return }
            panes[1].goToLocation(.local(targetPath))
            didRestoreSearchPane = true
            searchRestoreRequestedAt = Date()
            return
        }
        if !didCompleteArchiveSearchSmoke {
            advanceArchiveSearchSmoke(panes: panes, timer: timer)
            return
        }
        if !didCompleteExternalOpenSmoke {
            advanceExternalOpenSmoke(panes: panes, leftTable: leftTable, rightTable: rightTable, timer: timer)
            return
        }
        if !didCheckUtilityMenuItems {
            guard leftTable.numberOfRows == 4, rightTable.numberOfRows == 2 else { return }
            guard verifyUtilityMenusAndCopyNames(leftPane: panes[0], table: leftTable) else {
                fail("Utility menus or the Copy Names pasteboard action failed.", timer: timer)
                return
            }
            didCheckUtilityMenuItems = true
        }
        if let utilityEngineFailure {
            fail("Utility engine smoke failed: \(utilityEngineFailure)", timer: timer)
            return
        }
        guard didCompleteUtilityEngineChecks else { return }
        if didStartUtilityComparison && !didVerifyUtilityComparison {
            guard let diffWindow = application.windows.first(where: { $0.title == "Compare by Content" }),
                  let diffContent = diffWindow.contentView,
                  let diffTable = findView(diffContent, identifier: "utility-diff-table", as: NSTableView.self),
                  diffTable.numberOfRows > 0 else { return }
            diffWindow.performClose(nil)
            didVerifyUtilityComparison = true
        }
        if utilityDialogScenarioStarted {
            if advanceUtilityDialogScenario(leftPane: panes[0], rightPane: panes[1], timer: timer) {
                finishSmokePhase()
                succeeded = true
                if requestedPhase == .utilityDialogs {
                    print("SMOKE PHASE PASS: utility-dialogs (including expanded duplicate outline selection)")
                } else {
                    print("SMOKE PASS: external open/reveal routing and bundle declarations (callback-level; Finder Services menu and Dock drops unobserved); hotlist persistence/navigation; tree deep reveal/select/chooser; command-line cd, shell output, Terminal execution and filename insertion; shell-safe %N user commands; Return/F5 ZIP, TAR.GZ, and CPIO browsing/extraction; F5 add/F8 delete within ZIP; nested-archive navigation; queued ZIP Pack/Unpack with visible progress and partial-Pack cancellation; split/combine, checksums, content compare, sync, duplicate results, attributes, links, Base64/UUE, clipboard and selection workflows passed.")
                }
                fflush(stdout)
                timer.invalidate(); utilityModalAutomationTimer?.invalidate(); stopApplication()
            }
            return
        }
        guard didCompleteSupersededFailureRegression else { return }
        if !didCompletePaneSourcesSmoke {
            advancePaneSourcesSmoke(window: window, panes: panes, leftTable: leftTable, rightTable: rightTable, timer: timer)
            return
        }
        if requestedPhase == .paneSources, didCompletePaneSourcesSmoke {
            finishSmokePhase()
            succeeded = true
            print("SMOKE PHASE PASS: pane-sources (archive navigation, transfers, and SFTP disconnect)")
            fflush(stdout)
            timer.invalidate()
            utilityModalAutomationTimer?.invalidate()
            stopApplication()
            return
        }
        if didVerifyQueuedCopies {
            advanceConflictCancellation(window: window, leftPane: panes[0], rightPane: panes[1], rightTable: rightTable, timer: timer)
            return
        }

        if !didStartF5Copy {
        if !didSwitchPane {
            if !didCheckTrancheOneUI {
            if !didPrepareTrancheOneUI {
                guard leftTable.numberOfRows == 4, rightTable.numberOfRows == 2 else { return }
                let initialPaneWidths = panes.map { $0.view.frame.width }
                guard initialPaneWidths.count == 2, abs(initialPaneWidths[0] - initialPaneWidths[1]) <= 1 else {
                    let paneSplit = workspace.splitController.splitView
                    let itemFrames = workspace.splitController.splitViewItems.map { $0.viewController.view.frame }
                    let splitSubviews = paneSplit.subviews.map { $0.frame }
                    fail("The default split panes differ by more than one point: \(initialPaneWidths), split=\(paneSplit.bounds), divider=\(paneSplit.dividerThickness), items=\(itemFrames), subviews=\(splitSubviews).", timer: timer)
                    return
                }
                let defaultColumns: [PaneColumn] = [.name, .extension, .size, .modified, .attributes]
                let defaultColumnSet = Set(defaultColumns)
                let expectedColumnIDs = defaultColumns.map(\.rawValue)
                    + PaneColumn.allCases.filter { !defaultColumnSet.contains($0) }.map(\.rawValue) + ["path"]
                guard leftTable.tableColumns.map(\.identifier.rawValue) == expectedColumnIDs,
                      findView(content, identifier: "commander-f7-button", as: NSButton.self)?.action != nil,
                      rowIndex(named: "..", in: leftTable) == 0,
                      let volumeSelector = findView(content, identifier: "pane-left-volume-menu", as: NSPopUpButton.self),
                      volumeSelector.title != "Recent",
                      volumeSelector.image != nil,
                      let status = findView(content, identifier: "pane-left-status", as: NSTextField.self) else {
                    fail("Rich pane UI missing: visibleColumns=\(leftTable.tableColumns.filter({ !$0.isHidden }).map(\.identifier.rawValue)), columns=\(leftTable.tableColumns.map(\.identifier.rawValue)), tableWidth=\(leftTable.enclosingScrollView?.contentView.bounds.width ?? -1), f7=\(findView(content, identifier: "commander-f7-button", as: NSButton.self)?.action != nil), parent=\(String(describing: rowIndex(named: "..", in: leftTable))), volume=\(findView(content, identifier: "pane-left-volume-menu", as: NSPopUpButton.self)?.title ?? "missing")/\(findView(content, identifier: "pane-left-volume-menu", as: NSPopUpButton.self)?.image != nil), status=\(findView(content, identifier: "pane-left-status", as: NSTextField.self)?.stringValue ?? "missing")", timer: timer)
                    return
                }
                if richPaneStatusDeadline == nil { richPaneStatusDeadline = Date().addingTimeInterval(10) }
                panes[0].updateStatus()
                let expectedSummary = "0 of 2 files · 0 of 1 folder"
                guard status.stringValue.contains(expectedSummary),
                      !status.stringValue.contains("Zero KB") else {
                    if let richPaneStatusDeadline, Date() >= richPaneStatusDeadline {
                        fail("Pane listing summary did not settle to \(expectedSummary): \(status.stringValue)", timer: timer)
                    }
                    return
                }
                guard let summaryRange = status.stringValue.range(of: expectedSummary),
                      status.stringValue[summaryRange.upperBound...].contains(" · "),
                      status.stringValue[summaryRange.upperBound...].contains(" free of ") else {
                    if let richPaneStatusDeadline, Date() >= richPaneStatusDeadline {
                        fail("Pane volume-capacity status suffix did not arrive after \(expectedSummary): \(status.stringValue)", timer: timer)
                    }
                    return
                }
                guard let nameColumn = leftTable.tableColumns.first(where: { $0.identifier.rawValue == "name" }) else { return }
                clickHeader(nameColumn, in: leftTable, window: window)
                guard panes[0].sort == .nameDescending else {
                    fail("Clicking the Name header did not toggle its sort direction.", timer: timer)
                    return
                }
                panes[0].sort = .nameAscending
                guard let markerRow = rowIndex(named: "left-marker.txt", in: leftTable) else { return }
                leftTable.selectRowIndexes(IndexSet(integer: markerRow), byExtendingSelection: false)
                leftTable.keyDown(with: insertEvent(for: window))
                let downArrow = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                 timestamp: 0, windowNumber: window.windowNumber,
                                                 context: nil, characters: "", charactersIgnoringModifiers: "",
                                                 isARepeat: false, keyCode: 125)!
                guard let noteRow = rowIndex(named: "notes.md", in: leftTable),
                      panes[0].markedEntries.map(\.name) == ["left-marker.txt"],
                      panes[0].cursorEntry?.name == "notes.md",
                      leftTable.numberOfRows > noteRow else {
                    fail("Insert did not mark left-marker.txt and advance cursor to notes.md.", timer: timer)
                    return
                }
                leftTable.keyDown(with: downArrow)
                guard panes[0].markedEntries.map(\.name) == ["left-marker.txt"],
                      self.appDelegate.commandDispatcher.invoke("pane.deselectAll"),
                      panes[0].markedEntries.isEmpty else {
                    fail("Sticky arrow navigation or Deselect All failed after Insert.", timer: timer)
                    return
                }
                didPrepareTrancheOneUI = true
            }
            if !didRequestSelectGroupPrompt {
                if window.attachedSheet != nil {
                    _ = acknowledgeOperationSummary(in: window)
                    return
                }
                guard let selectGroup = findMenuItem(title: "Select Group…", in: application.mainMenu),
                      let action = selectGroup.action,
                      application.sendAction(action, to: selectGroup.target, from: selectGroup) else { return }
                didRequestSelectGroupPrompt = true
                selectGroupPromptRequestedAt = Date()
                return
            }
            if !didCompleteSelectGroupPrompt {
                guard let sheet = window.attachedSheet,
                      containsLabel("Select Group", in: sheet.contentView) else {
                    if let selectGroupPromptRequestedAt, Date().timeIntervalSince(selectGroupPromptRequestedAt) > 5 {
                        fail("Select Group prompt missing; location=\(panes[0].router.displayString(for: panes[0].navigation.location)), rows=\(leftTable.numberOfRows), status=\(findView(content, identifier: "pane-left-status", as: NSTextField.self)?.stringValue ?? "missing").", timer: timer)
                    }
                    return
                }
                guard let sheetContent = sheet.contentView,
                      let patternField = findEditableTextField(sheetContent),
                      let continueButton = findButton(sheetContent, title: "Continue") else { return }
                patternField.stringValue = "*.txt;*.md"
                continueButton.performClick(nil)
                didCompleteSelectGroupPrompt = true
                return
            }
            guard window.attachedSheet == nil,
                  panes[0].selectedEntries.map(\.name) == ["left-marker.txt", "notes.md"] else { return }
            let missingExactNames = panes[0].selectEntries(named: ["left-marker.txt", "NOTES.md", "missing.txt"])
            guard missingExactNames == ["NOTES.md", "missing.txt"],
                  panes[0].selectedEntries.map(\.name) == ["left-marker.txt"] else {
                fail("Exact-name selection did not return missing names or preserve case sensitivity.", timer: timer)
                return
            }
            let missingExtendedNames = panes[0].selectEntries(named: ["notes.md", "absent.txt"], extendSelection: true)
            guard missingExtendedNames == ["absent.txt"],
                  panes[0].selectedEntries.map(\.name) == ["left-marker.txt", "notes.md"],
                  findView(content, identifier: "pane-left-status", as: NSTextField.self)?.stringValue.contains("2 of 2 files") == true else {
                fail("Extended exact-name selection did not add the visible match or update status.", timer: timer)
                return
            }
            guard let swap = findMenuItem(title: "Swap Panes", in: application.mainMenu), let action = swap.action else { return }
            _ = application.sendAction(action, to: swap.target, from: swap)
            guard panes[0].navigation.location.localStandardizedURL == rightPath.standardizedFileURL,
                  panes[1].navigation.location.localStandardizedURL == leftPath.standardizedFileURL else {
                fail("Swap Panes did not exchange the pane locations.", timer: timer)
                return
            }
            _ = application.sendAction(action, to: swap.target, from: swap)
            panes[0].onActivate?()
            window.makeFirstResponder(leftTable)
            didCheckTrancheOneUI = true
        }
            if !didVerifyF7Folder {
                if !didStartF7Prompt {
                    if window.attachedSheet != nil {
                        _ = acknowledgeOperationSummary(in: window)
                        return
                    }
                    if !panes[0].currentCapabilities.contains(.create) {
                        if f7CapabilityWaitStartedAt == nil { f7CapabilityWaitStartedAt = Date() }
                        if let f7CapabilityWaitStartedAt, Date().timeIntervalSince(f7CapabilityWaitStartedAt) > 5 {
                            fail("Local pane did not regain create capability; location=\(panes[0].router.displayString(for: panes[0].navigation.location)), capabilities=\(panes[0].currentCapabilities.rawValue).", timer: timer)
                        }
                        return
                    }
                    f7CapabilityWaitStartedAt = nil
                    if !didRequestF7Prompt {
                        guard let button = findView(content, identifier: "commander-f7-button", as: NSButton.self),
                              let action = button.action,
                              application.sendAction(action, to: button.target, from: button) else {
                            fail("The F7 function-bar action was not delivered.", timer: timer)
                            return
                        }
                        didRequestF7Prompt = true
                        f7PromptRequestedAt = Date()
                    }
                    guard let sheet = window.attachedSheet, containsLabel("New Folder", in: sheet.contentView) else {
                        if let f7PromptRequestedAt, Date().timeIntervalSince(f7PromptRequestedAt) > 5 {
                            fail("F7 prompt missing; location=\(panes[0].router.displayString(for: panes[0].navigation.location)), capabilities=\(panes[0].currentCapabilities.rawValue), buttonEnabled=\(findView(content, identifier: "commander-f7-button", as: NSButton.self)?.isEnabled ?? false), status=\(findView(content, identifier: "pane-left-status", as: NSTextField.self)?.stringValue ?? "missing").", timer: timer)
                        }
                        return
                    }
                    didStartF7Prompt = true
                    return
                }
                if !didConfirmF7Prompt {
                    guard let sheet = window.attachedSheet,
                          let sheetContent = sheet.contentView,
                          let field = findEditableTextField(sheetContent),
                          let continueButton = findButton(sheetContent, title: "Continue") else { return }
                    field.stringValue = "smoke-created-folder"
                    continueButton.performClick(nil)
                    didConfirmF7Prompt = true
                    return
                }
                let createdFolder = leftPath.appendingPathComponent("smoke-created-folder", isDirectory: true)
                guard FileManager.default.fileExists(atPath: createdFolder.path) else { return }
                if let summary = window.attachedSheet,
                   let summaryContent = summary.contentView,
                   let acknowledge = findView(summaryContent, identifier: "operation-summary-acknowledge", as: NSButton.self) {
                    acknowledge.performClick(nil)
                    return
                } else if window.attachedSheet != nil {
                    return
                }
                guard panes[0].selectedEntries.contains(where: { $0.name == "smoke-created-folder" }) else { return }
                didVerifyF7Folder = true
            }
            let createdFolder = leftPath.appendingPathComponent("smoke-created-folder", isDirectory: true)
            if !didFinishCollisionCheck {
                let collision = createdFolder.appendingPathComponent("New Text File.txt")
                let sentinel = targetPath.appendingPathComponent("target-marker.txt")
                if !didPrepareCollision {
                    do {
                        try FileManager.default.createSymbolicLink(at: collision, withDestinationURL: sentinel)
                    } catch {
                        fail("Could not create the isolated Shift-F4 collision symlink: \(error.localizedDescription)", timer: timer)
                        return
                    }
                    guard let row = rowIndex(named: "smoke-created-folder", in: leftTable) else { return }
                    leftTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                    leftTable.keyDown(with: returnEvent(for: window))
                    didPrepareCollision = true
                    return
                }
                if didRequestCollisionGoUp {
                    if panes[0].navigation.location.localStandardizedURL == leftPath.standardizedFileURL {
                        didFinishCollisionCheck = true
                    } else if let startedAt = collisionGoUpStartedAt, Date().timeIntervalSince(startedAt) > 2 {
                        let status = findView(content, identifier: "pane-left-status", as: NSTextField.self)?.stringValue ?? "missing"
                        fail("Parent Return did not commit: location=\(panes[0].router.displayString(for: panes[0].navigation.location)), status=\(status)", timer: timer)
                    }
                    return
                }
                if panes[0].navigation.location.localStandardizedURL == createdFolder.standardizedFileURL {
                    if !didStartCollisionPrompt {
                        leftTable.keyDown(with: shiftF4Event(for: window))
                        guard let sheet = window.attachedSheet, containsLabel("New Text File", in: sheet.contentView) else {
                            fail("Shift-F4 did not open its New Text File prompt.", timer: timer)
                            return
                        }
                        didStartCollisionPrompt = true
                        return
                    }
                    if !didConfirmCollisionPrompt {
                        guard let sheet = window.attachedSheet,
                              let sheetContent = sheet.contentView,
                              let continueButton = findButton(sheetContent, title: "Continue") else { return }
                        continueButton.performClick(nil)
                        didConfirmCollisionPrompt = true
                        return
                    }
                    let markerBytes = try? Data(contentsOf: sentinel)
                    guard markerBytes == Data("target fixture".utf8) else {
                        fail("Shift-F4 changed its existing symlink target: \(markerBytes.map { String(decoding: $0, as: UTF8.self) } ?? "missing").", timer: timer)
                        return
                    }
                    guard (try? FileManager.default.destinationOfSymbolicLink(atPath: collision.path)) == sentinel.path else {
                        fail("Shift-F4 replaced the existing symbolic link.", timer: timer)
                        return
                    }
                    guard let parentRow = rowIndex(named: "..", in: leftTable) else {
                        fail("The parent row was not shown for the current directory.", timer: timer)
                        return
                    }
                    leftTable.selectRowIndexes(IndexSet(integer: parentRow), byExtendingSelection: false)
                    leftTable.keyDown(with: returnEvent(for: window))
                    guard findView(content, identifier: "pane-left-status", as: NSTextField.self)?.stringValue.hasPrefix("Loading ") == true else {
                        fail("Return on the parent row did not start its directory load.", timer: timer)
                        return
                    }
                    didRequestCollisionGoUp = true
                    collisionGoUpStartedAt = Date()
                    return
                }
                return
            }
            if !didVerifyHomeVolumeSelection {
                guard let volumeMenu = findView(content, identifier: "pane-left-volume-menu", as: NSPopUpButton.self) else { return }
                if !didStartHomeSelection {
                    guard volumeMenu.menu?.items.contains(where: { item in
                        guard item.title == "Home", let location = item.representedObject as? PaneLocation else { return false }
                        return location.localStandardizedURL == URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).standardizedFileURL
                    }) == true else {
                        fail("The volume popup did not offer Home.", timer: timer)
                        return
                    }
                    volumeMenu.selectItem(withTitle: "Home")
                    guard let action = volumeMenu.action,
                          application.sendAction(action, to: volumeMenu.target, from: volumeMenu) else {
                        fail("Selecting Home from the volume popup did not dispatch navigation.", timer: timer)
                        return
                    }
                    didStartHomeSelection = true
                    return
                }
                let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).standardizedFileURL
                if !didObserveHomeSelection {
                    guard panes[0].navigation.location.localStandardizedURL == home else { return }
                    didObserveHomeSelection = true
                    return
                }
                if !didRequestHomeRestore {
                    guard let pathField = findView(content, identifier: "pane-left-path", as: NSTextField.self),
                          let action = pathField.action else { return }
                    window.makeFirstResponder(pathField)
                    pathField.stringValue = leftPath.path
                    guard application.sendAction(action, to: pathField.target, from: pathField) else { return }
                    didRequestHomeRestore = true
                    return
                }
                guard panes[0].navigation.location.localStandardizedURL == leftPath.standardizedFileURL else { return }
                didVerifyHomeVolumeSelection = true
            }
            window.makeFirstResponder(leftTable)
            guard window.frame.width >= 920, window.frame.height >= 520 else {
                fail("Native window minimum frame was not applied: \(window.frame).", timer: timer)
                return
            }
            guard window.firstResponder === leftTable else {
                fail("The left file table was not initially first responder.", timer: timer)
                return
            }
            let tab = NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: "\t",
                charactersIgnoringModifiers: "\t",
                isARepeat: false,
                keyCode: 48
            )!
            leftTable.keyDown(with: tab)
            guard window.firstResponder === rightTable,
                  panes[0].view.accessibilityLabel() == "Inactive pane",
                  panes[1].view.accessibilityLabel() == "Active pane" else {
                fail("Tab did not move first-responder and active-pane state to the right table.", timer: timer)
                return
            }
            didSwitchPane = true
        }

        if !didSubmitPath {
            guard let pathField = findView(content, identifier: "pane-right-path", as: NSTextField.self) else { return }
            window.makeFirstResponder(pathField)
            pathField.stringValue = targetPath.path
            guard let action = pathField.action,
                  application.sendAction(action, to: pathField.target, from: pathField) else {
                fail("The real path field action was not delivered.", timer: timer)
                return
            }
            didSubmitPath = true
        }

        guard didSubmitPath,
              panes[0].navigation.location.localStandardizedURL == leftPath.standardizedFileURL else { return }
        if !didCreatePaneTab && panes[1].navigation.location.localStandardizedURL != targetPath.standardizedFileURL { return }
        guard panes[0].navigation.location.localStandardizedURL == leftPath.standardizedFileURL else {
            fail("Navigating a right-pane tab changed the left pane location.", timer: timer)
            return
        }
        if !didCreatePaneTab {
            guard let item = findMenuItem(title: "New Tab", in: application.mainMenu),
                  let action = item.action,
                  application.sendAction(action, to: item.target, from: item) else {
                fail("The New Tab menu command was not delivered.", timer: timer)
                return
            }
            guard panes[1].tabs.navigations.count == 2, panes[1].tabs.activeIndex == 1,
                  panes[1].navigation.location.localStandardizedURL == targetPath.standardizedFileURL else {
                fail("New Tab did not create an independent right-pane location.", timer: timer)
                return
            }
            didCreatePaneTab = true
            return
        }
        if !didVerifyActiveTabClick {
            guard let activeTab = findView(content, identifier: "pane-right-tab-1", as: NSButton.self) else { return }
            activeTab.performClick(nil)
            guard activeTab.state == .on,
                  panes[1].tabs.activeIndex == 1,
                  panes[1].navigation.location.localStandardizedURL == targetPath.standardizedFileURL else {
                fail("Clicking the active tab deselected its visual state or changed the model.", timer: timer)
                return
            }
            didVerifyActiveTabClick = true
            return
        }
        if !didNavigatePaneTab {
            guard let pathField = findView(content, identifier: "pane-right-path", as: NSTextField.self) else { return }
            window.makeFirstResponder(pathField)
            pathField.stringValue = rightPath.path
            guard let action = pathField.action,
                  application.sendAction(action, to: pathField.target, from: pathField) else {
                fail("The new tab path navigation action was not delivered.", timer: timer)
                return
            }
            didNavigatePaneTab = true
            return
        }
        if !didReturnToOriginalTab {
            guard panes[1].navigation.location.localStandardizedURL == rightPath.standardizedFileURL else { return }
            guard let tab = findView(content, identifier: "pane-right-tab-0", as: NSButton.self) else { return }
            tab.performClick(nil)
            didReturnToOriginalTab = true
            return
        }
        if !didVerifyOriginalBack {
            guard panes[1].tabs.activeIndex == 0,
                  panes[1].navigation.location.localStandardizedURL == targetPath.standardizedFileURL,
                  let item = findMenuItem(title: "Back", in: application.mainMenu),
                  let action = item.action,
                  application.sendAction(action, to: item.target, from: item) else { return }
            didVerifyOriginalBack = true
            return
        }
        if !didVerifyOriginalForward {
            guard panes[1].navigation.location.localStandardizedURL == rightPath.standardizedFileURL,
                  let item = findMenuItem(title: "Forward", in: application.mainMenu),
                  let action = item.action,
                  application.sendAction(action, to: item.target, from: item) else { return }
            didVerifyOriginalForward = true
            return
        }
        if !didClosePaneTab {
            guard panes[1].navigation.location.localStandardizedURL == targetPath.standardizedFileURL,
                  let tab = findView(content, identifier: "pane-right-tab-1", as: NSButton.self) else { return }
            tab.performClick(nil)
            guard panes[1].tabs.activeIndex == 1,
                  let item = findMenuItem(title: "Close Tab", in: application.mainMenu),
                  let action = item.action,
                  application.sendAction(action, to: item.target, from: item) else {
                fail("The created right-pane tab could not be closed.", timer: timer)
                return
            }
            didClosePaneTab = true
            return
        }
        let paneTabRowsSettled = panes[1].tabs.navigations.count == 1
            && panes[1].tabs.activeIndex == 0
            && panes[1].navigation.location.localStandardizedURL == targetPath.standardizedFileURL
            && leftTable.numberOfRows == 5
            && rightTable.numberOfRows == 10
        guard paneTabRowsSettled else {
            let startedAt = paneTabRowsWaitStartedAt ?? Date()
            paneTabRowsWaitStartedAt = startedAt
            if Date().timeIntervalSince(startedAt) >= 20 {
                fail("Pane-tab close did not settle: expected rows=5/10, actual rows=\(leftTable.numberOfRows)/\(rightTable.numberOfRows), tabs=\(panes[1].tabs.navigations.count)/\(panes[1].tabs.activeIndex), location=\(panes[1].router.displayString(for: panes[1].navigation.location)).", timer: timer)
            }
            return
        }
        paneTabRowsWaitStartedAt = nil
        if !didCloseQuickLook {
            window.makeFirstResponder(rightTable)
            guard let markerRow = rowIndex(named: "target-marker.txt", in: rightTable) else { return }
            rightTable.selectRowIndexes(IndexSet(integer: markerRow), byExtendingSelection: false)
            guard let panel = QLPreviewPanel.shared() else {
                fail("Quick Look did not provide its system preview panel.", timer: timer)
                return
            }
            if !didOpenQuickLook {
                rightTable.keyDown(with: spaceEvent(for: window))
                didOpenQuickLook = true
            } else if panel.isVisible {
                rightTable.keyDown(with: spaceEvent(for: window))
                didCloseQuickLook = true
            } else {
                fail("Space did not open the system Quick Look panel.", timer: timer)
                return
            }
            if didCloseQuickLook && (panel.isVisible || window.firstResponder !== rightTable) { return }
            if !didCloseQuickLook { return }
        }
        if !didStartF5Copy {
            guard let closedPanel = QLPreviewPanel.shared(),
                  didCloseQuickLook, !closedPanel.isVisible,
                  window.firstResponder === rightTable else { return }
        }
        if !didCompleteIndexedSearch {
            if indexedSearchWindow == nil {
                let controller = SearchWindowController(root: URL(fileURLWithPath: "/System/Volumes/Preboot", isDirectory: true),
                                                        commandDispatcher: appDelegate.commandDispatcher)
                indexedSearchWindow = controller
                controller.showWindow(self)
            }
            guard let controller = indexedSearchWindow,
                  let searchWindow = controller.window,
                  let content = searchWindow.contentView,
                  let query = findView(content, identifier: "search-query-field", as: NSSearchField.self),
                  let mode = findView(content, identifier: "search-mode-choice", as: NSSegmentedControl.self) else { return }
            if !didSubmitIndexedSearch {
                mode.selectedSegment = 1
                searchWindow.makeFirstResponder(query)
                query.stringValue = "boot"
                indexedSearchGenerationBeforeSubmit = controller.completedSearchGeneration
                guard let action = query.action,
                      application.sendAction(action, to: query.target, from: query) else {
                    fail("The indexed Spotlight search action was not delivered.", timer: timer)
                    return
                }
                indexedProbeStartedAt = Date()
                didSubmitIndexedSearch = true
            }
            let readiness = controller.readinessSnapshot
            guard readiness.completedGeneration > indexedSearchGenerationBeforeSubmit else {
                if let indexedProbeStartedAt, Date().timeIntervalSince(indexedProbeStartedAt) >= 30 {
                    fail("Indexed search did not report terminal readiness: status=\(readiness.status), rows=\(readiness.resultCount), searching=\(readiness.isSearching).", timer: timer)
                }
                return
            }
            guard !readiness.isSearching,
                  readiness.status.contains("Indexed results (eventually consistent)") else {
                fail("Indexed search ended without its expected result status: \(readiness.status).", timer: timer)
                return
            }
            indexedSearchResultCount = readiness.resultCount
            didCompleteIndexedSearch = true
            indexedSearchWindow?.close()
            indexedSearchWindow = nil
        }
        if !didOpenSearch {
            guard let findItem = findMenuItem(title: "Find…", in: application.mainMenu) else {
                fail("The Cmd-F search menu command was not installed.", timer: timer)
                return
            }
            panes[1].onActivate?()
            window.makeFirstResponder(rightTable)
            guard rowIndex(named: "upload-source", in: rightTable) != nil else { return }
            _ = panes[1].selectEntries(named: ["upload-source"])
            guard panes[1].selectedEntries.contains(where: { $0.name == "upload-source" }) else { return }
            guard findItem.keyEquivalent == "f", findItem.keyEquivalentModifierMask.contains(.command),
                  let action = findItem.action,
                  application.sendAction(action, to: findItem.target, from: findItem) else {
                fail("Cmd-F did not open the native search window.", timer: timer)
                return
            }
            didOpenSearch = true
        }
        if didRevealSearchResult && !didRestoreSearchPane {
            let revealFolder = targetPath.appendingPathComponent("upload-source", isDirectory: true)
                .appendingPathComponent("search-nested", isDirectory: true)
            guard panes[1].navigation.location.localStandardizedURL == revealFolder.standardizedFileURL,
                  panes[1].selectedEntries.contains(where: { $0.name == "reveal-marker.txt" }) else {
                if let searchRevealRequestedAt, Date().timeIntervalSince(searchRevealRequestedAt) > 5 {
                    fail("Search result was not selected in the active pane; location=\(panes[1].router.displayString(for: panes[1].navigation.location)), selected=\(panes[1].selectedEntries.map(\.name)).", timer: timer)
                }
                return
            }
            panes[1].goToLocation(.local(targetPath))
            didRestoreSearchPane = true
            searchRestoreRequestedAt = Date()
            return
        }
        if !didOpenInspector {
        if !didOpenBatchRename {
            if !didRevealSearchResult {
                guard let searchWindow = application.windows.first(where: { $0.title == "Search" && $0.isVisible }),
                      let searchContent = searchWindow.contentView,
                      let searchController = searchWindow.windowController as? SearchWindowController,
                      let queryField = findView(searchContent, identifier: "search-query-field", as: NSSearchField.self),
                      let rootChoice = findView(searchContent, identifier: "search-root-choice", as: NSPopUpButton.self),
                      let resultsTable = findView(searchContent, identifier: "search-results-table", as: NSTableView.self),
                      let goToFile = findView(searchContent, identifier: "search-go-to-file", as: NSButton.self) else { return }
                if !didSubmitSearch {
                    guard rootChoice.item(at: 1)?.isEnabled == true else {
                        fail("Find Files did not receive the selected directory root.", timer: timer)
                        return
                    }
                    rootChoice.selectItem(at: 1)
                    searchWindow.makeFirstResponder(queryField)
                    queryField.stringValue = "*marker*"
                    searchCompletionGenerationBeforeSubmit = searchController.completedSearchGeneration
                    guard let action = queryField.action,
                          application.sendAction(action, to: queryField.target, from: queryField) else {
                        fail("The native search query action was not delivered.", timer: timer)
                        return
                    }
                    didSubmitSearch = true
                    searchRequestedAt = Date()
                }
                guard didSubmitSearch else { return }
                let readiness = searchController.readinessSnapshot
                guard readiness.completedGeneration > searchCompletionGenerationBeforeSubmit else {
                    if let searchRequestedAt, Date().timeIntervalSince(searchRequestedAt) > 30 {
                        fail("Selected-root search did not complete: rows=\(readiness.resultCount), searching=\(readiness.isSearching), status=\(readiness.status).", timer: timer)
                    }
                    return
                }
                guard !readiness.isSearching, readiness.resultCount == 1, resultsTable.numberOfRows == 1 else {
                    fail("Selected-root search result count=\(readiness.resultCount), tableRows=\(resultsTable.numberOfRows), rootChoice=\(rootChoice.indexOfSelectedItem), enabled=\(rootChoice.item(at: 1)?.isEnabled ?? false), selected=\(panes[1].selectedEntries.map(\.name)), status=\(readiness.status).", timer: timer)
                    return
                }
                resultsTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
                goToFile.performClick(nil)
                searchRevealRequestedAt = Date()
                didRevealSearchResult = true
                return
            }

            guard panes[1].navigation.location.localStandardizedURL == targetPath.standardizedFileURL,
                  rowIndex(named: "target-marker.txt", in: rightTable) != nil else {
                if let searchRestoreRequestedAt, Date().timeIntervalSince(searchRestoreRequestedAt) > 5 {
                    let rightStatus = findView(window.contentView!, identifier: "pane-right-status", as: NSTextField.self)?.stringValue ?? "missing"
                    fail("Search restore failed; location=\(panes[1].router.displayString(for: panes[1].navigation.location)), status=\(rightStatus).", timer: timer)
                }
                return
            }
            _ = panes[1].selectEntries(named: ["target-marker.txt"])
            window.makeFirstResponder(rightTable)
            application.windows.first(where: { $0.title == "Search" })?.close()
            guard let batchItem = findMenuItem(title: "Batch Rename…", in: application.mainMenu),
                  batchItem.keyEquivalent == "m",
                  batchItem.keyEquivalentModifierMask.contains([.command, .shift]),
                  let action = batchItem.action,
                  application.sendAction(action, to: batchItem.target, from: batchItem) else {
                fail("Cmd-Shift-M did not open the native batch rename preview.", timer: timer)
                return
            }
            didOpenBatchRename = true
        }
        guard let batchWindow = application.windows.first(where: { $0.title == "Batch Rename" && $0.isVisible }),
              let batchContent = batchWindow.contentView,
              let prefixField = findView(batchContent, identifier: "batch-rename-prefix", as: NSTextField.self),
              let previewTable = findView(batchContent, identifier: "batch-rename-preview-table", as: NSTableView.self),
              let applyButton = findView(batchContent, identifier: "batch-rename-apply", as: NSButton.self) else { return }
        if !didSetBatchPrefix {
            batchWindow.makeFirstResponder(prefixField)
            prefixField.stringValue = "preview-"
            NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: prefixField)
            didSetBatchPrefix = true
        }
        if !didRepeatBatchOpen {
            guard let batchItem = findMenuItem(title: "Batch Rename…", in: application.mainMenu),
                  let action = batchItem.action,
                  application.sendAction(action, to: batchItem.target, from: batchItem) else {
                fail("Reopening Batch Rename did not reuse its active preview.", timer: timer)
                return
            }
            initialBatchWindowNumber = batchWindow.windowNumber
            didRepeatBatchOpen = true
            return
        }
        guard batchWindow.windowNumber == initialBatchWindowNumber else {
            fail("Repeating Cmd-Shift-M replaced the active Batch Rename window.", timer: timer)
            return
        }
        guard previewTable.numberOfRows == 1,
              let newNameCell = previewTable.view(atColumn: 1, row: 0, makeIfNecessary: true) as? NSTableCellView,
              newNameCell.textField?.stringValue == "preview-target-marker.txt",
              applyButton.isEnabled,
              FileManager.default.fileExists(atPath: targetPath.appendingPathComponent("target-marker.txt").path) else { return }
            batchWindow.close()
            panes[1].onActivate?()
            panes[1].sort = .nameAscending
            window.makeFirstResponder(rightTable)
            guard let markerRow = rowIndex(named: "target-marker.txt", in: rightTable) else { return }
            rightTable.selectRowIndexes(IndexSet(integer: markerRow), byExtendingSelection: false)
            rightTable.keyDown(with: f3Event(for: window))
            didOpenInspector = true
        }
            guard let inspectorWindow = application.windows.first(where: { $0.title.hasPrefix("File Inspector") && $0.isVisible }) else { return }
            guard let inspectorContent = inspectorWindow.contentView,
                  let textView = findView(inspectorContent, identifier: "inspector-text-view", as: NSTextView.self),
                  let digestStatus = findView(inspectorContent, identifier: "inspector-digest-result", as: NSTextField.self),
                  let computeButton = findView(inspectorContent, identifier: "inspector-compute-hash", as: NSButton.self),
                  let expectedField = findView(inspectorContent, identifier: "inspector-expected-hash", as: NSTextField.self),
                  let verifyButton = findView(inspectorContent, identifier: "inspector-verify-hash", as: NSButton.self) else { return }
            if textView.string.contains("target fixture") { didPreviewInspectorText = true }
            guard didPreviewInspectorText else { return }
            let fixtureDigest = "f84a28d332c70e240fda936ecbd8adeb4abbcbc1a7d3de744d0cbe60e3df7cdc"
            if !didStartDigest {
                guard digestStatus.stringValue.contains("has not been computed") else {
                    fail("The Inspector computed SHA-256 before the explicit command.", timer: timer)
                    return
                }
                guard computeButton.isEnabled else { return }
                computeButton.performClick(nil)
                didStartDigest = true
            }
            guard didPreviewInspectorText else { return }
            if !didStartVerify {
                guard digestStatus.stringValue.contains(fixtureDigest),
                      digestStatus.stringValue.contains("14 bytes read") else { return }
                expectedField.stringValue = fixtureDigest
                guard verifyButton.isEnabled else { return }
                verifyButton.performClick(nil)
                didStartVerify = true
                return
            }
            let digestMatches = digestStatus.stringValue.contains("matches the expected digest")
            let fixtureURL = targetPath.appendingPathComponent("target-marker.txt")
            let fixtureExists = FileManager.default.fileExists(atPath: fixtureURL.path)
            let fixtureUnchanged = (try? Data(contentsOf: fixtureURL)) == Data("target fixture".utf8)
            guard digestMatches, fixtureExists, fixtureUnchanged else { return }
            if isRunningListerSearchSmoke { return }
            if !didRunListerSearchSmoke {
                isRunningListerSearchSmoke = true
                do {
                    try runListerSearchNavigationSmoke(appDelegate: appDelegate,
                        fixture: targetPath.deletingLastPathComponent()
                            .appendingPathComponent("lister-search", isDirectory: true)
                            .appendingPathComponent("lister-search-smoke.txt"))
                    didRunListerSearchSmoke = true
                    isRunningListerSearchSmoke = false
                } catch {
                    isRunningListerSearchSmoke = false
                    fail("Lister search/navigation smoke failed: \(error.localizedDescription)", timer: timer)
                    return
                }
            }
            inspectorWindow.close()
            window.makeFirstResponder(rightTable)
            guard let markerRow = rowIndex(named: "target-marker.txt", in: rightTable) else { return }
            rightTable.selectRowIndexes(IndexSet(integer: markerRow), byExtendingSelection: false)
            rightTable.keyDown(with: f5Event(for: window))
            didStartF5Copy = true
            return
        }
        if !didDismissOperationSummary {
            guard let sheet = window.attachedSheet else { return }
            if let content = sheet.contentView,
               findView(content, identifier: "transfer-progress-title", as: NSTextField.self) != nil { return }
            guard let content = sheet.contentView,
                  let okButton = findView(content, identifier: "operation-summary-acknowledge", as: NSButton.self)
                    ?? findButton(content, title: "OK") else {
                fail("The real file-operation summary sheet did not expose its OK button.", timer: timer)
                return
            }
            okButton.performClick(nil)
            if application.windows.first(where: { $0.title == "Operations" && $0.isVisible }) != nil,
               let item = findMenuItem(title: "Show/Hide Operations", in: application.mainMenu),
               let action = item.action {
                _ = application.sendAction(action, to: item.target, from: item)
            }
            didDismissOperationSummary = true
        }
        if !didCreateQueueSources { guard window.attachedSheet == nil else { return } }
        if !didStartExternalFileCreation {
            let copiedFile = leftPath.appendingPathComponent("target-marker.txt")
            guard leftTable.numberOfRows == 6,
                  (try? Data(contentsOf: copiedFile)) == Data("target fixture".utf8) else { return }
            guard let copySettledAt else {
                copySettledAt = Date()
                return
            }
            guard Date().timeIntervalSince(copySettledAt) >= 0.75 else { return }
            didStartExternalFileCreation = true
            let externalFile = leftPath.appendingPathComponent("external-added.txt")
            let writeTask = Task.detached(priority: .utility) {
                try Data("created outside the pane".utf8).write(to: externalFile)
            }
            Task { @MainActor [weak self] in
                do {
                    try await writeTask.value
                    self?.didCreateExternalFile = true
                } catch {
                    guard let self else { return }
                    self.fail("Could not create the isolated external FSEvents fixture: \(error.localizedDescription)", timer: timer)
                }
            }
            return
        }
        let externalFile = leftPath.appendingPathComponent("external-added.txt")
        if !didVerifyExternalFSEvents {
            guard didCreateExternalFile,
                  FileManager.default.fileExists(atPath: externalFile.path),
                  leftTable.numberOfRows == 7 else { return }
            didVerifyExternalFSEvents = true
        }

        let firstSource = targetPath.appendingPathComponent("queue-one.txt")
        let secondSource = targetPath.appendingPathComponent("queue-two.txt")
        let firstDestination = leftPath.appendingPathComponent("queue-one.txt")
        let secondDestination = leftPath.appendingPathComponent("queue-two.txt")
        if !didCreateQueueSources {
            do {
                try Data("queue fixture one".utf8).write(to: firstSource)
                try Data("queue fixture two".utf8).write(to: secondSource)
                didCreateQueueSources = true
            } catch {
                fail("Could not create isolated operation-queue fixtures: \(error.localizedDescription)", timer: timer)
                return
            }
            return
        }
        guard let firstRow = rowIndex(named: "queue-one.txt", in: rightTable),
              let secondRow = rowIndex(named: "queue-two.txt", in: rightTable) else { return }
        if !didOpenOperationsPanel {
            guard let item = findMenuItem(title: "Show/Hide Operations", in: application.mainMenu),
                  let action = item.action,
                  application.sendAction(action, to: item.target, from: item) else {
                fail("The Show/Hide Operations menu command was not delivered.", timer: timer)
                return
            }
            didOpenOperationsPanel = true
            return
        }
        guard let operationsWindow = application.windows.first(where: { $0.title == "Operations" && $0.isVisible }),
              let pause = findView(operationsWindow.contentView!, identifier: "operation-queue-pause", as: NSButton.self),
              let resume = findView(operationsWindow.contentView!, identifier: "operation-queue-resume", as: NSButton.self),
              let operationTable = findView(operationsWindow.contentView!, identifier: "operation-queue-table", as: NSTableView.self) else { return }
        if !didPauseQueue {
            guard pause.isEnabled else { return }
            do { try setTransferSmokeConfirmation(true, app: appDelegate) }
            catch { fail(error.localizedDescription, timer: timer); return }
            pause.performClick(nil)
            didPauseQueue = true
            return
        }
        if !didStartFirstQueuedCopy {
            guard window.attachedSheet == nil else { return }
            guard queueCopy(at: firstRow, from: rightTable, in: window) else {
                fail("The first copy did not expose F2 in its destination sheet.", timer: timer); return
            }
            didStartFirstQueuedCopy = true
            return
        }
        if !didStartSecondQueuedCopy {
            guard window.attachedSheet == nil else { return }
            guard queueCopy(at: secondRow, from: rightTable, in: window) else {
                fail("The second copy did not expose F2 in its destination sheet.", timer: timer); return
            }
            didStartSecondQueuedCopy = true
            return
        }
        if !didCheckPausedDestinations {
            guard operationTable.numberOfRows >= 2,
                  tableContainsRow(containing: "queue-one.txt", in: operationTable),
                  tableContainsRow(containing: "queue-two.txt", in: operationTable),
                  !FileManager.default.fileExists(atPath: firstDestination.path),
                  !FileManager.default.fileExists(atPath: secondDestination.path) else { return }
            didCheckPausedDestinations = true
        }
        if !didResumeQueue {
            guard resume.isEnabled else { return }
            do { try setTransferSmokeConfirmation(false, app: appDelegate) }
            catch { fail(error.localizedDescription, timer: timer); return }
            resume.performClick(nil)
            didResumeQueue = true
            return
        }
        let firstBytes = try? Data(contentsOf: firstDestination)
        let secondBytes = try? Data(contentsOf: secondDestination)
        guard firstBytes == Data("queue fixture one".utf8),
              secondBytes == Data("queue fixture two".utf8),
              operationState(named: "queue-one.txt", in: operationTable) == "Completed",
              operationState(named: "queue-two.txt", in: operationTable) == "Completed" else { return }
        if window.attachedSheet != nil {
            fail("A queued copy opened a completion sheet.", timer: timer)
            return
        }
        if !didVerifyQueuedCopies {
            didVerifyQueuedCopies = true
            return
        }
        return
    }

    private func queueCopy(at row: Int, from table: CommanderTableView, in window: NSWindow) -> Bool {
        table.onActivate?()
        window.makeFirstResponder(table)
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.keyDown(with: f5Event(for: window))
        guard let sheet = window.attachedSheet, let content = sheet.contentView,
              let queue = findView(content, identifier: "transfer-destination-queue", as: NSButton.self),
              queue.isEnabled else { return false }
        sendTransferSmokeKey(120, "\u{f705}", to: sheet)
        return true
    }

    private func advancePaneSourcesSmoke(window: NSWindow, panes: [PaneViewController], leftTable: CommanderTableView,
                                         rightTable: CommanderTableView, timer: Timer) {
        let phaseTimeout: TimeInterval = paneSourcesPhase == 8 ? 300 : 40
        let packed = smokeOutput.appendingPathComponent("smoke-packed.zip")
        let operationsWindow = application.windows.first(where: { $0.title == "Operations" })
        let operationsTable = operationsWindow?.contentView.flatMap {
            findView($0, identifier: "operation-queue-table", as: NSTableView.self)
        }
        let packedOutputReady = paneSourcesPhase == 8
            && FileManager.default.fileExists(atPath: packed.path)
            && operationState(named: "smoke-packed.zip", in: operationsTable) == "Completed"
        if let started = paneSourcesPhaseStartedAt, Date().timeIntervalSince(started) > phaseTimeout, !packedOutputReady {
            let remoteNames = (try? FileManager.default.contentsOfDirectory(atPath: remoteRoot.path)) ?? []
            let remoteStatus = window.contentView.flatMap { findView($0, identifier: "pane-left-status", as: NSTextField.self)?.stringValue } ?? "missing"
            let remoteLocation = panes[0].router.displayString(for: panes[0].navigation.location)
            let destinationLocation = panes[1].router.displayString(for: panes[1].navigation.location)
            let visibleNames = (0..<leftTable.numberOfRows).compactMap { row in
                (leftTable.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue
            }
            let sheetTitle = window.attachedSheet?.title ?? "none"
            let outputNames = (try? FileManager.default.contentsOfDirectory(atPath: tarGzipOutput.path)) ?? []
            let unpackNames = (try? FileManager.default.contentsOfDirectory(atPath: unpackTarget.path)) ?? []
            let unpackSourceNames = (try? FileManager.default.contentsOfDirectory(
                atPath: unpackTarget.appendingPathComponent("upload-source", isDirectory: true).path
            )) ?? []
            let unpackedFile = unpackTarget.appendingPathComponent("upload-source/remote-upload.txt")
            let unpackedContents = (try? String(contentsOf: unpackedFile, encoding: .utf8)) ?? "missing-or-invalid-UTF8"
            let operationsWindow = application.windows.first(where: { $0.title == "Operations" })
            let operationsTable = operationsWindow?.contentView.flatMap {
                findView($0, identifier: "operation-queue-table", as: NSTableView.self)
            }
            let operationNames = operationsTable.flatMap { table -> [String]? in
                guard let column = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == "operation-name" }) else { return nil }
                return (0..<table.numberOfRows).compactMap { row in
                    let cell = table.view(atColumn: column, row: row, makeIfNecessary: true)
                    return (cell as? NSTableCellView)?.textField?.stringValue ?? (cell as? NSTextField)?.stringValue
                }
            } ?? []
            let copyState = operationState(named: "tar-gzip-output", in: operationsTable)
            let cpioCopyState = operationState(named: "download-target", in: operationsTable)
            let targetCopyState = operationState(named: "target-marker.txt", in: operationsTable)
            let packedArchive = smokeOutput.appendingPathComponent("smoke-packed.zip")
            let packedArchiveExists = FileManager.default.fileExists(atPath: packedArchive.path)
            let packedArchiveIsValid = packedArchiveExists && isValidZip(packedArchive)
            let packState = operationState(named: "smoke-packed.zip", in: operationsTable)
            let smokeOutputNames = (try? FileManager.default.contentsOfDirectory(atPath: smokeOutput.path)) ?? []
            let archiveContainsMarker = (try? ZipArchive(url: archiveURL).entries.contains {
                $0.path == "target-marker.txt"
            }) ?? false
            let archiveVisibleNames = (0..<rightTable.numberOfRows).compactMap { row in
                (rightTable.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue
            }
            let archiveSelectedNames = panes[1].selectedEntries.map(\.name)
            let extractState = operationState(named: "Extract", in: operationsTable)
            let destinationStatus = findView(panes[1].view, identifier: "pane-right-status", as: NSTextField.self)?.stringValue ?? "missing"
            fputs("PANE_SOURCE_DESTINATION_STATE location=\(destinationLocation) snapshot=\(panes[1].listingSnapshot.location.displayString) generation=\(panes[1].listingSnapshot.generation) loading=\(panes[1].isListingInProgress) status=\(destinationStatus).\n", stderr)
            fail("Typed pane/archive/remote smoke timed out in phase \(paneSourcesPhase); remoteNames=\(remoteNames), remoteLocation=\(remoteLocation), destinationLocation=\(destinationLocation), selected=\(panes[0].selectedEntries.map(\.name)), archiveSelectedNames=\(archiveSelectedNames), archiveSelectionRows=\(rightTable.selectedRowIndexes), deleteRequested=\(didRequestArchiveEntryDelete), archiveRefreshRequested=\(didRefreshArchiveBeforeDelete), waitingForSummaryDismissal=\(waitingForOperationSummaryDismissal), attachedSheet=\(window.attachedSheet != nil), status=\(remoteStatus), leftRows=\(leftTable.numberOfRows), visibleNames=\(visibleNames), archiveVisibleNames=\(archiveVisibleNames), archiveContainsMarker=\(archiveContainsMarker), smokeOutputNames=\(smokeOutputNames), packedArchiveExists=\(packedArchiveExists), packedArchiveIsValid=\(packedArchiveIsValid), packState=\(packState), sheet=\(sheetTitle), outputNames=\(outputNames), unpackNames=\(unpackNames), unpackSourceNames=\(unpackSourceNames), unpackedContents=\(unpackedContents), operationNames=\(operationNames), targetCopyState=\(targetCopyState), tarGzipCopyState=\(copyState), cpioCopyState=\(cpioCopyState), extractState=\(extractState).", timer: timer)
            return
        }
        func advance(_ phase: Int) {
            paneSourcesPhase = phase
            paneSourcesPhaseStartedAt = Date()
        }
        switch paneSourcesPhase {
        case 0:
            let leftGeneration = panes[0].listingSnapshot.generation
            let rightGeneration = panes[1].listingSnapshot.generation
            panes[0].createTab()
            panes[0].goToLocation(.local(targetPath))
            panes[1].createTab()
            panes[1].goToLocation(.local(smokeOutput))
            guard awaitListing(panes[0], after: leftGeneration, matching: { $0.location == .local(self.targetPath) }) != nil,
                  awaitListing(panes[1], after: rightGeneration, matching: { $0.location == .local(self.smokeOutput) }) != nil else {
                fail("Initial typed-pane listings did not commit.", timer: timer)
                return
            }
            advance(1)
        case 1:
            guard panes[0].navigation.location.localStandardizedURL == targetPath.standardizedFileURL,
                  panes[0].cursorEntry?.name == "..",
                  panes[1].navigation.location.localStandardizedURL == smokeOutput.standardizedFileURL else { return }
            let generation = panes[0].listingSnapshot.generation
            leftTable.keyDown(with: returnEvent(for: window))
            guard awaitListing(panes[0], after: generation,
                               matching: { $0.location == .local(self.targetPath.deletingLastPathComponent()) }) != nil else {
                fail("Parent Return did not commit its listing.", timer: timer)
                return
            }
            advance(55)
        case 2:
            guard case .archive(let url, let inner) = panes[0].navigation.location,
                  url.standardizedFileURL == archiveURL.standardizedFileURL, inner.isEmpty,
                  panes[0].cursorEntry?.name == ".." else { return }
            let generation = panes[0].listingSnapshot.generation
            leftTable.keyDown(with: returnEvent(for: window))
            guard awaitListing(panes[0], after: generation,
                               matching: { $0.location == .local(self.targetPath) }) != nil else {
                fail("Archive-root parent navigation did not commit its listing.", timer: timer)
                return
            }
            advance(51)
        case 52:
            guard case .archive(let url, let inner) = panes[0].navigation.location,
                  url.standardizedFileURL == archiveURL.standardizedFileURL, inner.isEmpty,
                  panes[0].cursorEntry?.name == "..",
                  let row = rowIndex(named: "archive-source", in: leftTable) else { return }
            let generation = panes[0].listingSnapshot.generation
            leftTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            leftTable.keyDown(with: returnEvent(for: window))
            let folderLocation = PaneLocation.archive(archiveURL: archiveURL, innerPath: "archive-source")
            guard awaitListing(panes[0], after: generation,
                               matching: { $0.location == folderLocation }) != nil else {
                fail("Archive child navigation did not commit its listing.", timer: timer)
                return
            }
            advance(3)
        case 3:
            guard case .archive(let url, let inner) = panes[0].navigation.location,
                  url.standardizedFileURL == archiveURL.standardizedFileURL, inner == "archive-source",
                  panes[0].cursorEntry?.name == "..",
                  let row = rowIndex(named: "archive-payload.txt", in: leftTable) else { return }
            if operationsWindow?.isVisible != true {
                guard let operations = findMenuItem(title: "Show/Hide Operations", in: application.mainMenu),
                      let action = operations.action,
                      application.sendAction(action, to: operations.target, from: operations) else {
                    fail("Could not open the Operations panel before archive extraction.", timer: timer)
                    return
                }
            }
            panes[0].onActivate?()
            leftTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            paneSourcesTerminalGeneration = appDelegate.operationPresenter.terminalSnapshot.generation
            leftTable.keyDown(with: f5Event(for: window))
            advance(4)
        case 4:
            let extracted = smokeOutput.appendingPathComponent("archive-payload.txt")
            // The row can read "Completed" from the queue snapshot before the completion handler
            // runs; its late pane refresh would then drop the cursor target of the next navigation.
            guard (try? Data(contentsOf: extracted)) == Data("archive smoke payload".utf8),
                  operationState(named: "archive-payload.txt", in: operationsTable) == "Completed",
                  appDelegate.operationPresenter.terminalSnapshot.generation > paneSourcesTerminalGeneration else { return }
            if waitingForOperationSummaryDismissal || window.attachedSheet != nil {
                guard acknowledgeOperationSummary(in: window) else { return }
            }
            guard rowIndex(named: "..", in: leftTable) != nil else { return }
            panes[0].onActivate?()
            _ = panes[0].selectEntries(named: [".."])
            guard panes[0].cursorEntry?.name == ".." else { return }
            window.makeFirstResponder(leftTable)
            leftTable.keyDown(with: returnEvent(for: window))
            // A late operation-completion refresh takes over the in-flight parent navigation; the cursor
            // must still land on the folder that was left (checked in phase 5).
            guard panes[0].isListingInProgress else {
                fail("Parent Return did not start a listing before the takeover refresh.", timer: timer)
                return
            }
            panes[0].refresh()
            advance(5)
        case 5:
            guard case .archive(let url, let inner) = panes[0].navigation.location,
                  url.standardizedFileURL == archiveURL.standardizedFileURL, inner.isEmpty,
                  panes[0].cursorEntry?.name == "archive-source",
                  rowIndex(named: "..", in: leftTable) != nil else { return }
            panes[0].onActivate?()
            _ = panes[0].selectEntries(named: [".."])
            guard panes[0].cursorEntry?.name == ".." else { return }
            leftTable.keyDown(with: returnEvent(for: window))
            advance(6)
        case 6:
            guard panes[0].navigation.location.localStandardizedURL == targetPath.standardizedFileURL,
                  panes[0].cursorEntry?.name == archiveURL.lastPathComponent,
                  let row = rowIndex(named: "upload-source", in: leftTable) else { return }
            panes[0].onActivate?()
            leftTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            if application.windows.first(where: { $0.title == "Operations" })?.isVisible != true {
                guard let operations = findMenuItem(title: "Show/Hide Operations", in: application.mainMenu),
                      let action = operations.action,
                      application.sendAction(action, to: operations.target, from: operations) else {
                    fail("Could not open the Operations panel before Pack.", timer: timer)
                    return
                }
            }
            panes[0].onActivate?()
            window.makeFirstResponder(leftTable)
            leftTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            guard panes[0].selectedEntries.contains(where: { $0.name == "upload-source" }) else { return }
            guard let packItem = findMenuItem(title: "Pack…", in: application.mainMenu),
                  let packAction = packItem.action, packItem.isEnabled else {
                fail("Pack menu command is missing or disabled for a local pane.", timer: timer)
                return
            }
            let packHandled = application.sendAction(packAction, to: packItem.target, from: packItem)
            guard packHandled else {
                fail("Pack menu command could not be invoked.", timer: timer)
                return
            }
            advance(7)
        case 7:
            guard let sheet = window.attachedSheet, let content = sheet.contentView,
                  let name = findView(content, identifier: "pack-archive-name", as: NSTextField.self),
                  let compression = findView(content, identifier: "pack-compression", as: NSPopUpButton.self),
                  let format = findView(content, identifier: "pack-format", as: NSPopUpButton.self),
                  let move = findView(content, identifier: "pack-move", as: NSButton.self),
                  let separate = findView(content, identifier: "pack-separate", as: NSButton.self),
                  let includeSubdirectories = findView(content, identifier: "pack-include-subdirectories", as: NSButton.self),
                  let pack = findButton(content, title: "Pack") else { return }
            name.stringValue = "smoke-packed"
            guard format.selectedItem?.representedObject as? ArchiveFormat == .zip else {
                fail("Pack dialog did not default to ZIP.", timer: timer)
                return
            }
            move.state = .off
            separate.state = .off
            includeSubdirectories.state = .on
            compression.selectItem(at: 0)
            pack.performClick(nil)
            advance(8)
        case 8:
            guard packedOutputReady else { return }
            guard isValidZip(packed) else {
                fail("Queued Pack output is not a valid ZIP archive.", timer: timer)
                return
            }
            if waitingForOperationSummaryDismissal || window.attachedSheet != nil {
                guard acknowledgeOperationSummary(in: window) else { return }
            }
            if operationsWindow?.isVisible == true {
                guard let operations = findMenuItem(title: "Show/Hide Operations", in: application.mainMenu),
                      let action = operations.action,
                      application.sendAction(action, to: operations.target, from: operations) else {
                    fail("Could not close the Operations panel after verifying queued Pack.", timer: timer)
                    return
                }
            }
            panes[0].goToLocation(.local(unpackTarget))
            panes[1].goToLocation(.local(smokeOutput))
            advance(9)
        case 9:
            guard panes[0].navigation.location.localStandardizedURL == unpackTarget.standardizedFileURL,
                  panes[1].navigation.location.localStandardizedURL == smokeOutput.standardizedFileURL,
                  let row = rowIndex(named: "smoke-packed.zip", in: rightTable) else { return }
            panes[1].onActivate?()
            rightTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            rightTable.keyDown(with: optionF9Event(for: window))
            advance(10)
        case 10:
            if let sheet = window.attachedSheet,
               let content = sheet.contentView,
               let fileMask = findView(content, identifier: "unpack-file-mask", as: NSTextField.self),
               let unpack = findButton(content, title: "Unpack") {
                guard fileMask.stringValue == "*" else {
                    fail("Unpack dialog did not default its file mask to '*'.", timer: timer)
                    return
                }
                unpack.performClick(nil)
                return
            }
            let unpacked = unpackTarget.appendingPathComponent("upload-source/remote-upload.txt")
            guard (try? Data(contentsOf: unpacked)) == Data("byte-identical remote transfer".utf8) else { return }
            let operationsWindow = application.windows.first(where: { $0.title == "Operations" })
            let operationsTable = operationsWindow?.contentView.flatMap {
                findView($0, identifier: "operation-queue-table", as: NSTableView.self)
            }
            guard operationState(named: "unpack-target", in: operationsTable) == "Completed" else { return }
            if waitingForOperationSummaryDismissal || window.attachedSheet != nil {
                guard acknowledgeOperationSummary(in: window) else { return }
            }
            panes[1].goToLocation(.archive(archiveURL: archiveURL, innerPath: ""))
            panes[0].goToLocation(.local(targetPath))
            advance(11)
        case 11:
            guard case .archive(let url, let inner) = panes[1].navigation.location,
                  url.standardizedFileURL == archiveURL.standardizedFileURL, inner.isEmpty,
                  let row = rowIndex(named: "target-marker.txt", in: leftTable) else { return }
            panes[0].onActivate?()
            leftTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            leftTable.keyDown(with: f5Event(for: window))
            advance(12)
        case 12:
            let archiveContainsMarker = (try? ZipArchive(url: archiveURL).entries.contains {
                $0.path == "target-marker.txt"
            }) ?? true
            if didRequestArchiveEntryDelete,
               let delete = immediateDeleteButton(in: window.attachedSheet?.contentView, for: "target-marker.txt") {
                didConfirmArchiveEntryDelete = true
                delete.performClick(nil)
                return
            }
            if waitingForOperationSummaryDismissal || window.attachedSheet != nil {
                guard acknowledgeOperationSummary(in: window) else { return }
            }
            if !didRequestArchiveEntryDelete {
                guard archiveContainsMarker else { return }
                if !didRefreshArchiveBeforeDelete {
                    didRefreshArchiveBeforeDelete = true
                    panes[1].refresh(selecting: "target-marker.txt")
                    return
                }
                panes[1].onActivate?()
                _ = panes[1].selectEntries(named: ["target-marker.txt"])
                if !panes[1].selectedEntries.contains(where: { $0.name == "target-marker.txt" }) {
                    panes[1].markEntries(named: ["target-marker.txt"])
                }
                guard panes[1].selectedEntries.contains(where: { $0.name == "target-marker.txt" }) else { return }
                rightTable.keyDown(with: f8Event(for: window))
                didRequestArchiveEntryDelete = true
                return
            }
            guard !archiveContainsMarker else { return }
            guard didConfirmArchiveEntryDelete else {
                fail("Archive entry deletion did not require explicit immediate-deletion confirmation.", timer: timer)
                return
            }
            guard case .archive(let url, let inner) = panes[1].navigation.location,
                  url.standardizedFileURL == archiveURL.standardizedFileURL, inner.isEmpty,
                  rowIndex(named: "archive-source", in: rightTable) != nil,
                  rowIndex(named: "target-marker.txt", in: rightTable) == nil else { return }
            panes[1].goToLocation(.local(smokeOutput))
            advance(13)
        case 13:
            guard panes[1].navigation.location.localStandardizedURL == smokeOutput.standardizedFileURL,
                  let item = findMenuItem(title: "Connect to Remote…", in: application.mainMenu),
                  let action = item.action else { return }
            panes[0].onActivate?()
            _ = application.sendAction(action, to: item.target, from: item)
            advance(14)
        case 14:
            guard let connection = application.windows.first(where: { $0.title == "Connect to Remote Server" && $0.isVisible }),
                  let content = connection.contentView,
                  let protocolPicker = findView(content, identifier: "remote-protocol-picker", as: NSPopUpButton.self),
                  let host = findView(content, identifier: "remote-host", as: NSTextField.self),
                  let username = findView(content, identifier: "remote-username", as: NSTextField.self),
                  let connect = findView(content, identifier: "remote-connect", as: NSButton.self),
                  let validation = findView(content, identifier: "remote-validation", as: NSTextField.self) else { return }
            protocolPicker.selectItem(at: 0)
            if let action = protocolPicker.action { _ = application.sendAction(action, to: protocolPicker.target, from: protocolPicker) }
            host.stringValue = ""
            username.stringValue = ""
            connect.performClick(nil)
            guard validation.stringValue.contains("valid port") else { return }
            guard let profilePicker = findView(content, identifier: "remote-profile-picker", as: NSPopUpButton.self) else { return }
            profilePicker.selectItem(at: 1)
            if let action = profilePicker.action { _ = application.sendAction(action, to: profilePicker.target, from: profilePicker) }
            advance(15)
        case 15:
            guard let connection = application.windows.first(where: { $0.title == "Connect to Remote Server" && $0.isVisible }),
                  let connect = findView(connection.contentView!, identifier: "remote-connect", as: NSButton.self) else { return }
            connect.performClick(nil)
            advance(16)
        case 16:
            guard case .remote(let profileID, let path) = panes[0].navigation.location,
                  profileID == remoteProfile.id, path == remoteRoot.path,
                  panes[0].cursorEntry?.name == ".." else { return }
            leftTable.keyDown(with: returnEvent(for: window))
            advance(53)
        case 17:
            guard panes[1].navigation.location.localStandardizedURL == uploadSource.standardizedFileURL,
                  let row = rowIndex(named: "remote-upload.txt", in: rightTable) else { return }
            uploadTerminalGeneration = appDelegate.operationTerminalSnapshot.generation
            panes[1].onActivate?()
            rightTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            rightTable.keyDown(with: f5Event(for: window))
            advance(18)
        case 18:
            let uploadTerminal = appDelegate.operationTerminalSnapshot
            guard uploadTerminal.generation > uploadTerminalGeneration else { return }
            guard uploadTerminal.title?.contains("remote-upload.txt") == true, uploadTerminal.state == "completed" else {
                fail("Remote upload did not finish successfully: \(uploadTerminal.title ?? "unknown") (\(uploadTerminal.state ?? "missing")).", timer: timer)
                return
            }
            let uploaded = remoteRoot.appendingPathComponent("remote-upload.txt")
            guard (try? Data(contentsOf: uploaded)) == Data("byte-identical remote transfer".utf8) else { return }
            if waitingForOperationSummaryDismissal || window.attachedSheet != nil {
                guard acknowledgeOperationSummary(in: window) else { return }
            }
            advance(19)
        case 19:
            if !didRequestDownloadDestinationNavigation {
                downloadDestinationNavigationGeneration = panes[1].listingSnapshot.generation
                panes[1].goToLocation(.local(downloadTarget))
                didRequestDownloadDestinationNavigation = true
                return
            }
            guard awaitListing(panes[1], after: downloadDestinationNavigationGeneration,
                               matching: { $0.location == .local(self.downloadTarget) }) != nil else {
                fail("Local destination pane did not commit its requested remote-download target navigation.", timer: timer)
                return
            }
            guard let row = rowIndex(named: "remote-upload.txt", in: leftTable) else { return }
            downloadTerminalGeneration = appDelegate.operationTerminalSnapshot.generation
            downloadDestinationListingGeneration = panes[1].listingSnapshot.generation
            panes[0].onActivate?()
            leftTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            leftTable.keyDown(with: f5Event(for: window))
            advance(20)
        case 20:
            let downloadTerminal = appDelegate.operationTerminalSnapshot
            guard downloadTerminal.generation > downloadTerminalGeneration else { return }
            guard downloadTerminal.title?.contains("remote-upload.txt") == true, downloadTerminal.state == "completed" else {
                fail("Remote download did not finish successfully: \(downloadTerminal.title ?? "unknown") (\(downloadTerminal.state ?? "missing")).", timer: timer)
                return
            }
            let downloaded = downloadTarget.appendingPathComponent("remote-upload.txt")
            guard awaitListing(panes[1], after: downloadDestinationListingGeneration,
                               matching: { snapshot in
                                   snapshot.location == .local(self.downloadTarget) &&
                                   snapshot.entries.contains(where: { $0.name == downloaded.lastPathComponent })
                               }) != nil else {
                fail("Completed remote download did not refresh and commit the local destination listing.", timer: timer)
                return
            }
            guard (try? Data(contentsOf: downloaded)) == Data("byte-identical remote transfer".utf8) else { return }
            if waitingForOperationSummaryDismissal || window.attachedSheet != nil {
                guard acknowledgeOperationSummary(in: window) else { return }
            }
            leftTable.keyDown(with: f7Event(for: window))
            advance(21)
        case 21:
            guard let sheet = window.attachedSheet, let sheetContent = sheet.contentView,
                  containsLabel("New Folder", in: sheetContent),
                  let field = findEditableTextField(sheetContent),
                  let create = findButton(sheetContent, title: "Continue") else { return }
            field.stringValue = "smoke-remote-folder"
            create.performClick(nil)
            advance(22)
        case 22:
            let folder = remoteRoot.appendingPathComponent("smoke-remote-folder", isDirectory: true)
            guard FileManager.default.fileExists(atPath: folder.path),
                  !appDelegate.operationPresenter.hasPendingOperations else { return }
            if waitingForOperationSummaryDismissal {
                guard window.attachedSheet == nil else { return }
                waitingForOperationSummaryDismissal = false
            } else if window.attachedSheet != nil {
                _ = acknowledgeOperationSummary(in: window)
                return
            }
            guard !panes[0].isListingInProgress,
                  panes[0].selectEntries(named: ["remote-upload.txt"]).isEmpty,
                  panes[0].selectedEntries.map(\.name) == ["remote-upload.txt"] else { return }
            leftTable.keyDown(with: f2Event(for: window))
            advance(23)
        case 23:
            guard let sheet = window.attachedSheet, let sheetContent = sheet.contentView,
                  let field = findView(sheetContent, identifier: "transfer-destination-field", as: NSTextField.self),
                  let rename = findView(sheetContent, identifier: "transfer-destination-confirm", as: NSButton.self) else { return }
            field.stringValue = "remote-renamed.txt"
            rename.performClick(nil)
            advance(24)
        case 24:
            guard FileManager.default.fileExists(atPath: remoteRoot.appendingPathComponent("remote-renamed.txt").path) else { return }
            if window.attachedSheet != nil {
                _ = acknowledgeOperationSummary(in: window)
                return
            }
            guard let row = rowIndex(named: "remote-renamed.txt", in: leftTable) else { return }
            leftTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            leftTable.keyDown(with: f8Event(for: window))
            advance(25)
        case 25:
            guard let delete = immediateDeleteButton(in: window.attachedSheet?.contentView, for: "remote-renamed.txt") else { return }
            delete.performClick(nil)
            advance(26)
        case 26:
            guard !FileManager.default.fileExists(atPath: remoteRoot.appendingPathComponent("remote-renamed.txt").path) else { return }
            if window.attachedSheet != nil {
                _ = acknowledgeOperationSummary(in: window)
                return
            }
            guard !panes[0].isListingInProgress,
                  let disconnect = findMenuItem(title: "Disconnect Remote", in: application.mainMenu),
                  let action = disconnect.action else { return }
            panes[0].onActivate?()
            guard application.sendAction(action, to: disconnect.target, from: disconnect) else {
                fail("Disconnect Remote menu command was not delivered.", timer: timer)
                return
            }
            panes[1].onActivate?()
            advance(27)
        case 27:
            let status = window.contentView.flatMap { findView($0, identifier: "pane-left-status", as: NSTextField.self)?.stringValue } ?? ""
            guard panes[0].currentConnectionState == .disconnected,
                  !panes[0].isListingInProgress,
                  status.localizedCaseInsensitiveContains("disconnected") else { return }
            panes[0].closeTab()
            panes[1].closeTab()
            if panes[0].navigation.location.localStandardizedURL != leftPath.standardizedFileURL {
                panes[0].goToLocation(.local(leftPath))
            }
            if panes[1].navigation.location.localStandardizedURL != rightPath.standardizedFileURL {
                panes[1].goToLocation(.local(rightPath))
            }
            advance(28)
        case 28:
            guard panes[0].navigation.location.localStandardizedURL == leftPath.standardizedFileURL,
                  panes[1].navigation.location.localStandardizedURL == rightPath.standardizedFileURL,
                  panes[0].listingSnapshot.location.localStandardizedURL == leftPath.standardizedFileURL,
                  panes[1].listingSnapshot.location.localStandardizedURL == rightPath.standardizedFileURL,
                  !panes[0].isListingInProgress, !panes[1].isListingInProgress else { return }
            panes[0].goToLocation(.local(packCancellationSource.deletingLastPathComponent()))
            panes[1].goToLocation(.local(smokeOutput))
            advance(29)
        case 29:
            if window.attachedSheet != nil {
                _ = acknowledgeOperationSummary(in: window)
                return
            }
            if waitingForOperationSummaryDismissal {
                _ = acknowledgeOperationSummary(in: window)
                return
            }
            guard panes[0].navigation.location.localStandardizedURL == packCancellationSource.deletingLastPathComponent().standardizedFileURL,
                  panes[1].navigation.location.localStandardizedURL == smokeOutput.standardizedFileURL,
                  let row = rowIndex(named: packCancellationSource.lastPathComponent, in: leftTable) else { return }
            panes[0].onActivate?()
            leftTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            if application.windows.first(where: { $0.title == "Operations" })?.isVisible != true {
                guard let operations = findMenuItem(title: "Show/Hide Operations", in: application.mainMenu),
                      let action = operations.action,
                      application.sendAction(action, to: operations.target, from: operations) else {
                    fail("Could not open the Operations panel for Pack cancellation.", timer: timer)
                    return
                }
            }
            panes[0].onActivate?()
            window.makeFirstResponder(leftTable)
            leftTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            guard panes[0].selectedEntries.contains(where: { $0.name == packCancellationSource.lastPathComponent }) else { return }
            guard let packItem = findMenuItem(title: "Pack…", in: application.mainMenu),
                  let packAction = packItem.action, packItem.isEnabled else {
                fail("Pack menu command is missing or disabled for Pack cancellation.", timer: timer)
                return
            }
            let packHandled = application.sendAction(packAction, to: packItem.target, from: packItem)
            guard packHandled else {
                fail("Pack menu command could not be started for cancellation.", timer: timer)
                return
            }
            advance(30)
        case 30:
            guard let sheet = window.attachedSheet, let content = sheet.contentView,
                  let name = findView(content, identifier: "pack-archive-name", as: NSTextField.self),
                  let compression = findView(content, identifier: "pack-compression", as: NSPopUpButton.self),
                  let pack = findButton(content, title: "Pack") else { return }
            name.stringValue = "cancelled-pack"
            compression.selectItem(at: 0)
            pack.performClick(nil)
            advance(31)
        case 31:
            guard let operationsWindow = application.windows.first(where: { $0.title == "Operations" && $0.isVisible }),
                  let operationsContent = operationsWindow.contentView,
                  let operationsTable = findView(operationsContent, identifier: "operation-queue-table", as: NSTableView.self),
                  tableContainsRow(containing: "Pack Archive", in: operationsTable),
                  let cancel = findView(operationsContent, identifier: "operation-queue-cancel-active", as: NSButton.self) else { return }
            let partialSize = cancelledPackStagingFiles.compactMap { url -> Int64? in
                let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
                return (attributes?[.size] as? NSNumber)?.int64Value
            }.max() ?? 0
            guard partialSize > 4_096, cancel.isEnabled else { return }
            cancel.performClick(nil)
            advance(32)
        case 32:
            let fileExists = FileManager.default.fileExists(atPath: cancelledPackArchive.path)
            let stagingFilesRemain = !cancelledPackStagingFiles.isEmpty
            let operationsContent = application.windows.first(where: { $0.title == "Operations" })?.contentView
            let operationsTable = operationsContent.flatMap { findView($0, identifier: "operation-queue-table", as: NSTableView.self) }
            let packState = operationState(named: "cancelled-pack.zip", in: operationsTable)
            guard !fileExists, !stagingFilesRemain, packState == "Cancelled" else { return }
            if window.attachedSheet != nil {
                _ = acknowledgeOperationSummary(in: window)
                return
            }
            if waitingForOperationSummaryDismissal {
                _ = acknowledgeOperationSummary(in: window)
                return
            }
            if application.windows.first(where: { $0.title == "Operations" })?.isVisible == true {
                guard let operations = findMenuItem(title: "Show/Hide Operations", in: application.mainMenu),
                      let action = operations.action,
                      application.sendAction(action, to: operations.target, from: operations) else {
                    fail("Could not close the Operations panel after cancelling Pack.", timer: timer)
                    return
                }
            }
            try? FileManager.default.removeItem(at: packCancellationSource.deletingLastPathComponent())
            panes[0].goToLocation(.local(leftPath))
            panes[1].goToLocation(.local(rightPath))
            advance(33)
        case 33:
            guard panes[0].navigation.location.localStandardizedURL == leftPath.standardizedFileURL,
                  panes[1].navigation.location.localStandardizedURL == rightPath.standardizedFileURL,
                  !FileManager.default.fileExists(atPath: cancelledPackArchive.path) else { return }
            panes[0].goToLocation(.local(targetPath))
            panes[1].goToLocation(.local(tarGzipOutput))
            advance(34)
        case 34:
            guard panes[0].navigation.location.localStandardizedURL == targetPath.standardizedFileURL,
                  panes[1].navigation.location.localStandardizedURL == tarGzipOutput.standardizedFileURL,
                  let row = rowIndex(named: tarGzipArchiveURL.lastPathComponent, in: leftTable) else { return }
            leftTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            leftTable.keyDown(with: returnEvent(for: window))
            advance(35)
        case 35:
            guard case .archive(let url, let inner) = panes[0].navigation.location,
                  url.standardizedFileURL == tarGzipArchiveURL.standardizedFileURL, inner.isEmpty,
                  let row = rowIndex(named: "archive-source", in: leftTable) else { return }
            leftTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            leftTable.keyDown(with: returnEvent(for: window))
            advance(36)
        case 36:
            guard case .archive(let url, let inner) = panes[0].navigation.location,
                  url.standardizedFileURL == tarGzipArchiveURL.standardizedFileURL, inner == "archive-source",
                  let row = rowIndex(named: "archive-payload.txt", in: leftTable) else { return }
            panes[0].onActivate?()
            leftTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            leftTable.keyDown(with: f5Event(for: window))
            advance(37)
        case 37:
            let extracted = tarGzipOutput.appendingPathComponent("archive-payload.txt")
            guard (try? Data(contentsOf: extracted)) == Data("archive smoke payload".utf8) else { return }
            let operationsWindow = application.windows.first(where: { $0.title == "Operations" })
            let operationsTable = operationsWindow?.contentView.flatMap {
                findView($0, identifier: "operation-queue-table", as: NSTableView.self)
            }
            guard operationState(named: "tar-gzip-output", in: operationsTable) == "Completed" else { return }
            if waitingForOperationSummaryDismissal || window.attachedSheet != nil {
                guard acknowledgeOperationSummary(in: window) else { return }
            }
            panes[0].goToLocation(.local(targetPath))
            panes[1].goToLocation(.local(downloadTarget))
            advance(38)
        case 38:
            guard panes[0].navigation.location.localStandardizedURL == targetPath.standardizedFileURL,
                  panes[1].navigation.location.localStandardizedURL == downloadTarget.standardizedFileURL,
                  let row = rowIndex(named: cpioArchiveURL.lastPathComponent, in: leftTable) else { return }
            leftTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            leftTable.keyDown(with: returnEvent(for: window))
            advance(39)
        case 39:
            guard case .archive(let url, let inner) = panes[0].navigation.location,
                  url.standardizedFileURL == cpioArchiveURL.standardizedFileURL, inner.isEmpty,
                  let row = rowIndex(named: "archive-source", in: leftTable) else { return }
            leftTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            leftTable.keyDown(with: returnEvent(for: window))
            advance(40)
        case 40:
            guard case .archive(let url, let inner) = panes[0].navigation.location,
                  url.standardizedFileURL == cpioArchiveURL.standardizedFileURL, inner == "archive-source",
                  let row = rowIndex(named: "archive-payload.txt", in: leftTable) else { return }
            panes[0].onActivate?()
            leftTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            leftTable.keyDown(with: f5Event(for: window))
            advance(41)
        case 41:
            let extracted = downloadTarget.appendingPathComponent("archive-payload.txt")
            guard (try? Data(contentsOf: extracted)) == Data("archive smoke payload".utf8) else { return }
            let operationsWindow = application.windows.first(where: { $0.title == "Operations" })
            let operationsTable = operationsWindow?.contentView.flatMap {
                findView($0, identifier: "operation-queue-table", as: NSTableView.self)
            }
            guard operationState(named: "download-target", in: operationsTable) == "Completed" else { return }
            if waitingForOperationSummaryDismissal || window.attachedSheet != nil {
                guard acknowledgeOperationSummary(in: window) else { return }
                paneSourcesRestoreNotBefore = Date().addingTimeInterval(0.25)
                return
            }
            if paneSourcesRestoreNotBefore == nil {
                paneSourcesRestoreNotBefore = Date().addingTimeInterval(0.25)
                return
            }
            guard let paneSourcesRestoreNotBefore, Date() >= paneSourcesRestoreNotBefore else { return }
            self.paneSourcesRestoreNotBefore = nil
            panes[0].goToLocation(.local(leftPath))
            panes[1].goToLocation(.local(rightPath))
            advance(42)
        case 42:
            guard panes[0].navigation.location.localStandardizedURL == leftPath.standardizedFileURL,
                  panes[1].navigation.location.localStandardizedURL == rightPath.standardizedFileURL else { return }
            panes[0].goToLocation(.local(targetPath))
            advance(43)
        case 43:
            guard panes[0].navigation.location.localStandardizedURL == targetPath.standardizedFileURL,
                  let row = rowIndex(named: archiveURL.lastPathComponent, in: leftTable) else { return }
            leftTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            leftTable.keyDown(with: returnEvent(for: window))
            advance(44)
        case 44:
            guard case .archive(let url, let inner) = panes[0].navigation.location,
                  url.standardizedFileURL == archiveURL.standardizedFileURL, inner.isEmpty,
                  panes[0].cursorEntry?.name == "..",
                  let row = rowIndex(named: "archive-source", in: leftTable) else { return }
            leftTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            leftTable.keyDown(with: returnEvent(for: window))
            advance(45)
        case 45:
            guard case .archive(let url, let inner) = panes[0].navigation.location,
                  url.standardizedFileURL == archiveURL.standardizedFileURL, inner == "archive-source",
                  panes[0].cursorEntry?.name == "..",
                  let row = rowIndex(named: "nested.zip", in: leftTable) else { return }
            leftTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            leftTable.keyDown(with: returnEvent(for: window))
            advance(46)
        case 46:
            guard case .archive(let url, let inner) = panes[0].navigation.location,
                  url.standardizedFileURL != archiveURL.standardizedFileURL, inner.isEmpty,
                  panes[0].cursorEntry?.name == "..",
                  let row = rowIndex(named: "nested-archive-source", in: leftTable) else { return }
            leftTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            leftTable.keyDown(with: returnEvent(for: window))
            advance(47)
        case 47:
            guard case .archive(let url, let inner) = panes[0].navigation.location,
                  url.standardizedFileURL != archiveURL.standardizedFileURL, inner == "nested-archive-source",
                  panes[0].cursorEntry?.name == "..",
                  rowIndex(named: "inside.txt", in: leftTable) != nil,
                  let parent = rowIndex(named: "..", in: leftTable) else { return }
            leftTable.selectRowIndexes(IndexSet(integer: parent), byExtendingSelection: false)
            leftTable.keyDown(with: returnEvent(for: window))
            advance(48)
        case 48:
            guard case .archive(let url, let inner) = panes[0].navigation.location,
                  url.standardizedFileURL != archiveURL.standardizedFileURL, inner.isEmpty,
                  panes[0].cursorEntry?.name == "nested-archive-source",
                  rowIndex(named: "nested-archive-source", in: leftTable) != nil,
                  rowIndex(named: "..", in: leftTable) != nil else { return }
            panes[0].onActivate?()
            _ = panes[0].selectEntries(named: [".."])
            guard panes[0].cursorEntry?.name == ".." else { return }
            leftTable.keyDown(with: returnEvent(for: window))
            advance(49)
        case 49:
            guard case .archive(let url, let inner) = panes[0].navigation.location,
                  url.standardizedFileURL == archiveURL.standardizedFileURL, inner == "archive-source",
                  panes[0].cursorEntry?.name == "nested.zip" else { return }
            panes[0].goToLocation(.local(targetPath))
            advance(50)
        case 50:
            guard panes[0].navigation.location.localStandardizedURL == targetPath.standardizedFileURL,
                  panes[0].cursorEntry?.name == "..",
                  panes[1].navigation.location.localStandardizedURL == rightPath.standardizedFileURL else { return }
            panes[0].goToLocation(.local(leftPath))
            advance(57)
        case 51:
            guard panes[0].navigation.location.localStandardizedURL == targetPath.standardizedFileURL,
                  panes[0].cursorEntry?.name == archiveURL.lastPathComponent else { return }
            let generation = panes[0].listingSnapshot.generation
            leftTable.keyDown(with: returnEvent(for: window))
            let archiveRoot = PaneLocation.archive(archiveURL: archiveURL, innerPath: "")
            guard awaitListing(panes[0], after: generation, matching: { $0.location == archiveRoot }) != nil else {
                fail("Opening the archive did not commit its root listing.", timer: timer)
                return
            }
            advance(52)
        case 53:
            guard case .remote(let profileID, let path) = panes[0].navigation.location,
                  profileID == remoteProfile.id,
                  path == remoteRoot.deletingLastPathComponent().path,
                  panes[0].cursorEntry?.name == remoteRoot.lastPathComponent else { return }
            leftTable.keyDown(with: returnEvent(for: window))
            advance(54)
        case 54:
            guard case .remote(let profileID, let path) = panes[0].navigation.location,
                  profileID == remoteProfile.id, path == remoteRoot.path,
                  panes[0].cursorEntry?.name == ".." else { return }
            panes[0].onActivate?()
            panes[1].goToLocation(.local(uploadSource))
            advance(17)
        case 55:
            guard panes[0].navigation.location.localStandardizedURL
                    == targetPath.deletingLastPathComponent().standardizedFileURL,
                  panes[0].cursorEntry?.name == targetPath.lastPathComponent else { return }
            let generation = panes[0].listingSnapshot.generation
            leftTable.keyDown(with: returnEvent(for: window))
            guard awaitListing(panes[0], after: generation,
                               matching: { $0.location == .local(self.targetPath) }) != nil else {
                fail("Entering the target directory did not commit its listing.", timer: timer)
                return
            }
            advance(56)
        case 56:
            guard panes[0].navigation.location.localStandardizedURL == targetPath.standardizedFileURL,
                  panes[0].cursorEntry?.name == "..",
                  panes[1].navigation.location.localStandardizedURL == smokeOutput.standardizedFileURL,
                  let row = rowIndex(named: archiveURL.lastPathComponent, in: leftTable) else { return }
            let generation = panes[0].listingSnapshot.generation
            leftTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            leftTable.keyDown(with: returnEvent(for: window))
            let archiveRoot = PaneLocation.archive(archiveURL: archiveURL, innerPath: "")
            guard awaitListing(panes[0], after: generation, matching: { $0.location == archiveRoot }) != nil else {
                fail("Opening the selected archive did not commit its root listing.", timer: timer)
                return
            }
            advance(2)
        case 57:
            guard panes[0].navigation.location.localStandardizedURL == leftPath.standardizedFileURL,
                  panes[0].cursorEntry?.name == "..",
                  panes[1].navigation.location.localStandardizedURL == rightPath.standardizedFileURL,
                  leftTable.numberOfRows == 4, rightTable.numberOfRows == 2 else { return }
            panes[0].onActivate?()
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(leftTable)
            do {
                try runSFTPPasswordConnectionSmoke()
            } catch {
                fputs("SMOKE FAIL: \(error.localizedDescription)\n", stderr)
                Darwin.exit(1)
            }
            didCompletePaneSourcesSmoke = true
            print("SMOKE_PANE_SOURCES_PASS")
        default: break
        }
    }

    private func advanceConflictCancellation(window: NSWindow, leftPane: PaneViewController, rightPane: PaneViewController, rightTable: CommanderTableView, timer: Timer) {
        let cancelSource = targetPath.appendingPathComponent("cancel-conflict.txt")
        let cancelDestination = leftPath.appendingPathComponent("cancel-conflict.txt")
        if !didCreateCancelConflict {
            do {
                try Data("source remains".utf8).write(to: cancelSource)
                try Data("destination remains".utf8).write(to: cancelDestination)
                didCreateCancelConflict = true
                rightPane.refresh()
            } catch {
                fail("Could not create Cancel Active conflict fixtures: \(error.localizedDescription)", timer: timer)
            }
            return
        }
        if !didStartCancelConflict {
            guard let row = rowIndex(named: "cancel-conflict.txt", in: rightTable) else {
                let startedAt = cancelConflictCreatedAt ?? Date()
                cancelConflictCreatedAt = startedAt
                if Date().timeIntervalSince(startedAt) > 8 {
                    fail("Cancel Active fixture never appeared in the right table (rows=\(rightTable.numberOfRows), rightLocation=\(rightPane.router.displayString(for: rightPane.navigation.location)), exists=\(FileManager.default.fileExists(atPath: cancelSource.path))).", timer: timer)
                }
                return
            }
            guard window.attachedSheet == nil else { return }
            do { try setTransferSmokeConfirmation(true, app: appDelegate) }
            catch { fail(error.localizedDescription, timer: timer); return }
            guard queueCopy(at: row, from: rightTable, in: window) else {
                fail("The Cancel Active fixture did not expose F2 in its destination sheet.", timer: timer); return
            }
            do { try setTransferSmokeConfirmation(false, app: appDelegate) }
            catch { fail(error.localizedDescription, timer: timer); return }
            cancelConflictOperationStartedAt = Date()
            didStartCancelConflict = true
            return
        }
        if !didClickCancelActive {
            if Date().timeIntervalSince(cancelConflictOperationStartedAt ?? Date()) > 8 {
                let sheetText = window.attachedSheet?.contentView.flatMap { containsLabel("An item already exists", in: $0) } ?? false
                let operationWindow = application.windows.first(where: { $0.title == "Operations" })
                let operationTable = operationWindow.flatMap { owner in
                    owner.contentView.flatMap { findView($0, identifier: "operation-queue-table", as: NSTableView.self) }
                }
                let sourceUnchanged = (try? Data(contentsOf: cancelSource)) == Data("source remains".utf8)
                let destinationUnchanged = (try? Data(contentsOf: cancelDestination)) == Data("destination remains".utf8)
                fail("Cancel Active conflict did not present (sheet=\(window.attachedSheet?.title ?? "none"), sheetText=\(sheetText), operationRow=\(operationTable.map { tableContainsRow(containing: "cancel-conflict.txt", in: $0) } ?? false), sourceUnchanged=\(sourceUnchanged), destinationUnchanged=\(destinationUnchanged)).", timer: timer)
                return
            }
            guard let sheet = window.attachedSheet,
                  containsLabel("An item already exists", in: sheet.contentView),
                  let operations = application.windows.first(where: { $0.title == "Operations" }),
                  let cancel = findView(operations.contentView!, identifier: "operation-queue-cancel-active", as: NSButton.self) else { return }
            if !operations.isVisible {
                guard let item = findMenuItem(title: "Show/Hide Operations", in: application.mainMenu),
                      let action = item.action else {
                    fail("Could not open Operations to cancel the active conflict.", timer: timer)
                    return
                }
                _ = application.sendAction(action, to: item.target, from: item)
                return
            }
            guard cancel.isEnabled else { return }
            cancel.performClick(nil)
            didClickCancelActive = true
            return
        }
        if !didVerifyCancelledTransfer {
            guard (try? Data(contentsOf: cancelSource)) == Data("source remains".utf8),
                  (try? Data(contentsOf: cancelDestination)) == Data("destination remains".utf8),
                  !appDelegate.operationPresenter.hasPendingOperations,
                  window.attachedSheet == nil else { return }
            didVerifyCancelledTransfer = true
            return
        }
        let terminationSource = targetPath.appendingPathComponent("termination-conflict.txt")
        guard let localLeft = leftPane.navigation.location.localStandardizedURL else {
            fail("Expected the smoke pane to hold a local location.", timer: timer)
            return
        }
        let terminationDestination = localLeft.appendingPathComponent("termination-conflict.txt")
        if !didCreateTerminationConflict {
            guard window.attachedSheet == nil else { return }
            do {
                try Data("termination source".utf8).write(to: terminationSource)
                try Data("termination destination".utf8).write(to: terminationDestination)
                didCreateTerminationConflict = true
                rightPane.refresh()
            } catch {
                fail("Could not create termination conflict fixtures: \(error.localizedDescription)", timer: timer)
            }
            return
        }
        if !didStartTerminationConflict {
            guard let row = rowIndex(named: "termination-conflict.txt", in: rightTable) else { return }
            rightPane.onActivate?()
            window.makeFirstResponder(rightTable)
            rightTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            let selectedSources = rightPane.localURLs(for: rightPane.selectedEntries).map(\.standardizedFileURL)
            guard rightPane.navigation.location.localStandardizedURL == targetPath.standardizedFileURL,
                  selectedSources == [terminationSource.standardizedFileURL] else {
                fail("Termination conflict source selection or destination pane was not deterministic: location=\(rightPane.router.displayString(for: rightPane.navigation.location)), selected=\(selectedSources.map(\.path)).", timer: timer)
                return
            }
            rightTable.keyDown(with: f5Event(for: window))
            didStartTerminationConflict = true
            terminationConflictStartedAt = Date()
            return
        }
        if didRequestTermination {
            guard window.attachedSheet == nil,
                  operationState(named: "termination-conflict.txt", in: terminationOperationTable) == "Cancelled",
                  (try? Data(contentsOf: terminationSource)) == Data("termination source".utf8),
                  (try? Data(contentsOf: terminationDestination)) == Data("termination destination".utf8) else { return }
            if !didStartUtilityAttributes {
                guard let row = rowIndex(named: "termination-conflict.txt", in: rightTable),
                      let item = findMenuItem(title: "Change Attributes…", in: application.mainMenu),
                      let action = item.action, let target = item.target else {
                    fail("Change Attributes utility smoke could not find its fixture or menu action.", timer: timer); return
                }
                rightPane.onActivate?(); rightTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                guard application.sendAction(action, to: target, from: item) else {
                    fail("Change Attributes utility menu action was rejected.", timer: timer); return
                }
                didStartUtilityAttributes = true
                return
            }
            do {
                guard try FileAttributesEditing.read(terminationSource).isHidden else { return }
            } catch {
                fail("Change Attributes utility smoke could not read its result: \(error.localizedDescription)", timer: timer); return
            }
            if !utilityDialogScenarioStarted {
                beginUtilityDialogScenario(leftPane: leftPane, rightPane: rightPane, timer: timer)
                return
            }
        }
        guard let sheet = window.attachedSheet,
              containsLabel("An item already exists", in: sheet.contentView) else {
            if Date().timeIntervalSince(terminationConflictStartedAt ?? Date()) > 8 {
                let ops = application.windows.first(where: { $0.title == "Operations" })
                let table = ops.flatMap { owner in owner.contentView.flatMap { findView($0, identifier: "operation-queue-table", as: NSTableView.self) } }
                fail("Termination conflict did not remain open (sheetText=\(window.attachedSheet?.contentView.flatMap { containsLabel("An item already exists", in: $0) } ?? false), destination=\(terminationDestination.path), operationState=\(operationState(named: "termination-conflict.txt", in: table))).", timer: timer)
            }
            return
        }
        let ops = application.windows.first(where: { $0.title == "Operations" })
        let table = ops.flatMap { owner in owner.contentView.flatMap { findView($0, identifier: "operation-queue-table", as: NSTableView.self) } }
        let state = operationState(named: "termination-conflict.txt", in: table)
        guard state == "Foreground" else {
            if state == "Cancelled" {
                fail("Termination conflict copy was cancelled before its conflict sheet could be tested.", timer: timer)
            }
            return
        }
        guard (try? Data(contentsOf: terminationSource)) == Data("termination source".utf8),
              (try? Data(contentsOf: terminationDestination)) == Data("termination destination".utf8) else {
            fail("Termination conflict changed source or destination bytes before cancellation.", timer: timer)
            return
        }
        terminationOperationTable = table
        guard appDelegate.applicationShouldTerminate(application) == .terminateLater else {
            fail("applicationShouldTerminate did not defer termination while a conflict sheet was open.", timer: timer)
            return
        }
        didRequestTermination = true
    }
    private func operationState(named name: String, in table: NSTableView?) -> String {
        func lookup(in target: NSTableView) -> String? {
            guard let nameColumn = target.tableColumns.firstIndex(where: { $0.identifier.rawValue == "operation-name" }),
                  let stateColumn = target.tableColumns.firstIndex(where: { $0.identifier.rawValue == "operation-state" }) else { return nil }
            for row in 0..<target.numberOfRows {
                let nameView = target.view(atColumn: nameColumn, row: row, makeIfNecessary: true)
                let nameText = (nameView as? NSTableCellView)?.textField?.stringValue ?? (nameView as? NSTextField)?.stringValue
                guard nameText?.contains(name) == true else { continue }
                let stateView = target.view(atColumn: stateColumn, row: row, makeIfNecessary: true)
                return (stateView as? NSTableCellView)?.textField?.stringValue ?? (stateView as? NSTextField)?.stringValue ?? "unknown"
            }
            return nil
        }
        guard let table else { return "unavailable" }
        if let found = lookup(in: table) { return found }
        if let content = table.window?.contentView,
           let completed = findView(content, identifier: "operation-completed-table", as: NSTableView.self),
           completed !== table,
           let found = lookup(in: completed) {
            return found
        }
        return "not listed"
    }
    private func startSupersededFailureRegression() {
        let listing = SupersededFailureListing()
        let remote = RemotePaneLocationProvider(profiles: []) { _ in SmokeRemoteFileSystem() }
        let router = PaneLocationRouter(local: LocalPaneLocationProvider(listing: listing), remote: remote)
        let pane = PaneViewController(
            paneID: "superseded-regression",
            tabLocations: [.local(URL(fileURLWithPath: "/tmp", isDirectory: true))],
            activeTabIndex: 0,
            sort: .nameAscending,
            showHidden: false,
            recents: [],
            router: router
        )
        let paneView = pane.view
        guard let timer else { return }
        guard let pathField = findView(paneView, identifier: "pane-superseded-regression-path", as: NSTextField.self),
              let status = findView(paneView, identifier: "pane-superseded-regression-status", as: NSTextField.self) else {
            fail("The superseded-listing regression pane did not expose its controls.", timer: timer)
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            pathField.stringValue = "/tmp/stale"
            guard let action = pathField.action,
                  application.sendAction(action, to: pathField.target, from: pathField) else {
                fail("Could not start the superseded listing failure regression.", timer: timer)
                return
            }
            await listing.waitForStaleRequest()
            defer { Task { await listing.finishFirstNewRequest() } }
            pathField.stringValue = "/tmp/new"
            guard let action = pathField.action,
                  application.sendAction(action, to: pathField.target, from: pathField) else {
                fail("Could not supersede the blocked directory listing.", timer: timer)
                return
            }
            await listing.waitForFirstNewRequest()
            pane.refresh()
            let refreshDeadline = Date().addingTimeInterval(2)
            while Date() < refreshDeadline &&
                (pane.navigation.location.localStandardizedURL?.path != "/tmp/new" ||
                 !status.stringValue.contains("0 of 2 files · 0 of 0 folders")) {
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            guard status.stringValue.contains("0 of 2 files · 0 of 0 folders"),
                  pane.navigation.location.localStandardizedURL?.path == "/tmp/new" else {
                fail("Refreshing during a pending navigation discarded the requested destination: location=\(pane.navigation.location), snapshot=\(pane.listingSnapshot.location), generation=\(pane.listingSnapshot.generation), loading=\(pane.isListingInProgress), status=\(status.stringValue).", timer: timer)
                return
            }
            await listing.failStaleRequest()
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !status.stringValue.contains("STALE_SUPERSEDED_FAILURE"),
                  pane.navigation.location.localStandardizedURL?.path == "/tmp/new" else {
                fail("A cancelled stale listing error overwrote the current pane state.", timer: timer)
                return
            }
            didCompleteSupersededFailureRegression = true
        }
    }

    private func findMenuItem(title: String, in menu: NSMenu?) -> NSMenuItem? {
        guard let menu else { return nil }
        for item in menu.items {
            if item.title == title { return item }
            if let nested = findMenuItem(title: title, in: item.submenu) { return nested }
        }
        return nil
    }

    private func clickHeader(_ column: NSTableColumn, in table: NSTableView, window: NSWindow) {
        guard let header = table.headerView,
              let columnIndex = table.tableColumns.firstIndex(of: column) else { return }
        let x = table.tableColumns.prefix(columnIndex).reduce(0.0) { $0 + $1.width } + column.width / 2
        let location = header.convert(NSPoint(x: x, y: header.bounds.midY), to: nil)
        guard let down = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: location,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        ), let up = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: location,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        ) else { return }
        application.postEvent(up, atStart: true)
        header.mouseDown(with: down)
    }

    private func dragHeader(in table: NSTableView, from start: CGFloat, to end: CGFloat,
                            duringTracking: (() throws -> Void)? = nil) throws {
        guard let header = table.headerView, let window = table.window else {
            throw smokeFailure("The table header is not attached to a window.")
        }
        func event(_ type: NSEvent.EventType, x: CGFloat) throws -> NSEvent {
            let location = header.convert(NSPoint(x: x, y: header.bounds.midY), to: nil)
            guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil,
                                                 eventNumber: 1, clickCount: 1, pressure: 1) else {
                throw smokeFailure("Could not create a table-header drag event.")
            }
            return event
        }
        let down = try event(.leftMouseDown, x: start)
        let up = try event(.leftMouseUp, x: end)
        let drags = try (1...3).map { try event(.leftMouseDragged, x: start + (end - start) * CGFloat($0) / 3) }
        if let duringTracking {
            var didRun = false
            var error: Error?
            let timer = Timer(timeInterval: 0.1, repeats: false) { _ in
                MainActor.assumeIsolated {
                    didRun = true
                    do { try duringTracking() } catch let failure { error = failure }
                    NSApp.postEvent(up, atStart: true)
                    NSApp.postEvent(drags[2], atStart: true)
                }
            }
            RunLoop.current.add(timer, forMode: .eventTracking)
            application.postEvent(drags[0], atStart: true)
            header.mouseDown(with: down)
            timer.invalidate()
            if let error { throw error }
            guard didRun else { throw smokeFailure("The native header drag did not enter event tracking.") }
            return
        }
        application.postEvent(up, atStart: true)
        for drag in drags.reversed() { application.postEvent(drag, atStart: true) }
        header.mouseDown(with: down)
    }

    private func verifyColumnLayouts(window: NSWindow, left: PaneViewController, right: PaneViewController) throws {
        guard let content = window.contentView,
              let leftTable = findView(content, identifier: "left-pane-table", as: CommanderTableView.self),
              let rightTable = findView(content, identifier: "right-pane-table", as: CommanderTableView.self),
              let header = leftTable.headerView else { throw smokeFailure("Both Full-view tables are required.") }
        let coordinator = appDelegate.settingsCoordinator!
        let originalFrame = window.frame
        let leftLocation = PaneLocation.local(leftPath)
        let targetLocation = PaneLocation.local(targetPath)

        func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            guard condition() else { throw smokeFailure(message) }
        }
        func column(_ id: PaneColumn, in table: NSTableView) -> NSTableColumn? {
            table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(id.rawValue))
        }
        func visible(in table: NSTableView) -> [String] {
            table.tableColumns.filter { !$0.isHidden }.map(\.identifier.rawValue)
        }
        func choose(_ title: String, in table: NSTableView) throws {
            guard let item = table.headerView?.menu?.item(withTitle: title), item.isEnabled, let action = item.action,
                  application.sendAction(action, to: item.target, from: item) else {
                throw smokeFailure("Could not invoke the Full-view header action \(title).")
            }
        }
        func navigate(_ pane: PaneViewController, to location: PaneLocation) throws {
            let generation = pane.listingSnapshot.generation
            pane.goToLocation(location)
            try require(awaitListing(pane, after: generation, matching: { $0.location == location }) != nil,
                        "Could not navigate to the column-layout fixture \(location.displayString).")
        }
        func resizeWindow(to width: CGFloat) {
            var frame = originalFrame
            frame.size.width = width
            window.setFrame(frame, display: true)
            content.layoutSubtreeIfNeeded()
        }
        func waitForAttributes(hidden: Bool) throws {
            let deadline = Date().addingTimeInterval(2)
            while column(.attributes, in: leftTable)?.isHidden != hidden, Date() < deadline {
                _ = RunLoop.current.run(mode: .default, before: min(deadline, Date().addingTimeInterval(0.02)))
            }
            let width = leftTable.enclosingScrollView?.contentView.bounds.width ?? -1
            try require(column(.attributes, in: leftTable)?.isHidden == hidden,
                        "Attributes did not become \(hidden ? "hidden" : "visible") at window width \(window.frame.width) and pane width \(width).")
        }
        func resize(_ id: PaneColumn, by delta: CGFloat) throws -> CGFloat {
            guard let column = column(id, in: leftTable), !column.isHidden,
                  let index = leftTable.tableColumns.firstIndex(of: column) else {
                throw smokeFailure("Column \(id) is unavailable for resizing.")
            }
            let previous = column.width
            let revision = coordinator.revision.rawValue
            let edge = header.headerRect(ofColumn: index).maxX - 1
            try dragHeader(in: leftTable, from: edge, to: edge + delta)
            try require(abs(column.width - previous - delta) < 3, "Header drag did not resize \(id) by \(delta) points.")
            try require(coordinator.revision.rawValue == revision + 1, "A multi-event resize must commit exactly once.")
            return column.width
        }

        try navigate(right, to: leftLocation)
        left.selectEntries(named: ["left-marker.txt", "notes.md"])
        right.selectEntries(named: ["notes.md"])
        let leftSelection = leftTable.selectedRowIndexes
        let rightSelection = rightTable.selectedRowIndexes
        let initialSettings = try Data(contentsOf: coordinator.settingsURL)
        let initialRevision = coordinator.revision
        resizeWindow(to: 780)
        try waitForAttributes(hidden: true)
        resizeWindow(to: originalFrame.width)
        try waitForAttributes(hidden: false)
        try require(coordinator.revision == initialRevision, "A responsive resize produced a settings edit.")
        let settingsAfterResize = try Data(contentsOf: coordinator.settingsURL)
        try require(settingsAfterResize == initialSettings, "A responsive resize wrote the settings file.")

        let attributesWidth = try resize(.attributes, by: 25)
        let sizeIndex = leftTable.column(withIdentifier: NSUserInterfaceItemIdentifier(PaneColumn.size.rawValue))
        let extensionIndex = leftTable.column(withIdentifier: NSUserInterfaceItemIdentifier(PaneColumn.extension.rawValue))
        let reorderRevision = coordinator.revision.rawValue
        try dragHeader(in: leftTable, from: header.headerRect(ofColumn: sizeIndex).midX,
                       to: header.headerRect(ofColumn: extensionIndex).minX + 5)
        let expectedOrder = ["name", "size", "extension", "modified", "attributes"]
        try require(visible(in: leftTable) == expectedOrder && visible(in: rightTable) == expectedOrder,
                    "Header drag did not persist the order in both views of the same path.")
        try require(coordinator.revision.rawValue == reorderRevision + 1, "A reorder must commit exactly once.")
        try choose(PaneColumn.attributes.title, in: leftTable)
        resizeWindow(to: 780)
        resizeWindow(to: originalFrame.width)
        try require(column(.attributes, in: leftTable)?.isHidden == true && column(.attributes, in: rightTable)?.isHidden == true,
                    "Widening brought back explicitly hidden Attributes.")
        try choose(PaneColumn.attributes.title, in: leftTable)
        try require(visible(in: leftTable) == expectedOrder && column(.attributes, in: leftTable)?.width == attributesWidth,
                    "Toggling Attributes lost its preferred width or position.")
        try choose(PaneColumn.attributes.title, in: leftTable)
        let nameWidth = try resize(.name, by: -35)
        try require(column(.name, in: rightTable)?.width == nameWidth && leftTable.selectedRowIndexes == leftSelection
                    && rightTable.selectedRowIndexes == rightSelection, "The shared layout lost a preferred width or selection.")

        try navigate(right, to: targetLocation)
        try require(visible(in: rightTable) != visible(in: leftTable), "A path override was applied to a different folder.")
        right.selectEntries(named: ["target-marker.txt"])
        let targetSelection = rightTable.selectedRowIndexes
        resizeWindow(to: 780)
        try choose(String(localized: "Set as Default"), in: leftTable)
        resizeWindow(to: originalFrame.width)
        let sharedOrder = Array(expectedOrder.dropLast())
        try require(visible(in: rightTable) == sharedOrder && column(.name, in: rightTable)?.width == nameWidth
                    && rightTable.selectedRowIndexes == targetSelection, "An inheriting path did not adopt the saved default and keep selection.")

        try choose(PaneColumn.size.title, in: rightTable)
        try choose(PaneColumn.kind.title, in: leftTable)
        try choose(String(localized: "Set as Default"), in: leftTable)
        try require(column(.kind, in: rightTable)?.isHidden == true && column(.size, in: rightTable)?.isHidden == true,
                    "Changing the default replaced an existing path override.")
        try choose(String(localized: "Reset to Default"), in: rightTable)
        try require(visible(in: rightTable) == sharedOrder + ["kind"] && rightTable.selectedRowIndexes == targetSelection,
                    "Reset did not apply the current default while keeping the selection.")
        try choose(PaneColumn.kind.title, in: leftTable)
        try choose(String(localized: "Set as Default"), in: leftTable)
        try require(visible(in: rightTable) == sharedOrder, "The reset path did not follow a subsequent default change.")

        try navigate(left, to: .archive(archiveURL: archiveURL, innerPath: ""))
        try require(visible(in: leftTable) == sharedOrder && column(.name, in: leftTable)?.width == nameWidth,
                    "The archive did not inherit the shared default and its preferred width.")
        try navigate(left, to: leftLocation)
        try require(visible(in: leftTable) == sharedOrder && column(.name, in: leftTable)?.width == nameWidth,
                    "Navigating away and back lost the saved layout.")

        let loaded = try SettingsCoordinator(url: coordinator.settingsURL).load().settings
        try require(loaded.paneColumnLayouts.hasOverride(for: leftLocation) && !loaded.paneColumnLayouts.hasOverride(for: targetLocation),
                    "The settings reload did not distinguish an override from a reset path.")
        let restored = PaneViewController(paneID: "right", tabLocations: [leftLocation], activeTabIndex: 0,
                                          sort: .nameAscending, showHidden: false, recents: [], router: left.router)
        restored.applySettings(panels: loaded.panels, quickSearchMode: loaded.general.quickSearchMode)
        restored.applyColumnLayouts(loaded.paneColumnLayouts)
        guard let restoredTable = findView(restored.view, identifier: "right-pane-table", as: CommanderTableView.self) else {
            throw smokeFailure("The fresh pane did not create a Full-view table.")
        }
        try require(column(.name, in: restoredTable)?.width == nameWidth && column(.attributes, in: restoredTable)?.isHidden == true,
                    "A new pane did not restore the persisted width and visibility.")
        let finalSettings = loaded.paneColumnLayouts.layout(for: leftLocation, migrationColumns: [])
        try require(finalSettings.visibleColumns.map(\.rawValue) == sharedOrder && loaded.panels == coordinator.settings.panels,
                    "Reloaded settings did not retain the saved order and other pane preferences.")

        // AppKit keeps old menu items alive while the pane can finish an asynchronous listing.
        guard let oldMenu = header.menu else { throw smokeFailure("Missing file-list column menu.") }
        let staleActions = [PaneColumn.attributes.title, String(localized: "Set as Default"), String(localized: "Reset to Default")]
        let beforeNavigationEdits = coordinator.revision
        try navigate(left, to: targetLocation)
        for title in staleActions {
            guard let item = oldMenu.item(withTitle: title), let action = item.action else {
                throw smokeFailure("The old header menu lost its \(title) action.")
            }
            application.sendAction(action, to: item.target, from: item)
        }
        try require(coordinator.revision == beforeNavigationEdits,
                    "An old header menu wrote column settings after navigation.")

        guard let sizeColumn = column(.size, in: leftTable) else { throw smokeFailure("Missing Size column.") }
        let targetSizeWidth = sizeColumn.width
        try navigate(left, to: leftLocation)
        let sizeEdge = header.headerRect(ofColumn: leftTable.column(withIdentifier: sizeColumn.identifier)).maxX - 1
        try dragHeader(in: leftTable, from: sizeEdge, to: sizeEdge + 44) {
            try navigate(left, to: targetLocation)
        }
        try require(sizeColumn.width == targetSizeWidth && coordinator.revision == beforeNavigationEdits,
                    "A resize in the old folder changed the new folder's displayed width or preferences.")

        let lowPermissionName = "zzz-permission-sort.txt"
        let highPermissionName = "aaa-permission-sort.txt"
        for folder in [leftPath, targetPath] {
            for (name, mode) in [(lowPermissionName, 0o400), (highPermissionName, 0o644)] {
                let fixture = folder.appendingPathComponent(name)
                try Data(name.utf8).write(to: fixture)
                try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: fixture.path)
            }
        }
        try navigate(left, to: leftLocation)
        try choose(PaneColumn.permissions.title, in: leftTable)
        left.sort = .permissionsAscending

        func checkPermissionOrder() throws {
            let expected = [lowPermissionName, highPermissionName]
            let deadline = Date().addingTimeInterval(4)
            while Date() < deadline {
                window.displayIfNeeded()
                if left.displayedEntries.map(\.name).filter(expected.contains) == expected { return }
                _ = RunLoop.current.run(mode: .default, before: min(deadline, Date().addingTimeInterval(0.02)))
            }
            throw smokeFailure("The pane did not sort by Permissions with its current layout.")
        }
        try checkPermissionOrder()
        try navigate(left, to: targetLocation)
        try require(column(.permissions, in: leftTable)?.isHidden == true && left.sort == .permissionsAscending,
                    "The target layout changed its column visibility or the pane's sort.")
        try checkPermissionOrder()
    }

    private func awaitListing(_ pane: PaneViewController, after generation: UInt64,
                              timeout: TimeInterval = 10,
                              matching isReady: @escaping (PaneListingSnapshot) -> Bool) -> PaneListingSnapshot? {
        var committed: PaneListingSnapshot?
        let observation = pane.observeListing { snapshot in
            guard snapshot.generation > generation, !pane.isListingInProgress, isReady(snapshot) else { return }
            committed = snapshot
        }
        defer { pane.removeListingObserver(observation) }
        let deadline = Date().addingTimeInterval(timeout)
        while committed == nil, Date() < deadline {
            _ = RunLoop.current.run(mode: .default, before: min(deadline, Date().addingTimeInterval(0.02)))
        }
        if committed == nil {
            fputs("SMOKE WAIT TIMEOUT: listing generation > \(generation), current=\(pane.listingSnapshot.generation), location=\(pane.router.displayString(for: pane.navigation.location)), loading=\(pane.isListingInProgress), snapshotLocation=\(pane.listingSnapshot.location.displayString), status=\(pane.currentStatusText).\n", stderr)
        }
        return committed
    }
    private func awaitOperation(after generation: UInt64, titleContaining title: String,
                                timeout: TimeInterval = 15) -> Bool {
        var terminal: FileOperationTerminalSnapshot?
        let observation = appDelegate.observeOperationTerminal { snapshot in
            guard snapshot.generation > generation, snapshot.title?.contains(title) == true else { return }
            terminal = snapshot
        }
        defer { appDelegate.removeOperationTerminalObserver(observation) }
        let deadline = Date().addingTimeInterval(timeout)
        while terminal == nil, Date() < deadline {
            _ = RunLoop.current.run(mode: .default, before: min(deadline, Date().addingTimeInterval(0.02)))
        }
        guard let terminal else {
            fputs("SMOKE WAIT TIMEOUT: operation '\(title)' after terminal generation \(generation); latest=\(appDelegate.operationTerminalSnapshot).\n", stderr)
            return false
        }
        return terminal.state == "completed"
    }
    private func awaitSheetLifecycle(_ window: NSWindow, presented: Bool, timeout: TimeInterval) -> Bool {
        if (window.attachedSheet != nil) == presented { return true }
        let notification = presented ? NSWindow.willBeginSheetNotification : NSWindow.didEndSheetNotification
        var didObserveLifecycleEvent = false
        let observer = NotificationCenter.default.addObserver(forName: notification, object: window, queue: .main) { _ in
            didObserveLifecycleEvent = true
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let deadline = Date().addingTimeInterval(timeout)
        while !didObserveLifecycleEvent, (window.attachedSheet != nil) != presented, Date() < deadline {
            _ = RunLoop.current.run(mode: .default, before: min(deadline, Date().addingTimeInterval(0.02)))
        }
        return (window.attachedSheet != nil) == presented || (!presented && didObserveLifecycleEvent)
    }
    private func waitForItem(_ url: URL, exists: Bool = true) -> Bool {
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            let found = FileManager.default.fileExists(atPath: url.path)
            if found == exists { return true }
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        return FileManager.default.fileExists(atPath: url.path) == exists
    }

    /// The title, texts, and buttons of a sheet, to name one that was not expected.
    private func describeSheet(_ sheet: NSWindow?) -> String {
        guard let sheet else { return "none" }
        var texts: [String] = [], buttons: [String] = []
        func collect(_ view: NSView) {
            if let button = view as? NSButton { if !button.title.isEmpty { buttons.append(button.title) } }
            else if let field = view as? NSTextField, !field.stringValue.isEmpty { texts.append(field.stringValue) }
            view.subviews.forEach(collect)
        }
        sheet.contentView.map(collect)
        return "title=\"\(sheet.title)\" texts=\(texts) buttons=\(buttons)"
    }

    /// Waits until `window` has no sheet and stays without one for a moment, acknowledging the
    /// "Operation complete" summaries of the operations that just ran: they are presented one
    /// after the other, each a moment after the one before it was dismissed. A sheet that is
    /// not a summary is left alone. False, with the sheet named, when one is still attached
    /// after `timeout`.
    private func drainAttachedSheets(in window: NSWindow, before step: String, timeout: TimeInterval = 10) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        var clearSince: Date?
        var acknowledged: NSWindow?
        while Date() < deadline {
            if let sheet = window.attachedSheet {
                clearSince = nil
                if sheet !== acknowledged, let content = sheet.contentView,
                   let acknowledge = findView(content, identifier: "operation-summary-acknowledge", as: NSButton.self) {
                    fputs("SMOKE_PHASE sheet drain: acknowledging a summary before \(step): \(describeSheet(sheet)).\n", stderr)
                    acknowledged = sheet
                    acknowledge.performClick(nil)
                }
            } else if let since = clearSince {
                if Date().timeIntervalSince(since) >= 0.3 { return true }
            } else {
                clearSince = Date()
            }
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        fputs("SMOKE FAIL: a sheet was still attached before \(step): \(describeSheet(window.attachedSheet)).\n", stderr)
        return false
    }

    /// Clicks `title` in the sheet of `window`, waiting until a sheet that has that button is
    /// attached: another sheet may be showing first, with this one queued behind it.
    private func waitAndClickSheetButton(in window: NSWindow, title: String) -> Bool {
        let appearance = Date().addingTimeInterval(10)
        var found: NSButton?
        while found == nil, Date() < appearance {
            found = window.attachedSheet?.contentView.flatMap { findButton($0, title: title) }
            if found == nil { _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02)) }
        }
        guard let button = found else {
            fputs("SMOKE_PHASE sheet wait: no sheet with button \(title) appeared; attached: \(describeSheet(window.attachedSheet)).\n", stderr)
            return false
        }
        let originalSheet = window.attachedSheet
        fputs("SMOKE_PHASE sheet wait: clicking \(title).\n", stderr)
        button.performClick(nil)
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            let attachedSheet = window.attachedSheet
            if attachedSheet == nil || (originalSheet != nil && attachedSheet !== originalSheet) { return true }
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        fputs("SMOKE_PHASE sheet wait: click \(title) did not dismiss or replace the sheet.\n", stderr)
        return false
    }
    private func verifySearchPaneInteractions(_ pane: PaneViewController, table: NSTableView) throws {
        let a = leftPath.appendingPathComponent("left-marker.txt")
        let b = rightPath.appendingPathComponent("left-marker.txt")
        let c = targetPath.appendingPathComponent("target-marker.txt")
        try Data("other folder".utf8).write(to: b)
        let feed = SearchPaneResults(query: "*marker*", roots: [leftPath, rightPath, targetPath], urls: [a, b, c])
        let tab = pane.tabs.activeID
        let generation = pane.listingSnapshot.generation
        pane.onActivate?()
        pane.setViewMode(.brief)
        guard pane.showSearchResults(feed),
              awaitListing(pane, after: generation, matching: { $0.entries.count == 3 }) != nil,
              pane.viewMode == .full, table.numberOfRows == 3,
              pane.selectEntries(named: ["left-marker.txt"]) == ["left-marker.txt"], pane.markedEntries.isEmpty,
              let row = pane.displayedEntries.firstIndex(where: { $0.id == .local(b.path) }) else {
            throw smokeFailure("Mixed-folder results lost duplicate names or allowed ambiguous marking.")
        }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        pane.toggleCurrentMarkAndAdvance()
        pane.sort = .nameDescending
        guard pane.markedEntries.map(\.id) == [.local(b.path)], pane.displayedEntries.first?.name == c.lastPathComponent,
              appDelegate.commandDispatcher.invoke("mark.copyPaths"), NSPasteboard.general.string(forType: .string) == b.path else {
            throw smokeFailure("Sorting or Copy Paths lost the identity of a marked search hit.")
        }
        appDelegate.focusCommandLine()
        guard let command = appDelegate.commandLineBar,
              let editor = (command.focusField as? NSTextField)?.currentEditor() as? NSTextView else {
            throw smokeFailure("The search hit could not be inserted into the command line.")
        }
        editor.string = ""
        guard command.handleTextInputCommand(NSSelectorFromString("insertNewline:"), modifiers: .control),
              editor.string == "'\(b.path)'" else {
            throw smokeFailure("Insert Name resolved a same-named hit against the underlying folder.")
        }
        editor.string = ""
        command.cancelCommandLine()
        guard try AppDelegate.transferDestination("renamed.txt", sources: [b], relativeTo: leftPath, fromSearch: true)
                    == .item(rightPath.appendingPathComponent("renamed.txt")),
              (try? AppDelegate.transferDestination(".", sources: [a, b], relativeTo: leftPath, fromSearch: true)) == nil,
              try AppDelegate.transferDestination(targetPath.path, sources: [a, b], relativeTo: leftPath, fromSearch: true)
                    == .intoDirectory(targetPath) else {
            throw smokeFailure("A relative transfer destination used an ambiguous source folder.")
        }
        let beforeTab = pane.listingSnapshot.generation
        pane.createTab(at: .local(targetPath))
        guard awaitListing(pane, after: beforeTab, matching: { $0.location == .local(self.targetPath) }) != nil,
              !pane.isShowingSearchResults else { throw smokeFailure("Search results leaked into another tab.") }
        let beforeClose = pane.listingSnapshot.generation
        pane.closeTab()
        guard awaitListing(pane, after: beforeClose, matching: { $0.entries.count == 3 }) != nil,
              pane.tabs.activeID == tab, pane.isShowingSearchResults else { throw smokeFailure("Search tab was lost.") }
        let beforeMove = appDelegate.operationTerminalSnapshot.generation
        let beforeRefresh = pane.listingSnapshot.generation
        guard pane.selectEntries(named: [c.lastPathComponent]).isEmpty,
              appDelegate.commandDispatcher.invoke("file.cutClipboard") else { throw smokeFailure("Could not cut a search hit.") }
        appDelegate.rightPane.onActivate?()
        guard appDelegate.commandDispatcher.invoke("file.pasteClipboard"),
              awaitOperation(after: beforeMove, titleContaining: c.lastPathComponent),
              awaitListing(pane, after: beforeRefresh, matching: { $0.entries.count == 2 }) != nil,
              pane.isShowingSearchResults,
              !FileManager.default.fileExists(atPath: c.path),
              try Data(contentsOf: rightPath.appendingPathComponent(c.lastPathComponent)) == Data("target fixture".utf8) else {
            throw smokeFailure("Moving a search hit did not reconcile the virtual listing.")
        }
        pane.onActivate?()
        guard let marked = pane.displayedEntries.firstIndex(where: { $0.id == .local(b.path) }) else {
            throw smokeFailure("The duplicate hit disappeared before replacement.")
        }
        table.selectRowIndexes(IndexSet(integer: marked), byExtendingSelection: false)
        pane.toggleCurrentMarkAndAdvance()
        guard pane.markedEntries.map(\.id) == [.local(b.path)] else { throw smokeFailure("Could not mark the stale hit.") }
        let beforeReplacement = pane.listingSnapshot.generation
        let beforeDelete = appDelegate.operationTerminalSnapshot.generation
        guard let window = pane.view.window else { throw smokeFailure("Missing pane window.") }
        appDelegate.deletePermanentlySelection()
        guard awaitSheetLifecycle(window, presented: true, timeout: 5) else { throw smokeFailure("Missing delete prompt.") }
        try FileManager.default.moveItem(at: b, to: rightPath.appendingPathComponent("previous-hit"))
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: false)
        let unrelated = b.appendingPathComponent("unrelated.txt")
        try Data("keep".utf8).write(to: unrelated)
        guard waitAndClickSheetButton(in: window, title: "Delete"),
              !awaitOperation(after: beforeDelete, titleContaining: b.lastPathComponent),
              appDelegate.operationTerminalSnapshot.generation > beforeDelete,
              appDelegate.operationTerminalSnapshot.state?.hasPrefix("failed") == true,
              awaitListing(pane, after: beforeReplacement, matching: { $0.entries.map(\.id) == [.local(a.path)] }) != nil,
              pane.markedEntries.isEmpty, try Data(contentsOf: unrelated) == Data("keep".utf8) else {
            throw smokeFailure("Delete accepted a replacement or refresh retained its mark.")
        }
        let beforeExit = pane.listingSnapshot.generation
        guard let exit = findView(pane.view, identifier: "pane-left-exit-search", as: NSButton.self) else {
            throw smokeFailure("Search results did not have an exit button.")
        }
        exit.performClick(nil)
        guard awaitListing(pane, after: beforeExit, matching: { $0.location == .local(self.leftPath) }) != nil,
              !pane.isShowingSearchResults, pane.viewMode == .brief else { throw smokeFailure("Search exit lost the prior view.") }
        print("SMOKE ASSERT PASS: mixed-folder marks, sort, tab isolation, move, refresh and exit")
    }

    private func verifyPaneInteractionSmoke(leftPane: PaneViewController, rightPane: PaneViewController,
                                            leftTable: CommanderTableView, rightTable: CommanderTableView) -> Bool {
        let board = NSPasteboard.general
        guard case .local(let leftDirectory) = leftPane.navigation.location,
              case .local(let rightDirectory) = rightPane.navigation.location else {
            fputs("SMOKE FAIL: interaction panes are not both local at the start of the check.\n", stderr)
            return false
        }
        fputs("SMOKE_PHASE pane-interactions: local panes ready.\n", stderr)
        let activeBeforeSelection = appDelegate.activePane
        let inactivePane = activeBeforeSelection === leftPane ? rightPane : leftPane
        let previousInactiveSelection = inactivePane.selectedEntries.map(\.name)
        guard let candidate = inactivePane.orderedFileURLs.first?.lastPathComponent else {
            fputs("SMOKE FAIL: inactive pane had no file for selection-activation check.\n", stderr)
            return false
        }
        guard inactivePane.selectEntries(named: [candidate]).isEmpty,
              appDelegate.activePane === activeBeforeSelection else {
            fputs("SMOKE FAIL: changing typed selection activated the inactive pane.\n", stderr)
            return false
        }
        _ = inactivePane.selectEntries(named: Set(previousInactiveSelection))
        fputs("SMOKE_PHASE pane-interactions: selection remained non-activating.\n", stderr)
        let copied = rightDirectory.appendingPathComponent("left-marker.txt")
        let moved = rightDirectory.appendingPathComponent("notes.md")
        let finderSource = targetPath.appendingPathComponent("finder-style-paste.txt")
        let finderDestination = rightDirectory.appendingPathComponent(finderSource.lastPathComponent)
        do {
            try Data("finder paste bytes".utf8).write(to: finderSource)
        } catch {
            fputs("SMOKE FAIL: could not create Finder-style clipboard fixture.\n", stderr)
            return false
        }
        guard leftPane.selectEntries(named: ["left-marker.txt"]).isEmpty else {
            fputs("SMOKE FAIL: left-marker.txt was not present in the active left listing.\n", stderr)
            return false
        }
        fputs("SMOKE_PHASE pane-interactions: starting clipboard copy.\n", stderr)
        leftPane.onActivate?()
        guard appDelegate.commandDispatcher.invoke("file.copyClipboard") else {
            fputs("SMOKE FAIL: registry did not invoke clipboard copy.\n", stderr)
            return false
        }
        rightPane.onActivate?()
        let copyTerminalGeneration = appDelegate.operationTerminalSnapshot.generation
        guard appDelegate.commandDispatcher.invoke("file.pasteClipboard") else {
            fputs("SMOKE FAIL: registry did not invoke clipboard paste.\n", stderr)
            return false
        }
        guard awaitOperation(after: copyTerminalGeneration, titleContaining: "left-marker.txt"),
              FileManager.default.fileExists(atPath: copied.path),
              (try? Data(contentsOf: copied)) == Data("left fixture".utf8) else {
            fputs("SMOKE FAIL: queued clipboard copy did not preserve file bytes.\n", stderr)
            return false
        }
        fputs("SMOKE_PHASE pane-interactions: clipboard copy completed.\n", stderr)
        fputs("SMOKE_PHASE pane-interactions: starting clipboard cut.\n", stderr)
        _ = leftPane.selectEntries(named: ["notes.md"])
        leftPane.onActivate?()
        guard appDelegate.commandDispatcher.invoke("file.cutClipboard") else {
            fputs("SMOKE FAIL: registry did not invoke clipboard cut.\n", stderr)
            return false
        }
        fputs("SMOKE_PHASE pane-interactions: clipboard cut written.\n", stderr)
        rightPane.onActivate?()
        let moveTerminalGeneration = appDelegate.operationTerminalSnapshot.generation
        guard appDelegate.commandDispatcher.invoke("file.pasteClipboard") else {
            fputs("SMOKE FAIL: registry did not invoke clipboard paste after cut.\n", stderr)
            return false
        }
        fputs("SMOKE_PHASE pane-interactions: clipboard move queued.\n", stderr)
        guard awaitOperation(after: moveTerminalGeneration, titleContaining: "notes.md"),
              FileManager.default.fileExists(atPath: moved.path),
              !FileManager.default.fileExists(atPath: leftDirectory.appendingPathComponent("notes.md").path),
              (try? Data(contentsOf: moved)) == Data("Project notes for visual review".utf8) else {
            fputs("SMOKE FAIL: clipboard cut/paste did not move the selected file.\n", stderr)
            return false
        }
        fputs("SMOKE_PHASE pane-interactions: clipboard move completed.\n", stderr)
        try? Data("Project notes for visual review".utf8).write(to: leftDirectory.appendingPathComponent("notes.md"))
        leftPane.refresh()
        board.clearContents()
        board.writeObjects([finderSource as NSURL])
        rightPane.onActivate?()
        fputs("SMOKE_PHASE pane-interactions: starting Finder-style paste.\n", stderr)
        let finderTerminalGeneration = appDelegate.operationTerminalSnapshot.generation
        guard appDelegate.commandDispatcher.invoke("file.pasteClipboard") else {
            fputs("SMOKE FAIL: registry did not invoke Finder-style paste.\n", stderr)
            return false
        }
        guard awaitOperation(after: finderTerminalGeneration, titleContaining: finderSource.lastPathComponent),
              FileManager.default.fileExists(atPath: finderDestination.path),
              (try? Data(contentsOf: finderDestination)) == Data("finder paste bytes".utf8) else {
            fputs("SMOKE FAIL: Finder-style file-URL paste did not copy bytes.\n", stderr)
            return false
        }
        board.clearContents()
        fputs("SMOKE_PHASE pane-interactions: Finder-style paste completed.\n", stderr)
        fputs("SMOKE_PHASE pane-interactions: starting drag fixture.\n", stderr)
        let dragSource = leftDirectory.appendingPathComponent("interaction-drag.txt")
        let dragDestination = rightDirectory.appendingPathComponent(dragSource.lastPathComponent)
        defer {
            try? FileManager.default.removeItem(at: finderSource)
            try? FileManager.default.removeItem(at: dragSource)
            try? FileManager.default.removeItem(at: dragDestination)
        }
        do { try Data("drag drop bytes".utf8).write(to: dragSource) }
        catch { fputs("SMOKE FAIL: could not create drag fixture.\n", stderr); return false }
        let listingGeneration = leftPane.listingSnapshot.generation
        leftPane.refresh()
        guard awaitListing(leftPane, after: listingGeneration,
                           matching: { $0.location == .local(leftDirectory) }) != nil else {
            fputs("SMOKE FAIL: drag fixture listing did not commit.\n", stderr)
            return false
        }
        fputs("SMOKE_PHASE pane-interactions: drag fixture listing ready.\n", stderr)
        let missingDragEntries = leftPane.selectEntries(named: [dragSource.lastPathComponent])
        guard missingDragEntries.isEmpty, leftTable.selectedRow >= 0 else {
            fputs("SMOKE FAIL: drag fixture could not be selected by the pane listing model.\n", stderr)
            return false
        }
        let dragRow = leftTable.selectedRow
        guard let sourceController = leftTable.dataSource as? FullPanePresentationAdapter else {
            fputs("SMOKE FAIL: left pane table has no pane data source.\n", stderr)
            return false
        }
        fputs("SMOKE_PHASE pane-interactions: drag row found.\n", stderr)
        let dragBoard = NSPasteboard(name: NSPasteboard.Name("WscommanderSmoke.Drag.\(UUID().uuidString)"))
        fputs("SMOKE_PHASE pane-interactions: drag pasteboard created.\n", stderr)
        let didWriteRows = sourceController.tableView(leftTable, writeRowsWith: IndexSet(integer: dragRow), to: dragBoard)
        fputs("SMOKE_PHASE pane-interactions: writeRowsWith returned \(didWriteRows).\n", stderr)
        guard didWriteRows else {
            fputs("SMOKE FAIL: table drag pasteboard rejected the selected row.\n", stderr)
            return false
        }
        fputs("SMOKE_PHASE pane-interactions: reading drag pasteboard.\n", stderr)
        guard let referencesData = dragBoard.data(forType: NSPasteboard.PasteboardType("com.wscommander.pane-entry-references")),
              let dragReferences = try? JSONDecoder().decode([PaneEntryReference].self, from: referencesData),
              let dragURLs = dragBoard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              dragURLs.contains(dragSource) else {
            fputs("SMOKE FAIL: table drag pasteboard did not expose both typed references and file URLs.\n", stderr)
            return false
        }
        fputs("SMOKE_PHASE pane-interactions: drag pasteboard ready.\n", stderr)
        let dragTerminalGeneration = appDelegate.operationTerminalSnapshot.generation
        rightPane.onDropEntries?(dragReferences, .local(rightDirectory), false, [:])
        fputs("SMOKE_PHASE pane-interactions: invoking pane drop.\n", stderr)
        guard awaitOperation(after: dragTerminalGeneration, titleContaining: dragSource.lastPathComponent),
              FileManager.default.fileExists(atPath: dragDestination.path),
              FileManager.default.fileExists(atPath: dragSource.path),
              (try? Data(contentsOf: dragDestination)) == Data("drag drop bytes".utf8) else {
            fputs("SMOKE FAIL: queued pane drop did not copy the drag fixture.\n", stderr)
            return false
        }
        fputs("SMOKE_PHASE pane-interactions: drag/drop completed.\n", stderr)
        let originalLeft = leftPane.tabs.navigations.map(\.location)
        leftPane.createTab(at: .local(leftPath.appendingPathComponent("Projects", isDirectory: true)))
        leftPane.createTab(at: .local(targetPath))
        leftPane.reorderTab(from: 0, to: 2)
        let workspaceURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/Wscommander/workspace.json")
        guard leftPane.tabs.navigations.map(\.location) == [
            .local(leftPath.appendingPathComponent("Projects", isDirectory: true)), .local(targetPath), .local(leftPath)
        ], (try? WorkspaceStore(fileURL: workspaceURL).load().leftTabLocations) == leftPane.tabs.navigations.map(\.location) else {
            fputs("SMOKE FAIL: reordering tabs did not persist their order.\n", stderr)
            return false
        }
        while leftPane.tabs.navigations.count > originalLeft.count {
            guard let index = leftPane.tabs.navigations.firstIndex(where: { !originalLeft.contains($0.location) }) else { return false }
            leftPane.closeTab(at: index)
        }
        fputs("SMOKE_PHASE pane-interactions: tabs restored.\n", stderr)
        leftPane.onActivate?()
        let leftUnique = leftDirectory.appendingPathComponent("interaction-left-only.txt")
        let rightUnique = rightDirectory.appendingPathComponent("interaction-right-only.txt")
        defer {
            try? FileManager.default.removeItem(at: finderSource)
            try? FileManager.default.removeItem(at: leftUnique)
            try? FileManager.default.removeItem(at: rightUnique)
        }
        do {
            try Data("left only".utf8).write(to: leftUnique)
            try Data("right only".utf8).write(to: rightUnique)
        } catch {
            fputs("SMOKE FAIL: could not create directory-compare fixtures.\n", stderr)
            return false
        }
        let leftListingGeneration = leftPane.listingSnapshot.generation
        let rightListingGeneration = rightPane.listingSnapshot.generation
        leftPane.refresh()
        rightPane.refresh()
        guard awaitListing(leftPane, after: leftListingGeneration,
                           matching: { $0.location == .local(leftDirectory) }) != nil,
              awaitListing(rightPane, after: rightListingGeneration,
                           matching: { $0.location == .local(rightDirectory) }) != nil else {
            fputs("SMOKE FAIL: comparison fixture listings did not commit.\n", stderr)
            return false
        }
        guard let leftRow = rowIndex(named: "left-marker.txt", in: leftTable),
              let comparison = try? DirectorySync().compare(left: leftDirectory, right: rightDirectory, recursive: false),
              comparison.comparisons.contains(where: { $0.relativePath == leftUnique.lastPathComponent && $0.difference == .leftOnly }),
              comparison.comparisons.contains(where: { $0.relativePath == rightUnique.lastPathComponent && $0.difference == .rightOnly }),
              findMenuItem(title: "Compare Directories", in: application.mainMenu) != nil,
              let mainWindow = application.windows.first(where: { $0.title == "WS Commander" }) else {
            fputs("SMOKE FAIL: directory comparison menu or unique-file classifications were missing.\n", stderr)
            return false
        }
        // The clipboard, Finder-paste, and drop operations above each end with a summary sheet;
        // Shift-F2 pressed under one of them would queue its own sheet behind it.
        guard drainAttachedSheets(in: mainWindow, before: "Shift-F2") else { return false }
        leftTable.deselectAll(nil)
        rightTable.deselectAll(nil)
        leftPane.onActivate?()
        mainWindow.makeKeyAndOrderFront(nil)
        guard mainWindow.makeFirstResponder(leftTable) else {
            fputs("SMOKE FAIL: could not focus the left pane before testing Shift-F2.\n", stderr)
            return false
        }
        let shiftF2 = functionMenuEvent("\u{F705}", keyCode: 120, modifiers: .shift, window: mainWindow)
        let compareID = CommandID(rawValue: "mark.compareDirectories")
        let compareBindings = appDelegate.commandDispatcher.effectiveBindings(for: compareID)
        let compareAvailable = appDelegate.commandDispatcher.isAvailable(compareID)
        leftTable.keyDown(with: shiftF2)
        fputs("SMOKE_PHASE pane-interactions: Shift-F2 scope=\(leftPane.commandBindingScope) bindings=\(compareBindings) available=\(compareAvailable) sheetAttached=\(mainWindow.attachedSheet != nil) left=\(leftPane.navigation.location) right=\(rightPane.navigation.location) status=\(findView(leftPane.view, identifier: "pane-left-status", as: NSTextField.self)?.stringValue ?? "missing") appWindowMatches=\(appDelegate.window === mainWindow).\n", stderr)
        guard waitAndClickSheetButton(in: mainWindow, title: "Compare") else {
            fputs("SMOKE FAIL: Shift-F2 did not present or accept the Compare Directories sheet (attached: \(describeSheet(mainWindow.attachedSheet))).\n", stderr)
            return false
        }
        guard waitAndClickSheetButton(in: mainWindow, title: "OK") else {
            fputs("SMOKE FAIL: Compare Directories did not present its completion sheet (attached=\(mainWindow.attachedSheet?.title ?? "none")).\n", stderr)
            return false
        }
        guard leftPane.selectedEntries.contains(where: { $0.name == leftUnique.lastPathComponent }),
              rightPane.selectedEntries.contains(where: { $0.name == rightUnique.lastPathComponent }) else {
            fputs("SMOKE FAIL: Compare Directories did not mark both unique entries.\n", stderr)
            return false
        }
        leftTable.selectRowIndexes(IndexSet(integer: leftRow), byExtendingSelection: false)
        leftPane.setShowOnlySelected(true)
        guard let status = findView(leftPane.view, identifier: "pane-left-status", as: NSTextField.self)?.stringValue,
              status.contains("Showing selected only"), leftPane.selectedEntries.map(\.name) == ["left-marker.txt"] else {
            fputs("SMOKE FAIL: Show Only Selected did not filter and annotate the pane.\n", stderr)
            return false
        }
        leftPane.setShowOnlySelected(false)
        guard leftTable.numberOfRows > 2, let projectsRow = rowIndex(named: "Projects", in: leftTable) else {
            fputs("SMOKE FAIL: Projects row was unavailable after restoring the selected-only view.\n", stderr)
            return false
        }
        let oldCount = leftPane.tabs.navigations.count
        leftTable.selectRowIndexes(IndexSet(integer: projectsRow), byExtendingSelection: false)
        leftPane.onActivate?()
        guard appDelegate.commandDispatcher.invoke("pane.openDirectoryInNewTab") else {
            fputs("SMOKE FAIL: registry did not invoke opening a tab in the active pane.\n", stderr)
            return false
        }
        guard leftPane.tabs.navigations.count == oldCount + 1,
              leftPane.navigation.location == .local(leftPath.appendingPathComponent("Projects", isDirectory: true)) else {
            fputs("SMOKE FAIL: Ctrl+Up did not open the directory under the cursor in a tab.\n", stderr)
            return false
        }
        leftPane.closeTab()
        leftPane.onActivate?()
        let projectsDeadline = Date().addingTimeInterval(8)
        while Date() < projectsDeadline && rowIndex(named: "Projects", in: leftTable) == nil {
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        guard let projectsRowAgain = rowIndex(named: "Projects", in: leftTable) else {
            fputs("SMOKE FAIL: Projects row disappeared before the other-pane tab action.\n", stderr)
            return false
        }
        leftTable.selectRowIndexes(IndexSet(integer: projectsRowAgain), byExtendingSelection: false)
        let otherCount = rightPane.tabs.navigations.count
        leftPane.onActivate?()
        guard appDelegate.commandDispatcher.invoke("pane.openDirectoryInOtherPaneTab") else {
            fputs("SMOKE FAIL: registry did not invoke opening a tab in the other pane.\n", stderr)
            return false
        }
        guard rightPane.tabs.navigations.count == otherCount + 1,
              rightPane.navigation.location == .local(leftPath.appendingPathComponent("Projects", isDirectory: true)) else {
            fputs("SMOKE FAIL: Ctrl+Shift+Up did not open the selected directory in the other pane.\n", stderr)
            return false
        }
        rightPane.closeTab()
        for url in [finderSource, copied, moved, finderDestination, dragSource, dragDestination, leftUnique, rightUnique] {
            try? FileManager.default.removeItem(at: url)
        }
        leftPane.refresh()
        rightPane.refresh()
        let cleanupDeadline = Date().addingTimeInterval(8)
        while Date() < cleanupDeadline &&
            ([finderSource.lastPathComponent, finderDestination.lastPathComponent, dragSource.lastPathComponent,
              dragDestination.lastPathComponent, leftUnique.lastPathComponent, rightUnique.lastPathComponent]
                .contains(where: { rowIndex(named: $0, in: leftTable) != nil || rowIndex(named: $0, in: rightTable) != nil })) {
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        let temporaryNames = [finderSource.lastPathComponent, finderDestination.lastPathComponent,
                              dragSource.lastPathComponent, dragDestination.lastPathComponent,
                              leftUnique.lastPathComponent, rightUnique.lastPathComponent]
        let remainingNames = temporaryNames.filter { rowIndex(named: $0, in: leftTable) != nil || rowIndex(named: $0, in: rightTable) != nil }
        let notesVisible = rowIndex(named: "notes.md", in: leftTable) != nil
        let transferCopiesRemoved = !FileManager.default.fileExists(atPath: copied.path) &&
            !FileManager.default.fileExists(atPath: moved.path)
        guard notesVisible, remainingNames.isEmpty, transferCopiesRemoved else {
            fputs("SMOKE FAIL: interaction fixture cleanup visible=\(remainingNames) notesVisible=\(notesVisible) copiesRemoved=\(transferCopiesRemoved).\n", stderr)
            return false
        }
        leftPane.onActivate?()
        // Mixed folder + file selection with Space calculates recursive sizes for every selected folder.
        let sizeDirA = leftDirectory.appendingPathComponent("size-dir-a", isDirectory: true)
        let sizeDirB = leftDirectory.appendingPathComponent("size-dir-b", isDirectory: true)
        let sizeFile = leftDirectory.appendingPathComponent("size-file.txt")
        defer {
            for url in [sizeDirA, sizeDirB, sizeFile] { try? FileManager.default.removeItem(at: url) }
        }
        do {
            try FileManager.default.createDirectory(at: sizeDirA, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: sizeDirB, withIntermediateDirectories: true)
            try Data(repeating: 0x41, count: 120).write(to: sizeDirA.appendingPathComponent("a.bin"))
            try Data(repeating: 0x42, count: 330).write(to: sizeDirB.appendingPathComponent("b.bin"))
            try Data(repeating: 0x43, count: 50).write(to: sizeFile)
        } catch {
            fputs("SMOKE FAIL: could not create multi-folder size fixtures.\n", stderr)
            return false
        }
        let sizeListGen = leftPane.listingSnapshot.generation
        leftPane.refresh()
        guard awaitListing(leftPane, after: sizeListGen, matching: {
            $0.location == .local(leftDirectory)
                && $0.entries.contains { $0.name == "size-dir-a" }
                && $0.entries.contains { $0.name == "size-dir-b" }
                && $0.entries.contains { $0.name == "size-file.txt" }
        }) != nil else {
            fputs("SMOKE FAIL: multi-folder size fixtures did not appear.\n", stderr)
            return false
        }
        let missingMixed = leftPane.selectEntries(named: ["size-dir-a", "size-dir-b", "size-file.txt"])
        guard missingMixed.isEmpty else {
            fputs("SMOKE FAIL: could not select mixed folder and file entries: \(missingMixed).\n", stderr)
            return false
        }
        leftPane.toggleQuickLook()
        let sizeFormat = appDelegate.settingsCoordinator.settings.panels.sizeFormat
        let expectedSizeA = PaneStatusModel.formatSize(120, format: sizeFormat)
        let expectedSizeB = PaneStatusModel.formatSize(330, format: sizeFormat)
        let expectedTotal = PaneStatusModel.formatSize(500, format: sizeFormat)
        let sizeColIndex = leftTable.tableColumns.firstIndex { $0.identifier.rawValue == "size" } ?? 2
        let multiSizeDeadline = Date().addingTimeInterval(8)
        var multiSizesVerified = false
        while Date() < multiSizeDeadline {
            if let rA = rowIndex(named: "size-dir-a", in: leftTable),
               let rB = rowIndex(named: "size-dir-b", in: leftTable),
               let cellA = (leftTable.view(atColumn: sizeColIndex, row: rA, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue,
               let cellB = (leftTable.view(atColumn: sizeColIndex, row: rB, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue,
               let statusText = findView(leftPane.view, identifier: "pane-left-status", as: NSTextField.self)?.stringValue,
               cellA == expectedSizeA, cellB == expectedSizeB, statusText.contains(expectedTotal) {
                multiSizesVerified = true
                break
            }
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        guard multiSizesVerified,
              Set(leftPane.selectedEntries.map(\.name)) == ["size-dir-a", "size-dir-b", "size-file.txt"] else {
            fputs("SMOKE FAIL: mixed folder+file Space did not compute all selected folder sizes.\n", stderr)
            return false
        }

        // Verify live in-cell progress/spinner, ambient watch survival, and Esc cancellation.
        final class SizeGate: @unchecked Sendable {
            private let lock = NSLock()
            private var openFlag = false
            var isOpen: Bool {
                lock.lock(); defer { lock.unlock() }
                return openFlag
            }
            func open() {
                lock.lock(); openFlag = true; lock.unlock()
            }
        }
        let defaultMeasurer = leftPane.recursiveSizeMeasurer
        let sizeGate = SizeGate()
        let ambientWatchURL = leftDirectory.appendingPathComponent("ambient-watch-ping.txt")
        defer {
            sizeGate.open()
            leftPane.cancelRecursiveSizeCalculation(notifyStatus: false)
            leftPane.recursiveSizeMeasurer = defaultMeasurer
            try? FileManager.default.removeItem(at: ambientWatchURL)
        }
        leftPane.recursiveSizeMeasurer = { url, isCancelled, onProgress in
            if url.lastPathComponent == "size-dir-a" {
                onProgress(77)
            }
            while !sizeGate.isOpen {
                if isCancelled() { return nil }
                Thread.sleep(forTimeInterval: 0.01)
            }
            return defaultMeasurer(url, isCancelled, onProgress)
        }
        leftPane.toggleQuickLook()
        let expectedPartialA = PaneStatusModel.formatSize(77, format: sizeFormat) + "…"
        let calcDeadline = Date().addingTimeInterval(5)
        var calcVisualsReady = false
        while Date() < calcDeadline {
            if leftPane.isCalculatingRecursiveSizes,
               let rA = rowIndex(named: "size-dir-a", in: leftTable),
               let rB = rowIndex(named: "size-dir-b", in: leftTable),
               let cellViewA = leftTable.view(atColumn: sizeColIndex, row: rA, makeIfNecessary: true) as? NSTableCellView,
               let cellViewB = leftTable.view(atColumn: sizeColIndex, row: rB, makeIfNecessary: true) as? NSTableCellView,
               cellViewA.textField?.stringValue == expectedPartialA,
               cellViewB.textField?.stringValue == String(localized: "Calculating…"),
               cellViewA.subviews.compactMap({ $0 as? NSProgressIndicator }).first?.isHidden == false,
               cellViewB.subviews.compactMap({ $0 as? NSProgressIndicator }).first?.isHidden == false,
               let statusText = findView(leftPane.view, identifier: "pane-left-status", as: NSTextField.self)?.stringValue,
               statusText.contains("(Esc to cancel)") {
                calcVisualsReady = true
                break
            }
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        guard calcVisualsReady else {
            fputs("SMOKE FAIL: live in-cell Calculating indicator, partial size, or persistent Esc status did not appear.\n", stderr)
            return false
        }

        // Ambient filesystem change in the same folder must NOT cancel ongoing folder-size calculation.
        let beforeAmbientGen = leftPane.listingSnapshot.generation
        do {
            try Data("ping".utf8).write(to: ambientWatchURL)
        } catch {
            fputs("SMOKE FAIL: could not write ambient watch trigger file.\n", stderr)
            return false
        }
        guard awaitListing(leftPane, after: beforeAmbientGen, matching: {
            $0.location == .local(leftDirectory)
                && $0.entries.contains { $0.name == "ambient-watch-ping.txt" }
        }) != nil else {
            fputs("SMOKE FAIL: ambient watch trigger file did not appear in listing.\n", stderr)
            return false
        }
        guard leftPane.isCalculatingRecursiveSizes,
              findView(leftPane.view, identifier: "pane-left-status", as: NSTextField.self)?.stringValue.contains("(Esc to cancel)") == true else {
            fputs("SMOKE FAIL: ambient reload prematurely cancelled active folder-size calculation.\n", stderr)
            return false
        }

        // Esc in the active pane cancels folder-size calculation and restores Folder label + clears spinner.
        mainWindow.makeFirstResponder(leftTable)
        let escEvent = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: mainWindow.windowNumber, context: nil,
            characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53
        )!
        leftTable.keyDown(with: escEvent)
        let cancelDeadline = Date().addingTimeInterval(5)
        var cancelledCleanly = false
        while Date() < cancelDeadline {
            if !leftPane.isCalculatingRecursiveSizes,
               let rA = rowIndex(named: "size-dir-a", in: leftTable),
               let cellViewA = leftTable.view(atColumn: sizeColIndex, row: rA, makeIfNecessary: true) as? NSTableCellView,
               cellViewA.textField?.stringValue == String(localized: "Folder"),
               cellViewA.subviews.compactMap({ $0 as? NSProgressIndicator }).first?.isHidden == true,
               let statusText = findView(leftPane.view, identifier: "pane-left-status", as: NSTextField.self)?.stringValue,
               !statusText.contains("(Esc to cancel)") {
                cancelledCleanly = true
                break
            }
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        guard cancelledCleanly else {
            fputs("SMOKE FAIL: Esc did not cancel folder-size calculation or restore Folder cells cleanly.\n", stderr)
            return false
        }
        leftPane.recursiveSizeMeasurer = defaultMeasurer
        for url in [sizeDirA, sizeDirB, sizeFile, ambientWatchURL] { try? FileManager.default.removeItem(at: url) }
        let cleanupSizeGen = leftPane.listingSnapshot.generation
        leftPane.refresh()
        guard awaitListing(leftPane, after: cleanupSizeGen, matching: {
            $0.location == .local(leftDirectory)
                && !$0.entries.contains { ["size-dir-a", "size-dir-b", "size-file.txt", "ambient-watch-ping.txt"].contains($0.name) }
        }) != nil else {
            fputs("SMOKE FAIL: multi-folder size fixtures did not clear after cleanup.\n", stderr)
            return false
        }
        guard verifyMouseDragSelectionAndLocationBadgesSmoke(
            leftPane: leftPane, leftTable: leftTable, leftDirectory: leftDirectory, mainWindow: mainWindow
        ) else {
            return false
        }
        return true
    }

    private func verifyMouseDragSelectionAndLocationBadgesSmoke(
        leftPane: PaneViewController,
        leftTable: CommanderTableView,
        leftDirectory: URL,
        mainWindow: NSWindow
    ) -> Bool {
        let dragNames = ["drag-01.txt", "drag-02.txt", "drag-03.txt", "drag-04.txt"]
        let dragURLs = dragNames.map { leftDirectory.appendingPathComponent($0) }
        let originalSort = leftPane.sort
        defer {
            for url in dragURLs { try? FileManager.default.removeItem(at: url) }
            if leftPane.viewMode != .full { leftPane.setViewMode(.full) }
            if leftPane.sort != originalSort { leftPane.sort = originalSort }
            leftPane.deselectAllEntries()
            leftPane.dismissVolumeMenu()
        }

        do {
            for url in dragURLs {
                try Data("drag-fixture".utf8).write(to: url)
            }
        } catch {
            fputs("SMOKE FAIL: could not create drag-selection fixtures: \(error.localizedDescription).\n", stderr)
            return false
        }
        if leftPane.sort != .nameAscending {
            leftPane.sort = .nameAscending
        }
        let gen = leftPane.listingSnapshot.generation
        leftPane.refresh()
        guard awaitListing(leftPane, after: gen, matching: { snap in
            snap.location == .local(leftDirectory)
                && dragNames.allSatisfy { name in snap.entries.contains { $0.name == name } }
        }) != nil else {
            fputs("SMOKE FAIL: drag-selection fixtures did not appear.\n", stderr)
            return false
        }

        mainWindow.makeKeyAndOrderFront(nil)
        mainWindow.layoutIfNeeded()
        leftTable.layoutSubtreeIfNeeded()
        leftTable.displayIfNeeded()

        guard let r1 = rowIndex(named: "drag-01.txt", in: leftTable),
              let r2 = rowIndex(named: "drag-02.txt", in: leftTable),
              let r3 = rowIndex(named: "drag-03.txt", in: leftTable),
              let r4 = rowIndex(named: "drag-04.txt", in: leftTable),
              r2 == r1 + 1, r3 == r2 + 1, r4 == r3 + 1 else {
            fputs("SMOKE FAIL: drag-selection rows were not consecutive.\n", stderr)
            return false
        }
        leftTable.scrollRowToVisible(r4)
        leftTable.scrollRowToVisible(r1)
        leftTable.layoutSubtreeIfNeeded()
        leftTable.displayIfNeeded()

        let nameColIndex = leftTable.tableColumns.firstIndex { $0.identifier.rawValue == "name" } ?? 0
        guard let cell1 = leftTable.view(atColumn: nameColIndex, row: r1, makeIfNecessary: true) as? NSTableCellView,
              let textField1 = cell1.textField else {
            fputs("SMOKE FAIL: missing name cell view for drag-01.txt.\n", stderr)
            return false
        }
        let textRect1 = leftTable.convert(textField1.bounds, from: textField1)
        let row1Rect = leftTable.rect(ofRow: r1)
        let row2Rect = leftTable.rect(ofRow: r2)
        let row3Rect = leftTable.rect(ofRow: r3)
        let row4Rect = leftTable.rect(ofRow: r4)

        let onTextX = min(textRect1.minX + 12, textRect1.maxX - 1)
        let onTextR1 = NSPoint(x: onTextX, y: row1Rect.midY)
        let onTextR2 = NSPoint(x: onTextX, y: row2Rect.midY)
        let onTextR3 = NSPoint(x: onTextX, y: row3Rect.midY)
        let onTextR4 = NSPoint(x: onTextX, y: row4Rect.midY)

        guard leftTable.isPointOnFileContent(onTextR1, row: r1) else {
            fputs("SMOKE FAIL: isPointOnFileContent returned false over filename text at \(onTextR1).\n", stderr)
            return false
        }

        let nameColRect = leftTable.rect(ofColumn: nameColIndex)
        if nameColRect.maxX > onTextX + 80 {
            let whitespaceNamePoint = NSPoint(x: nameColRect.maxX - 8, y: row1Rect.midY)
            guard !leftTable.isPointOnFileContent(whitespaceNamePoint, row: r1) else {
                fputs("SMOKE FAIL: isPointOnFileContent returned true in Name-column whitespace.\n", stderr)
                return false
            }
        }

        guard let secondaryCol = leftTable.tableColumns.firstIndex(where: { !$0.isHidden && $0.identifier.rawValue != "name" }) else {
            fputs("SMOKE FAIL: no visible secondary column for non-content drag test.\n", stderr)
            return false
        }
        let secondaryX = leftTable.rect(ofColumn: secondaryCol).midX
        guard !leftTable.isPointOnFileContent(NSPoint(x: secondaryX, y: row1Rect.midY), row: r1) else {
            fputs("SMOKE FAIL: isPointOnFileContent returned true in a secondary column.\n", stderr)
            return false
        }

        func postMouseDragSequence(points: [NSPoint], modifiers: NSEvent.ModifierFlags = []) {
            guard let start = points.first, let end = points.last else { return }
            for pt in points.dropFirst() {
                let drag = NSEvent.mouseEvent(
                    with: .leftMouseDragged,
                    location: leftTable.convert(pt, to: nil),
                    modifierFlags: modifiers,
                    timestamp: 0,
                    windowNumber: mainWindow.windowNumber,
                    context: nil,
                    eventNumber: 0,
                    clickCount: 1,
                    pressure: 1
                )!
                application.postEvent(drag, atStart: false)
            }
            let up = NSEvent.mouseEvent(
                with: .leftMouseUp,
                location: leftTable.convert(end, to: nil),
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: mainWindow.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 0
            )!
            application.postEvent(up, atStart: false)
            let down = NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: leftTable.convert(start, to: nil),
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: mainWindow.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )!
            leftTable.mouseDown(with: down)
        }

        // 1. Plain mouse marquee drag starting in secondary column across rows r1..r3.
        leftPane.deselectAllEntries()
        postMouseDragSequence(points: [
            NSPoint(x: secondaryX, y: row1Rect.midY),
            NSPoint(x: secondaryX, y: row2Rect.midY),
            NSPoint(x: secondaryX, y: row3Rect.midY)
        ])
        guard Set(leftPane.markedEntries.map(\.name)) == ["drag-01.txt", "drag-02.txt", "drag-03.txt"],
              !leftTable.isMarqueeOverlayVisible,
              mainWindow.firstResponder === leftTable else {
            fputs("SMOKE FAIL: plain marquee drag in non-content column selected \(leftPane.markedEntries.map(\.name)).\n", stderr)
            return false
        }

        // 2. Plain click and upward marquee drag from empty area below the last row.
        let lastRowRect = leftTable.rect(ofRow: leftTable.numberOfRows - 1)
        if leftTable.bounds.maxY > lastRowRect.maxY + 24 {
            let emptyPoint = NSPoint(x: secondaryX, y: lastRowRect.maxY + 20)
            postMouseDragSequence(points: [emptyPoint])
            guard leftPane.markedEntries.isEmpty else {
                fputs("SMOKE FAIL: plain click in empty table area did not clear marks.\n", stderr)
                return false
            }
            postMouseDragSequence(points: [emptyPoint, NSPoint(x: secondaryX, y: row3Rect.midY)])
            let marked = Set(leftPane.markedEntries.map(\.name))
            guard marked.contains("drag-03.txt"), marked.contains("drag-04.txt"),
                  !marked.contains("drag-01.txt"), !marked.contains("drag-02.txt"),
                  !leftTable.isMarqueeOverlayVisible else {
                fputs("SMOKE FAIL: upward marquee drag from empty space selected \(marked).\n", stderr)
                return false
            }
        }

        // 3. Cmd+drag directly ON filename text: r1 -> r3 -> back to r2 shrinks selection cleanly.
        leftPane.deselectAllEntries()
        postMouseDragSequence(points: [onTextR1, onTextR3, onTextR2], modifiers: .command)
        guard Set(leftPane.markedEntries.map(\.name)) == ["drag-01.txt", "drag-02.txt"] else {
            fputs("SMOKE FAIL: reversible Cmd+drag directly on filename text selected \(leftPane.markedEntries.map(\.name)).\n", stderr)
            return false
        }

        // 4. Second Cmd+drag starting on already-marked r1 unmarks r1..r2.
        postMouseDragSequence(points: [onTextR1, onTextR2], modifiers: .command)
        guard leftPane.markedEntries.isEmpty else {
            fputs("SMOKE FAIL: Cmd+drag unmarking did not clear drag-01..02: \(leftPane.markedEntries.map(\.name)).\n", stderr)
            return false
        }

        // 5. Shift+drag directly ON filename text from cursor at r1 down to r4 and back to r3.
        postMouseDragSequence(points: [NSPoint(x: secondaryX, y: row1Rect.midY)])
        guard leftPane.cursorEntry?.name == "drag-01.txt", leftPane.markedEntries.isEmpty else {
            fputs("SMOKE FAIL: plain click did not position cursor on drag-01.txt.\n", stderr)
            return false
        }
        postMouseDragSequence(points: [onTextR1, onTextR4, onTextR3], modifiers: .shift)
        guard Set(leftPane.markedEntries.map(\.name)) == ["drag-01.txt", "drag-02.txt", "drag-03.txt"] else {
            fputs("SMOKE FAIL: reversible Shift+drag directly on filename text selected \(leftPane.markedEntries.map(\.name)).\n", stderr)
            return false
        }

        // 5b. Left 14pt gutter in Name column starts marquee drag-select cleanly.
        leftPane.deselectAllEntries()
        let leftGutterX = leftTable.convert(NSPoint(x: 5, y: cell1.bounds.midY), from: cell1).x
        let leftGutterR1 = NSPoint(x: leftGutterX, y: row1Rect.midY)
        let leftGutterR2 = NSPoint(x: leftGutterX, y: row2Rect.midY)
        guard !leftTable.isPointOnFileContent(leftGutterR1, row: r1) else {
            fputs("SMOKE FAIL: isPointOnFileContent returned true in 14pt left gutter.\n", stderr)
            return false
        }
        postMouseDragSequence(points: [leftGutterR1, leftGutterR2])
        guard Set(leftPane.markedEntries.map(\.name)) == ["drag-01.txt", "drag-02.txt"] else {
            fputs("SMOKE FAIL: plain drag in 14pt left gutter selected \(leftPane.markedEntries.map(\.name)).\n", stderr)
            return false
        }

        // 6. Brief presentation delegate didSelectItemsAt syncs selection to PaneViewController.
        leftPane.deselectAllEntries()
        leftPane.setViewMode(.brief)
        mainWindow.layoutIfNeeded()
        guard let collectionView = findView(leftPane.view, identifier: "pane-left-collection-view", as: CommanderPaneCollectionView.self) else {
            fputs("SMOKE FAIL: missing CommanderPaneCollectionView in brief mode.\n", stderr)
            return false
        }
        collectionView.layoutSubtreeIfNeeded()
        let selectedPaths: Set<IndexPath> = [IndexPath(item: r1, section: 0), IndexPath(item: r2, section: 0)]
        collectionView.selectionIndexPaths = selectedPaths
        collectionView.delegate?.collectionView?(collectionView, didSelectItemsAt: selectedPaths)
        guard Set(leftPane.markedEntries.map(\.name)) == ["drag-01.txt", "drag-02.txt"] else {
            fputs("SMOKE FAIL: Brief NSCollectionView didSelectItemsAt did not sync selection: \(leftPane.markedEntries.map(\.name)).\n", stderr)
            return false
        }

        // 6b. Thumbnails mode preserves sticky marks on plain arrow keys and extends marks with Shift+arrow.
        leftPane.deselectAllEntries()
        leftPane.setViewMode(.thumbnails)
        mainWindow.layoutIfNeeded()
        collectionView.layoutSubtreeIfNeeded()
        _ = leftPane.selectEntries(named: ["drag-01.txt"])
        let plainRight = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: mainWindow.windowNumber, context: nil,
            characters: "\u{F703}", charactersIgnoringModifiers: "\u{F703}", isARepeat: false, keyCode: 124
        )!
        collectionView.keyDown(with: plainRight)
        guard Set(leftPane.markedEntries.map(\.name)) == ["drag-01.txt"],
              leftPane.cursorEntry?.name == "drag-02.txt" else {
            fputs("SMOKE FAIL: Thumbnails plain arrow lost sticky selection or failed to move cursor: marked=\(leftPane.markedEntries.map(\.name)), cursor=\(String(describing: leftPane.cursorEntry?.name)).\n", stderr)
            return false
        }
        let shiftRight = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0,
            windowNumber: mainWindow.windowNumber, context: nil,
            characters: "\u{F703}", charactersIgnoringModifiers: "\u{F703}", isARepeat: false, keyCode: 124
        )!
        collectionView.keyDown(with: shiftRight)
        guard Set(leftPane.markedEntries.map(\.name)) == ["drag-01.txt", "drag-02.txt", "drag-03.txt"],
              leftPane.cursorEntry?.name == "drag-03.txt" else {
            fputs("SMOKE FAIL: Thumbnails Shift+arrow did not extend marks cleanly: marked=\(leftPane.markedEntries.map(\.name)), cursor=\(String(describing: leftPane.cursorEntry?.name)).\n", stderr)
            return false
        }

        leftPane.setViewMode(.full)
        leftPane.deselectAllEntries()
        mainWindow.layoutIfNeeded()

        // 7. Location dropdown shows local host badge and saved network server entry filterable by hostname.
        let previousProvider = leftPane.recentNetworkServersProvider
        defer { leftPane.recentNetworkServersProvider = previousProvider }
        leftPane.recentNetworkServersProvider = { (try? [NetworkServerAddress("smb://Kristijan-M5.local/")]) ?? [] }
        leftPane.openVolumeMenu()
        let expectedLocalHost = NetworkVolumeMounter.localHostDisplayName()
        var volumeSearch: NSSearchField?
        var volumeList: NSTableView?
        let pickerDeadline = Date().addingTimeInterval(5)
        while Date() < pickerDeadline {
            for win in application.windows where win.isVisible {
                if let content = win.contentView,
                   let search = findView(content, identifier: "pane-left-volume-search", as: NSSearchField.self),
                   let list = findView(content, identifier: "pane-left-volume-list", as: NSTableView.self),
                   list.numberOfRows > 2 {
                    volumeSearch = search
                    volumeList = list
                    break
                }
            }
            if volumeList != nil { break }
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        guard let volumeSearch, let volumeList else {
            fputs("SMOKE FAIL: location dropdown did not open for server-badge check.\n", stderr)
            return false
        }
        func visibleTexts(in table: NSTableView) -> [String] {
            var texts: [String] = []
            for r in 0..<table.numberOfRows {
                if let cell = table.view(atColumn: 0, row: r, makeIfNecessary: true) {
                    var stack = [cell]
                    while let view = stack.popLast() {
                        if let label = view as? NSTextField, !label.stringValue.isEmpty {
                            texts.append(label.stringValue)
                        }
                        stack.append(contentsOf: view.subviews)
                    }
                }
            }
            return texts
        }
        let initialTexts = visibleTexts(in: volumeList)
        guard initialTexts.contains(expectedLocalHost), initialTexts.contains("Kristijan-M5") else {
            fputs("SMOKE FAIL: location dropdown lacked local host '\(expectedLocalHost)' or server 'Kristijan-M5': \(initialTexts).\n", stderr)
            return false
        }
        let rowToolTips = (0..<volumeList.numberOfRows).compactMap { row -> String? in
            volumeList.view(atColumn: 0, row: row, makeIfNecessary: true)?.toolTip
        }
        guard rowToolTips.contains(where: { $0.contains("\n\(expectedLocalHost)") }) else {
            fputs("SMOKE FAIL: location dropdown local tooltips omitted server host '\(expectedLocalHost)': \(rowToolTips).\n", stderr)
            return false
        }
        guard rowToolTips.contains(where: { $0.contains("smb://Kristijan-M5.local/") && $0.contains("Kristijan-M5 · SMB") }) else {
            fputs("SMOKE FAIL: location dropdown recent-server tooltip omitted server label 'Kristijan-M5 · SMB': \(rowToolTips).\n", stderr)
            return false
        }
        guard findView(leftPane.view, identifier: "pane-left-path", as: NSTextField.self)?.toolTip?.contains("\n\(expectedLocalHost)") == true,
              findView(leftPane.view, identifier: "pane-left-volume-menu", as: NSPopUpButton.self)?.toolTip?.contains("\n\(expectedLocalHost)") == true,
              findView(leftPane.view, identifier: "pane-left-tab-0", as: NSButton.self)?.toolTip?.contains("\n\(expectedLocalHost)") == true else {
            fputs("SMOKE FAIL: path bar, location control, or tab tooltip omitted local host '\(expectedLocalHost)'.\n", stderr)
            return false
        }
        volumeSearch.stringValue = "m5"
        (volumeSearch.delegate as? NSControlTextEditingDelegate)?.controlTextDidChange?(
            Notification(name: NSControl.textDidChangeNotification, object: volumeSearch)
        )
        let filterDeadline = Date().addingTimeInterval(3)
        var filteredContainsM5 = false
        while Date() < filterDeadline {
            if volumeList.numberOfRows >= 1, visibleTexts(in: volumeList).contains("Kristijan-M5") {
                filteredContainsM5 = true
                break
            }
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        guard filteredContainsM5 else {
            fputs("SMOKE FAIL: filtering location dropdown for 'm5' did not retain Kristijan-M5.\n", stderr)
            return false
        }
        leftPane.dismissVolumeMenu()

        for url in dragURLs { try? FileManager.default.removeItem(at: url) }
        let cleanupDragGen = leftPane.listingSnapshot.generation
        leftPane.refresh()
        guard awaitListing(leftPane, after: cleanupDragGen, matching: { snap in
            snap.location == .local(leftDirectory)
                && !dragNames.contains(where: { name in snap.entries.contains { $0.name == name } })
        }) != nil else {
            fputs("SMOKE FAIL: drag-selection fixtures did not clear after cleanup.\n", stderr)
            return false
        }
        fputs("SMOKE_PHASE pane-interactions: mouse/Shift/Cmd drag-selection and location server badges passed.\n", stderr)
        return true
    }
    private func verifyUtilityMenusAndCopyNames(leftPane: PaneViewController, table: CommanderTableView) -> Bool {
        guard let pack = findMenuItem(title: "Pack…", in: application.mainMenu),
              pack.keyEquivalent == "\u{F708}", pack.keyEquivalentModifierMask == .option,
              let unpack = findMenuItem(title: "Unpack…", in: application.mainMenu),
              unpack.keyEquivalent == "\u{F70C}", unpack.keyEquivalentModifierMask == .option,
              let editFile = findMenuItem(title: "Edit Selected File", in: application.mainMenu),
              editFile.keyEquivalent == "\u{F707}", editFile.keyEquivalentModifierMask.isEmpty,
              let newText = findMenuItem(title: "New Text File…", in: application.mainMenu),
              newText.keyEquivalent == "\u{F707}", newText.keyEquivalentModifierMask == .shift,
              let preview = findMenuItem(title: "Quick Look", in: application.mainMenu),
              preview.keyEquivalent == " ", preview.keyEquivalentModifierMask.isEmpty,
              let compare = findMenuItem(title: "Compare Directories", in: application.mainMenu),
              compare.keyEquivalent == "\u{F705}", compare.keyEquivalentModifierMask == .shift,
              let rename = findMenuItem(title: "Rename…", in: application.mainMenu),
              rename.keyEquivalent == "\u{F705}", rename.keyEquivalentModifierMask.isEmpty else {
            fputs("SMOKE FAIL: Pack/Unpack/Edit/New Text/Quick Look/Compare menu key equivalents are incorrect.\n", stderr)
            return false
        }
        guard let window = application.windows.first(where: { $0.title == "WS Commander" }) else {
            fputs("SMOKE FAIL: could not find the main window for Shift-F2 routing.\n", stderr)
            return false
        }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(table)
        application.sendEvent(functionMenuEvent("\u{F705}", keyCode: 120, modifiers: .shift, window: window))
        guard let compareSheet = window.attachedSheet,
              containsLabel("Mark unique and newer files in both panes. Directory contents are not traversed.",
                            in: compareSheet.contentView),
              let cancelCompare = compareSheet.contentView.flatMap({ findButton($0, title: "Cancel") }) else {
            fputs("SMOKE FAIL: Shift-F2 did not open Compare Directories instead of Rename.\n", stderr)
            return false
        }
        cancelCompare.performClick(nil)
        let expected = [
            "Split File…", "Combine Files…", "Create Checksum Files…", "Verify Checksums…", "Compare by Content…", "Change Attributes…",
            "Create Symbolic Link…", "Create Hard Link…", "Encode File…", "Decode File…", "Synchronize Directories…",
            "Find Duplicate Files…", "Copy Names", "Copy Full Paths", "Copy Names with Details", "Save Selection…",
            "Load Selection…", "Restore Selection from Clipboard"
        ]
        var utilityItems: [NSMenuItem] = []
        for title in expected {
            guard let item = findMenuItem(title: title, in: application.mainMenu) else {
                fputs("SMOKE FAIL: missing utility menu item \(title)\n", stderr); return false
            }
            guard item.action != nil else {
                fputs("SMOKE FAIL: utility menu item has no action: \(title)\n", stderr); return false
            }
            utilityItems.append(item)
        }
        guard let utilityDispatcher = utilityItems.first?.target as? CommandDispatcher else {
            fputs("SMOKE FAIL: utility menu items do not target the command dispatcher.\n", stderr); return false
        }
        guard verifyMetadataColumnsSmoke(leftPane: leftPane, table: table) else { return false }
        let originalNavigation = leftPane.navigation
        leftPane.onActivate?()
        guard utilityItems.allSatisfy({ utilityDispatcher.validateMenuItem($0) }) else {
            fputs("SMOKE FAIL: local panes did not enable all utility menu items.\n", stderr); return false
        }
        leftPane.navigation = PaneNavigation(location: .archive(archiveURL: targetPath.appendingPathComponent("typed-smoke.zip"), innerPath: ""),
                                            home: originalNavigation.location)
        let archiveDisabled = utilityItems.allSatisfy { !utilityDispatcher.validateMenuItem($0) }
        leftPane.navigation = PaneNavigation(location: .remote(profileID: "smoke-sftp", path: "/"),
                                            home: originalNavigation.location)
        let remoteDisabled = utilityItems.allSatisfy { !utilityDispatcher.validateMenuItem($0) }
        leftPane.navigation = originalNavigation
        guard archiveDisabled, remoteDisabled else {
            fputs("SMOKE FAIL: archive/remote locations did not disable utility menu items.\n", stderr); return false
        }
        guard let row = rowIndex(named: "left-marker.txt", in: table) else {
            fputs("SMOKE FAIL: left-marker.txt row not found for Copy Names.\n", stderr); return false
        }
        guard let item = findMenuItem(title: "Copy Names", in: application.mainMenu), let action = item.action, let target = item.target else {
            fputs("SMOKE FAIL: Copy Names action/target missing.\n", stderr); return false
        }
        let oldSelection = table.selectedRowIndexes
        let board = NSPasteboard.general
        let originalItems = board.pasteboardItems?.map { item -> NSPasteboardItem in
            let copy = NSPasteboardItem()
            for type in item.types { if let data = item.data(forType: type) { copy.setData(data, forType: type) } }
            return copy
        } ?? []
        defer {
            table.selectRowIndexes(oldSelection, byExtendingSelection: false)
            board.clearContents()
            if !originalItems.isEmpty { board.writeObjects(originalItems) }
        }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        guard leftPane.selectedEntries.map(\.name) == ["left-marker.txt"] else {
            fputs("SMOKE FAIL: fixture selection did not select left-marker.txt: \(leftPane.selectedEntries.map(\.name))\n", stderr); return false
        }
        guard application.sendAction(action, to: target, from: item) else {
            fputs("SMOKE FAIL: NSApplication.sendAction rejected Copy Names.\n", stderr); return false
        }
        guard board.string(forType: .string) == "left-marker.txt" else {
            fputs("SMOKE FAIL: Copy Names pasteboard contained \(board.string(forType: .string) ?? "<none>").\n", stderr); return false
        }
        let expectedClipboardActions = [
            ("Copy Full Paths", { (leftPane.localURLs(for: leftPane.selectedEntries).first?.path ?? "") }),
            ("Copy Names with Details", { "left-marker.txt\t" })
        ]
        for (title, expectedValue) in expectedClipboardActions {
            guard let item = findMenuItem(title: title, in: application.mainMenu), let action = item.action, let target = item.target,
                  application.sendAction(action, to: target, from: item),
                  let value = board.string(forType: .string), value.hasPrefix(expectedValue()) else {
                fputs("SMOKE FAIL: \(title) did not produce expected clipboard text.\n", stderr); return false
            }
        }
        isRunningPaneInteractionSmoke = true
        defer { isRunningPaneInteractionSmoke = false }
        guard let mainWindow = application.windows.first(where: { $0.title == "WS Commander" }),
              let workspace = mainWindow.contentViewController as? CommanderWorkspaceViewController,
              let rightPane = workspace.splitController.splitViewItems.compactMap({ $0.viewController as? PaneViewController }).last,
              let rightTable = findView(mainWindow.contentView ?? NSView(), identifier: "right-pane-table", as: CommanderTableView.self),
              verifyPaneInteractionSmoke(leftPane: leftPane, rightPane: rightPane, leftTable: table, rightTable: rightTable) else {
            fputs("SMOKE FAIL: pane clipboard, comparison, tab, or selected-only interactions failed.\n", stderr)
            return false
        }
        guard let markerRow = rowIndex(named: "left-marker.txt", in: table),
              let noteRow = rowIndex(named: "notes.md", in: table),
              let compareItem = findMenuItem(title: "Compare by Content…", in: application.mainMenu),
              let compareAction = compareItem.action, let compareTarget = compareItem.target else {
            fputs("SMOKE FAIL: compare fixture or menu action missing.\n", stderr); return false
        }
        leftPane.onActivate?()
        table.selectRowIndexes(IndexSet([markerRow, noteRow]), byExtendingSelection: false)
        guard leftPane.selectedEntries.count == 2,
              application.sendAction(compareAction, to: compareTarget, from: compareItem) else {
            fputs("SMOKE FAIL: Compare by Content menu action did not launch for two selected files.\n", stderr); return false
        }
        didStartUtilityComparison = true
        return true
    }
    private func verifyMetadataColumnsSmoke(leftPane: PaneViewController, table: CommanderTableView) -> Bool {
        guard case .local(let originalLocation) = leftPane.navigation.location else {
            fputs("SMOKE FAIL: metadata-column smoke did not start in a local pane.\n", stderr)
            return false
        }
        let originalNavigation = leftPane.navigation
        let originalSort = leftPane.sort
        let originalSelection = leftPane.selectedEntries.map(\.name)
        let fixture = leftPath.appendingPathComponent("metadata-smoke", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: false)
            try Data("metadata kind fixture".utf8).write(to: fixture.appendingPathComponent("z-kind.txt"))
            try Data("metadata tag fixture".utf8).write(to: fixture.appendingPathComponent("a-tagged.txt"))
            for (name, width, height) in [("b-small.png", 20, 10), ("c-large.png", 100, 50)] {
                guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                    isPlanar: false, colorSpaceName: .deviceRGB,
                                                    bytesPerRow: 0, bitsPerPixel: 0),
                      let png = bitmap.representation(using: .png, properties: [:]) else {
                    throw NSError(domain: "WscommanderAppSmoke", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "Could not generate a PNG metadata fixture."])
                }
                try png.write(to: fixture.appendingPathComponent(name))
            }
            let taggedURL = fixture.appendingPathComponent("a-tagged.txt")
            let tagReport = try FileAttributesEditing.apply(
                to: [taggedURL],
                changes: FileAttributeChanges(tags: .add(["MetadataSmokeTag"])))
            guard tagReport.outcomes.first?.succeeded == true else {
                throw NSError(domain: "WscommanderAppSmoke", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "Could not assign a Finder tag to the metadata fixture."])
            }
        } catch {
            fputs("SMOKE FAIL: could not create metadata column fixtures: \(error.localizedDescription)\n", stderr)
            try? FileManager.default.removeItem(at: fixture)
            return false
        }

        var restored = false
        func restore() {
            guard !restored else { return }
            restored = true
            _ = try? appDelegate.settingsCoordinator.update(.setPaneColumnLayout(.local(fixture), nil))
            leftPane.sort = originalSort
            leftPane.navigation = originalNavigation
            leftPane.refresh()
            let deadline = Date().addingTimeInterval(8)
            while Date() < deadline {
                if leftPane.navigation.location.localStandardizedURL == originalLocation.standardizedFileURL,
                   rowIndex(named: "left-marker.txt", in: table) != nil { break }
                _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
            }
            leftPane.selectEntries(named: Set(originalSelection))
            try? FileManager.default.removeItem(at: fixture)
            leftPane.refresh()
            let rowsDeadline = Date().addingTimeInterval(5)
            while Date() < rowsDeadline && table.numberOfRows != 4 {
                _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
            }
        }
        defer { restore() }

        leftPane.onActivate?()
        leftPane.goToLocation(.local(fixture))
        let navigationDeadline = Date().addingTimeInterval(8)
        while Date() < navigationDeadline
            && (leftPane.navigation.location.localStandardizedURL != fixture.standardizedFileURL || table.numberOfRows < 5) {
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        guard leftPane.navigation.location.localStandardizedURL == fixture.standardizedFileURL else {
            fputs("SMOKE FAIL: metadata fixture directory did not load.\n", stderr)
            return false
        }
        let requiredColumns: [PaneColumn] = [.created, .kind, .permissions, .finderTags, .dimensions]
        for column in requiredColumns {
            guard let item = table.headerView?.menu?.items.first(where: { $0.title == column.title }),
                  let action = item.action, let target = item.target else {
                fputs("SMOKE FAIL: column chooser is missing \(column.title).\n", stderr)
                return false
            }
            if item.state != .on { _ = application.sendAction(action, to: target, from: item) }
        }
        func cellText(_ name: String, _ columnID: String) -> String? {
            guard let row = rowIndex(named: name, in: table),
                  let column = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == columnID }),
                  let cell = table.view(atColumn: column, row: row, makeIfNecessary: true) as? NSTableCellView else { return nil }
            return cell.textField?.stringValue
        }
        func pumpUntil(_ condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(8)
            while Date() < deadline {
                if condition() { return true }
                _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
            }
            return condition()
        }
        guard pumpUntil({
            let created = cellText("a-tagged.txt", "created")
            let kind = cellText("a-tagged.txt", "kind")
            let permissions = cellText("a-tagged.txt", "permissions")
            let tags = cellText("a-tagged.txt", "finderTags")
            let dimensions = cellText("b-small.png", "dimensions")
            return created.map { $0 != "—" && !$0.isEmpty } == true
                && kind.map { $0 != "—" && !$0.isEmpty } == true
                && permissions?.range(of: #"^[0-7]{4} \([rwx-]{9}\)$"#, options: .regularExpression) != nil
                && tags?.contains("MetadataSmokeTag") == true
                && dimensions == "20 × 10"
        }) else {
            fputs("SMOKE FAIL: Created/Kind/Permissions/Finder Tags/Dimensions cells did not resolve: \(cellText("a-tagged.txt", "created") ?? "missing")/\(cellText("a-tagged.txt", "kind") ?? "missing")/\(cellText("a-tagged.txt", "permissions") ?? "missing")/\(cellText("a-tagged.txt", "finderTags") ?? "missing")/\(cellText("b-small.png", "dimensions") ?? "missing").\n", stderr)
            return false
        }

        guard let dimensionsHeader = table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("dimensions")),
              let kindHeader = table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("kind")) else {
            fputs("SMOKE FAIL: metadata sort headers were unavailable after enabling columns.\n", stderr)
            return false
        }
        leftPane.tableView(table, didClick: dimensionsHeader)
        guard pumpUntil({
            guard let small = rowIndex(named: "b-small.png", in: table),
                  let large = rowIndex(named: "c-large.png", in: table) else { return false }
            return small < large && leftPane.sort.column == .dimensions
        }) else {
            fputs("SMOKE FAIL: Dimensions sort did not order small PNG before large PNG.\n", stderr)
            return false
        }
        leftPane.tableView(table, didClick: kindHeader)
        guard pumpUntil({
            guard let textRow = rowIndex(named: "z-kind.txt", in: table),
                  let imageRow = rowIndex(named: "c-large.png", in: table),
                  let textKind = cellText("z-kind.txt", "kind"),
                  let imageKind = cellText("c-large.png", "kind") else { return false }
            let expectedTextFirst = textKind.compare(imageKind, options: [.caseInsensitive, .numeric],
                                                     locale: Locale.current) == .orderedAscending
            return leftPane.sort.column == .kind && ((expectedTextFirst && textRow < imageRow)
                || (!expectedTextFirst && imageRow < textRow))
        }) else {
            fputs("SMOKE FAIL: Kind sort did not follow localized Kind values.\n", stderr)
            return false
        }

        guard let header = table.headerView,
              let dimensionsIndex = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == "dimensions" }),
              let kindIndex = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == "kind" }) else {
            fputs("SMOKE FAIL: metadata columns could not be found for reordering.\n", stderr)
            return false
        }
        table.scrollColumnToVisible(dimensionsIndex)
        do {
            try dragHeader(in: table, from: header.headerRect(ofColumn: dimensionsIndex).midX,
                           to: header.headerRect(ofColumn: kindIndex).minX + 5)
        } catch {
            fputs("SMOKE FAIL: \(error.localizedDescription)\n", stderr)
            return false
        }
        table.scrollColumnToVisible(table.column(withIdentifier: NSUserInterfaceItemIdentifier(PaneColumn.name.rawValue)))
        let reordered = table.tableColumns.compactMap { column -> PaneColumn? in
            guard !column.isHidden, column.identifier.rawValue != "path" else { return nil }
            return PaneColumn(rawValue: column.identifier.rawValue)
        }
        leftPane.goToLocation(.local(originalLocation))
        guard let movedDimensions = reordered.firstIndex(of: .dimensions),
              let movedKind = reordered.firstIndex(of: .kind), movedDimensions < movedKind else {
            fputs("SMOKE FAIL: dragging Dimensions did not change the visible column order.\n", stderr)
            return false
        }
        guard pumpUntil({ leftPane.navigation.location.localStandardizedURL == originalLocation.standardizedFileURL }) else {
            fputs("SMOKE FAIL: metadata-column smoke could not return to the original pane location.\n", stderr)
            return false
        }
        leftPane.goToLocation(.local(fixture))
        guard pumpUntil({
            guard leftPane.navigation.location.localStandardizedURL == fixture.standardizedFileURL,
                  rowIndex(named: "z-kind.txt", in: table) != nil else { return false }
            let current = table.tableColumns.compactMap { column -> PaneColumn? in
                guard !column.isHidden, column.identifier.rawValue != "path" else { return nil }
                return PaneColumn(rawValue: column.identifier.rawValue)
            }
            return current == reordered
        }) else {
            fputs("SMOKE FAIL: reordered columns did not persist across pane reload.\n", stderr)
            return false
        }

        let archiveURL = targetPath.appendingPathComponent("typed-smoke.zip")
        leftPane.goToLocation(.archive(archiveURL: archiveURL, innerPath: ""))
        guard pumpUntil({ if case .archive = leftPane.navigation.location { return true }; return false }),
              table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("kind"))?.isHidden == true else {
            fputs("SMOKE FAIL: archive pane did not hide unsupported metadata columns.\n", stderr)
            return false
        }
        leftPane.goToLocation(.local(fixture))
        guard pumpUntil({
            leftPane.navigation.location.localStandardizedURL == fixture.standardizedFileURL
                && rowIndex(named: "z-kind.txt", in: table) != nil
        }), let localRow = rowIndex(named: "z-kind.txt", in: table) else {
            fputs("SMOKE FAIL: metadata-column smoke could not reload/select the local command fixture (location=\(leftPane.router.displayString(for: leftPane.navigation.location)), rows=\(table.numberOfRows)).\n", stderr)
            return false
        }
        leftPane.selectEntries(named: ["z-kind.txt"])
        guard let downloadItem = findMenuItem(title: "Download Now", in: application.mainMenu),
              let removeItem = findMenuItem(title: "Remove Download…", in: application.mainMenu),
              let dispatcher = downloadItem.target as? CommandDispatcher,
              !dispatcher.validateMenuItem(downloadItem), !dispatcher.validateMenuItem(removeItem) else {
            fputs("SMOKE FAIL: iCloud download commands were enabled for an ordinary local file.\n", stderr)
            return false
        }
        _ = localRow
        restore()
        return true
    }
    private func rowIndex(named name: String, in table: NSTableView) -> Int? {
        let nameColumn = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == "name" }) ?? 0
        for row in 0..<table.numberOfRows {
            guard let cell = table.view(atColumn: nameColumn, row: row, makeIfNecessary: true) as? NSTableCellView else { continue }
            let value = cell.textField?.stringValue.replacingOccurrences(of: "▸  ", with: "").replacingOccurrences(of: "↰  ", with: "") ?? ""
            if value == name { return row }
        }
        return nil
    }
    private func tableContainsRow(containing text: String, in table: NSTableView) -> Bool {
        guard let column = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == "operation-name" }) else { return false }
        return (0..<table.numberOfRows).contains { row in
            let view = table.view(atColumn: column, row: row, makeIfNecessary: true)
            let cell = (view as? NSTableCellView)?.textField ?? (view as? NSTextField)
            return cell?.stringValue.contains(text) == true
        }
    }
    private func returnEvent(for window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
    }
    private func shiftF4Event(for window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 118)!
    }
    private func insertEvent(for window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 114)!
    }
    private func spaceEvent(for window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: " ",
            charactersIgnoringModifiers: " ",
            isARepeat: false,
            keyCode: 49
        )!
    }
    private func f3Event(for window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: 99
        )!
    }
    private func f5Event(for window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: 96
        )!
    }
    private func optionF9Event(for window: NSWindow) -> NSEvent { functionEvent(101, modifiers: .option, window: window) }
    private func f2Event(for window: NSWindow) -> NSEvent { functionEvent(120, modifiers: [], window: window) }
    private func f7Event(for window: NSWindow) -> NSEvent { functionEvent(98, modifiers: [], window: window) }
    private func f8Event(for window: NSWindow) -> NSEvent { functionEvent(100, modifiers: [], window: window) }
    private func functionEvent(_ keyCode: UInt16, modifiers: NSEvent.ModifierFlags, window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                         windowNumber: window.windowNumber, context: nil, characters: "",
                         charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode)!
    }
    private func functionMenuEvent(_ keyEquivalent: String, keyCode: UInt16,
                                  modifiers: NSEvent.ModifierFlags, window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                         windowNumber: window.windowNumber, context: nil, characters: keyEquivalent,
                         charactersIgnoringModifiers: keyEquivalent, isARepeat: false, keyCode: keyCode)!
    }

    private func acknowledgeOperationSummary(in window: NSWindow) -> Bool {
        if waitingForOperationSummaryDismissal {
            waitingForOperationSummaryDismissal = false
            return true
        }
        guard let sheet = window.attachedSheet,
              let content = sheet.contentView,
              let acknowledge = findView(content, identifier: "operation-summary-acknowledge", as: NSButton.self) else { return false }
        acknowledge.performClick(nil)
        waitingForOperationSummaryDismissal = true
        return false
    }
    private func isValidZip(_ url: URL) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-t", url.path]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do { try process.run(); process.waitUntilExit(); return process.terminationStatus == 0 }
        catch { return false }
    }

    private func findView<T: NSView>(_ view: NSView, identifier: String, as type: T.Type) -> T? {
        if let match = view as? T, match.accessibilityIdentifier() == identifier { return match }
        if let scroll = view as? NSScrollView, let documentView = scroll.documentView,
           let match = findView(documentView, identifier: identifier, as: type) { return match }
        for child in view.subviews {
            if let match = findView(child, identifier: identifier, as: type) { return match }
        }
        return nil
    }
    private func selectOpenPanelFile(_ name: String, in view: NSView) -> Bool {
        if let browser = view as? NSBrowser, browser.lastColumn >= 0 {
            for column in 0...browser.lastColumn {
                for row in 0..<1024 {
                    guard let item = browser.item(atRow: row, inColumn: column) else { break }
                    let itemName = (item as? URL)?.lastPathComponent ?? (item as? String)
                    let cellName = (browser.loadedCell(atRow: row, column: column) as? NSBrowserCell)?.stringValue
                    if itemName == name || cellName == name {
                        browser.selectRow(row, inColumn: column)
                        return true
                    }
                }
            }
        }
        if let table = view as? NSTableView {
            for row in 0..<table.numberOfRows {
                for column in 0..<table.numberOfColumns {
                    guard let cell = table.view(atColumn: column, row: row, makeIfNecessary: true) else { continue }
                    if viewContainsText(name, in: cell) {
                        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                        return true
                    }
                }
            }
        }
        if let scroll = view as? NSScrollView, let documentView = scroll.documentView,
           selectOpenPanelFile(name, in: documentView) { return true }
        for child in view.subviews where selectOpenPanelFile(name, in: child) { return true }
        return false
    }
    private func viewContainsText(_ text: String, in view: NSView) -> Bool {
        if let field = view as? NSTextField, field.stringValue == text { return true }
        for child in view.subviews where viewContainsText(text, in: child) { return true }
        return false
    }
    private func findButton(_ view: NSView, title: String) -> NSButton? {
        if let button = view as? NSButton, button.title == title { return button }
        for child in view.subviews {
            if let match = findButton(child, title: title) { return match }
        }
        return nil
    }
    private func findEditableTextField(_ view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.isEditable { return field }
        if let scroll = view as? NSScrollView, let documentView = scroll.documentView,
           let field = findEditableTextField(documentView) { return field }
        for child in view.subviews {
            if let field = findEditableTextField(child) { return field }
        }
        return nil
    }
    private func containsLabel(_ text: String, in view: NSView?) -> Bool {
        guard let view else { return false }
        if let field = view as? NSTextField, field.stringValue == text { return true }
        return view.subviews.contains { containsLabel(text, in: $0) }
    }
    /// Invokes a pane volume-menu command. The popup menu tracks modally, so `invoke` returns only after the menu
    /// closes; an event-tracking timer observes the open menu from inside that loop and dismisses it.
    private func invokeVolumeMenuCommand(_ commandID: String, on pane: PaneViewController) -> (handled: Bool, observedOpen: Bool) {
        final class Observation: @unchecked Sendable { var observedOpen = false } // Main-thread only.
        let observation = Observation()
        let started = Date()
        let watcher = Timer(timeInterval: 0.05, repeats: true) { watcher in
            MainActor.assumeIsolated {
                if pane.isVolumeMenuVisible { observation.observedOpen = true }
                guard observation.observedOpen || Date().timeIntervalSince(started) > 5 else { return }
                watcher.invalidate()
                pane.dismissVolumeMenu()
            }
        }
        RunLoop.main.add(watcher, forMode: .common)
        RunLoop.main.add(watcher, forMode: .eventTracking)
        let handled = appDelegate.commandDispatcher.invoke(commandID)
        if !observation.observedOpen && pane.isVolumeMenuVisible {
            observation.observedOpen = true
            pane.dismissVolumeMenu()
        }
        watcher.invalidate()
        return (handled, observation.observedOpen)
    }
    /// The destructive Delete button of an immediate-deletion confirmation for `name`, which must also offer Escape Cancel.
    private func immediateDeleteButton(in view: NSView?, for name: String) -> NSButton? {
        guard let view,
              containsLabel(String.localizedStringWithFormat(String(localized: "Delete “%1$@” immediately?"), name), in: view),
              let delete = findButton(view, title: String(localized: "Delete")), delete.hasDestructiveAction,
              findButton(view, title: String(localized: "Cancel"))?.keyEquivalent == "\u{1b}" else { return nil }
        return delete
    }

    private func beginUtilityDialogScenario(leftPane: PaneViewController, rightPane: PaneViewController, timer: Timer) {
        let root = leftPath.deletingLastPathComponent()
        utilityLeftDirectory = root.appendingPathComponent("utility-dialogs-left", isDirectory: true)
        utilityRightDirectory = root.appendingPathComponent("utility-dialogs-right", isDirectory: true)
        utilitySyncLeft = root.appendingPathComponent("utility-sync-left", isDirectory: true)
        utilitySyncRight = root.appendingPathComponent("utility-sync-right", isDirectory: true)
        guard let left = utilityLeftDirectory, let right = utilityRightDirectory, let syncLeft = utilitySyncLeft, let syncRight = utilitySyncRight else { return }
        do {
            for directory in [left, right, syncLeft, syncRight] {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            let source = Data("Menu-driven utility smoke fixture\n".utf8)
            try source.write(to: left.appendingPathComponent("utility-source.txt"))
            try Data("Menu-driven utility smoke changed fixture\n".utf8).write(to: left.appendingPathComponent("utility-different.txt"))
            try source.write(to: left.appendingPathComponent("utility-attribute.txt"))
            try source.write(to: left.appendingPathComponent("utility-duplicate-a.txt"))
            try source.write(to: left.appendingPathComponent("utility-duplicate-b.txt"))
            try Data("synchronize from the left pane".utf8).write(to: syncLeft.appendingPathComponent("sync-left-only.txt"))
            leftPane.goToLocation(.local(left))
            rightPane.goToLocation(.local(right))
            utilityDialogScenarioStarted = true
        } catch {
            fail("Could not prepare utility dialog fixtures: \(error.localizedDescription)", timer: timer)
        }
    }

    private func advanceUtilityDialogScenario(leftPane: PaneViewController, rightPane: PaneViewController, timer: Timer) -> Bool {
        utilityAdvanceCount += 1
        guard let left = utilityLeftDirectory, let right = utilityRightDirectory,
              let syncLeft = utilitySyncLeft, let syncRight = utilitySyncRight,
              let mainWindow = application.windows.first(where: { $0.title == "WS Commander" }),
              let content = mainWindow.contentView,
              let leftTable = findView(content, identifier: "left-pane-table", as: CommanderTableView.self),
              let rightTable = findView(content, identifier: "right-pane-table", as: CommanderTableView.self) else { return false }

        func launch(_ title: String, pane: PaneViewController, table: CommanderTableView, names: [String], answers: [String] = []) -> Bool {
            let indexes = names.compactMap { rowIndex(named: $0, in: table) }
            if indexes.count != names.count {
                let started = utilityLaunchWaitStartedAt ?? Date()
                utilityLaunchWaitStartedAt = started
                if Date().timeIntervalSince(started) > 8 {
                    fail("Utility smoke step \(utilityDialogScenarioStage) could not find \(names) in a \(table.numberOfRows)-row pane.", timer: timer)
                }
                return false
            }
            let item = findMenuItem(title: title, in: application.mainMenu)
            guard let item, let action = item.action, let target = item.target else {
                fail("Utility menu action was missing: \(title)", timer: timer); return false
            }
            mainWindow.makeFirstResponder(table); pane.onActivate?()
            table.selectRowIndexes(IndexSet(indexes), byExtendingSelection: false)
            let selectedNames = Set(pane.selectedEntries.map(\.name))
            if selectedNames != Set(names) {
                let started = utilityLaunchWaitStartedAt ?? Date()
                utilityLaunchWaitStartedAt = started
                if Date().timeIntervalSince(started) > 8 {
                    fail("Utility smoke step \(utilityDialogScenarioStage) selected \(selectedNames) instead of \(Set(names)).", timer: timer)
                }
                return false
            }
            mainWindow.makeFirstResponder(table); pane.onActivate?()
            application.mainMenu?.update()
            utilityLaunchWaitStartedAt = nil
            utilityPromptAnswers = answers
            fputs("UTILITY_MENU_START: \(title) stage \(utilityDialogScenarioStage) answers=\(answers)\n", stderr)
            guard item.isEnabled else {
                fail("Utility action is disabled for \(title): selected=\(selectedNames), left=\(leftPane.navigation.location), right=\(rightPane.navigation.location).", timer: timer)
                return false
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(10)) { [self] in
                mainWindow.makeFirstResponder(table)
                pane.onActivate?()
                let currentIndexes = names.compactMap { rowIndex(named: $0, in: table) }
                guard currentIndexes.count == names.count else {
                    self.fail("Utility selection disappeared before dispatching \(title).", timer: timer)
                    return
                }
                table.selectRowIndexes(IndexSet(currentIndexes), byExtendingSelection: false)
                guard Set(pane.selectedEntries.map(\.name)) == Set(names) else {
                    self.fail("Utility selection changed before dispatching \(title).", timer: timer)
                    return
                }
                guard self.application.sendAction(action, to: target, from: item) else {
                    self.fail("Utility menu action was not handled: \(title).", timer: timer)
                    return
                }
            }
            utilityDialogActionLaunched = true
            return true
        }
        func settle(_ condition: Bool, refresh pane: PaneViewController) -> Bool {
            guard condition, mainWindow.attachedSheet == nil else {
                if utilityDialogActionLaunched {
                    let started = utilityLaunchWaitStartedAt ?? Date()
                    utilityLaunchWaitStartedAt = started
                    if Date().timeIntervalSince(started) > 20 {
                        let modalTitle = application.modalWindow?.title ?? mainWindow.attachedSheet?.title ?? "none"
                        let visibleWindows = application.windows.filter(\.isVisible).map(\.title)
                        let activePane = appDelegate.activePane
                        fail("Utility smoke output did not settle at stage \(utilityDialogScenarioStage); modal=\(modalTitle), windows=\(visibleWindows), prompts=\(utilityPromptAnswers), active=\(activePane.router.displayString(for: activePane.navigation.location)), selected=\(activePane.selectedEntries.map(\.name)), outputReady=\(condition).", timer: timer)
                    }
                }
                return false
            }
            pane.refresh()
            utilityDialogActionLaunched = false
            utilityLaunchWaitStartedAt = nil
            utilityDialogScenarioStage += 1
            return false
        }
        func existingOutput(_ name: String) -> (pane: PaneViewController, table: CommanderTableView, url: URL)? {
            for (directory, pane, table) in [(left, leftPane, leftTable), (right, rightPane, rightTable)] {
                let url = directory.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: url.path) { return (pane, table, url) }
            }
            return nil
        }

        switch utilityDialogScenarioStage {
        case 0: // Split File…
            if !utilityDialogActionLaunched {
                _ = launch("Split File…", pane: leftPane, table: leftTable, names: ["utility-source.txt"], answers: ["5"])
                return false
            }
            return settle(FileManager.default.fileExists(atPath: right.appendingPathComponent("utility-source.txt.001").path), refresh: rightPane)
        case 1: // Combine Files… using .001
            if !utilityDialogActionLaunched {
                _ = launch("Combine Files…", pane: rightPane, table: rightTable, names: ["utility-source.txt.001"], answers: ["utility-combined-parts.txt"])
                return false
            }
            return settle(FileManager.default.fileExists(atPath: left.appendingPathComponent("utility-combined-parts.txt").path), refresh: leftPane)

        case 2: // Combine Files… using the .crc manifest
            if !utilityDialogActionLaunched {
                _ = launch("Combine Files…", pane: rightPane, table: rightTable, names: ["utility-source.txt.crc"], answers: ["utility-combined-manifest.txt"])
                return false
            }
            return settle(FileManager.default.fileExists(atPath: left.appendingPathComponent("utility-combined-manifest.txt").path), refresh: leftPane)

        case 3: // Create Checksum Files…
            if !utilityDialogActionLaunched {
                _ = launch("Create Checksum Files…", pane: leftPane, table: leftTable, names: ["utility-source.txt"], answers: ["blake3", "combined", "checksums.blake3"])
                return false
            }
            return settle(FileManager.default.fileExists(atPath: left.appendingPathComponent("checksums.blake3").path), refresh: leftPane)

        case 4: // Verify Checksums…
            if !utilityDialogActionLaunched {
                _ = launch("Verify Checksums…", pane: leftPane, table: leftTable, names: ["checksums.blake3"])
                return false
            }
            if let resultWindow = application.windows.first(where: { $0.title == "Verify Checksums" }),
               let resultContent = resultWindow.contentView,
               let resultTable = findView(resultContent, identifier: "utility-checksum-results-table", as: NSTableView.self),
               resultTable.numberOfRows == 1,
               let statusColumn = resultTable.tableColumns.firstIndex(where: { $0.identifier.rawValue == "status" }) {
                let statusView = resultTable.view(atColumn: statusColumn, row: 0, makeIfNecessary: true)
                let status = (statusView as? NSTextField)?.stringValue ?? ((statusView as? NSTableCellView)?.textField?.stringValue ?? "")
                guard status.lowercased() == "ok" else {
                    fail("Verify BLAKE3 checksum menu result was \(status), not OK.", timer: timer); return false
                }
                resultWindow.performClose(nil); utilityDialogActionLaunched = false; utilityDialogScenarioStage += 1
            }
            return false

        case 5: // Compare by Content…
            if !utilityDialogActionLaunched {
                _ = launch("Compare by Content…", pane: leftPane, table: leftTable,
                           names: ["utility-source.txt", "utility-different.txt"])
                return false
            }
            if let resultWindow = application.windows.first(where: { $0.title == "Compare by Content" }),
               let resultContent = resultWindow.contentView,
               let resultTable = findView(resultContent, identifier: "utility-diff-table", as: NSTableView.self),
               resultTable.numberOfRows > 0 {
                resultWindow.performClose(nil)
                utilityDialogActionLaunched = false
                utilityDialogScenarioStage += 1
            }
            return false

        case 6: // Change Attributes…
            if !utilityDialogActionLaunched {
                _ = launch("Change Attributes…", pane: leftPane, table: leftTable, names: ["utility-attribute.txt"])
                return false
            }
            if (try? FileAttributesEditing.read(left.appendingPathComponent("utility-attribute.txt")).isHidden) == true {
                utilityDialogActionLaunched = false; utilityDialogScenarioStage += 1; leftPane.refresh()
            }
            return false

        case 7: // Create Symbolic Link…
            if !utilityDialogActionLaunched {
                _ = launch("Create Symbolic Link…", pane: leftPane, table: leftTable, names: ["utility-source.txt"], answers: ["utility-symbolic-link", "relative"])
                return false
            }
            var info = stat()
            if lstat(right.appendingPathComponent("utility-symbolic-link").path, &info) == 0,
               (info.st_mode & S_IFMT) == S_IFLNK {
                return settle(true, refresh: rightPane)
            }
            let started = utilityLaunchWaitStartedAt ?? Date()
            utilityLaunchWaitStartedAt = started
            if Date().timeIntervalSince(started) > 20 {
                var leftLinkInfo = stat()
                var rightLinkInfo = stat()
                let leftLinkExists = lstat(left.appendingPathComponent("utility-symbolic-link").path, &leftLinkInfo) == 0
                let rightLinkExists = lstat(right.appendingPathComponent("utility-symbolic-link").path, &rightLinkInfo) == 0
                let modalTitle = mainWindow.attachedSheet?.title ?? application.modalWindow?.title ?? "none"
                let leftStatus = findView(mainWindow.contentView ?? NSView(), identifier: "pane-left-status", as: NSTextField.self)?.stringValue ?? "missing"
                fail("Create Symbolic Link did not create the expected link: left=\(leftLinkExists), right=\(rightLinkExists), modal=\(modalTitle), pendingPrompts=\(utilityPromptAnswers), leftStatus=\(leftStatus).", timer: timer)
            }
            return false

        case 8: // Create Hard Link…
            if !utilityDialogActionLaunched {
                _ = launch("Create Hard Link…", pane: leftPane, table: leftTable, names: ["utility-source.txt"], answers: ["utility-hard-link"])
                return false
            }
            let sourcePath = left.appendingPathComponent("utility-source.txt").path
            var sourceInfo = stat()
            if lstat(sourcePath, &sourceInfo) == 0 {
                for (directory, pane) in [(left, leftPane), (right, rightPane)] {
                    let linkPath = directory.appendingPathComponent("utility-hard-link").path
                    var linkInfo = stat()
                    if lstat(linkPath, &linkInfo) == 0, sourceInfo.st_ino == linkInfo.st_ino, sourceInfo.st_dev == linkInfo.st_dev {
                        utilityLaunchWaitStartedAt = nil
                        return settle(true, refresh: pane)
                    }
                }
            }
            let started = utilityLaunchWaitStartedAt ?? Date()
            utilityLaunchWaitStartedAt = started
            if Date().timeIntervalSince(started) > 20 {
                let leftExists = FileManager.default.fileExists(atPath: left.appendingPathComponent("utility-hard-link").path)
                let rightExists = FileManager.default.fileExists(atPath: right.appendingPathComponent("utility-hard-link").path)
                fail("Hard-link utility did not create an inode-sharing link; left=\(leftExists), right=\(rightExists).", timer: timer)
            }
            return false

        case 9: // Encode File… as Base64
            if !utilityDialogActionLaunched {
                _ = launch("Encode File…", pane: leftPane, table: leftTable, names: ["utility-source.txt"], answers: ["base64", "utility-source.txt.base64"])
                return false
            }
            let rightOutput = right.appendingPathComponent("utility-source.txt.base64")
            let leftOutput = left.appendingPathComponent("utility-source.txt.base64")
            if FileManager.default.fileExists(atPath: leftOutput.path),
               !FileManager.default.fileExists(atPath: rightOutput.path) {
                fail("Encode File wrote its output into the active pane instead of the other pane.", timer: timer)
                return false
            }
            if FileManager.default.fileExists(atPath: rightOutput.path) {
                return settle(true, refresh: rightPane)
            }
            let started = utilityLaunchWaitStartedAt ?? Date()
            utilityLaunchWaitStartedAt = started
            if Date().timeIntervalSince(started) > 8 {
                fail("Encode File did not write its output into the other pane.", timer: timer)
            }
            return false

        case 10: // Decode File… as Base64
            if !utilityDialogActionLaunched {
                guard let encoded = existingOutput("utility-source.txt.base64") else { return false }
                _ = launch("Decode File…", pane: encoded.pane, table: encoded.table, names: ["utility-source.txt.base64"], answers: ["base64", "utility-source.txt.base64.decoded"])
                return false
            }
            guard let decoded = existingOutput("utility-source.txt.base64.decoded"),
                  (try? Data(contentsOf: decoded.url)) == (try? Data(contentsOf: left.appendingPathComponent("utility-source.txt"))) else { return false }
            return settle(true, refresh: decoded.pane)

        case 11: // Encode File… as uuencode
            if !utilityDialogActionLaunched {
                _ = launch("Encode File…", pane: leftPane, table: leftTable, names: ["utility-source.txt"], answers: ["uue", "utility-source.txt.uue"])
                return false
            }
            guard let output = existingOutput("utility-source.txt.uue") else { return false }
            return settle(true, refresh: output.pane)

        case 12: // Decode File… as uuencode
            if !utilityDialogActionLaunched {
                guard let encoded = existingOutput("utility-source.txt.uue") else { return false }
                _ = launch("Decode File…", pane: encoded.pane, table: encoded.table, names: ["utility-source.txt.uue"], answers: ["uue", "utility-source.txt.uue.decoded"])
                return false
            }
            guard let decoded = existingOutput("utility-source.txt.uue.decoded"),
                  (try? Data(contentsOf: decoded.url)) == (try? Data(contentsOf: left.appendingPathComponent("utility-source.txt"))) else { return false }
            return settle(true, refresh: decoded.pane)

        case 13: // DirectorySync compare, plan, and execute
            if leftPane.navigation.location != .local(syncLeft) || rightPane.navigation.location != .local(syncRight) {
                leftPane.goToLocation(.local(syncLeft)); rightPane.goToLocation(.local(syncRight)); return false
            }
            if !utilityDialogActionLaunched && !utilitySyncExecuted {
                _ = launch("Synchronize Directories…", pane: leftPane, table: leftTable, names: [], answers: ["yes", "no", "0", ""])
                return false
            }
            if !utilitySyncExecuted,
               let planWindow = application.windows.first(where: { $0.title == "Synchronize Directories" }),
               let planContent = planWindow.contentView,
               let planTable = findView(planContent, identifier: "utility-sync-results-table", as: NSTableView.self),
               planTable.numberOfRows == 1,
               let execute = findView(planContent, identifier: "utility-sync-execute", as: NSButton.self) {
                execute.performClick(nil); utilitySyncExecuted = true; utilityDialogActionLaunched = false
                return false
            }
            if utilitySyncExecuted {
                let copied = FileManager.default.fileExists(atPath: syncRight.appendingPathComponent("sync-left-only.txt").path)
                guard copied, mainWindow.attachedSheet == nil else { return false }
                utilitySyncExecuted = false
                return settle(true, refresh: rightPane)
            }
            return false

        case 14: // Find Duplicate Files… and verify grouped results.
            if leftPane.navigation.location != .local(left) || rightPane.navigation.location != .local(right) {
                leftPane.goToLocation(.local(left)); rightPane.goToLocation(.local(right)); return false
            }
            if !utilityDialogActionLaunched {
                _ = launch("Find Duplicate Files…", pane: leftPane, table: leftTable, names: ["utility-duplicate-a.txt", "utility-duplicate-b.txt"], answers: ["no", "1"])
                return false
            }
            if let duplicateWindow = application.windows.first(where: { $0.title == "Duplicate Files" }),
               let duplicateContent = duplicateWindow.contentView,
               let duplicates = findView(duplicateContent, identifier: "utility-duplicate-results-table", as: NSOutlineView.self),
               let selectInPane = findView(duplicateContent, identifier: "utility-duplicate-select-in-pane", as: NSButton.self) {
                guard duplicates.numberOfRows >= 3 else {
                    let started = utilityLaunchWaitStartedAt ?? Date()
                    utilityLaunchWaitStartedAt = started
                    if Date().timeIntervalSince(started) > 20 {
                        fail("Duplicate outline did not expand the expected group and two file rows; rows=\(duplicates.numberOfRows), status=\(findView(duplicateContent, identifier: "utility-duplicate-results-table", as: NSOutlineView.self)?.numberOfRows ?? -1).", timer: timer)
                    }
                    return false
                }
                let rootRows = (0..<duplicates.numberOfRows).filter { duplicates.level(forRow: $0) == 0 }
                var selectedExpectedGroup = false
                for row in rootRows {
                    duplicates.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                    selectInPane.performClick(nil)
                    if leftPane.selectedEntries.map(\.name).sorted() == ["utility-duplicate-a.txt", "utility-duplicate-b.txt"] {
                        selectedExpectedGroup = true
                        break
                    }
                }
                if selectedExpectedGroup {
                    guard FileManager.default.fileExists(atPath: left.appendingPathComponent("utility-duplicate-a.txt").path),
                          FileManager.default.fileExists(atPath: left.appendingPathComponent("utility-duplicate-b.txt").path) else {
                        fail("Duplicate search unexpectedly changed its fixture files.", timer: timer); return false
                    }
                    duplicateWindow.performClose(nil); utilityDialogActionLaunched = false; utilityDialogScenarioStage += 1
                    utilityLaunchWaitStartedAt = nil
                } else {
                    let started = utilityLaunchWaitStartedAt ?? Date()
                    utilityLaunchWaitStartedAt = started
                    if Date().timeIntervalSince(started) > 20 {
                        fail("Duplicate Select in Pane did not identify the expected duplicate group; rows=\(duplicates.numberOfRows), roots=\(rootRows.count), selected=\(leftPane.selectedEntries.map(\.name)).", timer: timer)
                    }
                }
            }
            return false

        case 15: // Save Selection…
            if !utilityDialogActionLaunched {
                _ = launch("Save Selection…", pane: leftPane, table: leftTable, names: ["utility-source.txt"], answers: ["utility-selection.txt"])
            }
            let selectionFile = left.appendingPathComponent("utility-selection.txt")
            if FileManager.default.fileExists(atPath: selectionFile.path) {
                let source = left.appendingPathComponent("utility-source.txt")
                let size = Int64((try? Data(contentsOf: source).count) ?? 0)
                let entry = FileEntry(url: source, name: source.lastPathComponent, isDirectory: false, size: size, modifiedAt: nil)
                do {
                    let savedSelection = try ListingExport.restoreSelection(from: selectionFile, availableEntries: [entry])
                    guard savedSelection.selectedEntries.map(\.name) == ["utility-source.txt"] else {
                        fail("Save Selection did not preserve the selected filename.", timer: timer); return false
                    }
                } catch {
                    fail("Saved selection could not be read: \(error.localizedDescription)", timer: timer); return false
                }
                utilityDialogActionLaunched = false; utilityDialogScenarioStage += 1
            }
            return false

        case 16: // Load Selection…
            if !utilityDialogActionLaunched {
                _ = launch("Load Selection…", pane: leftPane, table: leftTable, names: ["utility-duplicate-a.txt"], answers: ["utility-selection.txt"])
                return false
            }
            if leftPane.selectedEntries.map(\.name) == ["utility-source.txt"] {
                utilityDialogActionLaunched = false; utilityLaunchWaitStartedAt = nil; utilityDialogScenarioStage += 1
            } else {
                let started = utilityLaunchWaitStartedAt ?? Date()
                utilityLaunchWaitStartedAt = started
                if Date().timeIntervalSince(started) > 20 {
                    fail("Load Selection did not restore the expected entry; prompts=\(utilityPromptAnswers), modal=\(application.modalWindow?.title ?? "none"), left=\(leftPane.navigation.location).", timer: timer)
                }
            }
            return false

        case 17: // Restore Selection from Clipboard
            if !utilityDialogActionLaunched {
                let board = NSPasteboard.general
                let originalItems = board.pasteboardItems?.map { item -> NSPasteboardItem in
                    let copy = NSPasteboardItem()
                    for type in item.types { if let data = item.data(forType: type) { copy.setData(data, forType: type) } }
                    return copy
                } ?? []
                guard let selectionText = try? String(contentsOf: left.appendingPathComponent("utility-selection.txt"), encoding: .utf8) else {
                    fail("Saved selection text was unavailable for clipboard restore.", timer: timer); return false
                }
                board.clearContents(); board.setString(selectionText, forType: .string)
                _ = launch("Restore Selection from Clipboard", pane: leftPane, table: leftTable, names: ["utility-duplicate-b.txt"], answers: [])
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(100)) {
                    board.clearContents()
                    if !originalItems.isEmpty { board.writeObjects(originalItems) }
                }
                return false
            }
            if leftPane.selectedEntries.map(\.name) == ["utility-source.txt"] {
                utilityDialogActionLaunched = false; utilityDialogScenarioStage += 1
                utilityLaunchWaitStartedAt = nil
            } else {
                let started = utilityLaunchWaitStartedAt ?? Date()
                utilityLaunchWaitStartedAt = started
                if Date().timeIntervalSince(started) > 20 {
                    fail("Restore Selection from Clipboard did not restore the expected entry.", timer: timer)
                }
            }
            return false

        default:
            guard utilityDialogScenarioStage >= 18 else { return false }
            if leftPane.navigation.location.localStandardizedURL != leftPath.standardizedFileURL ||
               rightPane.navigation.location.localStandardizedURL != rightPath.standardizedFileURL {
                leftPane.goToLocation(.local(leftPath))
                rightPane.goToLocation(.local(rightPath))
                return false
            }
            guard !leftPane.isListingInProgress, !rightPane.isListingInProgress else { return false }
            for fixture in [utilityLeftDirectory, utilityRightDirectory, utilitySyncLeft, utilitySyncRight].compactMap({ $0 }) {
                try? FileManager.default.removeItem(at: fixture)
            }
            return true
        }
    }
    private func fail(_ message: String, timer: Timer) {
        finishSmokePhase()
        succeeded = false
        timer.invalidate()
        fputs("SMOKE FAIL: \(message)\n", stderr)
        stopApplication()
    }
    private func stopApplication() {
        application.stop(nil)
        if let event = NSEvent.otherEvent(
            with: .applicationDefined,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            subtype: 0,
            data1: 0,
            data2: 0
        ) {
            application.postEvent(event, atStart: true)
        }
    }
}
private actor SupersededFailureListing: DirectoryListing {
    private var staleContinuation: CheckedContinuation<[FileEntry], Error>?
    private var staleStarted = false
    private var staleWaiter: CheckedContinuation<Void, Never>?
    private var firstNewContinuation: CheckedContinuation<[FileEntry], Never>?
    private var firstNewRequestStarted = false
    private var firstNewRequestWaiter: CheckedContinuation<Void, Never>?
    private var newRequestCount = 0

    func list(_ directory: URL) async throws -> [FileEntry] {
        if directory.lastPathComponent == "stale" {
            return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[FileEntry], Error>) in
                staleContinuation = continuation
                staleStarted = true
                staleWaiter?.resume()
                staleWaiter = nil
            }
        }
        if directory.lastPathComponent == "new" {
            newRequestCount += 1
            if newRequestCount == 1 {
                return await withCheckedContinuation { (continuation: CheckedContinuation<[FileEntry], Never>) in
                    firstNewContinuation = continuation
                    firstNewRequestStarted = true
                    firstNewRequestWaiter?.resume()
                    firstNewRequestWaiter = nil
                }
            }
            return [entry("new-one.txt"), entry("new-two.txt")]
        }
        return [entry("initial.txt")]
    }

    func waitForStaleRequest() async {
        if staleStarted { return }
        await withCheckedContinuation { staleWaiter = $0 }
    }

    func waitForFirstNewRequest() async {
        if firstNewRequestStarted { return }
        await withCheckedContinuation { firstNewRequestWaiter = $0 }
    }

    func finishFirstNewRequest() {
        firstNewContinuation?.resume(returning: [entry("new-one.txt"), entry("new-two.txt")])
        firstNewContinuation = nil
    }

    func failStaleRequest() {
        staleContinuation?.resume(throwing: NSError(
            domain: "SupersededFailureListing",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "STALE_SUPERSEDED_FAILURE"]
        ))
        staleContinuation = nil
    }

    private func entry(_ name: String) -> FileEntry {
        FileEntry(
            url: URL(fileURLWithPath: "/tmp/\(name)"),
            name: name,
            isDirectory: false,
            size: 1,
            modifiedAt: nil
        )
    }
}
@MainActor
private extension AppKitSmoke {
    func advancePanePerformanceSmoke(timer: Timer) -> Bool {
        if panePerformanceStage == 2 { return true }
        if panePerformanceStage == 0 {
            let directory = URL(fileURLWithPath: "/tmp/wscommander-pane-performance", isDirectory: true)
            let entries = (0..<100_000).map { index -> FileEntry in
                let extensionName = index.isMultiple(of: 2) ? "txt" : "md"
                let name = "perf-\(index).\(extensionName)"
                return FileEntry(url: directory.appendingPathComponent(name), name: name,
                                 isDirectory: false, size: 1, modifiedAt: nil)
            }
            let listing = SmokePerformanceDirectoryListing(entries: entries)
            let remote = RemotePaneLocationProvider(profiles: []) { _ in SmokeRemoteFileSystem() }
            let router = PaneLocationRouter(local: LocalPaneLocationProvider(listing: listing), remote: remote)
            let pane = PaneViewController(paneID: "performance",
                                          tabLocations: [.local(directory)],
                                          activeTabIndex: 0,
                                          sort: .extensionAscending,
                                          showHidden: false,
                                          recents: [],
                                          router: router)
            let hiddenWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                                        styleMask: .borderless, backing: .buffered, defer: false)
            hiddenWindow.isReleasedWhenClosed = false
            hiddenWindow.contentViewController = pane
            hiddenWindow.orderOut(nil)
            hiddenWindow.contentView?.layoutSubtreeIfNeeded()
            panePerformancePane = pane
            panePerformanceWindow = hiddenWindow
            panePerformanceStartedAt = Date()
            panePerformanceStage = 1
            return false
        }
        guard panePerformanceStage == 1,
              let pane = panePerformancePane,
              let table = findView(pane.view, identifier: "performance-pane-table", as: CommanderTableView.self),
              let status = findView(pane.view, identifier: "pane-performance-status", as: NSTextField.self) else {
            if panePerformanceStage == 1 {
                fail("The synthetic 100k-entry pane did not expose its table and status.", timer: timer)
                panePerformanceStage = -1
            }
            return false
        }
        guard table.numberOfRows == 100_001 else {
            if let started = panePerformanceStartedAt, Date().timeIntervalSince(started) > 60 {
                fail("The synthetic 100k-entry listing did not finish within 60 seconds.", timer: timer)
                panePerformanceStage = -1
            }
            return false
        }
        func processCPUSeconds() -> Double {
            var usage = rusage()
            guard getrusage(RUSAGE_SELF, &usage) == 0 else { return .infinity }
            let user = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000
            let system = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000
            return user + system
        }
        let selectAllStarted = processCPUSeconds()
        table.selectRowIndexes(IndexSet(integersIn: 0..<table.numberOfRows), byExtendingSelection: false)
        let selectAllDuration = processCPUSeconds() - selectAllStarted
        let selectAllStatusStarted = processCPUSeconds()
        pane.updateStatus()
        let selectAllStatusDuration = processCPUSeconds() - selectAllStatusStarted
        let toggleStarted = processCPUSeconds()
        table.deselectRow(1)
        let toggleDuration = processCPUSeconds() - toggleStarted
        let toggleStatusStarted = processCPUSeconds()
        pane.updateStatus()
        let toggleStatusDuration = processCPUSeconds() - toggleStatusStarted
        let countFormatter = NumberFormatter()
        countFormatter.numberStyle = .decimal
        countFormatter.maximumFractionDigits = 0
        let selectedCount = countFormatter.string(from: 99_999) ?? "99999"
        let visibleCount = countFormatter.string(from: 100_000) ?? "100000"
        guard selectAllDuration < 0.250, toggleDuration < 0.050,
              selectAllStatusDuration < 0.050, toggleStatusDuration < 0.050,
              table.selectedRowIndexes.count == 100_000,
              status.stringValue.contains(selectedCount),
              status.stringValue.contains(visibleCount) else {
            fail("The 100k-entry selection/status hot path exceeded its bound or reported incorrect counts: select-all \(selectAllDuration), toggle \(toggleDuration), status \(max(selectAllStatusDuration, toggleStatusDuration)); \(status.stringValue).", timer: timer)
            panePerformanceStage = -1
            return false
        }
        panePerformanceWindow?.close()
        panePerformanceWindow = nil
        panePerformancePane = nil
        panePerformanceStage = 2
        print("SMOKE_PANE_PERFORMANCE_PASS select-all=\(selectAllDuration) toggle=\(toggleDuration) status=\(max(selectAllStatusDuration, toggleStatusDuration))")
        return true
    }
    func advancePaneViewModesSmoke(window: NSWindow, workspace: CommanderWorkspaceViewController,
                                   panes: [PaneViewController], timer: Timer) -> Bool {
        if paneViewsStage == 10 { return true }
        guard panes.count == 2, let viewMenu = menu(named: "View") else { return false }
        let leftPane = panes[0]
        let rightPane = panes[1]
        guard let fullItem = viewMenu.item(withTitle: "Full View"),
              let briefItem = viewMenu.item(withTitle: "Brief View"),
              let thumbnailItem = viewMenu.item(withTitle: "Thumbnails"),
              let branchItem = viewMenu.item(withTitle: "Branch View"),
              let selectedBranchItem = viewMenu.item(withTitle: "Branch View (Selected Directories)"),
              let quickViewItem = viewMenu.item(withTitle: "Quick View Pane") else {
            fail("Pane mode, branch, or Quick View menu entries are missing.", timer: timer)
            paneViewsStage = -1
            return false
        }
        func activate(_ item: NSMenuItem) -> Bool {
            guard let action = item.action else { return false }
            return application.sendAction(action, to: item.target, from: item)
        }
        switch paneViewsStage {
        case 0:
            let fixture = leftPath.deletingLastPathComponent().appendingPathComponent("pane-views-smoke", isDirectory: true)
            let nested = fixture.appendingPathComponent("nested", isDirectory: true)
            let copyDestination = rightPath
            do {
                try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
                for index in 0..<80 {
                    try Data("brief \(index)".utf8).write(to: fixture.appendingPathComponent("brief-\(String(format: "%02d", index)).txt"))
                }
                try Data("nested copy".utf8).write(to: nested.appendingPathComponent("nested-copy.txt"))
                let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32,
                                              bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                              isPlanar: false, colorSpaceName: .deviceRGB,
                                              bytesPerRow: 0, bitsPerPixel: 0)
                guard let bitmap else { throw NSError(domain: "PaneViewSmoke", code: 1) }
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
                NSColor.systemPurple.setFill()
                NSBezierPath(rect: NSRect(x: 0, y: 0, width: 32, height: 32)).fill()
                NSGraphicsContext.restoreGraphicsState()
                guard let png = bitmap.representation(using: .png, properties: [:]) else {
                    throw NSError(domain: "PaneViewSmoke", code: 2)
                }
                try png.write(to: fixture.appendingPathComponent("0-preview.png"))
            } catch {
                fail("Could not create pane view-mode fixtures: \(error.localizedDescription)", timer: timer)
                paneViewsStage = -1
                return false
            }
            paneViewOriginalLeftLocation = leftPane.navigation.location
            paneViewOriginalRightLocation = rightPane.navigation.location
            paneViewOriginalLeftMode = leftPane.viewMode
            paneViewOriginalRightMode = rightPane.viewMode
            paneViewOriginalPanes = panes
            paneViewOriginalLeftTabCount = leftPane.tabs.navigations.count
            paneViewOriginalLeftTabIndex = leftPane.tabs.activeIndex
            paneViewFixture = fixture
            paneViewCopyDestination = copyDestination
            paneViewPreviewURL = fixture.appendingPathComponent("0-preview.png")
            leftPane.onActivate?()
            leftPane.createTab(at: .local(fixture))
            leftPane.setViewMode(.full)
            paneViewStageStartedAt = Date()
            paneViewsStage = 1
            return false
        case 1:
            guard let fixture = paneViewFixture,
                  leftPane.navigation.location == .local(fixture),
                  let table = findView(leftPane.view, identifier: "left-pane-table", as: CommanderTableView.self),
                  table.numberOfRows == 83,
                  let pathColumn = table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("path")) else {
                if let started = paneViewStageStartedAt, Date().timeIntervalSince(started) > 30 {
                    fail("The Full view fixture did not load the expected rows and Path column.", timer: timer)
                    paneViewsStage = -1
                }
                return false
            }
            guard leftPane.viewMode == .full, pathColumn.isHidden,
                  table.tableColumns.filter({ !$0.isHidden && $0.identifier.rawValue != "path" }).count == 5,
                  fullItem.keyEquivalent == "1", fullItem.keyEquivalentModifierMask == [.command, .option],
                  briefItem.keyEquivalent == "2", briefItem.keyEquivalentModifierMask == [.command, .option],
                  thumbnailItem.keyEquivalent == "3", thumbnailItem.keyEquivalentModifierMask == [.command, .option],
                  branchItem.keyEquivalent == "b", branchItem.keyEquivalentModifierMask == [.command, .option],
                  selectedBranchItem.keyEquivalentModifierMask == [.command, .option, .shift],
                  quickViewItem.keyEquivalent == "q", quickViewItem.keyEquivalentModifierMask == [.command, .option] else {
                fail("Pane view shortcuts, Full columns, or Path-column visibility are incorrect.", timer: timer)
                paneViewsStage = -1
                return false
            }
            guard activate(briefItem) else {
                fail("View > Brief View did not activate the active pane's Brief mode.", timer: timer)
                paneViewsStage = -1
                return false
            }
            paneViewStageStartedAt = Date()
            paneViewsStage = 11
            return false
        case 11:
            guard let table = findView(leftPane.view, identifier: "left-pane-table", as: CommanderTableView.self),
                  let collection = findView(leftPane.view, identifier: "pane-left-collection-view", as: NSCollectionView.self),
                  leftPane.viewMode == .brief, collection.numberOfItems(inSection: 0) == table.numberOfRows else {
                if let started = paneViewStageStartedAt, Date().timeIntervalSince(started) > 20 {
                    fail("Brief mode did not install the expected virtualized collection items.", timer: timer)
                    paneViewsStage = -1
                }
                return false
            }
            let selection = leftPane.selectEntries(named: ["brief-00.txt"])
            guard selection.isEmpty, let before = leftPane.cursorEntry?.name else {
                fail("Brief mode could not establish a keyboard cursor: missing \(selection), cursor \(String(describing: leftPane.cursorEntry?.name)).", timer: timer)
                paneViewsStage = -1
                return false
            }
            collection.keyDown(with: functionEvent(124, modifiers: [], window: window))
            guard let after = leftPane.cursorEntry?.name, after != before else {
                fail("Brief mode did not move the cursor right between columns: before \(before), after \(String(describing: leftPane.cursorEntry?.name)).", timer: timer)
                paneViewsStage = -1
                return false
            }
            collection.keyDown(with: functionEvent(123, modifiers: [], window: window))
            guard leftPane.cursorEntry?.name == before else {
                fail("Brief mode did not navigate back left to the original column.", timer: timer)
                paneViewsStage = -1
                return false
            }
            collection.keyDown(with: functionEvent(125, modifiers: .shift, window: window))
            guard leftPane.selectedEntries.count >= 2 else {
                fail("Brief mode Shift-arrow marking did not extend selection.", timer: timer)
                paneViewsStage = -1
                return false
            }
            guard activate(thumbnailItem), leftPane.viewMode == .thumbnails,
                  collection.numberOfItems(inSection: 0) == table.numberOfRows else {
                fail("View > Thumbnails did not activate the virtualized thumbnail grid.", timer: timer)
                paneViewsStage = -1
                return false
            }
            let missing = leftPane.selectEntries(named: ["0-preview.png"])
            guard missing.isEmpty else {
                fail("The generated PNG was not visible in the pane: missing \(missing).", timer: timer)
                paneViewsStage = -1
                return false
            }
            paneViewStageStartedAt = Date()
            paneViewsStage = 2
            return false
        case 2:
            guard paneViewPreviewURL != nil,
                  findView(leftPane.view, identifier: "thumbnail-real-left-0-preview.png", as: NSImageView.self) != nil else {
                if let started = paneViewStageStartedAt, Date().timeIntervalSince(started) > 20 {
                    fail("Thumbnail mode did not produce a real Quick Look thumbnail for the generated PNG.", timer: timer)
                    paneViewsStage = -1
                }
                return false
            }
            _ = activate(fullItem)
            guard leftPane.viewMode == .full,
                  let table = findView(leftPane.view, identifier: "left-pane-table", as: CommanderTableView.self),
                  table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("path"))?.isHidden == true else {
                fail("Full mode did not restore before Branch view.", timer: timer)
                paneViewsStage = -1
                return false
            }
            _ = leftPane.selectEntries(named: ["nested"])
            leftPane.toggleBranchView(selectedOnly: true)
            paneViewStageStartedAt = Date()
            paneViewsStage = 3
            return false
        case 3:
            guard let table = findView(leftPane.view, identifier: "left-pane-table", as: CommanderTableView.self),
                  leftPane.isBranchViewActive,
                  table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("path"))?.isHidden == false,
                  rowIndex(named: "nested-copy.txt", in: table) != nil else {
                if let started = paneViewStageStartedAt, Date().timeIntervalSince(started) > 30 {
                    fail("Selected-only Branch view did not list the nested file with a Path column.", timer: timer)
                    paneViewsStage = -1
                }
                return false
            }
            guard findView(leftPane.view, identifier: "pane-left-status", as: NSTextField.self)?
                .stringValue.contains("Selected branch view") == true else {
                fail("Selected-only Branch view did not report its active mode.", timer: timer)
                paneViewsStage = -1
                return false
            }
            leftPane.toggleBranchView(selectedOnly: false)
            paneViewStageStartedAt = Date()
            paneViewsStage = 4
            return false
        case 4:
            guard let fixture = paneViewFixture,
                  leftPane.navigation.location == .local(fixture),
                  let table = findView(leftPane.view, identifier: "left-pane-table", as: CommanderTableView.self),
                  table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("path"))?.isHidden == true else {
                if let started = paneViewStageStartedAt, Date().timeIntervalSince(started) > 30 {
                    fail("Selected-only Branch view did not restore the Full listing.", timer: timer)
                    paneViewsStage = -1
                }
                return false
            }
            leftPane.toggleBranchView(selectedOnly: false)
            paneViewStageStartedAt = Date()
            paneViewsStage = 5
            return false
        case 5:
            guard let table = findView(leftPane.view, identifier: "left-pane-table", as: CommanderTableView.self),
                  leftPane.isBranchViewActive else {
                if let started = paneViewStageStartedAt, Date().timeIntervalSince(started) > 30 {
                    fail("Branch view did not start for the current local directory.", timer: timer)
                    paneViewsStage = -1
                }
                return false
            }
            let nestedRow = rowIndex(named: "nested-copy.txt", in: table)
            let pathColumnIndex = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == "path" })
            let pathColumnHidden = table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("path"))?.isHidden
            guard !leftPane.canCancelBranchListing, !leftPane.isListingInProgress,
                  pathColumnHidden == false,
                  let nestedRow, let pathColumnIndex else {
                if let started = paneViewStageStartedAt, Date().timeIntervalSince(started) > 30 {
                    fail("Branch listing did not finish with the expected nested row: branchLoading=\(leftPane.canCancelBranchListing), paneLoading=\(leftPane.isListingInProgress), rows=\(table.numberOfRows), row=\(String(describing: nestedRow)), pathColumn=\(String(describing: pathColumnIndex)), hidden=\(String(describing: pathColumnHidden)), status=\(leftPane.currentStatusText).", timer: timer)
                    paneViewsStage = -1
                }
                return false
            }
            table.scrollRowToVisible(nestedRow)
            table.layoutSubtreeIfNeeded()
            window.contentView?.layoutSubtreeIfNeeded()
            let pathCell = table.view(atColumn: pathColumnIndex, row: nestedRow, makeIfNecessary: true) as? NSTableCellView
            let pathCellText = pathCell?.textField?.stringValue
            guard pathCellText == "nested" else {
                if let started = paneViewStageStartedAt, Date().timeIntervalSince(started) > 30 {
                    fail("Branch view did not render the nested Path cell after listing completion and row visibility (row=\(nestedRow), pathColumn=\(pathColumnIndex), hidden=\(String(describing: pathColumnHidden)), cellText=\(String(describing: pathCellText)), status=\(leftPane.currentStatusText)).", timer: timer)
                    paneViewsStage = -1
                }
                return false
            }
            _ = leftPane.selectEntries(named: ["nested-copy.txt"])
            leftPane.onActivate?()
            let copyEvent = functionEvent(96, modifiers: [], window: window)
            table.keyDown(with: copyEvent)
            paneViewStageStartedAt = Date()
            paneViewsStage = 6
            return false
        case 6:
            guard let destination = paneViewCopyDestination,
                  let expected = try? Data(contentsOf: paneViewFixture!.appendingPathComponent("nested/nested-copy.txt")),
                  let copied = try? Data(contentsOf: destination.appendingPathComponent("nested-copy.txt")),
                  expected == copied else {
                if let started = paneViewStageStartedAt, Date().timeIntervalSince(started) > 45 {
                    fail("F5 from Branch view did not copy the selected nested file into the other pane.", timer: timer)
                    paneViewsStage = -1
                }
                return false
            }
            if let sheet = window.attachedSheet {
                if let acknowledge = findView(sheet.contentView ?? NSView(),
                                              identifier: "operation-summary-acknowledge",
                                              as: NSButton.self) {
                    acknowledge.performClick(nil)
                } else if let started = paneViewStageStartedAt,
                          Date().timeIntervalSince(started) > 45 {
                    fail("Branch-view F5 left an unexpected sheet open: \(sheet.title).", timer: timer)
                    paneViewsStage = -1
                }
                return false
            }
            if let started = paneViewStageStartedAt, Date().timeIntervalSince(started) < 1 {
                return false
            }
            do {
                try FileManager.default.removeItem(at: destination.appendingPathComponent("nested-copy.txt"))
                rightPane.refresh()
            } catch {
                fail("Could not clean the Branch view copy fixture: \(error.localizedDescription)", timer: timer)
                paneViewsStage = -1
                return false
            }
            leftPane.toggleBranchView(selectedOnly: false)
            paneViewStageStartedAt = Date()
            paneViewsStage = 7
            return false
        case 7:
            guard let fixture = paneViewFixture,
                  leftPane.navigation.location == .local(fixture),
                  leftPane.viewMode == .full,
                  let table = findView(leftPane.view, identifier: "left-pane-table", as: CommanderTableView.self),
                  table.numberOfRows == 83 else {
                if let started = paneViewStageStartedAt, Date().timeIntervalSince(started) > 30 {
                    fail("The original full listing was not restored before Quick View.", timer: timer)
                    paneViewsStage = -1
                }
                return false
            }
            let missing = leftPane.selectEntries(named: ["0-preview.png"])
            guard missing.isEmpty, leftPane.cursorEntry?.name == "0-preview.png" else {
                fail("Quick View smoke could not select its local cursor fixture: \(missing), cursor \(String(describing: leftPane.cursorEntry?.name)).", timer: timer)
                paneViewsStage = -1
                return false
            }
            leftPane.onActivate?()
            guard activate(quickViewItem) else {
                fail("Quick View could not replace the inactive pane.", timer: timer)
                paneViewsStage = -1
                return false
            }
            paneViewStageStartedAt = Date()
            paneViewsStage = 8
            return false
        case 8:
            let previewView = findView(window.contentView ?? NSView(), identifier: "quick-view-preview", as: QLPreviewView.self)
            let actualPreviewURL = previewView?.previewItem?.previewItemURL
            let previewMatches = paneViewPreviewURL.map {
                actualPreviewURL?.standardizedFileURL == $0.standardizedFileURL
            } ?? false
            guard previewMatches else {
                if let started = paneViewStageStartedAt, Date().timeIntervalSince(started) > 20 {
                    let message = findView(window.contentView ?? NSView(), identifier: "quick-view-message", as: NSTextField.self)?.stringValue ?? "missing"
                    fail("Quick View did not follow the active pane cursor to the local PNG: previewView=\(previewView != nil), actual=\(String(describing: actualPreviewURL)), expected=\(String(describing: paneViewPreviewURL)), cursor=\(String(describing: leftPane.cursorEntry?.name)), message=\(message), splitControllers=\(workspace.splitController.splitViewItems.count).", timer: timer)
                    paneViewsStage = -1
                }
                return false
            }
            guard workspace.splitController.splitViewItems.compactMap({ $0.viewController as? PaneViewController }).count == 1,
                  activate(quickViewItem) else {
                fail("Quick View did not restore the inactive pane.", timer: timer)
                paneViewsStage = -1
                return false
            }
            guard workspace.splitController.splitViewItems.compactMap({ $0.viewController as? PaneViewController }).count == 2,
                  leftPane.viewMode == .full, leftPane.cursorEntry?.name == "0-preview.png" else {
                fail("Quick View restoration did not preserve the inactive pane and active cursor state.", timer: timer)
                paneViewsStage = -1
                return false
            }
            guard let originalTabCount = paneViewOriginalLeftTabCount,
                  leftPane.tabs.navigations.count == originalTabCount + 1 else {
                fail("Quick View smoke could not identify its temporary pane tab for cleanup.", timer: timer)
                paneViewsStage = -1
                return false
            }
            leftPane.closeTab()
            paneViewStageStartedAt = Date()
            paneViewsStage = 9
            return false
        case 9:
            guard leftPane.navigation.location == paneViewOriginalLeftLocation,
                  rightPane.navigation.location == paneViewOriginalRightLocation,
                  leftPane.viewMode == paneViewOriginalLeftMode,
                  rightPane.viewMode == paneViewOriginalRightMode,
                  leftPane.tabs.navigations.count == paneViewOriginalLeftTabCount,
                  leftPane.tabs.activeIndex == paneViewOriginalLeftTabIndex,
                  let rightTable = findView(rightPane.view, identifier: "right-pane-table", as: CommanderTableView.self),
                  rightTable.numberOfRows == 2 else {
                if let started = paneViewStageStartedAt, Date().timeIntervalSince(started) > 30 {
                    fail("Quick View restored, but pane locations, tabs, modes, or the other pane's listing did not return to their saved state.", timer: timer)
                    paneViewsStage = -1
                }
                return false
            }
            if let fixture = paneViewFixture {
                try? FileManager.default.removeItem(at: fixture)
                paneViewFixture = nil
            }
            paneViewsStage = 10
            print("SMOKE_PANE_VIEW_MODES_PASS")
            if requestedPhase == .paneViewModes {
                finishSmokePhase()
                succeeded = true
                print("SMOKE PHASE PASS: pane-view-modes")
                fflush(stdout)
                timer.invalidate()
                utilityModalAutomationTimer?.invalidate()
                stopApplication()
            }
            return true
        default:
            return false
        }
    }
    func advanceAdvancedComponentsSmoke(window: NSWindow, workspace: CommanderWorkspaceViewController,
                                        panes: [PaneViewController], timer: Timer) -> Bool {
        guard panes.count == 2 else { return false }
        guard let commandsMenu = menu(named: "Commands"),
              let hotlistMenu = commandsMenu.item(withTitle: "Directory Hotlist")?.submenu,
              let viewMenu = menu(named: "View"),
              let commandLine = workspace.children.compactMap({ $0 as? CommandLineBarViewController }).first,
              let buttonBar = workspace.children.compactMap({ $0 as? UserCommandBarViewController }).first else {
            let menuTitles = application.mainMenu?.items.map { "\($0.title):\($0.submenu?.title ?? "none")" } ?? []
            let children = workspace.children.map { String(describing: type(of: $0)) }
            fail("Advanced smoke bootstrap failed; menus=\(menuTitles), children=\(children).", timer: timer)
            return false
        }
        let leftPane = panes[0]
        guard advancePanePerformanceSmoke(timer: timer) else { return false }
        if advancedComponentsStage == 0 {
            guard let content = window.contentView,
                  let leftTable = findView(content, identifier: "left-pane-table", as: CommanderTableView.self),
                  let rightTable = findView(content, identifier: "right-pane-table", as: CommanderTableView.self),
                  leftTable.numberOfRows == 4, rightTable.numberOfRows == 2 else { return false }
        }

        switch advancedComponentsStage {
        case 0:
            if let failure = verifyWindowCompositionSmoke(window: window, workspace: workspace,
                                                          panes: panes, commandLine: commandLine) {
                fail(failure, timer: timer)
                return false
            }
            guard let userBarToggle = viewMenu.item(withTitle: "Show User Command Bar"),
                  let treeToggle = viewMenu.item(withTitle: "Toggle Directory Tree"),
                  let treeChooser = viewMenu.item(withTitle: "Choose Directory from Tree…"),
                  let hotlistShortcut = menu(named: "File")?.item(withTitle: "Directory Hotlist") else {
                fail("Hotlist, tree, or button-bar menu items are missing.", timer: timer)
                return false
            }
            guard hotlistShortcut.keyEquivalent == "d", hotlistShortcut.keyEquivalentModifierMask == .control,
                  treeToggle.keyEquivalentModifierMask == .control, treeChooser.keyEquivalentModifierMask == .option else {
                fail("Advanced navigation shortcut mappings are incorrect.", timer: timer)
                return false
            }
            let barWasVisible = !buttonBar.view.isHidden
            guard barWasVisible == (userBarToggle.state == .on) else {
                fail("The persisted button-bar visibility and View menu state disagree.", timer: timer)
                return false
            }
            _ = application.sendAction(userBarToggle.action!, to: userBarToggle.target, from: userBarToggle)
            guard UserDefaults.standard.bool(forKey: "WscommanderShowUserCommandBar") == !barWasVisible else {
                fail("Button-bar visibility did not persist.", timer: timer)
                return false
            }
            _ = application.sendAction(userBarToggle.action!, to: userBarToggle.target, from: userBarToggle)
            do {
                try FileManager.default.createDirectory(at: advancedCommandSubdirectory, withIntermediateDirectories: true)
                try Data("parameter smoke".utf8).write(to: advancedCommandSubdirectory.appendingPathComponent(advancedMaliciousFilename))
            } catch {
                fail("Could not prepare advanced-component fixture: \(error.localizedDescription)", timer: timer)
                return false
            }
            hotlistMenu.update()
            if let failure = verifyHotlistConfigurePlacement(menu: hotlistMenu, window: window) {
                fail(failure, timer: timer)
                return false
            }
            print("SMOKE_HOTLIST_CONFIGURE_PLACEMENT_PASS")
            guard let add = hotlistMenu.item(withTitle: "Add Current Directory…") else {
                fail("The local Directory Hotlist does not offer Add Current Directory.", timer: timer)
                return false
            }
            _ = application.sendAction(add.action!, to: add.target, from: add)
            advancedComponentsStage = 1
            return false

        case 1:
            let store = DirectoryHotlistStore(url: HotlistMenuController.defaultStoreURL)
            guard (try? store.load().entries.contains(where: { $0.path == leftPath.path })) == true else { return false }
            application.windows.first(where: { $0.title == "Directory Hotlist" })?.performClose(nil)
            leftPane.goToLocation(.local(targetPath))
            advancedComponentsStage = 2
            return false

        case 2:
            guard leftPane.navigation.location == .local(targetPath) else { return false }
            (hotlistMenu.delegate as? HotlistMenuController)?.menuNeedsUpdate(hotlistMenu)
            guard let destination = findMenuItem(hotlistMenu, toolTip: leftPath.path),
                  let action = destination.action else { return false }
            _ = application.sendAction(action, to: destination.target, from: destination)
            advancedComponentsStage = 3
            return false

        case 3:
            guard leftPane.navigation.location == .local(leftPath),
                  let leftTable = findView(window.contentView ?? NSView(), identifier: "left-pane-table", as: CommanderTableView.self) else { return false }
            let marker = leftPath.appendingPathComponent("left-marker.txt")
            leftPane.onActivate?()
            window.makeFirstResponder(leftTable)
            let markerContents = try? Data(contentsOf: marker)
            let treeWasVisible = workspace.splitController.splitViewItems.contains { $0.viewController is DirectoryTreeViewController }
            guard let treeToggle = menu(named: "View")?.item(withTitle: "Toggle Directory Tree"),
                  let trashItem = menu(named: "File")?.item(withTitle: "Delete Selection"),
                  treeToggle.keyEquivalent == "\u{F70B}", treeToggle.keyEquivalentModifierMask == .control,
                  trashItem.keyEquivalent == "\u{F70B}", trashItem.keyEquivalentModifierMask.isEmpty else {
                fail("Ctrl-F8 and F8 did not map to the distinct directory-tree and Delete Selection commands.", timer: timer)
                return false
            }
            let controlF8 = functionMenuEvent("\u{F70B}", keyCode: 100, modifiers: .control, window: window)
            application.sendEvent(controlF8)
            let treeAfterMenuRouting = workspace.splitController.splitViewItems.contains { $0.viewController is DirectoryTreeViewController }
            guard FileManager.default.fileExists(atPath: marker.path),
                  markerContents == Data("left fixture".utf8),
                  (try? Data(contentsOf: marker)) == markerContents,
                  treeAfterMenuRouting != treeWasVisible else {
                fail("Ctrl-F8 did not toggle the directory tree without changing files.", timer: timer)
                return false
            }
            if !treeAfterMenuRouting { application.sendEvent(controlF8) }
            guard (try? Data(contentsOf: marker)) == markerContents,
                  workspace.splitController.splitViewItems.contains(where: { $0.viewController is DirectoryTreeViewController }) else {
                fail("The directory tree could not be restored after the Ctrl-F8 shortcut assertion.", timer: timer)
                return false
            }
            advancedComponentsStage = 4
            return false

        case 4:
            guard let tree = workspace.splitController.splitViewItems.compactMap({ $0.viewController as? DirectoryTreeViewController }).first else { return false }
            tree.reveal(advancedCommandSubdirectory)
            advancedComponentsStage = 5
            return false

        case 5:
            guard leftPane.navigation.location == .local(advancedCommandSubdirectory) else { return false }
            guard let choose = viewMenu.item(withTitle: "Choose Directory from Tree…"), let action = choose.action,
                  application.sendAction(action, to: choose.target, from: choose) else {
                fail("Choose Directory from Tree did not dispatch its menu action.", timer: timer)
                return false
            }
            advancedComponentsStage = 6
            advancedStageStartedAt = Date()
            return false

        case 6:
            guard let sheet = window.attachedSheet, sheet.title == "Choose Directory from Tree",
                  let content = sheet.contentView,
                  let outline = findView(content, identifier: "directory-tree-outline", as: NSOutlineView.self),
                  let choose = findButton(content, title: "Choose") else {
                if let started = advancedStageStartedAt, Date().timeIntervalSince(started) > 10 {
                    let status = findView(leftPane.view, identifier: "pane-left-status", as: NSTextField.self)?.stringValue ?? "missing"
                    let windowTitles = application.windows.map(\.title)
                    fail("Choose Directory from Tree did not present its expected sheet (attached=\(window.attachedSheet?.title ?? "nil"), paneStatus=\(status), windows=\(windowTitles)).", timer: timer)
                }
                return false
            }
            let row = outline.row(forItem: advancedCommandSubdirectory.path)
            guard row >= 0 else {
                if let started = advancedStageStartedAt, Date().timeIntervalSince(started) > 10 {
                    fail("The tree chooser did not reveal the requested directory.", timer: timer)
                }
                return false
            }
            outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            choose.performClick(nil)
            advancedComponentsStage = 7
            advancedStageStartedAt = Date()
            return false
        case 7:
            guard window.attachedSheet == nil, leftPane.navigation.location == .local(advancedCommandSubdirectory) else {
                if let started = advancedStageStartedAt, Date().timeIntervalSince(started) > 20 {
                    fail("The tree chooser did not navigate to the confirmed directory.", timer: timer)
                }
                return false
            }
            leftPane.goToLocation(.local(advancedCommandDirectory))
            advancedComponentsStage = 8
            return false

        case 8:
            guard leftPane.navigation.location == .local(advancedCommandDirectory) else {
                if let started = advancedStageStartedAt, Date().timeIntervalSince(started) > 20 {
                    let status = findView(leftPane.view, identifier: "pane-left-status", as: NSTextField.self)?.stringValue ?? "missing"
                    fail("Pane navigation after Choose Directory from Tree did not commit: location=\(leftPane.navigation.location), listing=\(leftPane.listingSnapshot.location), generation=\(leftPane.listingSnapshot.generation), loading=\(leftPane.isListingInProgress), status=\(status).", timer: timer)
                }
                return false
            }
            commandLine.submit("cd sub")
            advancedComponentsStage = 9
            return false

        case 9:
            guard leftPane.navigation.location == .local(advancedCommandSubdirectory) else { return false }
            commandLine.submit("echo advanced-components-smoke")
            advancedComponentsStage = 10
            advancedStageStartedAt = Date()
            return false

        case 10:
            guard let output = findView(workspace.view, identifier: "command-output-text", as: NSTextView.self),
                  let functionBar = findView(workspace.view, identifier: "commander-function-key-bar", as: NSStackView.self),
                  output.string.contains("advanced-components-smoke"),
                  commandLine.isOutputDrawerVisible,
                  !commandLine.outputDrawerView.isHidden,
                  commandLine.outputDrawerView.frame.height >= 100,
                  workspace.splitController.view.frame.height >= 220,
                  abs(functionBar.convert(functionBar.bounds, to: window.contentView).minY) <= 1 else {
                if let start = advancedStageStartedAt, Date().timeIntervalSince(start) > 20 {
                    fail("Command-line shell output was not shown in the resizable drawer.", timer: timer)
                }
                return false
            }
            guard let outputSplit = commandLine.outputDrawerView.superview as? NSSplitView else {
                fail("Command output is not hosted in a resizable split view.", timer: timer)
                return false
            }
            let originalDrawerHeight = commandLine.outputDrawerView.frame.height
            outputSplit.setPosition(outputSplit.bounds.height - 190, ofDividerAt: 0)
            outputSplit.layoutSubtreeIfNeeded()
            let resizedDrawerHeight = commandLine.outputDrawerView.frame.height
            guard resizedDrawerHeight >= 180, resizedDrawerHeight > originalDrawerHeight + 20 else {
                fail("The command-output divider did not resize the drawer.", timer: timer)
                return false
            }
            outputSplit.setPosition(outputSplit.bounds.height - originalDrawerHeight, ofDividerAt: 0)
            outputSplit.layoutSubtreeIfNeeded()
            let originalFrame = window.frame
            let originalMinimumSize = window.minSize
            window.minSize = NSSize(width: 600, height: 480)
            func outputDrawerFits(_ size: NSSize) -> Bool {
                window.setFrame(NSRect(origin: originalFrame.origin, size: size), display: true)
                window.contentView?.layoutSubtreeIfNeeded()
                let barBottom = functionBar.convert(functionBar.bounds, to: window.contentView).minY
                return commandLine.outputDrawerView.frame.height >= 100
                    && workspace.splitController.view.frame.height >= 220
                    && abs(barBottom) <= 1
            }
            guard outputDrawerFits(NSSize(width: 1100, height: 680)),
                  outputDrawerFits(NSSize(width: 1440, height: 900)),
                  outputDrawerFits(NSSize(width: 760, height: 520)) else {
                window.setFrame(originalFrame, display: true)
                window.minSize = originalMinimumSize
                fail("Resizable command output drawer or window-bottom layout failed at a target size.", timer: timer)
                return false
            }
            window.setFrame(originalFrame, display: true)
            window.minSize = originalMinimumSize
            leftPane.selectEntry(named: advancedMaliciousFilename)
            advancedComponentsStage = 11
            return false

        case 11:
            guard leftPane.selectedEntries.first?.name == advancedMaliciousFilename,
                  let field = findView(workspace.view, identifier: "command-line-input", as: NSTextField.self) else { return false }
            commandLine.focusCommandLine()
            guard let editor = field.currentEditor() as? NSTextView else { return false }
            editor.string = ""
            let newline = NSSelectorFromString("insertNewline:")
            guard commandLine.handleTextInputCommand(newline, modifiers: .control),
                  editor.string == "'\(advancedMaliciousFilename)'" else {
                fail("Control+Enter did not insert a shell-quoted current filename.", timer: timer)
                return false
            }
            editor.string = ""
            guard commandLine.handleTextInputCommand(newline, modifiers: [.control, .shift]),
                  editor.string == "'\(advancedCommandSubdirectory.appendingPathComponent(advancedMaliciousFilename).path)'" else {
                fail("Control+Shift+Enter did not insert the shell-quoted full path.", timer: timer)
                return false
            }
            do {
                let entry = UserCommandEntry(title: "Smoke %N", symbolName: "terminal",
                                             kind: .shell(command: "printf '%s' %N"),
                                             startInPath: advancedCommandSubdirectory.path)
                try UserCommandsStore(url: UserCommandBarViewController.defaultStoreURL).save(try UserCommands(entries: [entry]))
                buttonBar.reload()
            } catch {
                fail("Could not persist the shell-safe user-command fixture: \(error.localizedDescription)", timer: timer)
                return false
            }
            advancedComponentsStage = 12
            return false

        case 12:
            guard let button = findView(workspace.view, identifier: "user-command-\(advancedCommandID)", as: NSButton.self) else {
                let entries = (try? UserCommandsStore(url: UserCommandBarViewController.defaultStoreURL).load().entries) ?? []
                if let id = entries.first?.id { advancedCommandID = id.uuidString }
                return false
            }
            let previousStatusHandler = buttonBar.onStatus
            buttonBar.onStatus = { [weak self] message in
                self?.advancedUserCommandStatus = message
                previousStatusHandler?(message)
            }
            leftPane.onActivate?()
            guard let action = button.action,
                  application.sendAction(action, to: button.target, from: button) else {
                fail("The user-command button did not dispatch its action.", timer: timer)
                return false
            }
            advancedComponentsStage = 13
            advancedStageStartedAt = Date()
            return false

        case 13:
            let status = findView(leftPane.view, identifier: "pane-left-status", as: NSTextField.self)?.stringValue ?? ""
            let output = advancedUserCommandStatus
            guard output.contains(advancedMaliciousFilename), output.contains("Exit status: 0"),
                  status.contains(advancedMaliciousFilename), status.contains("Exit status: 0"),
                  !FileManager.default.fileExists(atPath: advancedCommandSubdirectory.appendingPathComponent("injected-marker").path) else {
                if let start = advancedStageStartedAt, Date().timeIntervalSince(start) > 20 {
                    let rightStatus = findView(panes[1].view, identifier: "pane-right-status", as: NSTextField.self)?.stringValue ?? ""
                    let context = buttonBar.contextProvider?.userCommandParameters()
                    fail("The %N user command failed or expanded a hostile filename unsafely: output=\(output), left=\(status), right=\(rightStatus), context=\(context.map { "\($0.sourcePath ?? "nil")|\($0.currentFileName ?? "nil")|\($0.selectedNames)" } ?? "nil")", timer: timer)
                }
                return false
            }
            guard let terminal = findView(workspace.view, identifier: "command-line-terminal-toggle", as: NSButton.self) else { return false }
            terminal.state = .on
            let terminalCommand = "printf terminal-smoke > \(shellQuote(advancedTerminalMarker.path))"
            commandLine.submit(terminalCommand)
            advancedComponentsStage = 14
            advancedStageStartedAt = Date()
            return false

        case 14:
            let expectedTerminalCommand = "printf terminal-smoke > \(shellQuote(advancedTerminalMarker.path))"
            guard let configuredAppURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") else {
                fail("Smoke could not resolve its configured application bundle.", timer: timer)
                return false
            }
            let request = (appDelegate.applicationLauncher as? RecordingApplicationLauncher)?
                .terminalRequest(for: expectedTerminalCommand)
            if let request, request.bundleIdentifier == "com.apple.TextEdit",
               request.directory.standardizedFileURL == advancedCommandSubdirectory.standardizedFileURL,
               request.command == expectedTerminalCommand,
               request.appURL == configuredAppURL,
               request.commandURL.lastPathComponent.hasPrefix("wscommander-command-"),
               request.commandURL.pathExtension == "command",
               request.script.contains("cd -- '\(advancedCommandSubdirectory.path)' || exit $?"),
               request.script.contains(expectedTerminalCommand) {
                guard let recording = appDelegate.applicationLauncher as? RecordingApplicationLauncher,
                      let selectedURL = leftPane.localURLs(for: leftPane.selectedEntries).first else {
                    fail("Smoke could not identify the selected file for launch routing.", timer: timer)
                    return false
                }
                let requestCountBeforeEditor = recording.requests.count
                _ = appDelegate.commandDispatcher.invoke("file.edit")
                guard recording.requests.dropFirst(requestCountBeforeEditor).contains(where: {
                    if case let .openWithApplication(urls, appURL) = $0 {
                        return urls == [selectedURL] && appURL == configuredAppURL
                    }
                    return false
                }) else {
                    fail("F4 did not record the configured editor request.", timer: timer)
                    return false
                }
                var externalViewerSettings = appDelegate.settingsCoordinator.settings
                externalViewerSettings.viewerEditorTerminal.inspectorBehavior = .externalApplication
                do {
                    _ = try appDelegate.settingsCoordinator.replace(with: externalViewerSettings,
                                                                    changedKeys: [.viewerEditorTerminal])
                } catch {
                    fail("Smoke could not configure the external viewer: \(error.localizedDescription)", timer: timer)
                    return false
                }
                let requestCountBeforeViewer = recording.requests.count
                _ = appDelegate.commandDispatcher.invoke("file.inspect")
                guard recording.requests.dropFirst(requestCountBeforeViewer).contains(where: {
                    if case let .openWithApplication(urls, appURL) = $0 {
                        return urls == [selectedURL] && appURL == configuredAppURL
                    }
                    return false
                }) else {
                    fail("F3 did not record the configured external viewer request.", timer: timer)
                    return false
                }
                var internalViewerSettings = appDelegate.settingsCoordinator.settings
                internalViewerSettings.viewerEditorTerminal.inspectorBehavior = .internalLister
                do {
                    _ = try appDelegate.settingsCoordinator.replace(with: internalViewerSettings,
                                                                    changedKeys: [.viewerEditorTerminal])
                } catch {
                    fail("Smoke could not restore the internal viewer setting: \(error.localizedDescription)", timer: timer)
                    return false
                }
                _ = appDelegate.commandDispatcher.invoke("file.revealFinder")
                guard recording.requests.contains(where: {
                    if case let .reveal(urls) = $0 {
                        return urls.contains(where: { $0.standardizedFileURL == selectedURL.standardizedFileURL })
                    }
                    return false
                }) else {
                    fail("Reveal in Finder did not record the selected file URL.", timer: timer)
                    return false
                }
                guard case .local(let terminalDirectory) = appDelegate.activePane.terminalLocation else {
                    fail("Open in Terminal smoke did not have a local directory.", timer: timer)
                    return false
                }
                let requestCountBeforeOpenTerminal = recording.requests.count
                _ = appDelegate.commandDispatcher.invoke("file.openTerminal")
                guard recording.requests.dropFirst(requestCountBeforeOpenTerminal).contains(where: {
                    if case let .openWithApplication(urls, appURL) = $0 {
                        return urls == [terminalDirectory] && appURL == configuredAppURL
                    }
                    return false
                }) else {
                    fail("Open in Terminal did not record the active directory and configured terminal app.", timer: timer)
                    return false
                }
                if let terminal = findView(workspace.view, identifier: "command-line-terminal-toggle", as: NSButton.self) { terminal.state = .off }
                if let toggle = viewMenu.item(withTitle: "Toggle Directory Tree"), let action = toggle.action {
                    _ = application.sendAction(action, to: toggle.target, from: toggle)
                }
                leftPane.goToLocation(.local(leftPath))
                do {
                    let entry = UserCommandEntry(title: "Smoke Internal Pane Switch", symbolName: "arrow.left.arrow.right",
                                                 kind: .internalCommand(identifier: "pane.switch"))
                    try UserCommandsStore(url: UserCommandBarViewController.defaultStoreURL)
                        .save(try UserCommands(entries: [entry]))
                    advancedInternalCommandID = entry.id.uuidString
                    buttonBar.reload()
                } catch {
                    fail("Could not persist the internal button-bar command fixture: \(error.localizedDescription).", timer: timer)
                    return false
                }
                advancedComponentsStage = 15
                advancedStageStartedAt = Date()
                return false
            }
            if let start = advancedStageStartedAt, Date().timeIntervalSince(start) > 35 {
                let recorded = (appDelegate.applicationLauncher as? RecordingApplicationLauncher)?
                    .terminalRequest(for: expectedTerminalCommand)
                fail("Run in Terminal request assertion failed: \(recorded.map { "\($0.directory.path)|\($0.command)|\($0.appURL.path)|\($0.commandURL.path)|\($0.script)" } ?? "missing request").", timer: timer)
            }
            return false

        case 15:
            guard leftPane.navigation.location == .local(leftPath),
                  workspace.splitController.splitViewItems.compactMap({ $0.viewController as? PaneViewController }).count == 2 else { return false }
            guard let button = findView(workspace.view, identifier: "user-command-\(advancedInternalCommandID)", as: NSButton.self) else {
                if let start = advancedStageStartedAt, Date().timeIntervalSince(start) > 20 {
                    fail("The internal button-bar command was not rendered.", timer: timer)
                }
                return false
            }
            let entries = (try? UserCommandsStore(url: UserCommandBarViewController.defaultStoreURL).load().entries) ?? []
            guard let entry = entries.first(where: { $0.id.uuidString == advancedInternalCommandID }),
                  case .internalCommand(let rawID) = entry.kind,
                  let definition = appDelegate.commandDispatcher.commandRegistry.command(id: rawID),
                  definition.id == "pane.switch" else {
                fail("The button-bar internal identifier is not a command registry ID.", timer: timer)
                return false
            }
            leftPane.onActivate?()
            let leftFocusAccepted = window.makeFirstResponder(leftPane.focusView)
            guard let action = button.action,
                  application.sendAction(action, to: button.target, from: button) else {
                fail("The internal button-bar Switch Panes command was not accepted by the registry.", timer: timer)
                return false
            }
            let switchDeadline = Date().addingTimeInterval(2)
            while Date() < switchDeadline && window.firstResponder !== panes[1].focusView {
                _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
            }
            guard window.firstResponder === panes[1].focusView else {
                let target = panes[1].focusView
                fail("The internal button-bar command did not switch focus (activeLabel=\(panes.map { $0.view.accessibilityLabel() }), firstResponder=\(String(describing: window.firstResponder)), leftFocusAccepted=\(leftFocusAccepted), target=\(type(of: target)), targetWindow=\(target.window === window), targetHidden=\(target.isHidden), targetAccepts=\(target.acceptsFirstResponder), modes=\(panes.map(\.viewMode))).", timer: timer)
                return false
            }
            guard application.sendAction(action, to: button.target, from: button) else {
                fail("The registry-backed internal button command was not accepted on its return transition.", timer: timer)
                return false
            }
            let restoreDeadline = Date().addingTimeInterval(2)
            while Date() < restoreDeadline && window.firstResponder !== leftPane.focusView {
                _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
            }
            guard window.firstResponder === leftPane.focusView else {
                fail("The registry-backed internal button command did not restore the left pane focus.", timer: timer)
                return false
            }
            guard let functionBar = findView(workspace.view, identifier: "commander-function-key-bar", as: NSStackView.self) else {
                fail("Function-key bar was unavailable for command-surface registry coverage.", timer: timer)
                return false
            }
            if let failure = verifyCommandSurfaceRegistryCoverage(window: window, workspace: workspace,
                                                                  functionBar: functionBar) {
                fail("Command-surface registry coverage failed: \(failure)", timer: timer)
                return false
            }
            advancedComponentsStage = 16
            return false

        case 16:
            try? FileManager.default.removeItem(at: advancedCommandDirectory)
            try? FileManager.default.removeItem(at: advancedTerminalMarker)
            print("SMOKE_ADVANCED_COMPONENTS_PASS")
            return true
        default: return true
        }
    }

    private func verifyHotlistConfigurePlacement(menu: NSMenu, window: NSWindow) -> String? {
        guard let configure = menu.items.first(where: {
            ($0.representedObject as? CommandMenuInvocation)?.commandID == "navigation.hotlistConfigure"
        }), let action = configure.action else {
            return "The Directory Hotlist does not offer Configure."
        }

        let originalOrigin = window.frame.origin
        defer { window.setFrameOrigin(originalOrigin) }
        for offset: CGFloat in [0, 120] {
            window.setFrameOrigin(NSPoint(x: originalOrigin.x + offset, y: originalOrigin.y))
            guard let screen = window.screen,
                  application.sendAction(action, to: configure.target, from: configure),
                  let editor = application.windows.first(where: {
                      $0.isVisible && $0.windowController is HotlistEditorWindowController
                  }) else {
                return "Configure did not present the Directory Hotlist editor on the commander window's screen."
            }
            defer { editor.close() }

            let expected = WindowFramePlacement.centeredFrame(parentFrame: window.frame,
                                                               auxiliarySize: editor.frame.size,
                                                               visibleFrame: screen.visibleFrame)
            guard abs(editor.frame.minX - expected.minX) <= 1, abs(editor.frame.minY - expected.minY) <= 1 else {
                return "The Directory Hotlist editor opened at \(editor.frame.origin), expected \(expected.origin) for commander frame \(window.frame)."
            }
            guard application.sendAction(action, to: configure.target, from: configure),
                  application.windows.filter({ $0.isVisible && $0.title == editor.title }) == [editor] else {
                return "Configure opened a second editor while the first was still visible."
            }
        }
        return nil
    }

    private func menu(named title: String) -> NSMenu? {
        application.mainMenu?.items.compactMap(\.submenu).first(where: { $0.title == title })
    }
    private func findMenuItem(_ menu: NSMenu, toolTip: String) -> NSMenuItem? {
        for item in menu.items {
            if item.toolTip == toolTip { return item }
            if let submenu = item.submenu, let nested = findMenuItem(submenu, toolTip: toolTip) { return nested }
        }
        return nil
    }
    private func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
private extension AppKitSmoke {
    func runListerSmoke() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("wscommander-lister-smoke-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let textURL = directory.appendingPathComponent("text.txt")
        var bytes = Data(repeating: 0x61, count: 64 * 1024 - 5)
        bytes.append(Data("needleXYZ".utf8))
        try bytes.write(to: textURL)
        let reader = try PagedFileReader(url: textURL)
        guard try reader.find("needleXYZ", from: 64 * 1024 - 10, chunkSize: 16) == UInt64(64 * 1024 - 5) else {
            throw NSError(domain: "Lister smoke", code: 1, userInfo: [NSLocalizedDescriptionKey: "Text search failed across a page boundary."])
        }

        let pngURL = directory.appendingPathComponent("image.png")
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 12, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        _ = bitmap.colorAt(x: 1, y: 1)
        try bitmap.representation(using: .png, properties: [:])!.write(to: pngURL)

        let pdfURL = directory.appendingPathComponent("preview.pdf")
        let pdfCanvas = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        try pdfCanvas.dataWithPDF(inside: pdfCanvas.bounds).write(to: pdfURL)

        let registry = try CommandRegistry(definitions: BuiltInCommands.definitions)
        let settings = SettingsCoordinator(url: directory.appendingPathComponent("settings.json"))
        let dispatcher = CommandDispatcher(registry: registry, settings: settings) { CommandAvailabilityContext() }
        let controller = FileInspectorWindowController(url: textURL, orderedFileURLs: [textURL, pngURL, pdfURL],
                                                       commandDispatcher: dispatcher)
        dispatcher.register("lister.toggleWrap") { [weak controller] _ in controller?.toggleInspectorWordWrap() }
        dispatcher.register("lister.nextFile") { [weak controller] _ in controller?.moveToNextFile() }
        dispatcher.register("lister.modeHex") { [weak controller] _ in controller?.setInspectorMode(1) }
        dispatcher.register("lister.modeImage") { [weak controller] _ in controller?.setInspectorMode(2) }
        dispatcher.register("lister.modePreview") { [weak controller] _ in controller?.setInspectorMode(3) }
        dispatcher.register("lister.close") { [weak controller] _ in controller?.closeInspector() }
        controller.showWindow(self)
        guard let window = controller.window else { throw NSError(domain: "Lister smoke", code: 2) }
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        guard let mode = findView(window.contentView!, identifier: "inspector-mode", as: NSSegmentedControl.self) else {
            throw NSError(domain: "Lister smoke", code: 3, userInfo: [NSLocalizedDescriptionKey: "Lister mode control is missing."])
        }

        func press(_ key: String) {
            let keyCode: UInt16 = key == "\u{1b}" ? 53 : 0
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: keyCode) else { return }
            window.sendEvent(event)
        }
        press("w")
        guard findView(window.contentView!, identifier: "inspector-text-view", as: NSTextView.self)?.textContainer?.widthTracksTextView == false else {
            throw NSError(domain: "Lister smoke", code: 9, userInfo: [NSLocalizedDescriptionKey: "Word-wrap did not toggle."])
        }
        press("2")
        guard mode.selectedSegment == 1 else { throw NSError(domain: "Lister smoke", code: 4, userInfo: [NSLocalizedDescriptionKey: "Lister did not switch to Hex."]) }
        press("n")
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        guard window.title.contains("image.png") else { throw NSError(domain: "Lister smoke", code: 5, userInfo: [NSLocalizedDescriptionKey: "Next-file navigation failed."]) }
        press("3")
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        guard let scroll = findView(window.contentView!, identifier: "inspector-content-scroll", as: NSScrollView.self),
              scroll.documentView is NSImageView else {
            throw NSError(domain: "Lister smoke", code: 6, userInfo: [NSLocalizedDescriptionKey: "Image mode did not display an image view."])
        }
        press("n")
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        press("4")
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        guard window.title.contains("preview.pdf"),
              findView(window.contentView!, identifier: "inspector-content-scroll", as: NSScrollView.self)?.documentView is QLPreviewView else {
            throw NSError(domain: "Lister smoke", code: 7, userInfo: [NSLocalizedDescriptionKey: "Preview mode did not display Quick Look for the PDF."])
        }
        press("\u{1b}")
        guard !window.isVisible else { throw NSError(domain: "Lister smoke", code: 8, userInfo: [NSLocalizedDescriptionKey: "Escape did not close Lister."]) }

    }
}

private extension PaneLocation {
    var localStandardizedURL: URL? {
        guard case .local(let url) = self else { return nil }
        return url.standardizedFileURL
    }
}

struct SmokeRemoteFileSystem: RemoteFileSystem {
    func list(path: String) async throws -> [RemoteEntry] { [] }
    func download(from remotePath: String, to localURL: URL, conflict: RemoteConflictPolicy,
                  progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome { .completed }
    func upload(from localURL: URL, to remotePath: String, conflict: RemoteConflictPolicy,
                progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome { .completed }
    func makeDirectory(path: String) async throws {}
    func delete(path: String, isDirectory: Bool) async throws {}
    func rename(from sourcePath: String, to destinationPath: String) async throws {}
    func disconnect() async {}
}

/// A remote that, like an FTP server without MLST and MLSD, cannot show a name to be unused:
/// a plain rename changes nothing and says so, and only the confirmed rename goes ahead.
private actor UnvouchedRenameFileSystem: RemoteFileSystem {
    private(set) var names: Set<String>
    init(names: Set<String>) { self.names = names }
    func list(path: String) async throws -> [RemoteEntry] {
        names.sorted().map { RemoteEntry(name: $0, isDirectory: false, isSymlink: false, size: 1, modified: nil, permissions: nil) }
    }
    func download(from remotePath: String, to localURL: URL, conflict: RemoteConflictPolicy,
                  progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome { .completed }
    func upload(from localURL: URL, to remotePath: String, conflict: RemoteConflictPolicy,
                progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome { .completed }
    func makeDirectory(path: String) async throws {}
    func delete(path: String, isDirectory: Bool) async throws {}
    func rename(from sourcePath: String, to destinationPath: String) async throws {
        if names.contains((destinationPath as NSString).lastPathComponent) {
            throw RemoteFileSystemError.conflict(destinationPath)
        }
        throw RemoteFileSystemError.absenceUnconfirmed(destinationPath)
    }
    func renameAcceptingUnconfirmedName(from sourcePath: String, to destinationPath: String) async throws {
        let name = (destinationPath as NSString).lastPathComponent
        guard !names.contains(name) else { throw RemoteFileSystemError.conflict(destinationPath) }
        guard names.remove((sourcePath as NSString).lastPathComponent) != nil else {
            throw RemoteFileSystemError.notFound(sourcePath)
        }
        names.insert(name)
    }
    func disconnect() async {}
}

/// A remote that, like an SFTP server with neither `posix-rename@openssh.com` nor a checksum
/// extension, cannot replace a file with an upload: it says so, and an upload to a name that
/// is taken is a conflict.
private actor NoReplaceUploadFileSystem: RemoteFileSystem {
    private(set) var names: Set<String>
    private(set) var replacements = 0
    private let uploadGate: SmokeAsyncGate?
    private let unknownDownload: (name: String, gate: SmokeAsyncGate)?
    init(names: Set<String>, uploadGate: SmokeAsyncGate? = nil, unknownDownload: (String, SmokeAsyncGate)? = nil) {
        self.names = names
        self.uploadGate = uploadGate
        self.unknownDownload = unknownDownload
    }
    func list(path: String) async throws -> [RemoteEntry] {
        names.sorted().map {
            RemoteEntry(name: $0, isDirectory: false, isSymlink: false, size: $0 == unknownDownload?.name ? nil : 1,
                        modified: nil, permissions: nil)
        }
    }
    func download(from remotePath: String, to localURL: URL, conflict: RemoteConflictPolicy,
                  progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome {
        if let unknownDownload, (remotePath as NSString).lastPathComponent == unknownDownload.name {
            progress(RemoteTransferProgress(path: remotePath, bytesTransferred: 4_096, totalBytes: nil))
            let gate = unknownDownload.gate
            await withTaskCancellationHandler { await gate.wait() } onCancel: { gate.open() }
            throw CancellationError()
        }
        return .completed
    }
    func upload(from localURL: URL, to remotePath: String, conflict: RemoteConflictPolicy,
                progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome {
        if let uploadGate {
            let data = try Data(contentsOf: localURL)
            progress(RemoteTransferProgress(path: remotePath, bytesTransferred: UInt64(data.count / 4), totalBytes: UInt64(data.count)))
            await uploadGate.wait()
            progress(RemoteTransferProgress(path: remotePath, bytesTransferred: UInt64(data.count), totalBytes: UInt64(data.count)))
        }
        let name = (remotePath as NSString).lastPathComponent
        if conflict == .replace { replacements += 1 }
        guard !names.contains(name) else {
            if conflict == .skip { return .skipped }
            throw RemoteFileSystemError.conflict(remotePath)
        }
        names.insert(name)
        return .completed
    }
    func makeDirectory(path: String) async throws {}
    func delete(path: String, isDirectory: Bool) async throws {}
    func rename(from sourcePath: String, to destinationPath: String) async throws {}
    func canReplaceUploadedFile() async -> Bool { false }
    func disconnect() async {}
}

private final class SmokeSFTPTransport: SFTPByteTransport, @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let lock = NSLock()
    private var started = false
    private var inputReaderClosed = false
    private var inputWriterClosed = false
    private var outputReaderClosed = false
    private var outputWriterClosed = false
    private let readGate: SmokeAsyncGate?

    init(root: URL, readGate: SmokeAsyncGate? = nil) {
        self.readGate = readGate
        process.executableURL = URL(fileURLWithPath: "/usr/libexec/sftp-server")
        process.arguments = ["-d", root.path]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
    }
    var stderrText: String { "" }
    func start() async throws {
        try startProcessIfNeeded()
    }
    private func startProcessIfNeeded() throws {
        lock.lock()
        defer { lock.unlock() }
        guard !started else { return }
        do {
            try process.run()
            closeChildPipeEnds()
            started = true
        } catch {
            closeAllPipeEnds()
            throw error
        }
    }
    func writePacket(_ packet: Data) async throws {
        // The first four bytes are the packet length; type 5 is SSH_FXP_READ.
        if packet.count > 4, packet[4] == 5 { await readGate?.wait() }
        let handle = input.fileHandleForWriting
        try await Task.detached { try handle.write(contentsOf: packet) }.value
    }
    func readPacket() async throws -> SFTPPacket {
        let handle = output.fileHandleForReading
        return try await Task.detached {
            let header = try Self.readExactly(handle, count: 4)
            let packetLength = header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            guard packetLength > 0, packetLength <= 16 * 1024 * 1024 else {
                throw RemoteFileSystemError.invalidResponse("Smoke SFTP packet length is invalid.")
            }
            let body = try Self.readExactly(handle, count: Int(packetLength))
            guard let type = body.first else { throw RemoteFileSystemError.invalidResponse("Smoke SFTP packet is empty.") }
            if type == 2 { return SFTPPacket(type: type, id: nil, payload: Data(body.dropFirst())) }
            guard body.count >= 5 else { throw RemoteFileSystemError.invalidResponse("Smoke SFTP response has no request id.") }
            let id = body[1..<5].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            return SFTPPacket(type: type, id: id, payload: Data(body.dropFirst(5)))
        }.value
    }
    func close() async {
        let state = detachPipeEndsForClose()
        if state.closeInputWriter { try? input.fileHandleForWriting.close() }
        if state.closeInputReader { try? input.fileHandleForReading.close() }
        if state.closeOutputWriter { try? output.fileHandleForWriting.close() }
        if state.running {
            process.terminate()
            process.waitUntilExit()
        }
        if state.closeOutputReader { try? output.fileHandleForReading.close() }
    }
    private func detachPipeEndsForClose() -> (
        running: Bool, closeInputWriter: Bool, closeInputReader: Bool,
        closeOutputWriter: Bool, closeOutputReader: Bool
    ) {
        lock.lock()
        defer { lock.unlock() }
        let running = started && process.isRunning
        started = false
        let closeInputWriter = !inputWriterClosed
        let closeInputReader = !inputReaderClosed
        let closeOutputWriter = !outputWriterClosed
        let closeOutputReader = !outputReaderClosed
        inputWriterClosed = true
        inputReaderClosed = true
        outputWriterClosed = true
        outputReaderClosed = true
        return (running, closeInputWriter, closeInputReader, closeOutputWriter, closeOutputReader)
    }
    private func closeChildPipeEnds() {
        if !inputReaderClosed {
            try? input.fileHandleForReading.close()
            inputReaderClosed = true
        }
        if !outputWriterClosed {
            try? output.fileHandleForWriting.close()
            outputWriterClosed = true
        }
    }
    private func closeAllPipeEnds() {
        closeChildPipeEnds()
        if !inputWriterClosed {
            try? input.fileHandleForWriting.close()
            inputWriterClosed = true
        }
        if !outputReaderClosed {
            try? output.fileHandleForReading.close()
            outputReaderClosed = true
        }
    }
    private static func readExactly(_ handle: FileHandle, count: Int) throws -> Data {
        var result = Data()
        while result.count < count {
            guard let bytes = try handle.read(upToCount: count - result.count), !bytes.isEmpty else {
                throw RemoteFileSystemError.connectionLost("Smoke SFTP server closed its output.")
            }
            result.append(bytes)
        }
        return result
    }
}
@MainActor
private func runBatchRenameEndToEndSmoke(home: URL) throws {
    let root = home.appendingPathComponent("Fixtures/multi-rename", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let originals = ["file-one.txt", "file-two.txt", "file-three.txt"]
    for name in originals { try Data(name.utf8).write(to: root.appendingPathComponent(name)) }
    let appSupport = home.appendingPathComponent("Library/Application Support/Wscommander", isDirectory: true)
    let controller = BatchRenameWindowController(
        selection: originals.map { root.appendingPathComponent($0) },
        undoDirectoryURL: appSupport.appendingPathComponent("rename-undo", isDirectory: true),
        presetFileURL: appSupport.appendingPathComponent("rename-presets.json"),
        lastSettingsFileURL: appSupport.appendingPathComponent("rename-settings.json")
    )
    controller.showWindow(nil)
    guard let content = controller.window?.contentView else {
        throw NSError(domain: "WscommanderAppSmoke.MultiRename", code: 1, userInfo: [NSLocalizedDescriptionKey: "Multi-Rename window has no content view."])
    }
    func find(_ identifier: String) -> NSView? {
        if content.accessibilityIdentifier() == identifier { return content }
        var pending = [content]
        while let view = pending.popLast() {
            if view.accessibilityIdentifier() == identifier { return view }
            if let scroll = view as? NSScrollView, let documentView = scroll.documentView { pending.append(documentView) }
            pending.append(contentsOf: view.subviews)
        }
        return nil
    }
    guard let nameMask = find("batch-rename-name-mask") as? NSTextField,
          let extensionMask = find("batch-rename-extension-mask") as? NSTextField,
          let search = find("batch-rename-find") as? NSTextField,
          let replacement = find("batch-rename-replace") as? NSTextField,
          let regex = find("batch-rename-regex") as? NSButton,
          let preview = find("batch-rename-preview-table") as? NSTableView,
          let apply = find("batch-rename-apply") as? NSButton,
          let presetName = find("batch-rename-preset-name") as? NSTextField,
          let savePreset = find("batch-rename-save-preset") as? NSButton,
          let presetChoice = find("batch-rename-presets") as? NSPopUpButton,
          let deletePreset = find("batch-rename-delete-preset") as? NSButton else {
        controller.close()
        throw NSError(domain: "WscommanderAppSmoke.MultiRename", code: 2, userInfo: [NSLocalizedDescriptionKey: "Multi-Rename controls are missing."])
    }
    nameMask.stringValue = "[N]_[C10+5:3]"
    extensionMask.stringValue = "[E]"
    search.stringValue = "file"
    replacement.stringValue = "item"
    regex.state = .on
    controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
    controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: nameMask))
    let deadline = Date().addingTimeInterval(10)
    while !apply.isEnabled && Date() < deadline {
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
    }
    let expected = ["item-one_010.txt", "item-two_015.txt", "item-three_020.txt"]
    guard preview.numberOfRows == expected.count else {
        controller.close()
        throw NSError(domain: "WscommanderAppSmoke.MultiRename", code: 3, userInfo: [NSLocalizedDescriptionKey: "Multi-Rename preview row count was \(preview.numberOfRows), expected \(expected.count)."])
    }
    for index in expected.indices {
        let cell = preview.view(atColumn: 1, row: index, makeIfNecessary: true) as? NSTableCellView
        guard cell?.textField?.stringValue == expected[index] else {
            controller.close()
            throw NSError(domain: "WscommanderAppSmoke.MultiRename", code: 4, userInfo: [NSLocalizedDescriptionKey: "Multi-Rename preview row \(index) was \(cell?.textField?.stringValue ?? "<missing>"), expected \(expected[index])."])
        }
    }
    guard apply.isEnabled else {
        controller.close()
        throw NSError(domain: "WscommanderAppSmoke.MultiRename", code: 5, userInfo: [NSLocalizedDescriptionKey: "Valid Multi-Rename preview did not enable Apply."])
    }
    apply.performClick(nil)
    let applyDeadline = Date().addingTimeInterval(15)
    while !expected.allSatisfy({ FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) }) && Date() < applyDeadline {
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
    }
    guard expected.allSatisfy({ FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) }) else {
        controller.close()
        throw NSError(domain: "WscommanderAppSmoke.MultiRename", code: 6, userInfo: [NSLocalizedDescriptionKey: "Apply did not create all previewed names."])
    }
    let completionDeadline = Date().addingTimeInterval(10)
    while controller.isRunning && Date() < completionDeadline {
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
    }
    guard !controller.isRunning else {
        controller.close()
        throw NSError(domain: "WscommanderAppSmoke.MultiRename", code: 12, userInfo: [NSLocalizedDescriptionKey: "Batch Rename did not finish its UI completion phase."])
    }
    let presetStore = BatchRenamePresetStore(fileURL: appSupport.appendingPathComponent("rename-presets.json"))
    presetName.stringValue = "Smoke Rules"
    savePreset.performClick(nil)
    let presetDeadline = Date().addingTimeInterval(5)
    while !(try presetStore.load()).contains(where: { $0.name == "Smoke Rules" }) && Date() < presetDeadline {
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
    }
    guard try presetStore.load().contains(where: { $0.name == "Smoke Rules" }),
          presetChoice.indexOfItem(withTitle: "Smoke Rules") >= 0 else {
        controller.close()
        throw NSError(domain: "WscommanderAppSmoke.MultiRename", code: 7, userInfo: [NSLocalizedDescriptionKey: "Rename preset UI did not save a preset."])
    }
    nameMask.stringValue = "changed"
    controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: nameMask))
    presetChoice.selectItem(withTitle: "Smoke Rules")
    if let action = presetChoice.action { NSApp.sendAction(action, to: presetChoice.target, from: presetChoice) }
    guard nameMask.stringValue == "[N]_[C10+5:3]", search.stringValue == "file", replacement.stringValue == "item" else {
        controller.close()
        throw NSError(domain: "WscommanderAppSmoke.MultiRename", code: 10, userInfo: [NSLocalizedDescriptionKey: "Selecting a saved preset did not restore its rules."])
    }
    deletePreset.performClick(nil)
    guard try presetStore.load().isEmpty else {
        controller.close()
        throw NSError(domain: "WscommanderAppSmoke.MultiRename", code: 11, userInfo: [NSLocalizedDescriptionKey: "Rename preset UI did not delete the selected preset."])
    }
    let undo = try BatchRenameWindowController.undoLast(directoryURL: appSupport.appendingPathComponent("rename-undo", isDirectory: true))
    guard undo.conflicts.isEmpty,
          undo.execution?.items.count == originals.count,
          originals.allSatisfy({ FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) }) else {
        controller.close()
        throw NSError(domain: "WscommanderAppSmoke.MultiRename", code: 8, userInfo: [NSLocalizedDescriptionKey: "Undo did not restore all original names."])
    }
    nameMask.stringValue = "["
    controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: nameMask))
    guard !apply.isEnabled, let errorStatus = find("batch-rename-status") as? NSTextField, errorStatus.stringValue.contains("Unclosed placeholder") else {
        controller.close()
        throw NSError(domain: "WscommanderAppSmoke.MultiRename", code: 9, userInfo: [NSLocalizedDescriptionKey: "Malformed mask did not disable Apply with a validation error."])
    }
    try BatchRenameSettingsStore(fileURL: appSupport.appendingPathComponent("rename-settings.json")).save(BatchRenameRules())
    controller.close()
    try FileManager.default.removeItem(at: root)
}

@MainActor
private func runSearchCriteriaSmoke(home: URL) throws {
    let root = home.appendingPathComponent("Fixtures/search-criteria", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let matching = root.appendingPathComponent("match.txt")
    let excludedByName = root.appendingPathComponent("skip_exclude.txt")
    let excludedByContent = root.appendingPathComponent("contains.txt")
    try Data(repeating: 0x41, count: 1_500).write(to: matching)
    try Data(repeating: 0x42, count: 1_500).write(to: excludedByName)
    try Data(("forbidden " + String(repeating: "C", count: 1_500)).utf8).write(to: excludedByContent)

    let criteria = WscommanderCore.SearchCriteria(
        namePatterns: "*.txt | *_exclude.txt",
        minimumSize: SearchSizeLimit(value: 1, unit: .kibibytes),
        content: SearchContentCriteria(text: "forbidden", filesNotContaining: true)
    )
    let report = try walkSearchCriteriaResponsively(roots: [root], criteria: criteria)
    guard report.matches.map(\.url) == [matching] else {
        throw NSError(domain: "WscommanderAppSmoke.Search", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Search criteria smoke returned unexpected matches: \(report.matches.map(\.url.path))"
        ])
    }

    let store = try SearchTemplateStore.applicationSupportStore()
    try store.save(criteria, named: "Smoke search")
    try store.saveLast(criteria)
    guard try store.load(named: "Smoke search") == criteria,
          try store.loadLast() == criteria else {
        throw NSError(domain: "WscommanderAppSmoke.Search", code: 2, userInfo: [
            NSLocalizedDescriptionKey: "Search template smoke could not reload saved criteria."
        ])
    }
    let cancellation = SearchCancellationBox()
    let startGate = SmokeAsyncGate()
    let finished = DispatchSemaphore(value: 0)
    let worker = Task.detached {
        defer { finished.signal() }
        await startGate.wait()
        do {
            let report = try WscommanderCore.SearchCriteria.walk(roots: [root], criteria: WscommanderCore.SearchCriteria()) { _ in
                cancellation.cancel()
            }
            cancellation.finish(.success(false))
            return report
        } catch is CancellationError {
            cancellation.finish(.success(true))
            throw CancellationError()
        } catch {
            cancellation.finish(.failure(error))
            throw error
        }
    }
    cancellation.install(worker)
    startGate.open()
    finished.wait()
    guard cancellation.cancellationObserved() == true else {
        throw NSError(domain: "WscommanderAppSmoke.Search", code: 3, userInfo: [
            NSLocalizedDescriptionKey: "Stop-search smoke did not cancel an in-progress walk."
        ])
    }
    let registry = try CommandRegistry(definitions: BuiltInCommands.definitions)
    let settings = SettingsCoordinator(url: home.appendingPathComponent("search-controller-settings.json"))
    let dispatcher = CommandDispatcher(registry: registry, settings: settings) { CommandAvailabilityContext() }
    let controller = SearchWindowController(root: root, commandDispatcher: dispatcher)
    let stopRoot = home.appendingPathComponent("Fixtures/search-stop", isDirectory: true)
    try FileManager.default.createDirectory(at: stopRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: stopRoot) }
    let smallStopFileCount = 512
    let stopFileData = Data(repeating: 0x41, count: 512)
    for index in 0..<smallStopFileCount {
        try stopFileData.write(to: stopRoot.appendingPathComponent("stop-\(index).txt"))
    }
    let stopContentQuery = "WSCOMMANDER_STOP_CANCEL_SENTINEL"
    // APFS sparse file (zero allocated blocks); sized for ~9.7 GiB/s BMH raw-byte scan throughput under -O so full scan takes ~3s and Stop-button cancellation (including the 0.5s quiet check) has reliable headroom.
    let stopLargeFileSize = UInt64(32) * 1024 * 1024 * 1024
    let largeStopFileNames = ["zz-stop-a.txt"]
    for name in largeStopFileNames {
        let url = stopRoot.appendingPathComponent(name)
        try Data().write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: stopLargeFileSize)
        try handle.close()
    }
    let stopCriteria = WscommanderCore.SearchCriteria(content: SearchContentCriteria(
        text: stopContentQuery, filesNotContaining: false
    ))
    let fullSearchStartedAt = ProcessInfo.processInfo.systemUptime
    let fullSearchReport = try walkSearchCriteriaResponsively(roots: [stopRoot], criteria: stopCriteria)
    let fullSearchDuration = ProcessInfo.processInfo.systemUptime - fullSearchStartedAt
    let expectedVisitedCount = 1 + smallStopFileCount + largeStopFileNames.count
    guard fullSearchReport.matches.isEmpty, fullSearchReport.visitedCount == expectedVisitedCount,
          fullSearchDuration >= 1 else {
        throw NSError(domain: "WscommanderAppSmoke.Search", code: 10, userInfo: [
            NSLocalizedDescriptionKey: "Stop-search fixture completed too quickly or returned unexpected results: visited=\(fullSearchReport.visitedCount), matches=\(fullSearchReport.matches.count), seconds=\(fullSearchDuration)."
        ])
    }
    var revealedURL: URL?
    controller.revealHandler = { revealedURL = $0.standardizedFileURL }
    controller.showWindow(nil)
    guard let window = controller.window,
          let content = window.contentView,
          let query = findSearchSmokeView("search-query-field", in: content) as? NSSearchField,
          let table = findSearchSmokeView("search-results-table", in: content) as? NSTableView,
          let goToFile = findSearchSmokeView("search-go-to-file", in: content) as? NSButton,
          let stop = findSearchSmokeView("search-stop-button", in: content) as? NSButton,
          let contentField = findSearchSmokeView("search-content-field", in: content) as? NSTextField,
          let contentEnabled = findSearchSmokeView("search-content-enabled-checkbox", in: content) as? NSButton,
          let notContaining = findSearchSmokeView("search-content-not-containing-checkbox", in: content) as? NSButton,
          let status = findSearchSmokeView("search-status-label", in: content) as? NSTextField else {
        controller.close()
        throw NSError(domain: "WscommanderAppSmoke.Search", code: 4, userInfo: [
            NSLocalizedDescriptionKey: "Find Files smoke could not locate search controls."
        ])
    }
    query.stringValue = "match.txt"
    guard let searchAction = query.action else {
        controller.close()
        throw NSError(domain: "WscommanderAppSmoke.Search", code: 5, userInfo: [
            NSLocalizedDescriptionKey: "Find Files query action was unavailable."
        ])
    }
    _ = NSApp.sendAction(searchAction, to: query.target, from: query)
    let searchDeadline = Date().addingTimeInterval(10)
    while table.numberOfRows == 0 && Date() < searchDeadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
    let searchStatus = (findSearchSmokeView("search-status-label", in: window.contentView ?? NSView()) as? NSTextField)?.stringValue ?? "missing"
    guard table.numberOfRows == 1 else {
        controller.close()
        throw NSError(domain: "WscommanderAppSmoke.Search", code: 6, userInfo: [
            NSLocalizedDescriptionKey: "Find Files smoke did not display the expected result: rows=\(table.numberOfRows), status=\(searchStatus), query=\(query.stringValue), root=\(root.path)"
        ])
    }
    guard let sizeColumn = table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("size")),
          let sizeCell = controller.tableView(table, viewFor: sizeColumn, row: 0) as? NSTableCellView,
          let sizeText = sizeCell.textField?.stringValue,
          let dateColumn = table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("date")),
          let dateCell = controller.tableView(table, viewFor: dateColumn, row: 0) as? NSTableCellView,
          let dateText = dateCell.textField?.stringValue,
          !sizeText.isEmpty,
          !dateText.isEmpty else {
        controller.close()
        throw NSError(domain: "WscommanderAppSmoke.Search", code: 9, userInfo: [
            NSLocalizedDescriptionKey: "Search result metadata was not captured for the size and date columns."
        ])
    }
    table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    goToFile.performClick(nil)
    guard revealedURL == matching.standardizedFileURL else {
        controller.close()
        throw NSError(domain: "WscommanderAppSmoke.Search", code: 7, userInfo: [
            NSLocalizedDescriptionKey: "Go to File smoke did not route the expected URL."
        ])
    }

    controller.setRoot(stopRoot)
    query.stringValue = "*"
    contentField.stringValue = stopContentQuery
    contentEnabled.state = .on
    notContaining.state = .off
    let statusBeforeStopSearch = status.stringValue
    let completedGenerationBeforeStopSearch = controller.readinessSnapshot.completedGeneration
    let stopSearchStartedAt = ProcessInfo.processInfo.systemUptime
    _ = NSApp.sendAction(searchAction, to: query.target, from: query)
    let runningDeadline = Date().addingTimeInterval(10)
    while (!controller.readinessSnapshot.isSearching || !stop.isEnabled ||
           status.stringValue == statusBeforeStopSearch) && Date() < runningDeadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
    let activeSnapshot = controller.readinessSnapshot
    let activeElapsed = ProcessInfo.processInfo.systemUptime - stopSearchStartedAt
    guard activeSnapshot.isSearching, stop.isEnabled,
          activeSnapshot.status == status.stringValue,
          activeSnapshot.status != statusBeforeStopSearch,
          activeSnapshot.completedGeneration == completedGenerationBeforeStopSearch,
          activeSnapshot.resultCount == 0,
          activeElapsed < fullSearchDuration / 2 else {
        controller.close()
        throw NSError(domain: "WscommanderAppSmoke.Search", code: 8, userInfo: [
            NSLocalizedDescriptionKey: "Find Files Stop action did not observe an active, incomplete content search: status=\(activeSnapshot.status), results=\(activeSnapshot.resultCount), completed=\(fullSearchReport.matches.count), elapsed=\(activeElapsed)s, full=\(fullSearchDuration)s."
        ])
    }
    stop.performClick(nil)
    let stopDeadline = Date().addingTimeInterval(5)
    while (controller.readinessSnapshot.completedGeneration == completedGenerationBeforeStopSearch ||
           controller.readinessSnapshot.isSearching ||
           !controller.readinessSnapshot.status.localizedCaseInsensitiveContains("stopped")) &&
          Date() < stopDeadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
    let stoppedSnapshot = controller.readinessSnapshot
    guard stoppedSnapshot.completedGeneration > completedGenerationBeforeStopSearch,
          !stoppedSnapshot.isSearching,
          stoppedSnapshot.status.localizedCaseInsensitiveContains("stopped"),
          stoppedSnapshot.resultCount == 0 else {
        controller.close()
        throw NSError(domain: "WscommanderAppSmoke.Search", code: 8, userInfo: [
            NSLocalizedDescriptionKey: "Find Files Stop action did not cancel before content-search completion: status=\(stoppedSnapshot.status), results=\(stoppedSnapshot.resultCount), completed=\(fullSearchReport.matches.count)."
        ])
    }
    let resultCountAfterStop = stoppedSnapshot.resultCount
    let batchQuietDeadline = Date().addingTimeInterval(0.5)
    while Date() < batchQuietDeadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
    let quietSnapshot = controller.readinessSnapshot
    let stopSearchElapsed = ProcessInfo.processInfo.systemUptime - stopSearchStartedAt
    guard quietSnapshot.resultCount == resultCountAfterStop,
          stopSearchElapsed < fullSearchDuration / 2 else {
        controller.close()
        throw NSError(domain: "WscommanderAppSmoke.Search", code: 8, userInfo: [
            NSLocalizedDescriptionKey: "Find Files Stop action allowed later result batches or completed too late: stopped=\(resultCountAfterStop), afterQuiet=\(quietSnapshot.resultCount), elapsed=\(stopSearchElapsed)s, full=\(fullSearchDuration)s."
        ])
    }
    controller.close()
    try store.saveLast(WscommanderCore.SearchCriteria())
    try FileManager.default.removeItem(at: stopRoot)
    try FileManager.default.removeItem(at: root)
}

@MainActor
private func verifyWorkspacePersistenceAfterClose(
    appDelegate: AppDelegate,
    store: WorkspaceStore,
    defaultLocation: PaneLocation
) throws {
    guard let window = appDelegate.window,
          let leftPane = appDelegate.leftPane,
          let rightPane = appDelegate.rightPane else {
        throw smokeError("Workspace persistence close test could not access the main window and panes.")
    }
    guard !window.isReleasedWhenClosed else {
        throw smokeError("AppKit must leave the workspace window alive for the quit snapshot.")
    }
    let frame = window.frame
    window.performClose(nil)
    let state = try store.load(defaultLocation: defaultLocation)
    guard !window.isVisible,
          state.leftTabLocations.count == leftPane.tabs.navigations.count,
          state.rightTabLocations.count == rightPane.tabs.navigations.count,
          state.leftTabViewModes == leftPane.tabs.viewModes,
          state.rightTabViewModes == rightPane.tabs.viewModes,
          state.leftActiveTabIndex == leftPane.tabs.activeIndex,
          state.rightActiveTabIndex == rightPane.tabs.activeIndex,
          state.leftSort == leftPane.sort,
          state.rightSort == rightPane.sort,
          state.windowX == Double(frame.minX),
          state.windowY == Double(frame.minY),
          state.windowWidth == Double(frame.width),
          state.windowHeight == Double(frame.height),
          state.showHiddenFiles == appDelegate.showHiddenFiles else {
        throw smokeError("Closing the main window did not flush the current workspace snapshot.")
    }
}

@MainActor
private func runWorkspacePersistenceCoordinatorSmoke(home: URL) throws {
    let root = home.appendingPathComponent("workspace-persistence-smoke", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let defaultLocation = PaneLocation.local(root.appendingPathComponent("default", isDirectory: true))
    let store = WorkspaceStore(fileURL: root.appendingPathComponent("workspace.json"))
    let coordinator = WorkspacePersistenceCoordinator(store: store)
    let restored = try coordinator.restore(defaultLocation: defaultLocation)
    guard restored.leftLocation == defaultLocation, restored.rightLocation == defaultLocation else {
        throw smokeError("Workspace restore did not use the caller's default location.")
    }

    let first = WorkspaceState(
        leftLocation: .local(root.appendingPathComponent("first-left", isDirectory: true)),
        rightLocation: .local(root.appendingPathComponent("first-right", isDirectory: true))
    )
    let leftTabs: [PaneLocation] = [
        .local(root.appendingPathComponent("left-one", isDirectory: true)),
        .local(root.appendingPathComponent("left-two", isDirectory: true))
    ]
    let rightTabs: [PaneLocation] = [.remote(profileID: "workspace-smoke", path: "/remote")]
    let second = WorkspaceState(
        leftLocation: leftTabs[1],
        rightLocation: rightTabs[0],
        leftTabLocations: leftTabs,
        rightTabLocations: rightTabs,
        leftTabViewModes: [.brief, .thumbnails],
        rightTabViewModes: [.full],
        leftSort: .sizeDescending,
        rightSort: .dateDescending,
        windowX: 23,
        windowY: 41,
        windowWidth: 1180,
        windowHeight: 720,
        showHiddenFiles: true,
        recentLocations: [leftTabs[1], rightTabs[0]],
        leftActiveTabIndex: 1,
        rightActiveTabIndex: 0
    )
    coordinator.schedule(snapshot: WorkspaceSnapshot(state: first))
    coordinator.schedule(snapshot: WorkspaceSnapshot(state: second))
    let saveDeadline = Date().addingTimeInterval(2)
    while Date() < saveDeadline {
        if let saved = try? store.load(defaultLocation: defaultLocation), saved == second { break }
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    guard try store.load(defaultLocation: defaultLocation) == second else {
        throw smokeError("Workspace debounce did not save the latest snapshot.")
    }

    coordinator.schedule(snapshot: WorkspaceSnapshot(state: first))
    try coordinator.flush(snapshot: WorkspaceSnapshot(state: second))
    let flushDeadline = Date().addingTimeInterval(0.35)
    while Date() < flushDeadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    guard try store.load(defaultLocation: defaultLocation) == second else {
        throw smokeError("Workspace flush did not supersede a pending debounced save.")
    }

    let blocker = root.appendingPathComponent("blocker")
    try Data().write(to: blocker)
    let failing = WorkspacePersistenceCoordinator(store: WorkspaceStore(fileURL: blocker.appendingPathComponent("workspace.json")))
    var reportedError: Error?
    failing.onSaveError = { reportedError = $0 }
    failing.schedule(snapshot: WorkspaceSnapshot(state: first))
    let errorDeadline = Date().addingTimeInterval(2)
    while reportedError == nil, Date() < errorDeadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    guard reportedError != nil else {
        throw smokeError("A failed debounced workspace save was not reported.")
    }
}

@MainActor
private func runOperationPresentationCoordinatorSmoke() throws {
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 360, height: 240),
        styleMask: [.titled],
        backing: .buffered,
        defer: true
    )
    let presenter = RecordingOperationSummaryPresenter()
    let coordinator = OperationPresentationCoordinator(presenter: presenter)
    let fileReport = FileOperationReport(
        items: [FileOperationItemResult(
            source: URL(fileURLWithPath: "/tmp/file-copy.txt"),
            destination: nil,
            outcome: .completed
        )],
        wasCancelled: false
    )
    let paneReport = PaneOperationReport(
        items: [PaneOperationItemResult(
            source: .local(URL(fileURLWithPath: "/tmp/pane-copy.txt")),
            destination: nil,
            outcome: .completed
        )],
        wasCancelled: false
    )
    var dismissedFileReports = 0
    coordinator.accept(.file(fileReport), context: OperationContext(afterDismissal: { dismissedFileReports += 1 }))
    coordinator.presentNext(in: window)
    guard coordinator.isPresenting,
          presenter.summaries.first?.informativeText.contains("file-copy.txt") == true else {
        throw smokeError("The first local operation summary was not presented.")
    }

    coordinator.accept(.pane(paneReport), context: OperationContext())
    coordinator.presentNext(in: window)
    guard presenter.summaries.count == 1 else {
        throw smokeError("Operation summaries were presented concurrently.")
    }
    presenter.dismissCurrent()
    let paneSummaryDeadline = Date().addingTimeInterval(1)
    while presenter.summaries.count < 2 && Date() < paneSummaryDeadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    guard presenter.summaries.count == 2,
          presenter.summaries[1].informativeText.contains("pane-copy.txt"),
          dismissedFileReports == 1 else {
        throw smokeError("Pane and local summaries did not serialize through sheet dismissal.")
    }
    presenter.dismissCurrent()
    guard !coordinator.isPresenting else {
        throw smokeError("Operation summary presentation remained active after chained dismissal.")
    }
}

@MainActor
private final class RecordingOperationSummaryPresenter: OperationSummaryPresenting {
    private(set) var summaries: [OperationSummary] = []
    private var dismissal: (@MainActor () -> Void)?

    func present(
        _ summary: OperationSummary,
        in window: NSWindow,
        completion: @escaping @MainActor () -> Void
    ) {
        summaries.append(summary)
        dismissal = completion
    }

    func dismissCurrent() {
        let completion = dismissal
        dismissal = nil
        completion?()
    }
}

@MainActor
private func findSearchSmokeView(_ identifier: String, in root: NSView) -> NSView? {
    var pending = [root]
    var visited = Set<ObjectIdentifier>()
    while let view = pending.popLast() {
        guard visited.insert(ObjectIdentifier(view)).inserted else { continue }
        if view.accessibilityIdentifier() == identifier { return view }
        if let scroll = view as? NSScrollView, let documentView = scroll.documentView {
            pending.append(documentView)
        }
        pending.append(contentsOf: view.subviews)
    }
    return nil
}

private final class SearchCancellationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<SearchWalkReport, Error>?
    private var cancellationRequested = false
    private var result: Result<Bool, Error>?

    func install(_ task: Task<SearchWalkReport, Error>) {
        lock.lock()
        self.task = task
        let shouldCancel = cancellationRequested
        lock.unlock()
        if shouldCancel { task.cancel() }
    }

    func cancel() {
        lock.lock()
        cancellationRequested = true
        let task = self.task
        lock.unlock()
        task?.cancel()
    }

    func finish(_ result: Result<Bool, Error>) {
        lock.lock()
        self.result = result
        lock.unlock()
    }

    func cancellationObserved() -> Bool? {
        lock.lock()
        defer { lock.unlock() }
        guard let result else { return nil }
        return try? result.get()
    }
}

private final class SmokeAsyncGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var isOpen = false
    var hasWaiter: Bool { lock.withLock { continuation != nil } }

    func wait() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if isOpen {
                lock.unlock()
                continuation.resume()
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }

    func open() {
        lock.lock()
        isOpen = true
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume()
    }
}
private final class SearchWalkResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<SearchWalkReport, Error>?

    func store(_ result: Result<SearchWalkReport, Error>) {
        lock.lock()
        self.result = result
        lock.unlock()
    }

    func load() -> Result<SearchWalkReport, Error>? {
        lock.lock()
        defer { lock.unlock() }
        return result
    }
}

@MainActor
private func walkSearchCriteriaResponsively(
    roots: [URL],
    criteria: WscommanderCore.SearchCriteria,
    timeout: TimeInterval = 120
) throws -> SearchWalkReport {
    let resultBox = SearchWalkResultBox()
    let finished = DispatchSemaphore(value: 0)
    let worker = Task.detached(priority: .utility) {
        let result = Result { try WscommanderCore.SearchCriteria.walk(roots: roots, criteria: criteria) }
        resultBox.store(result)
        finished.signal()
    }
    let deadline = Date().addingTimeInterval(timeout)
    while finished.wait(timeout: .now()) == .timedOut {
        guard Date() < deadline else {
            worker.cancel()
            throw NSError(domain: "WscommanderAppSmoke.Search", code: 11, userInfo: [
                NSLocalizedDescriptionKey: "Background search criteria baseline exceeded its \(timeout)-second limit."
            ])
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    guard let result = resultBox.load() else {
        throw NSError(domain: "WscommanderAppSmoke.Search", code: 12, userInfo: [
            NSLocalizedDescriptionKey: "Background search criteria baseline finished without a result."
        ])
    }
    return try result.get()
}

@MainActor
private extension AppKitSmoke {
    func verifyCommandSurfaceRegistryCoverage(window: NSWindow, workspace: CommanderWorkspaceViewController,
                                               functionBar: NSStackView) -> String? {
        guard let registry = try? CommandRegistry(definitions: BuiltInCommands.definitions),
              let mainMenu = application.mainMenu else {
            return "Could not construct the command registry or main menu for coverage checks."
        }
        func verifyMenu(_ menu: NSMenu) -> Bool {
            for item in menu.items {
                if let submenu = item.submenu, !verifyMenu(submenu) { return false }
                guard item.action != nil, item.target is CommandDispatcher else { continue }
                let id: CommandID?
                if let invocation = item.representedObject as? CommandMenuInvocation {
                    id = invocation.commandID
                } else if let rawID = item.representedObject as? String {
                    id = CommandID(rawID)
                } else {
                    return false
                }
                guard let id, registry.command(id: id)?.surfaces.contains(.menu) == true else { return false }
            }
            return true
        }
        guard verifyMenu(mainMenu) else { return "An actionable menu item does not map to a menu command ID in the registry." }

        let toolbarCommandIDs = BuiltInCommands.toolbarOrder.flatMap { item -> [CommandID] in
            switch item {
            case .command(let id): [id]
            case .paneViewModes: BuiltInCommands.toolbarViewModeCommandIDs
            }
        }
        for id in toolbarCommandIDs {
            guard registry.command(id: id)?.surfaces.contains(.toolbar) == true else {
                return "Toolbar command \(id.rawValue) is not registered for the toolbar surface."
            }
        }
        let toolbarIDs = Set((window.toolbar?.items ?? []).map { $0.itemIdentifier.rawValue })
        for item in BuiltInCommands.toolbarOrder {
            switch item {
            case .command(let id):
                guard toolbarIDs.contains(id.rawValue) else { return "Toolbar item \(id.rawValue) is missing." }
            case .paneViewModes:
                guard toolbarIDs.contains(BuiltInCommands.toolbarViewModesIdentifier),
                      let control = window.toolbar?.items.first(where: {
                          $0.itemIdentifier.rawValue == BuiltInCommands.toolbarViewModesIdentifier
                      })?.view as? NSSegmentedControl,
                      control.segmentCount == BuiltInCommands.toolbarViewModeCommandIDs.count else {
                    return "The segmented view-mode toolbar control does not match its registry command IDs."
                }
            }
        }

        let functionIDs = functionBar.arrangedSubviews.compactMap { ($0 as? NSButton)?.identifier?.rawValue }
        guard functionIDs == BuiltInCommands.functionBarOrder.map(\.rawValue),
              functionIDs.allSatisfy({ registry.command(id: $0)?.surfaces.contains(.functionBar) == true }) else {
            return "Function-bar buttons do not map to their registry command IDs in catalog order."
        }
        guard findView(functionBar, identifier: "commander-exit-button", as: NSButton.self)?.title == "⌘Q Quit" else {
            return "The function-bar Quit button is missing its short label."
        }

        let userEntries = (try? UserCommandsStore(url: UserCommandBarViewController.defaultStoreURL).load().entries) ?? []
        for entry in userEntries {
            guard case .internalCommand(let rawID) = entry.kind else { continue }
            guard registry.command(id: rawID) != nil,
                  findView(workspace.view, identifier: "user-command-\(entry.id.uuidString)", as: NSButton.self) != nil else {
                return "Internal button-bar action \(rawID) does not map to a registered command button."
            }
        }
        return nil
    }

    func verifyWindowCompositionSmoke(window: NSWindow, workspace: CommanderWorkspaceViewController,
                                      panes: [PaneViewController], commandLine: CommandLineBarViewController) -> String? {
        guard let content = window.contentView,
              let functionBar = findView(workspace.view, identifier: "commander-function-key-bar", as: NSStackView.self),
              let viewMenu = menu(named: "View"),
              let treeToggle = viewMenu.item(withTitle: "Toggle Directory Tree"),
              let fileMenu = menu(named: "File"),
              let trashItem = fileMenu.item(withTitle: "Delete Selection") else {
            return "Window composition controls are missing."
        }
        if let coverageFailure = verifyCommandSurfaceRegistryCoverage(window: window, workspace: workspace,
                                                                      functionBar: functionBar) {
            return coverageFailure
        }
        let expectedToolbarItems = BuiltInCommands.toolbarOrder.map { item -> String in
            switch item {
            case .command(let id): id.rawValue
            case .paneViewModes: BuiltInCommands.toolbarViewModesIdentifier
            }
        }
        let visibleToolbarItems = window.toolbar?.items.map(\.itemIdentifier.rawValue).filter { expectedToolbarItems.contains($0) } ?? []
        guard visibleToolbarItems == expectedToolbarItems else {
            return "NSToolbar is missing or reordering commander actions: \(visibleToolbarItems)."
        }
        guard let modeControl = window.toolbar?.items.first(where: {
            $0.itemIdentifier.rawValue == BuiltInCommands.toolbarViewModesIdentifier
        })?.view as? NSSegmentedControl,
              modeControl.segmentCount == BuiltInCommands.toolbarViewModeCommandIDs.count else {
            return "The pane view mode toolbar segmented control is missing."
        }
        guard let appearanceProbePane = panes.first,
              verifyRuntimeAppearanceSwitch(window: window, pane: appearanceProbePane) else {
            return "Pane background layer did not update when NSApp appearance switched between light and dark."
        }
        let expectedControl = NSEvent.ModifierFlags.control
        guard treeToggle.keyEquivalent == "\u{F70B}",
              treeToggle.keyEquivalentModifierMask == expectedControl,
              trashItem.keyEquivalent == "\u{F70B}",
              trashItem.keyEquivalentModifierMask.isEmpty,
              !commandLine.isOutputDrawerVisible, commandLine.outputDrawerView.isHidden else {
            return "Tree shortcut or idle command-output drawer state is incorrect."
        }
        func functionBarFillsWindowAndStaysAtBottom() -> Bool {
            let barRect = functionBar.convert(functionBar.bounds, to: content)
            return abs(barRect.width - content.bounds.width) <= 1
                && abs(barRect.minY - content.bounds.minY) <= 1
        }
        guard functionBarFillsWindowAndStaysAtBottom() else { return "Function-key bar does not span the window bottom with the tree closed." }
        let originalFrame = window.frame
        let originalMinimumSize = window.minSize
        window.minSize = NSSize(width: 600, height: 480)
        defer {
            window.setFrame(originalFrame, display: true)
            window.minSize = originalMinimumSize
        }
        func layoutFits(_ size: NSSize) -> Bool {
            window.setFrame(NSRect(origin: originalFrame.origin, size: size), display: true)
            content.layoutSubtreeIfNeeded()
            return functionBarFillsWindowAndStaysAtBottom()
        }
        guard layoutFits(NSSize(width: 1100, height: 680)),
              layoutFits(NSSize(width: 1440, height: 900)),
              layoutFits(NSSize(width: 760, height: 520)) else {
            return "Function-key bar failed full-width bottom alignment at a target window size."
        }
        window.setFrame(originalFrame, display: true)
        content.layoutSubtreeIfNeeded()
        guard let treeAction = treeToggle.action,
              application.sendAction(treeAction, to: treeToggle.target, from: treeToggle) else {
            return "Control-F8 could not open the tree sidebar."
        }
        workspace.splitController.view.layoutSubtreeIfNeeded()
        content.layoutSubtreeIfNeeded()
        guard functionBarFillsWindowAndStaysAtBottom(),
              workspace.splitController.splitViewItems.contains(where: { $0.viewController is DirectoryTreeViewController }),
              layoutFits(NSSize(width: 1100, height: 680)),
              layoutFits(NSSize(width: 1440, height: 900)) else {
            return "Function-key bar or tree sidebar layout failed at a target window size."
        }
        guard layoutFits(NSSize(width: 760, height: 520)) else {
            return "Function-key bar failed at the minimum window size."
        }
        appDelegate.windowDidResize(Notification(name: NSWindow.didResizeNotification, object: window))
        guard !workspace.splitController.splitViewItems.contains(where: { $0.viewController is DirectoryTreeViewController }) else {
            return "Tree sidebar did not auto-collapse below the narrow-window threshold."
        }
        window.setFrame(originalFrame, display: true)
        content.layoutSubtreeIfNeeded()
        appDelegate.windowDidResize(Notification(name: NSWindow.didResizeNotification, object: window))
        guard workspace.splitController.splitViewItems.contains(where: { $0.viewController is DirectoryTreeViewController }) else {
            return "Tree sidebar did not restore after widening the window."
        }
        let paneSplit = workspace.splitController.splitView
        paneSplit.setPosition(230, ofDividerAt: 0)
        paneSplit.layoutSubtreeIfNeeded()
        appDelegate.windowDidResize(Notification(name: NSWindow.didResizeNotification, object: window))
        let savedTreeWidth = UserDefaults.standard.double(forKey: "WscommanderTreePanelWidth")
        guard savedTreeWidth >= 190 else { return "Tree sidebar width was not persisted." }
        _ = application.sendAction(treeAction, to: treeToggle.target, from: treeToggle)
        _ = application.sendAction(treeAction, to: treeToggle.target, from: treeToggle)
        workspace.splitController.view.layoutSubtreeIfNeeded()
        let reopenedWidth = workspace.splitController.splitViewItems.first(where: { $0.viewController is DirectoryTreeViewController })?.viewController.view.frame.width ?? -1
        let functionBarIsAtBottom = functionBarFillsWindowAndStaysAtBottom()
        guard reopenedWidth >= 190, abs(reopenedWidth - savedTreeWidth) < 4,
              functionBarIsAtBottom else {
            return "Tree width restore failed: saved=\(savedTreeWidth), restored=\(reopenedWidth), functionBarBottom=\(functionBarIsAtBottom), window=\(content.bounds)."
        }
        _ = application.sendAction(treeAction, to: treeToggle.target, from: treeToggle)
        guard let activePane = panes.first,
              let activeTable = findView(activePane.view, identifier: "left-pane-table", as: CommanderTableView.self),
              activePane.view.nextKeyView === commandLine.focusField,
              activeTable.nextKeyView === commandLine.focusField,
              commandLine.focusField.nextKeyView === activePane.view else {
            return "Pane table and command-line Tab focus cycle is incorrect."
        }
        commandLine.focusCommandLine()
        guard commandLine.handleTextInputCommand(NSSelectorFromString("cancelOperation:"), modifiers: []),
              window.firstResponder is CommanderTableView else {
            return "Escape did not return focus to the active pane."
        }
        if let settingsFailure = verifySettingsWindowSmoke(window: window, panes: panes) {
            return settingsFailure
        }
        return nil
    }
    private var workspaceThemeMenu: NSMenu? {
        application.mainMenu?.items.compactMap(\.submenu).flatMap(\.items)
            .first { ($0.representedObject as? String) == "view.themeMenu" }?.submenu
    }

    private func verifyWorkspaceThemes(window: NSWindow, pane: PaneViewController, table: NSTableView,
                                       choice: NSPopUpButton) -> String? {
        guard let menu = workspaceThemeMenu,
              choice.itemArray.compactMap({ $0.representedObject as? WorkspaceThemeSelection }).count == WorkspaceTheme.allCases.count,
              let content = window.contentView else { return "The workspace theme switchers are missing." }
        let selection = table.selectedRowIndexes
        let generation = pane.listingSnapshot.generation
        let settingsFile = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Application Support/Wscommander/settings.json")
        for theme in WorkspaceTheme.allCases {
            let expected = WorkspaceThemeSelection.builtIn(theme)
            guard let option = menu.items.first(where: { $0.representedObject as? WorkspaceThemeSelection == expected }),
                  let action = option.action,
                  application.sendAction(action, to: option.target, from: option),
                  menu.items.filter({ $0.state == .on }).compactMap({ $0.representedObject as? WorkspaceThemeSelection }) == [expected],
                  choice.selectedItem?.representedObject as? WorkspaceThemeSelection == expected else {
                return "Theme menu and Settings did not agree for \(theme.rawValue)."
            }
            guard (try? SettingsStore(url: settingsFile).loadOrBackup().settings.panels.theme) == theme,
                  application.appearance?.name == theme.appearanceName,
                  window.toolbarStyle == (theme.usesNativeStyle ? .unified : .automatic),
                  table.style == (theme.usesNativeStyle ? .inset : .fullWidth),
                  table.selectedRowIndexes == selection, pane.listingSnapshot.generation == generation else {
                return "Theme \(theme.rawValue) failed to apply, persist, or preserve the pane."
            }
            if let listColor = WorkspaceAppearance(theme: theme).palette.list, table.backgroundColor != listColor {
                return "Theme \(theme.rawValue) did not update the file list palette."
            }
            let glass = findView(content, identifier: "workspace-glass-controls", as: NSView.self)
            guard (glass != nil) == theme.usesGlass else {
                return "The Glass container did not follow \(theme.rawValue)."
            }
            #if compiler(>=6.4)
            if #available(macOS 27.0, *), theme.usesGlass,
               (glass as? NSGlassEffectView)?.effectIsInteractive != true {
                return "The macOS 27 Glass bar did not use native interactive glass."
            }
            #endif
        }
        choice.selectItem(at: 0)
        guard let action = choice.action, application.sendAction(action, to: choice.target, from: choice),
              appDelegate.settingsCoordinator.settings.panels.theme == .original,
              menu.items.first?.state == .on, table.style == .fullWidth else {
            return "Selecting the original theme in Settings did not restore the original workspace."
        }
        print("SMOKE ASSERT PASS: all workspace themes switch live, preserve the pane, and persist")
        return nil
    }

    private func verifyCustomWorkspaceThemes(settingsWindow: NSWindow, mainWindow: NSWindow, content: NSView,
                                             panes: [PaneViewController], table: NSTableView, choice: NSPopUpButton) throws {
        func control<T: NSView>(_ id: String, in root: NSView, as type: T.Type) throws -> T {
            guard let result = findView(root, identifier: id, as: type), !(result.accessibilityLabel() ?? "").isEmpty else {
                throw smokeFailure("Theme control \(id) is missing or has no accessibility label.")
            }
            return result
        }
        func editor(opening button: NSButton) throws -> NSView {
            button.performClick(nil)
            try waitForSmokeCondition("The theme editor sheet did not open.") { settingsWindow.attachedSheet?.contentView != nil }
            guard let sheet = settingsWindow.attachedSheet?.contentView else { throw smokeFailure("Missing theme editor content.") }
            return sheet
        }
        func choose(_ target: WorkspaceThemeSelection, in menu: NSMenu) throws {
            guard let item = menu.items.first(where: { $0.representedObject as? WorkspaceThemeSelection == target }) else {
                throw smokeFailure("A theme was missing from its switcher.")
            }
            menu.performActionForItem(at: menu.index(of: item))
            guard appDelegate.settingsCoordinator.settings.panels.themeSelection == target else {
                throw smokeFailure("A theme switcher did not apply the chosen theme.")
            }
        }
        let newTheme = try control("settings-theme-new", in: content, as: NSButton.self)
        let editTheme = try control("settings-theme-edit", in: content, as: NSButton.self)
        let removeTheme = try control("settings-theme-remove", in: content, as: NSButton.self)
        guard let menu = workspaceThemeMenu, let popupMenu = choice.menu,
              panes.count == 2, !editTheme.isEnabled, !removeTheme.isEnabled,
              let marker = rowIndex(named: "left-marker.txt", in: table),
              let project = rowIndex(named: "Projects", in: table) else {
            throw smokeFailure("The theme switchers or selection fixtures are missing.")
        }
        let right = panes[1]
        let rightMode = right.viewMode
        right.setViewMode(.brief)
        defer { right.setViewMode(rightMode) }
        guard let brief = findView(right.view, identifier: "pane-right-collection-view", as: NSCollectionView.self),
              let briefLayout = brief.collectionViewLayout as? NSCollectionViewFlowLayout,
              let rightEntry = right.displayedEntries.first else {
            throw smokeFailure("The Brief pane was unavailable for the custom-theme check.")
        }
        table.selectRowIndexes(IndexSet(integer: max(project, marker)), byExtendingSelection: false)
        table.selectRowIndexes(IndexSet(integer: min(project, marker)), byExtendingSelection: true)
        right.selectEntry(named: rightEntry.name)
        let generations = panes.map { $0.listingSnapshot.generation }
        let marks = panes.map { $0.selectedEntries.map(\.id) }
        let cursors = panes.map { $0.cursorEntry?.id }
        let settings = appDelegate.settingsCoordinator.settings.panels
        let store = SettingsStore(url: appDelegate.settingsCoordinator.settingsURL)

        let create = try editor(opening: newTheme)
        let name = try control("theme-editor-name", in: create, as: NSTextField.self)
        let base = try control("theme-editor-base", in: create, as: NSPopUpButton.self)
        let font = try control("theme-editor-font", in: create, as: FontPickerControl.self)
        let size = try control("theme-editor-size", in: create, as: NSTextField.self)
        let save = try control("theme-editor-save", in: create, as: NSButton.self)
        save.performClick(nil)
        guard settingsWindow.attachedSheet != nil, appDelegate.settingsCoordinator.settings.panels == settings,
              let error = findView(create, identifier: "theme-editor-error", as: NSTextField.self), !error.isHidden,
              name.currentEditor() != nil else {
            throw smokeFailure("An empty theme name was accepted or lost focus.")
        }
        name.stringValue = "Studio"
        name.currentEditor()?.string = name.stringValue
        base.selectItem(withTitle: WorkspaceTheme.macDark.title)
        font.stringValue = "Menlo-Regular"
        let pointSize = 31.756
        size.stringValue = pointSize.formatted(.number.precision(.fractionLength(0...3)))
        let colors: [(String, UInt32)] = [
            ("chrome", 0x212631), ("list", 0x192231), ("alternate", 0x202834), ("text", 0xFFEEDD), ("accent", 0x77AAFF)
        ]
        for (role, value) in colors {
            let inherit = try control("theme-editor-inherit-\(role)", in: create, as: NSButton.self)
            let well = try control("theme-editor-color-\(role)", in: create, as: NSColorWell.self)
            inherit.performClick(nil)
            guard well.isEnabled else { throw smokeFailure("The \(role) color override did not enable its color well.") }
            well.color = WorkspacePalette.color(value)
        }
        save.performClick(nil)
        try waitForSmokeCondition("Saving a custom theme did not close the editor.") { settingsWindow.attachedSheet == nil }
        mainWindow.contentView?.layoutSubtreeIfNeeded()
        guard let preset = appDelegate.settingsCoordinator.settings.panels.selectedCustomTheme,
              preset.name == "Studio", preset.base == .macDark, preset.fontName == "Menlo-Regular", preset.fontSize == pointSize,
              preset.colors == WorkspaceThemeColors(chrome: 0x212631, list: 0x192231, alternate: 0x202834, text: 0xFFEEDD, accent: 0x77AAFF),
              try store.loadOrBackup().settings.panels.selectedCustomTheme == preset,
              editTheme.isEnabled, removeTheme.isEnabled else {
            throw smokeFailure("The custom theme did not persist or become editable after saving.")
        }
        guard mainWindow.toolbarStyle == .unified, table.style == .inset, application.appearance?.name == .darkAqua else {
            throw smokeFailure("The custom theme did not keep its macOS Dark layout.")
        }
        mainWindow.contentView?.displayIfNeeded()
        let renderedColors: [(String, NSColor?, UInt32)] = [
            ("chrome", mainWindow.contentView?.layer?.backgroundColor.flatMap(NSColor.init(cgColor:)), 0x212631),
            ("Full background", table.backgroundColor, 0x192231),
            ("Brief background", brief.backgroundColors.first, 0x192231),
            ("alternate row", (table.rowView(atRow: 1, makeIfNecessary: true) as? PaletteTableRowView)?.fillColor, 0x202834)
        ]
        for (role, color, rgb) in renderedColors where color.flatMap(WorkspacePalette.rgb) != rgb {
            throw smokeFailure("The custom theme did not render the \(role) color.")
        }
        guard briefLayout.itemSize.height == table.rowHeight,
              let cell = table.view(atColumn: 0, row: marker, makeIfNecessary: true) as? NSTableCellView,
              let label = cell.textField, label.font?.fontName == "Menlo-Regular",
              abs((label.font?.pointSize ?? 0) - pointSize) < 0.01,
              label.textColor == WorkspacePalette.color(0xFFEEDD), table.rowHeight >= label.fittingSize.height else {
            throw smokeFailure("The custom theme did not render its large font or size both file lists to fit it.")
        }
        let custom = WorkspaceThemeSelection.custom(preset.id)
        try choose(.builtIn(.original), in: menu)
        try choose(custom, in: popupMenu)
        try choose(.builtIn(.originalDark), in: menu)
        try choose(custom, in: menu)

        let edit = try editor(opening: editTheme)
        let editName = try control("theme-editor-name", in: edit, as: NSTextField.self)
        let editBase = try control("theme-editor-base", in: edit, as: NSPopUpButton.self)
        let editAccent = try control("theme-editor-inherit-accent", in: edit, as: NSButton.self)
        let editSave = try control("theme-editor-save", in: edit, as: NSButton.self)
        editName.stringValue = "Studio Glass"
        editName.currentEditor()?.string = editName.stringValue
        editBase.selectItem(withTitle: WorkspaceTheme.glassSystem.title)
        editAccent.performClick(nil)
        editSave.performClick(nil)
        try waitForSmokeCondition("Saving an edited theme did not close the editor.") { settingsWindow.attachedSheet == nil }
        let edited = try store.loadOrBackup().settings.panels.selectedCustomTheme
        guard edited?.id == preset.id, edited?.name == "Studio Glass", edited?.base == .glassSystem,
              edited?.colors.accent == nil, edited?.fontSize == pointSize,
              application.appearance == nil, mainWindow.titlebarSeparatorStyle == .none,
              let mainContent = mainWindow.contentView,
              findView(mainContent, identifier: "workspace-glass-controls", as: NSView.self) != nil,
              menu.items.first(where: { $0.representedObject as? WorkspaceThemeSelection == custom })?.title == "Studio Glass (Custom)",
              choice.selectedItem?.title == "Studio Glass (Custom)" else {
            throw smokeFailure("Editing the selected preset did not update both switchers or preserve the Glass base.")
        }
        let lightPalette = WorkspaceAppearance(theme: .macLight, overrides: .init(list: 0x191E25, text: 0xFFFFFF)).palette
        let darkPalette = WorkspaceAppearance(theme: .macLight, overrides: .init(chrome: 0x191E25)).palette
        guard lightPalette.statusText == .secondaryLabelColor, darkPalette.statusText == .white else {
            throw smokeFailure("Pane status contrast used the file-list text color.")
        }
        removeTheme.performClick(nil)
        try waitForSmokeCondition("Removing a theme did not ask for confirmation.") { settingsWindow.attachedSheet?.contentView != nil }
        guard let confirmation = settingsWindow.attachedSheet?.contentView else { throw smokeFailure("Missing theme removal sheet.") }
        try control("settings-theme-confirm-remove", in: confirmation, as: NSButton.self).performClick(nil)
        try waitForSmokeCondition("The custom theme was not removed.") {
            settingsWindow.attachedSheet == nil && appDelegate.settingsCoordinator.settings.panels.customThemes.isEmpty
        }
        guard appDelegate.settingsCoordinator.settings.panels.themeSelection == .builtIn(.glassSystem),
              !menu.items.contains(where: { $0.representedObject as? WorkspaceThemeSelection == custom }),
              !choice.itemArray.contains(where: { $0.representedObject as? WorkspaceThemeSelection == custom }) else {
            throw smokeFailure("Removing the active preset did not return to its built-in base.")
        }
        try choose(.builtIn(.original), in: menu)
        guard try store.loadOrBackup().settings.panels == settings,
              panes.allSatisfy({ !$0.isListingInProgress }),
              panes.map({ $0.listingSnapshot.generation }) == generations,
              panes.map({ $0.selectedEntries.map(\.id) }) == marks,
              panes.map({ $0.cursorEntry?.id }) == cursors else {
            throw smokeFailure("The theme settings workflow changed unrelated panel preferences, listings, cursors, or selections.")
        }
        print("SMOKE ASSERT PASS: Settings creates, edits and removes persisted themes and both switchers apply them live")
    }

    /// Shows the shared color panel (driven by `well` when given), runs `action`, and requires the panel to be gone afterwards.
    private func expectColorPanelDismissal(after step: String, well: NSColorWell? = nil, _ action: () throws -> Void) throws {
        well?.activate(true)
        NSColorPanel.shared.orderFront(nil)
        guard NSColorPanel.shared.isVisible, well?.isActive != false else {
            throw smokeFailure("The shared color panel could not be shown before \(step).")
        }
        try action()
        guard !NSColorPanel.shared.isVisible, well?.isActive != true else {
            throw smokeFailure("The shared color panel stayed open after \(step).")
        }
    }

    private func verifyColorPanelAutoDismiss(settingsWindow: NSWindow, content: NSView, tabs: NSTabView) throws {
        // The theme workflow above already switched tabs and saved editors; none of that may have created the panel.
        guard !NSColorPanel.sharedColorPanelExists else {
            throw smokeFailure("Settings created the shared color panel before any color well asked for it.")
        }
        guard let newTheme = findView(content, identifier: "settings-theme-new", as: NSButton.self) else {
            throw smokeFailure("The New Theme button is missing for the color panel check.")
        }
        newTheme.performClick(nil)
        try waitForSmokeCondition("The theme editor sheet did not open for the color panel check.") {
            settingsWindow.attachedSheet?.contentView != nil
        }
        guard let editor = settingsWindow.attachedSheet?.contentView,
              let inherit = findView(editor, identifier: "theme-editor-inherit-accent", as: NSButton.self),
              let well = findView(editor, identifier: "theme-editor-color-accent", as: NSColorWell.self),
              let italic = findView(editor, identifier: "theme-editor-italic", as: NSButton.self),
              let cancel = findView(editor, identifier: "theme-editor-cancel", as: NSButton.self) else {
            throw smokeFailure("The theme editor controls are missing for the color panel check.")
        }
        if inherit.state == .on { inherit.performClick(nil) }
        guard well.isEnabled, !NSColorPanel.sharedColorPanelExists else {
            throw smokeFailure("Overriding a theme color did not enable its well, or created the shared color panel early.")
        }
        try expectColorPanelDismissal(after: "changing a non-color Theme Editor control", well: well) {
            italic.performClick(nil)
        }
        try expectColorPanelDismissal(after: "cancelling the Theme Editor", well: well) {
            cancel.performClick(nil)
            try waitForSmokeCondition("Cancelling the Theme Editor did not close it and its color panel.") {
                settingsWindow.attachedSheet == nil && !NSColorPanel.shared.isVisible
            }
        }
        try expectColorPanelDismissal(after: "switching Settings tabs") {
            tabs.selectTabViewItem(withIdentifier: "panels")
        }
        tabs.selectTabViewItem(withIdentifier: "theme")
        print("SMOKE ASSERT PASS: the shared color panel closes on non-color edits, Theme Editor cancel, and Settings tab switches")
    }

    private func verifyThemeKeepsCursorVisible() throws {
        let folder = targetPath.appendingPathComponent("theme-scroll", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        for index in 0..<80 {
            try Data().write(to: folder.appendingPathComponent(String(format: "entry-%03d.txt", index)))
        }
        let paneID = "theme-scroll-smoke"
        let pane = PaneViewController(paneID: paneID, tabLocations: [.local(folder)], activeTabIndex: 0,
                                      sort: .nameAscending, showHidden: false, recents: [],
                                      router: PaneLocationRouter(remote: RemotePaneLocationProvider(profiles: [])))
        let viewport = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 420),
                                styleMask: [.titled], backing: .buffered, defer: false)
        viewport.isReleasedWhenClosed = false
        viewport.contentViewController = pane
        viewport.setContentSize(NSSize(width: 440, height: 420))
        viewport.orderFront(nil)
        defer { viewport.close() }
        try waitForSmokeCondition("The theme scroll fixture did not list the deep cursor.") {
            !pane.isListingInProgress && pane.displayedEntries.contains { $0.name == "entry-064.txt" }
        }
        let settings = PanelSettings(fontSize: 12, theme: .macLight)
        var magnified = settings
        let large = CustomWorkspaceTheme(name: "Large", base: .macLight, fontName: "system", fontSize: 32)
        magnified.saveCustomTheme(large)
        magnified.selectTheme(.custom(large.id))
        for mode in [PaneViewMode.full, .brief] {
            pane.setViewMode(mode)
            pane.applySettings(panels: settings, quickSearchMode: .typeToFilter)
            viewport.contentView?.layoutSubtreeIfNeeded()
            pane.selectEntry(named: "entry-064.txt")
            guard let cursor = pane.cursorEntry, let row = pane.displayedEntries.firstIndex(where: { $0.id == cursor.id }) else {
                throw smokeFailure("The theme scroll fixture has no cursor.")
            }
            if let table = pane.focusView as? NSTableView {
                table.scrollRowToVisible(row)
            } else if let collection = pane.focusView as? NSCollectionView {
                collection.scrollToItems(at: [IndexPath(item: row, section: 0)], scrollPosition: .centeredHorizontally)
            }
            func cursorIsVisible() -> Bool {
                if let table = pane.focusView as? NSTableView {
                    return table.visibleRect.intersects(table.rect(ofRow: row))
                }
                guard let collection = pane.focusView as? NSCollectionView,
                      let item = collection.layoutAttributesForItem(at: IndexPath(item: row, section: 0)) else { return false }
                return collection.visibleRect.intersects(item.frame)
            }
            try waitForSmokeCondition("The \(mode) cursor at row \(row) was offscreen before applying a larger font.") { cursorIsVisible() }
            pane.applySettings(panels: magnified, quickSearchMode: .typeToFilter)
            try waitForSmokeCondition("The larger font hid the cursor in \(mode).") {
                pane.cursorEntry?.id == cursor.id && cursorIsVisible()
            }
        }
        print("SMOKE ASSERT PASS: Full and Brief keep a visible deep cursor after changing the theme font")
    }

    private func verifyMCPConfigurationPreview(window: NSWindow, content: NSView, tabs: NSTabView) throws {
        tabs.selectTabViewItem(withIdentifier: "automation")
        guard let open = findView(content, identifier: "settings-automation-view-configuration", as: NSButton.self) else {
            throw smokeFailure("Settings did not offer a preview of the MCP configuration.")
        }
        open.performClick(nil)
        try waitForSmokeCondition("The MCP configuration preview did not open.") { window.attachedSheet?.contentView != nil }
        window.attachedSheet?.contentView?.layoutSubtreeIfNeeded()
        guard let sheet = window.attachedSheet?.contentView,
              let json = findView(sheet, identifier: "mcp-configuration-text", as: NSTextView.self),
              let close = findView(sheet, identifier: "mcp-configuration-close", as: NSButton.self),
              json.isSelectable, !json.isEditable, json.visibleRect.width > 400, json.visibleRect.height > 100,
              let server = JSONValue.parse(Data(json.string.utf8))?["mcpServers"]?["ws-commander"],
              server["command"] == .string(Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/bin/wsc").path),
              server["args"] == ["mcp"] else {
            throw smokeFailure("The MCP preview did not show selectable JSON for the app's own launcher.")
        }
        close.performClick(nil)
        try waitForSmokeCondition("The MCP configuration preview did not close.") { window.attachedSheet == nil }
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        clipboard.setString("existing clipboard text", forType: .string)
        let app = URL(fileURLWithPath: "/Applications/WS \"Test\" Commander.app", isDirectory: true)
        MCPConfigurationPreview(bundleURL: app).present(in: window, pasteboard: clipboard)
        try waitForSmokeCondition("The copy test could not open the MCP configuration preview.") { window.attachedSheet?.contentView != nil }
        guard let copySheet = window.attachedSheet?.contentView,
              let preview = findView(copySheet, identifier: "mcp-configuration-text", as: NSTextView.self),
              let format = findView(copySheet, identifier: "mcp-configuration-format", as: NSPopUpButton.self),
              let copy = findView(copySheet, identifier: "mcp-configuration-copy", as: NSButton.self),
              let action = format.action else {
            throw smokeFailure("The MCP preview did not expose the format and copy controls.")
        }
        format.selectItem(at: 1)
        guard application.sendAction(action, to: format.target, from: format),
              preview.string.hasPrefix("[mcp_servers.ws-commander]\n"),
              preview.string.contains(#"command = "/Applications/WS \"Test\" Commander.app/Contents/Resources/bin/wsc""#),
              preview.string.hasSuffix(#"args = ["mcp"]"#),
              clipboard.string(forType: .string) == "existing clipboard text" else {
            throw smokeFailure("Selecting Codex did not render TOML with the quoted launcher path.")
        }
        let displayed = preview.string
        copy.performClick(nil)
        try waitForSmokeCondition("Copy did not write the displayed MCP configuration.") {
            window.attachedSheet == nil && clipboard.string(forType: .string) == displayed
        }
        print("SMOKE ASSERT PASS: MCP configuration previews JSON and copies the displayed Codex TOML")
    }

    private func verifyToolbarSizes(mainWindow: NSWindow, content: NSView) throws {
        guard let sizeChoice = findView(content, identifier: "settings-panels-toolbarSize", as: NSPopUpButton.self),
              let modeChoice = findView(content, identifier: "settings-panels-toolbarDisplayMode", as: NSPopUpButton.self),
              let toolbar = mainWindow.toolbar else {
            throw smokeFailure("The toolbar size and display mode settings controls are missing.")
        }
        let coordinator = appDelegate.settingsCoordinator!
        let original = coordinator.settings
        defer { _ = try? coordinator.replace(with: original, changedKeys: [.panels, .workspaceTheme]) }
        func select(_ index: Int, in choice: NSPopUpButton) throws {
            choice.selectItem(at: index)
            guard let action = choice.action, application.sendAction(action, to: choice.target, from: choice) else {
                throw smokeFailure("A toolbar settings control did not send its action.")
            }
        }
        let custom = CustomWorkspaceTheme(name: "Toolbar Height", base: .nord, colors: .init(chrome: 0x212631),
                                          fontName: "Menlo-Regular", fontSize: 13)
        try coordinator.updateWorkspaceThemes { $0.saveCustomTheme(custom) }
        let themes: [WorkspaceThemeSelection] = [.builtIn(.original), .builtIn(.macDark), .builtIn(.glassSystem), .custom(custom.id)]
        var heights: [ToolbarDisplayModeOption: [ToolbarSizeOption: CGFloat]] = [:]
        // Compact comes first so the larger sizes must also restore the labels that the compact style hides.
        for (modeIndex, mode) in [(1, ToolbarDisplayModeOption.iconOnly), (0, .iconAndLabel)] {
            try select(modeIndex, in: modeChoice)
            for (sizeIndex, size) in ToolbarSizeOption.allCases.enumerated() {
                try select(sizeIndex, in: sizeChoice)
                let controlSize: NSControl.ControlSize = switch size {
                case .compact: .small
                case .regular: .regular
                case .large: .large
                }
                for selection in themes {
                    try coordinator.updateWorkspaceThemes { $0.selectTheme(selection) }
                    let panels = coordinator.settings.panels
                    let name = "\(size.rawValue)/\(mode.rawValue)/\(selection)"
                    let style: NSWindow.ToolbarStyle = switch size {
                    case .compact: .unifiedCompact
                    case .regular: panels.theme.usesNativeStyle ? .unified : .automatic
                    case .large: .expanded
                    }
                    guard panels.themeSelection == selection, panels.toolbarSize == size, panels.toolbarDisplayMode == mode,
                          mainWindow.toolbarStyle == style else {
                        throw smokeFailure("Toolbar style \(mainWindow.toolbarStyle.rawValue) did not follow \(name).")
                    }
                    mainWindow.layoutIfNeeded()
                    let contentTop = mainWindow.contentLayoutRect.maxY
                    let height = mainWindow.frame.height - contentTop
                    guard height == heights[mode, default: [:]][size, default: height] else {
                        throw smokeFailure("Switching the theme changed the toolbar height for \(name) to \(height).")
                    }
                    heights[mode, default: [:]][size] = height
                    guard size == .compact || toolbar.displayMode == (mode == .iconAndLabel ? .iconAndLabel : .iconOnly) else {
                        throw smokeFailure("The toolbar lost its display mode for \(name).")
                    }
                    for item in toolbar.items {
                        guard let view = item.view, view.window === mainWindow else { continue }
                        let frame = view.convert(view.bounds, to: nil)
                        let control = view as? NSControl
                            ?? findView(view, identifier: "toolbar-operations-button", as: NSButton.self)
                        guard control?.controlSize == controlSize, frame.height >= view.fittingSize.height,
                              frame.minY >= contentTop, frame.maxY <= mainWindow.frame.height else {
                            throw smokeFailure("Toolbar item \(item.itemIdentifier.rawValue) was clipped or kept the wrong control size for \(name): controlSize=\(control?.controlSize.rawValue ?? 99), frame=\(frame), fitting=\(view.fittingSize), contentTop=\(contentTop).")
                        }
                    }
                }
            }
        }
        for (mode, bySize) in heights {
            guard let compact = bySize[.compact], let regular = bySize[.regular], let large = bySize[.large],
                  compact < regular, regular < large else {
                throw smokeFailure("Toolbar height did not grow from compact to large for \(mode.rawValue): \(bySize).")
            }
        }
        guard let icons = heights[.iconOnly], let labels = heights[.iconAndLabel],
              let regularIcons = icons[.regular], let regularLabels = labels[.regular], regularLabels > regularIcons,
              let largeIcons = icons[.large], let largeLabels = labels[.large], largeLabels > largeIcons else {
            throw smokeFailure("Toolbar labels did not return after the compact size: \(heights).")
        }
        print("SMOKE ASSERT PASS: toolbar size sets the toolbar height (icons \(icons.sorted { $0.value < $1.value }.map { "\($0.key.rawValue)=\($0.value)" }), labels \(labels.sorted { $0.value < $1.value }.map { "\($0.key.rawValue)=\($0.value)" })) and survives theme switching")
    }

    func verifySettingsWindowSmoke(window: NSWindow, panes: [PaneViewController]) -> String? {
        guard appDelegate.commandDispatcher.invoke("settings.open"),
              let settingsWindow = application.windows.first(where: { $0.title == "Settings" }),
              let content = settingsWindow.contentView,
              let tabs = findView(content, identifier: "settings-tabs", as: NSTabView.self) else {
            return "Settings command did not open the full Settings window."
        }
        let expectedPanes = ["General", "Panels", "Theme", "Operations", "Viewer, Editor & Terminal", "Keyboard", "Remote", "Automation", "Advanced"]
        guard tabs.tabViewItems.map(\.label) == expectedPanes else {
            return "Settings window is missing one or more approved panes."
        }
        do { try verifyMCPConfigurationPreview(window: settingsWindow, content: content, tabs: tabs) }
        catch {
            settingsWindow.close()
            return error.localizedDescription
        }
        tabs.selectTabViewItem(withIdentifier: "theme")
        guard let pane = panes.first,
              let table = findView(pane.view, identifier: "left-pane-table", as: NSTableView.self),
              let themeChoice = findView(content, identifier: "settings-panels-theme", as: NSPopUpButton.self) else {
            settingsWindow.close()
            return "Theme settings controls or the active pane table are unavailable."
        }
        if let failure = verifyWorkspaceThemes(window: window, pane: pane, table: table, choice: themeChoice) {
            settingsWindow.close()
            return failure
        }
        do {
            try verifyCustomWorkspaceThemes(settingsWindow: settingsWindow, mainWindow: window, content: content,
                                            panes: panes, table: table, choice: themeChoice)
            try verifyToolbarSizes(mainWindow: window, content: content)
            try verifyColorPanelAutoDismiss(settingsWindow: settingsWindow, content: content, tabs: tabs)
            try verifyThemeKeepsCursorVisible()
        }
        catch {
            settingsWindow.close()
            return error.localizedDescription
        }
        tabs.selectTabViewItem(withIdentifier: "panels")
        guard let density = findView(content, identifier: "settings-panels-rowDensity", as: NSPopUpButton.self) else {
            settingsWindow.close()
            return "Panel density control is unavailable."
        }
        density.selectItem(at: 0)
        guard let densityAction = density.action,
              application.sendAction(densityAction, to: density.target, from: density),
              table.rowHeight == 18 else {
            settingsWindow.close()
            return "Compact row density was not applied to the live pane."
        }
        density.selectItem(at: 1)
        _ = application.sendAction(densityAction, to: density.target, from: density)
        guard table.rowHeight == 20 else {
            settingsWindow.close()
            return "Restoring regular row density did not update the live pane."
        }
        guard let directoriesFirst = findView(content, identifier: "settings-panels-directoriesFirst", as: NSButton.self),
              let caseSensitive = findView(content, identifier: "settings-panels-sortCaseSensitive", as: NSButton.self) else {
            settingsWindow.close()
            return "Panel sorting settings controls are missing."
        }
        let originalSort = pane.sort
        defer {
            pane.sort = originalSort
            directoriesFirst.state = .on
            caseSensitive.state = .off
            if let action = directoriesFirst.action { _ = application.sendAction(action, to: directoriesFirst.target, from: directoriesFirst) }
            if let action = caseSensitive.action { _ = application.sendAction(action, to: caseSensitive.target, from: caseSensitive) }
        }
        pane.sort = .nameAscending
        directoriesFirst.state = .off
        guard let directoriesAction = directoriesFirst.action,
              application.sendAction(directoriesAction, to: directoriesFirst.target, from: directoriesFirst),
              let directoryRow = rowIndex(named: "Projects", in: table),
              let fileRow = rowIndex(named: "left-marker.txt", in: table),
              fileRow < directoryRow else {
            settingsWindow.close()
            return "Disabling directories-first did not reorder pane entries by name."
        }
        caseSensitive.state = .on
        let expectedCaseOrder = ["Projects", "left-marker.txt"].sorted { lhs, rhs in
            let comparison = lhs.compare(rhs, options: [.numeric], locale: Locale.current)
            return comparison == .orderedSame ? lhs < rhs : comparison == .orderedAscending
        }
        guard let caseAction = caseSensitive.action,
              application.sendAction(caseAction, to: caseSensitive.target, from: caseSensitive),
              appDelegate.settingsCoordinator.settings.panels.sortCaseSensitive,
              let uppercaseDirectoryRow = rowIndex(named: "Projects", in: table),
              let lowercaseFileRow = rowIndex(named: "left-marker.txt", in: table),
              [("Projects", uppercaseDirectoryRow), ("left-marker.txt", lowercaseFileRow)]
                .sorted(by: { $0.1 < $1.1 }).map(\.0) == expectedCaseOrder else {
            settingsWindow.close()
            return "Case-sensitive sorting was not applied to the live pane."
        }
        tabs.selectTabViewItem(withIdentifier: "remote")
        guard let tls = findView(content, identifier: "settings-remote-tlsDefault", as: NSPopUpButton.self),
              tls.indexOfSelectedItem == 0 else {
            settingsWindow.close()
            return "New FTP connections did not default to explicit TLS."
        }
        tabs.selectTabViewItem(withIdentifier: "operations")
        guard findView(content, identifier: "settings-operations-verifyCopiesWithChecksum", as: NSButton.self) != nil,
              findView(content, identifier: "settings-operations-cloneEnabled", as: NSButton.self) != nil else {
            settingsWindow.close()
            return "Operation settings controls are missing."
        }
        guard let deleteChoice = findView(content, identifier: "settings-operations-deleteBehavior", as: NSPopUpButton.self),
              let deleteDefaultChoice = findView(content, identifier: "settings-operations-deleteConfirmationDefault", as: NSPopUpButton.self),
              let markerRow = rowIndex(named: "left-marker.txt", in: table),
              let originalMarker = try? Data(contentsOf: leftPath.appendingPathComponent("left-marker.txt")) else {
            settingsWindow.close()
            return "Permanent-delete settings smoke could not find its fixture."
        }
        guard deleteDefaultChoice.indexOfSelectedItem == 0 else {
            settingsWindow.close()
            return "Delete confirmation default did not start on Delete."
        }
        deleteDefaultChoice.selectItem(at: 1)
        guard let deleteDefaultAction = deleteDefaultChoice.action,
              application.sendAction(deleteDefaultAction, to: deleteDefaultChoice.target, from: deleteDefaultChoice),
              appDelegate.settingsCoordinator.settings.operations.deleteConfirmationDefault == .cancel else {
            settingsWindow.close()
            return "Delete confirmation default could not be changed to Cancel."
        }
        deleteDefaultChoice.selectItem(at: 0)
        _ = application.sendAction(deleteDefaultAction, to: deleteDefaultChoice.target, from: deleteDefaultChoice)
        guard appDelegate.settingsCoordinator.settings.operations.deleteConfirmationDefault == .delete else {
            settingsWindow.close()
            return "Delete confirmation default could not be restored to Delete."
        }
        deleteChoice.selectItem(at: 1)
        guard let deleteAction = deleteChoice.action,
              application.sendAction(deleteAction, to: deleteChoice.target, from: deleteChoice) else {
            settingsWindow.close()
            return "Permanent-delete behavior could not be selected."
        }
        pane.onActivate?()
        table.selectRowIndexes(IndexSet(integer: markerRow), byExtendingSelection: false)
        window.makeKeyAndOrderFront(nil)
        let deleteHandled = appDelegate.commandDispatcher.invoke("file.trash")
        let deleteSheet = window.attachedSheet
        let deleteSettings = appDelegate.settingsCoordinator.settings
        let permanentButton = immediateDeleteButton(in: deleteSheet?.contentView, for: "left-marker.txt") != nil
        let trashButton = deleteSheet.flatMap {
            findButton($0.contentView ?? NSView(), title: String(localized: "Move to Trash"))
        } != nil
        guard deleteHandled, let sheet = deleteSheet, permanentButton, !trashButton,
              let cancel = findButton(sheet.contentView ?? NSView(), title: String(localized: "Cancel")) else {
            settingsWindow.close()
            return "Permanent deletion did not require explicit confirmation (handled=\(deleteHandled), behavior=\(deleteSettings.operations.deleteBehavior.rawValue), generalConfirm=\(deleteSettings.general.confirmDestructiveOperations), permanentConfirm=\(deleteSettings.operations.confirmPermanentDelete), selected=\(pane.selectedEntries.map(\.name)), sheet=\(deleteSheet?.title ?? "none"), permanentButton=\(permanentButton), trashButton=\(trashButton))."
        }
        cancel.performClick(nil)
        guard (try? Data(contentsOf: leftPath.appendingPathComponent("left-marker.txt"))) == originalMarker else {
            settingsWindow.close()
            return "Cancelling permanent deletion changed the file."
        }
        deleteChoice.selectItem(at: 0)
        _ = application.sendAction(deleteAction, to: deleteChoice.target, from: deleteChoice)

        // Verify "Columns for ..." dialog lays out its accessory checkboxes cleanly without collapsing.
        tabs.selectTabViewItem(withIdentifier: "panels")
        guard let columnsButton = findView(content, identifier: "settings-left-columns", as: NSButton.self) else {
            settingsWindow.close()
            return "Left columns chooser button was missing in Settings."
        }
        var columnsCheckError: String?
        let columnsModalDeadline = Date().addingTimeInterval(8)
        let columnsModalTimer = Timer(timeInterval: 0.03, repeats: true) { timer in
            MainActor.assumeIsolated {
                guard let modal = self.application.modalWindow, let modalContent = modal.contentView else {
                    if Date() >= columnsModalDeadline {
                        columnsCheckError = "Timed out waiting for Columns chooser modal."
                        timer.invalidate()
                        self.application.abortModal()
                    }
                    return
                }
                guard let accessory = self.findView(modalContent, identifier: "settings-columns-accessory", as: NSView.self) else {
                    columnsCheckError = "Columns chooser modal was missing settings-columns-accessory."
                    timer.invalidate()
                    self.application.stopModal(withCode: .alertSecondButtonReturn)
                    return
                }
                func collectButtons(in root: NSView) -> [NSButton] {
                    var result: [NSButton] = []
                    if let btn = root as? NSButton { result.append(btn) }
                    for child in root.subviews { result.append(contentsOf: collectButtons(in: child)) }
                    return result
                }
                let checkboxes = collectButtons(in: accessory).filter { !$0.title.isEmpty }
                let expectedCount = PaneColumn.available(in: panes[0].navigation.location).count
                if accessory.frame.width < 280 || accessory.frame.height < 80 {
                    columnsCheckError = "Columns accessory view collapsed: frame=\(accessory.frame)."
                } else if checkboxes.count != expectedCount {
                    columnsCheckError = "Expected \(expectedCount) column checkboxes, found \(checkboxes.count)."
                } else if checkboxes.contains(where: { $0.frame.height < 14 || $0.frame.width < 40 }) {
                    columnsCheckError = "One or more column checkboxes collapsed inside accessory view."
                }
                timer.invalidate()
                self.application.stopModal(withCode: .alertSecondButtonReturn)
            }
        }
        RunLoop.main.add(columnsModalTimer, forMode: .modalPanel)
        defer { columnsModalTimer.invalidate() }
        columnsButton.performClick(nil)
        if let columnsCheckError {
            settingsWindow.close()
            return columnsCheckError
        }
        print("SMOKE ASSERT PASS: Columns chooser NSAlert lays out its accessory checkboxes cleanly")

        tabs.selectTabViewItem(withIdentifier: "keyboard")
        settingsWindow.makeKeyAndOrderFront(nil)
        settingsWindow.layoutIfNeeded()
        content.layoutSubtreeIfNeeded()
        guard let keyboardTable = findView(content, identifier: "keyboard-command-bindings", as: NSTableView.self) else {
            settingsWindow.close()
            return "Keyboard shortcuts table was missing in Settings."
        }
        keyboardTable.scrollRowToVisible(0)
        keyboardTable.layoutSubtreeIfNeeded()
        guard let recorder = findView(keyboardTable, identifier: "keyboard-binding-application.about", as: NSButton.self) else {
            settingsWindow.close()
            return "Shortcut recorder button for application.about was missing."
        }
        let originalBindings = appDelegate.settingsCoordinator.settings.keyboard.bindings
        defer {
            var restored = appDelegate.settingsCoordinator.settings.keyboard.bindings
            if let prior = originalBindings["application.about"] {
                restored["application.about"] = prior
            } else {
                restored.removeValue(forKey: "application.about")
            }
            _ = try? appDelegate.settingsCoordinator.update(.setBindings(restored))
        }
        let recorderCenter = recorder.convert(NSPoint(x: recorder.bounds.midX, y: recorder.bounds.midY), to: nil)
        guard content.hitTest(recorderCenter) === recorder else {
            settingsWindow.close()
            return "Shortcut recorder button did not receive hitTest inside NSTableView."
        }
        guard recorder.attributedTitle.string == String(localized: "Click to record") else {
            settingsWindow.close()
            return "Initial unassigned recorder title was '\(recorder.attributedTitle.string)' instead of Click to record."
        }
        recorder.performClick(nil)
        guard recorder.attributedTitle.string == String(localized: "Press shortcut…"),
              settingsWindow.firstResponder === recorder else {
            settingsWindow.close()
            return "Clicking shortcut recorder did not enter recording state (title='\(recorder.attributedTitle.string)', firstResponder=\(settingsWindow.firstResponder.map { String(describing: type(of: $0)) } ?? "nil"))."
        }
        if let escapeEvent = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: settingsWindow.windowNumber,
            context: nil,
            characters: "\u{1B}",
            charactersIgnoringModifiers: "\u{1B}",
            isARepeat: false,
            keyCode: 53
        ) {
            settingsWindow.sendEvent(escapeEvent)
        }
        guard appDelegate.settingsCoordinator.settings.keyboard.bindings["application.about"] == nil,
              recorder.attributedTitle.string == String(localized: "Click to record") else {
            settingsWindow.close()
            return "Escape did not cancel shortcut recording cleanly."
        }
        recorder.performClick(nil)
        guard let captureEvent = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.option, .shift],
            timestamp: 0,
            windowNumber: settingsWindow.windowNumber,
            context: nil,
            characters: "a",
            charactersIgnoringModifiers: "a",
            isARepeat: false,
            keyCode: 0
        ) else {
            settingsWindow.close()
            return "Could not construct synthetic shortcut keyEvent."
        }
        settingsWindow.sendEvent(captureEvent)
        let expectedBinding = KeyBinding(key: .character("a"), modifiers: [.option, .shift], scope: .pane)
        guard appDelegate.settingsCoordinator.settings.keyboard.bindings["application.about"] == [expectedBinding] else {
            settingsWindow.close()
            return "Shortcut recorder did not save captured ⌥⇧A binding (actual=\(String(describing: appDelegate.settingsCoordinator.settings.keyboard.bindings["application.about"])))."
        }
        print("SMOKE ASSERT PASS: Keyboard shortcut recorder handles hit-test, click-to-record, Escape cancel, and key capture")

        do { try expectColorPanelDismissal(after: "closing the Settings window") { settingsWindow.close() } }
        catch {
            settingsWindow.close()
            return error.localizedDescription
        }
        print("SMOKE ASSERT PASS: closing Settings dismisses the shared color panel")
        window.makeKeyAndOrderFront(nil)
        return nil
    }
    func verifyRuntimeAppearanceSwitch(window: NSWindow, pane: PaneViewController) -> Bool {
        let application = NSApplication.shared
        let originalApplicationAppearance = application.appearance
        let originalWindowAppearance = window.appearance
        defer {
            window.appearance = originalWindowAppearance
            application.appearance = originalApplicationAppearance
            window.displayIfNeeded()
        }
        window.appearance = nil
        func backgroundColor(for name: NSAppearance.Name) -> CGColor? {
            guard let appearance = NSAppearance(named: name) else { return nil }
            application.appearance = appearance
            window.contentView?.layoutSubtreeIfNeeded()
            pane.view.needsDisplay = true
            pane.view.layoutSubtreeIfNeeded()
            pane.view.displayIfNeeded()
            return pane.view.layer?.backgroundColor
        }
        guard let lightColor = backgroundColor(for: .aqua),
              let darkColor = backgroundColor(for: .darkAqua),
              let lightAgainColor = backgroundColor(for: .aqua) else { return false }
        return lightColor != darkColor && lightColor == lightAgainColor
    }
}

@MainActor
private func runRemoteProfileStoreSmoke(home: URL) throws {
    let directory = home.appendingPathComponent("remote-profile-store-smoke", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appendingPathComponent("remote-profiles.json")
    let store = RemoteProfileStore(fileURL: file)
    guard try store.load().isEmpty else {
        throw NSError(domain: "WscommanderAppSmoke.RemoteProfiles", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "A missing remote profile store did not load as empty."
        ])
    }
    let original = RemoteConnectionProfile(host: "saved.test", username: "smoke")
    try store.upsert(original)
    guard try store.load() == [original] else {
        throw NSError(domain: "WscommanderAppSmoke.RemoteProfiles", code: 2, userInfo: [
            NSLocalizedDescriptionKey: "Remote profile persistence did not round-trip."
        ])
    }
    let plaintext = RemoteConnectionProfile(
        host: "plaintext.test",
        username: "smoke",
        tlsMode: RemoteTLSMode.none,
        allowsInsecureFTP: true
    )
    try store.upsert(plaintext)
    guard try store.load() == [original, plaintext] else {
        throw NSError(domain: "WscommanderAppSmoke.RemoteProfiles", code: 12, userInfo: [
            NSLocalizedDescriptionKey: "Plaintext FTP confirmation was not persisted with its profile."
        ])
    }
    let malformed = Data("{malformed".utf8)
    try malformed.write(to: file)
    do {
        _ = try store.load()
        throw NSError(domain: "WscommanderAppSmoke.RemoteProfiles", code: 3, userInfo: [
            NSLocalizedDescriptionKey: "Malformed remote profile data was silently accepted."
        ])
    } catch is DecodingError {
        // Expected: malformed data is surfaced without replacing the file.
    }
    do {
        try store.upsert(RemoteConnectionProfile(host: "new.test", username: "smoke"))
        throw NSError(domain: "WscommanderAppSmoke.RemoteProfiles", code: 4, userInfo: [
            NSLocalizedDescriptionKey: "Upsert replaced unreadable remote profile data."
        ])
    } catch is DecodingError {
        // Expected: failed upsert must preserve the existing bytes.
    }
    guard try Data(contentsOf: file) == malformed else {
        throw NSError(domain: "WscommanderAppSmoke.RemoteProfiles", code: 5, userInfo: [
            NSLocalizedDescriptionKey: "Failed remote profile upsert changed the original file."
        ])
    }
}

@MainActor
private func runRemoteConnectionSecuritySmoke() throws {
    var connectedProfile: RemoteConnectionProfile?
    let controller = RemoteConnectionWindowController(profiles: [])
    controller.onConnect = { profile, _, _ in connectedProfile = profile }
    controller.showWindow(nil)
    guard let window = controller.window,
          let content = window.contentView,
          let host = findSearchSmokeView("remote-host", in: content) as? NSTextField,
          let username = findSearchSmokeView("remote-username", in: content) as? NSTextField,
          let tls = findSearchSmokeView("remote-tls-mode", in: content) as? NSPopUpButton,
          let confirmation = findSearchSmokeView("remote-plaintext-ftp-confirmation", in: content) as? NSButton,
          let connect = findSearchSmokeView("remote-connect", in: content) as? NSButton,
          let validation = findSearchSmokeView("remote-validation", in: content) as? NSTextField else {
        controller.close()
        throw NSError(domain: "WscommanderAppSmoke.RemoteProfiles", code: 6, userInfo: [
            NSLocalizedDescriptionKey: "Remote connection security controls were unavailable."
        ])
    }
    host.stringValue = "ftp-smoke.test"
    username.stringValue = "smoke"
    guard tls.indexOfSelectedItem == 1 else {
        controller.close()
        throw NSError(domain: "WscommanderAppSmoke.RemoteProfiles", code: 7, userInfo: [
            NSLocalizedDescriptionKey: "New FTP profiles did not default to explicit TLS."
        ])
    }
    connect.performClick(nil)
    guard connectedProfile?.tlsMode == .explicit else {
        controller.close()
        throw NSError(domain: "WscommanderAppSmoke.RemoteProfiles", code: 8, userInfo: [
            NSLocalizedDescriptionKey: "The default secure FTP mode was not used for connection."
        ])
    }
    connectedProfile = nil
    tls.selectItem(at: 0)
    if let action = tls.action { _ = NSApp.sendAction(action, to: tls.target, from: tls) }
    guard !confirmation.isHidden else {
        controller.close()
        throw NSError(domain: "WscommanderAppSmoke.RemoteProfiles", code: 9, userInfo: [
            NSLocalizedDescriptionKey: "Plain FTP did not display its explicit security warning."
        ])
    }
    connect.performClick(nil)
    guard connectedProfile == nil, validation.stringValue.localizedCaseInsensitiveContains("without encryption") else {
        controller.close()
        throw NSError(domain: "WscommanderAppSmoke.RemoteProfiles", code: 10, userInfo: [
            NSLocalizedDescriptionKey: "Plain FTP connected without an explicit warning confirmation."
        ])
    }
    confirmation.performClick(nil)
    if let action = confirmation.action { _ = NSApp.sendAction(action, to: confirmation.target, from: confirmation) }
    if let action = connect.action { _ = NSApp.sendAction(action, to: connect.target, from: connect) }
    let connectedDescription = connectedProfile.map {
        "tls=\($0.tlsMode) insecure=\($0.allowsInsecureFTP)"
    } ?? "no connection callback"
    guard confirmation.state == .on,
          connectedProfile?.tlsMode == RemoteTLSMode.none,
          connectedProfile?.allowsInsecureFTP == true else {
        controller.close()
        throw NSError(domain: "WscommanderAppSmoke.RemoteProfiles", code: 11, userInfo: [
            NSLocalizedDescriptionKey: "Confirmed plaintext FTP was not recorded in the profile (checkbox=\(confirmation.state.rawValue), \(connectedDescription), validation=\(validation.stringValue))."
        ])
    }
    controller.close()
}
private struct SmokePerformanceDirectoryListing: DirectoryListing {
    let entries: [FileEntry]

    func list(_ directory: URL) async throws -> [FileEntry] { entries }
}

@MainActor
private extension AppKitSmoke {
    func advanceExternalOpenSmoke(panes: [PaneViewController], leftTable: NSTableView,
                                  rightTable: NSTableView, timer: Timer) {
        if externalOpenStartedAt == nil {
            externalOpenStartedAt = Date()
        }
        if let externalOpenStartedAt, Date().timeIntervalSince(externalOpenStartedAt) > 60 {
            fail("External-open smoke timed out at stage \(externalOpenStage): locations=\(panes.map { $0.navigation.location.localStandardizedURL?.path ?? "remote" }), rows=\(leftTable.numberOfRows)/\(rightTable.numberOfRows), selected=\(panes.map { $0.selectedEntries.map(\.name) }).", timer: timer)
            return
        }
        let fixtureRoot = targetPath.appendingPathComponent("external-open-smoke", isDirectory: true)
        let firstFolder = fixtureRoot.appendingPathComponent("first", isDirectory: true)
        let secondFolder = fixtureRoot.appendingPathComponent("second", isDirectory: true)
        let file = secondFolder.appendingPathComponent("selected.txt")
        if externalOpenStage == 0 {
            do {
                try FileManager.default.createDirectory(at: firstFolder, withIntermediateDirectories: true)
                try FileManager.default.createDirectory(at: secondFolder, withIntermediateDirectories: true)
                try Data("first fixture".utf8).write(to: firstFolder.appendingPathComponent("first-marker.txt"))
                try Data("external open".utf8).write(to: file)
            } catch {
                fail("Could not create external-open fixtures: \(error.localizedDescription)", timer: timer)
                return
            }
            appDelegate.application(application, open: [firstFolder])
            externalOpenStage = 1
            return
        }
        guard panes.count == 2 else { return }
        switch externalOpenStage {
        case 1:
            guard appDelegate.activePane.navigation.location.localStandardizedURL == firstFolder.standardizedFileURL,
                  panes[0].navigation.location.localStandardizedURL == firstFolder.standardizedFileURL,
                  leftTable.numberOfRows > 0 else { return }
            appDelegate.application(application, open: [firstFolder, secondFolder])
            externalOpenStage = 2
        case 2:
            guard panes[0].navigation.location.localStandardizedURL == firstFolder.standardizedFileURL,
                  panes[1].navigation.location.localStandardizedURL == secondFolder.standardizedFileURL,
                  leftTable.numberOfRows > 0, rightTable.numberOfRows > 0 else { return }
            appDelegate.application(application, open: [file])
            externalOpenStage = 3
        case 3:
            guard panes[0].navigation.location.localStandardizedURL == secondFolder.standardizedFileURL,
                  panes[0].selectedEntries.contains(where: { $0.name == "selected.txt" }) else { return }
            var components = URLComponents()
            components.scheme = "wscommander"
            components.host = "open"
            components.queryItems = [
                URLQueryItem(name: "path", value: firstFolder.path),
                URLQueryItem(name: "pane", value: "left")
            ]
            guard let url = components.url else {
                fail("Could not construct the documented Wscommander URL.", timer: timer)
                return
            }
            guard ExternalOpenRequest(url: url)?.action == .open(path: firstFolder.path, pane: .left, newTab: false) else {
                fail("The generated URL was not accepted by the documented URL parser: \(url.absoluteString).", timer: timer)
                return
            }
            externalURLBeforePaths = panes.map { $0.navigation.location.localStandardizedURL?.path }
            appDelegate.application(application, open: [url])
            externalOpenStage = 4
        case 4:
            guard let urlPaneIndex = panes.firstIndex(where: { $0.navigation.location.localStandardizedURL?.path == firstFolder.path }),
                  externalURLBeforePaths?.enumerated().contains(where: { index, before in
                      before != firstFolder.path && panes[index].navigation.location.localStandardizedURL?.path == firstFolder.path
                  }) == true,
                  (urlPaneIndex == 0 ? leftTable : rightTable).numberOfRows > 0 else { return }
            let before = panes.map { $0.navigation.location.localStandardizedURL?.path }
            let activeStatusIdentifier = appDelegate.activePane === panes[0] ? "pane-left-status" : "pane-right-status"
            let activeTable = appDelegate.activePane === panes[0] ? leftTable : rightTable
            appDelegate.application(application, open: [URL(string: "wscommander://open?path=relative")!])
            guard panes.map({ $0.navigation.location.localStandardizedURL?.path }) == before,
                  activeTable.window?.contentView.flatMap({ findView($0, identifier: activeStatusIdentifier, as: NSTextField.self) })?.stringValue == "Rejected invalid WS Commander URL." else {
                fail("An invalid Wscommander URL navigated or was not rejected.", timer: timer)
                return
            }
            let openPasteboard = NSPasteboard(name: NSPasteboard.Name("WscommanderExternalOpenSmoke"))
            openPasteboard.clearContents()
            guard openPasteboard.writeObjects([secondFolder as NSURL]) else {
                fail("Could not populate the private Open Services pasteboard.", timer: timer)
                return
            }
            var serviceError: NSString?
            WscommanderServicesProvider(appDelegate: appDelegate).openInWscommander(
                openPasteboard, userData: nil, error: &serviceError
            )
            externalOpenStage = 5
        case 5:
            guard appDelegate.activePane.navigation.location.localStandardizedURL?.path == secondFolder.path,
                  appDelegate.activePane.view.window?.isVisible == true,
                  panes[0].tabs.navigations.count == 1,
                  panes[1].tabs.navigations.count == 1 else { return }
            let tabURL = URL(string: "wscommander://open?path=\(firstFolder.path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")&pane=left&tab=new")!
            guard let tabRequest = ExternalOpenRequest(url: tabURL),
                  tabRequest.action == .open(path: firstFolder.path, pane: .left, newTab: true) else {
                fail("The tab=new URL was not accepted by the documented URL parser.", timer: timer)
                return
            }
            appDelegate.handle(tabRequest)
            externalOpenStage = 8
        case 8:
            guard panes[0].tabs.navigations.count == 2,
                  panes[0].navigation.location.localStandardizedURL?.path == firstFolder.path,
                  panes[1].tabs.navigations.count == 1,
                  panes[1].navigation.location.localStandardizedURL?.path == secondFolder.path else { return }
            panes[0].closeTab()
            guard panes[0].tabs.navigations.count == 1 else { return }
            appDelegate.handle(ExternalOpenRequest(action: .open(
                path: fixtureRoot.appendingPathComponent("missing").path, pane: .left, newTab: true
            )))
            guard panes[0].tabs.navigations.count == 1 else {
                fail("A tab=new URL for a missing path created a tab.", timer: timer)
                return
            }
            let fileTabURL = ExternalOpenRequest(action: .open(path: file.path, pane: .left, newTab: true)).url
            guard let fileTabRequest = ExternalOpenRequest(url: fileTabURL) else {
                fail("The canonical tab=new file URL was rejected: \(fileTabURL.absoluteString).", timer: timer)
                return
            }
            appDelegate.handle(fileTabRequest)
            externalOpenStage = 9
        case 9:
            guard panes[0].tabs.navigations.count == 2,
                  panes[0].navigation.location.localStandardizedURL == file.deletingLastPathComponent().standardizedFileURL,
                  panes[0].selectedEntries.contains(where: { $0.name == file.lastPathComponent }) else { return }
            panes[0].closeTab()
            guard panes[0].tabs.navigations.count == 1 else { return }
            let revealPasteboard = NSPasteboard(name: NSPasteboard.Name("WscommanderExternalRevealSmoke"))
            revealPasteboard.clearContents()
            guard revealPasteboard.writeObjects([firstFolder as NSURL]) else {
                fail("Could not populate the private Reveal Services pasteboard.", timer: timer)
                return
            }
            var serviceError: NSString?
            WscommanderServicesProvider(appDelegate: appDelegate).revealInWscommander(
                revealPasteboard, userData: nil, error: &serviceError
            )
            externalOpenStage = 6
        case 6:
            let revealPane = appDelegate.activePane
            guard revealPane.navigation.location.localStandardizedURL?.path == fixtureRoot.path,
                  revealPane.selectedEntries.contains(where: { $0.name == "first" }) else { return }
            let productDirectory = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.deletingLastPathComponent()
            let appURL = productDirectory.appendingPathComponent("WS Commander.app", isDirectory: true)
            guard let plistData = try? Data(contentsOf: appURL.appendingPathComponent("Contents/Info.plist")),
                  let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
                  plist["CFBundleIdentifier"] as? String == "io.wsagency.Wscommander",
                  plist["CFBundleName"] as? String == "WS Commander",
                  plist["CFBundleDisplayName"] as? String == "WS Commander",
                  plist["CFBundleExecutable"] as? String == "Wscommander",
                  FileManager.default.isExecutableFile(atPath: appURL.appendingPathComponent("Contents/MacOS/Wscommander").path),
                  plist["CFBundleShortVersionString"] as? String == "1.0.0",
                  plist["CFBundleVersion"] as? String == "1",
                  plist["LSMinimumSystemVersion"] as? String == "13.0",
                  plist["NSPrincipalClass"] as? String == "NSApplication",
                  let services = plist["NSServices"] as? [[String: Any]], services.count >= 2,
                  Set(services.compactMap { ($0["NSMenuItem"] as? [String: String])?["default"] })
                    == ["Open in WS Commander", "Reveal in WS Commander"],
                  services.allSatisfy({ $0["NSPortName"] as? String == "Wscommander" }),
                  let urlTypes = plist["CFBundleURLTypes"] as? [[String: Any]],
                  urlTypes.contains(where: { ($0["CFBundleURLSchemes"] as? [String])?.contains("wscommander") == true }),
                  let documentTypes = plist["CFBundleDocumentTypes"] as? [[String: Any]],
                  documentTypes.contains(where: { ($0["LSItemContentTypes"] as? [String])?.contains("public.folder") == true }),
                  FileManager.default.fileExists(atPath: appURL.appendingPathComponent("Contents/Resources/Metadata.appintents").path),
                  let intentMetadata = try? Data(contentsOf: appURL.appendingPathComponent("Contents/Resources/Metadata.appintents/extract.actionsdata")),
                  let intentMetadataText = String(data: intentMetadata, encoding: .utf8),
                  ["OpenFolderInWscommanderIntent", "RevealInWscommanderIntent", "GetCurrentFolderIntent",
                   "GetSelectedFilesIntent", "CalculateChecksumIntent", "FindFilesIntent"].allSatisfy(intentMetadataText.contains),
                  FileManager.default.isExecutableFile(atPath: appURL.appendingPathComponent("Contents/Resources/bin/wsc").path),
                  let launcherText = try? String(contentsOf: appURL.appendingPathComponent("Contents/Resources/bin/wsc"), encoding: .utf8),
                  launcherText.contains("bundle_id=io.wsagency.Wscommander"),
                  launcherText.contains("version='\(plist["CFBundleShortVersionString"] as? String ?? "")'") else {
                fail("The built app bundle lacks the WS Commander names, Services, URL scheme, folder declarations, App Intents metadata, or the wsc launcher.", timer: timer)
                return
            }
            do {
                try FileManager.default.removeItem(at: fixtureRoot)
            } catch {
                fail("Could not remove external-open fixtures: \(error.localizedDescription)", timer: timer)
                return
            }
            let restoreURLs = appDelegate.activePane === panes[0] ? [leftPath, rightPath] : [rightPath, leftPath]
            appDelegate.application(application, open: restoreURLs)
            externalOpenStage = 7
        case 7:
            guard panes[0].navigation.location.localStandardizedURL == leftPath.standardizedFileURL,
                  panes[1].navigation.location.localStandardizedURL == rightPath.standardizedFileURL,
                  leftTable.numberOfRows == 4, rightTable.numberOfRows == 2 else { return }
            guard appIntentsSmokeCompleted else {
                runCommanderIntentsSmoke(timer: timer)
                return
            }
            didCompleteExternalOpenSmoke = true
        default:
            fail("External-open smoke reached an unexpected stage.", timer: timer)
        }
    }
}
@MainActor
private extension AppKitSmoke {
    func advanceNetworkVolumeConnectionSmoke(window: NSWindow, timer: Timer) {
        let smokeHome = targetPath.deletingLastPathComponent().deletingLastPathComponent()
        let recentURL = smokeHome.appendingPathComponent("Library/Application Support/Wscommander/recent-network-servers.json")
        let fakeMountURL = smokeHome.appendingPathComponent("Fixtures/network-smoke-mount", isDirectory: true)
        if networkVolumeSmokeStage == 0 {
            do {
                try FileManager.default.createDirectory(at: fakeMountURL, withIntermediateDirectories: true)
            } catch {
                fail("Could not create fake network mount fixture: \(error.localizedDescription)", timer: timer)
                return
            }
            appDelegate.networkRecentServersFileURL = recentURL
            appDelegate.networkVolumeMountOperation = { address, allowUserInteraction in
                guard allowUserInteraction else {
                    throw NSError(domain: "NetworkConnectionSmoke", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "The sheet did not request the normal interactive mount mode."])
                }
                if address.url.host == "smoke-success.invalid" { return [fakeMountURL] }
                return try await NetworkVolumeMounter().mount(address, allowUserInteraction: false)
            }
            guard appDelegate.commandDispatcher.invoke("net.connectServer"),
                  let controller = appDelegate.networkConnectionWindowController else {
                fail("Connect to Server command did not create its sheet controller.", timer: timer)
                return
            }
            controller.addressField.stringValue = "vnc://unsupported-host"
            controller.validateAddress()
            guard !controller.connectButton.isEnabled,
                  controller.validationMessage.stringValue.contains("valid") else {
                fail("Invalid server input did not disable Connect with validation feedback.", timer: timer)
                return
            }
            networkVolumeSmokeStage = 1
            return
        }

        if networkVolumeSmokeStage == 1 {
            guard let controller = appDelegate.networkConnectionWindowController else { return }
            if window.attachedSheet !== controller.window {
                if networkVolumeSheetWaitStartedAt == nil { networkVolumeSheetWaitStartedAt = Date() }
                if let networkVolumeSheetWaitStartedAt,
                   Date().timeIntervalSince(networkVolumeSheetWaitStartedAt) > 10 {
                    fail("Connect to Server controller did not attach to the main window as a sheet.", timer: timer)
                }
                return
            }
            networkVolumeSheetWaitStartedAt = nil
            controller.addressField.stringValue = "smoke-success.invalid/share"
            controller.validateAddress()
            guard controller.connectButton.isEnabled,
                  controller.normalizedAddress.stringValue == "Connect to smb://smoke-success.invalid/share" else {
                fail("A valid network address did not normalize to its SMB URL.", timer: timer)
                return
            }
            controller.connectButton.performClick(nil)
            networkVolumeSmokeStage = 2
            return
        }

        if networkVolumeSmokeStage == 2 {
            guard appDelegate.networkConnectionWindowController == nil,
                  appDelegate.activePane.navigation.location.localStandardizedURL == fakeMountURL.standardizedFileURL else { return }
            do {
                let recent = try RecentServersStore(fileURL: recentURL).load()
                guard recent.first?.url.absoluteString == "smb://smoke-success.invalid/share" else {
                    fail("The successful connection did not persist the normalized address in smoke HOME recents.", timer: timer)
                    return
                }
            } catch {
                fail("Could not read recent servers from smoke HOME: \(error.localizedDescription)", timer: timer)
                return
            }
            guard !appDelegate.commandDispatcher.isAvailable("net.disconnect") else {
                fail("Disconnect Network Volume was enabled for a local non-network volume.", timer: timer)
                return
            }
            appDelegate.activePane.goHome()
            guard appDelegate.commandDispatcher.invoke("net.connectServer"),
                  let controller = appDelegate.networkConnectionWindowController else {
                fail("Could not reopen Connect to Server for the refused-endpoint check.", timer: timer)
                return
            }
            controller.addressField.stringValue = "smb://127.0.0.1:1/nonexistent"
            controller.validateAddress()
            guard controller.connectButton.isEnabled else {
                fail("The refused SMB endpoint was not considered valid input.", timer: timer)
                return
            }
            controller.connectButton.performClick(nil)
            networkVolumeSmokeStage = 3
            return
        }

        if networkVolumeSmokeStage == 3 {
            guard let controller = appDelegate.networkConnectionWindowController,
                  controller.validationMessage.stringValue == "The network server could not be reached." else { return }
            do {
                let recent = try RecentServersStore(fileURL: recentURL).load()
                guard recent.count == 1 else {
                    fail("The failed mount was incorrectly recorded as a recent server.", timer: timer)
                    return
                }
            } catch {
                fail("Could not verify recent servers after failed mount: \(error.localizedDescription)", timer: timer)
                return
            }
            controller.cancelButton.performClick(nil)
            networkVolumeSmokeStage = 4
            return
        }

        if networkVolumeSmokeStage == 4 {
            guard appDelegate.networkConnectionWindowController == nil else { return }
            appDelegate.networkVolumeMountOperation = { address, allowUserInteraction in
                try await NetworkVolumeMounter().mount(address, allowUserInteraction: allowUserInteraction)
            }
            appDelegate.activePane.goToLocation(.local(leftPath))
            networkVolumeSmokeStage = 5
            return
        }

        if networkVolumeSmokeStage == 5 {
            guard appDelegate.activePane.navigation.location.localStandardizedURL == leftPath.standardizedFileURL else { return }
            guard !appDelegate.commandDispatcher.isAvailable("net.disconnect") else {
                fail("Disconnect Network Volume was enabled after returning to a local non-network volume.", timer: timer)
                return
            }
            didCompleteNetworkVolumeSmoke = true
            print("SMOKE PHASE PASS: connect-to-server")
            fflush(stdout)
        }
    }
}
@MainActor
private func runSFTPPasswordConnectionSmoke() throws {
    let profile = RemoteConnectionProfile(id: "sftp-password-smoke", host: "example.test", port: 2222,
                                          username: "smoke-user", protocolKind: .sftp,
                                          sftpAuthentication: .password)
    let credentials = SmokeInjectedCredentialStore(password: "injected-smoke-password")
    let controller = RemoteConnectionWindowController(profiles: [profile], credentialStore: credentials,
                                                      selectedProfileID: profile.id)
    var connected: (RemoteConnectionProfile, String?, Bool)?
    controller.onConnect = { connected = ($0, $1, $2) }
    controller.showWindow(nil)
    guard let window = controller.window, let content = controller.window?.contentView else {
        throw smokeError("SFTP connection window was not created.")
    }
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    func findView(_ identifier: String, in root: NSView) -> NSView? {
        if root.accessibilityIdentifier() == identifier { return root }
        for child in root.subviews {
            if let found = findView(identifier, in: child) { return found }
        }
        return nil
    }
    func findButton(_ title: String, in root: NSView) -> NSButton? {
        if let button = root as? NSButton, button.title == title { return button }
        for child in root.subviews {
            if let found = findButton(title, in: child) { return found }
        }
        return nil
    }
    guard let protocolPicker = findView("remote-protocol-picker", in: content) as? NSPopUpButton,
          let authPicker = findView("remote-sftp-authentication", in: content) as? NSPopUpButton else {
        throw smokeError("SFTP protocol or authentication selectors are unavailable.")
    }
    protocolPicker.selectItem(at: 1)
    _ = protocolPicker.sendAction(protocolPicker.action, to: protocolPicker.target)
    authPicker.selectItem(at: 1)
    _ = authPicker.sendAction(authPicker.action, to: authPicker.target)
    func containsText(_ text: String, in root: NSView) -> Bool {
        if let field = root as? NSTextField, field.stringValue.contains(text) { return true }
        return root.subviews.contains { containsText(text, in: $0) }
    }
    guard let password = findView("remote-password", in: content) as? NSSecureTextField,
          let validation = findView("remote-validation", in: content) as? NSTextField,
          let connect = findButton("Connect", in: content) else {
        throw smokeError("SFTP connection controls are unavailable.")
    }
    let passwordLoadDeadline = Date().addingTimeInterval(5)
    while password.stringValue != "injected-smoke-password" && Date() < passwordLoadDeadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    guard password.stringValue == "injected-smoke-password", password.isEnabled else {
        throw smokeError("SFTP password was not loaded from the injected credential store.")
    }
    password.stringValue = ""
    connect.performClick(nil)
    guard validation.stringValue.contains("password") else {
        throw smokeError("SFTP password validation was not presented inline.")
    }
    password.stringValue = "one-time-smoke-password"
    guard let remember = findView("remote-remember-password", in: content) as? NSButton else {
        throw smokeError("The optional Keychain remember control is unavailable.")
    }
    remember.state = .on
    connect.performClick(nil)
    guard let connected, connected.0.sftpAuthentication == .password,
          connected.1 == "one-time-smoke-password", connected.2 else {
        throw smokeError("SFTP password settings did not reach the injected callback.")
    }
    let scanned = SSHScannedHostKey(host: profile.host, port: profile.port,
                                    line: "[example.test]:2222 ssh-ed25519 AAAA",
                                    fingerprint: "SHA256:smoke-fingerprint")
    var trusted: Bool?
    Task { trusted = await controller.confirmHostKey(scanned) }
    RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    guard let sheet = window.attachedSheet, let sheetContent = sheet.contentView,
          let trustButton = findButton("Trust and Connect", in: sheetContent) else {
        throw smokeError("The host-key confirmation sheet was not shown.")
    }
    guard containsText("SHA256:smoke-fingerprint", in: sheetContent) else {
        throw smokeError("The host-key confirmation did not display the injected fingerprint.")
    }
    trustButton.performClick(nil)
    let deadline = Date().addingTimeInterval(2)
    while trusted == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    guard trusted == true else { throw smokeError("Trust and Connect did not accept the sheet response.") }
    controller.close()
}

func smokeError(_ message: String) -> NSError {
    NSError(domain: "WscommanderAppSmoke", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
}

@MainActor
func waitForSmokeCondition(_ message: String, seconds: TimeInterval = 10, _ condition: () -> Bool) throws {
    let deadline = Date().addingTimeInterval(seconds)
    while !condition(), Date() < deadline {
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
    guard condition() else { throw smokeError(message) }
}

private struct SlowSmokeDirectoryListing: DirectoryListing {
    var error: POSIXError.Code? = nil

    func list(_ directory: URL) async throws -> [FileEntry] {
        try await Task.sleep(for: .seconds(1))
        if let error { throw POSIXError(error) }
        return try await LocalDirectoryListing().list(directory)
    }
}

@MainActor
private func runBackgroundListingStatusSmoke(home: URL) throws {
    let folder = home.appendingPathComponent("background-listing", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    try Data("initial".utf8).write(to: folder.appendingPathComponent("initial.txt"))
    let remote = RemotePaneLocationProvider(profiles: [])
    let pane = PaneViewController(paneID: "background-listing", tabLocations: [.local(folder)],
                                  activeTabIndex: 0, sort: .nameAscending, showHidden: false, recents: [],
                                  router: PaneLocationRouter(remote: remote))
    _ = pane.view
    try waitForSmokeCondition("The initial background refresh fixture did not finish listing.") {
        pane.listingSnapshot.generation > 0 && !pane.isListingInProgress
    }
    _ = pane.selectEntries(named: ["initial.txt"])
    let generation = pane.listingSnapshot.generation
    pane.router = PaneLocationRouter(local: LocalPaneLocationProvider(listing: SlowSmokeDirectoryListing()), remote: remote)
    try Data("external".utf8).write(to: folder.appendingPathComponent("external.txt"))

    try waitForSmokeCondition("The background listing did not start after an external change.") {
        pane.isListingInProgress
    }
    guard pane.currentStatusText.hasPrefix("Selected"),
          pane.currentStatusText.contains("1 of 1 files") else {
        throw smokeError("A background listing replaced the selection summary: \(pane.currentStatusText)")
    }
    try waitForSmokeCondition("The background listing did not update the selection summary.") {
        pane.listingSnapshot.generation > generation && !pane.isListingInProgress
            && pane.currentStatusText.contains("1 of 2 files")
    }

    pane.router = PaneLocationRouter(local: LocalPaneLocationProvider(listing: SlowSmokeDirectoryListing(error: .EACCES)),
                                     remote: remote)
    try Data("denied".utf8).write(to: folder.appendingPathComponent("denied.txt"))
    try waitForSmokeCondition("A background listing failure did not show its permission error.") {
        !pane.isListingInProgress && pane.currentStatusText.contains(POSIXError(.EACCES).localizedDescription)
    }
    let permissionError = pane.currentStatusText
    pane.router = PaneLocationRouter(local: LocalPaneLocationProvider(listing: SlowSmokeDirectoryListing()), remote: remote)
    try Data("restored".utf8).write(to: folder.appendingPathComponent("restored.txt"))
    try waitForSmokeCondition("The background retry after a permission error did not start.") { pane.isListingInProgress }
    pane.updateStatus()
    guard pane.currentStatusText == permissionError else {
        throw smokeError("The background retry hid the last listing error: \(pane.currentStatusText)")
    }
    try waitForSmokeCondition("A successful background retry did not clear the permission error.") {
        !pane.isListingInProgress && pane.currentStatusText.contains("1 of 4 files")
    }
    print("SMOKE ASSERT PASS: background listings preserve selection counts and permission errors until the next result")
}

/// Persists a workspace whose left tab points at a directory that is deleted before restore; the
/// restored pane must land on the nearest surviving ancestor, while ordinary navigation to a missing
/// folder must keep the pane where it was.
@MainActor
private func runPaneRestoreFallbackSmoke(home: URL) throws {
    let root = home.appendingPathComponent("restore-fallback-smoke", isDirectory: true)
    let kept = root.appendingPathComponent("kept", isDirectory: true)
    let removed = kept.appendingPathComponent("removed", isDirectory: true)
    try FileManager.default.createDirectory(at: removed, withIntermediateDirectories: true)
    try Data("survivor".utf8).write(to: kept.appendingPathComponent("survivor.txt"))
    defer { try? FileManager.default.removeItem(at: root) }
    let store = WorkspaceStore(fileURL: root.appendingPathComponent("workspace.json"))
    try WorkspacePersistenceCoordinator(store: store).flush(snapshot: WorkspaceSnapshot(state: WorkspaceState(
        leftLocation: .local(removed), rightLocation: .local(kept)
    )))
    try FileManager.default.removeItem(at: removed)

    let restored = try WorkspacePersistenceCoordinator(store: store).restore(defaultLocation: .local(home))
    guard restored.leftTabLocations == [.local(removed)] else {
        throw smokeError("Restore fallback smoke did not reload the saved missing location.")
    }
    let pane = PaneViewController(
        paneID: "restore-fallback-smoke", tabLocations: restored.leftTabLocations,
        activeTabIndex: restored.leftActiveTabIndex, sort: restored.leftSort, showHidden: false, recents: [],
        router: PaneLocationRouter(remote: RemotePaneLocationProvider(profiles: []))
    )
    _ = pane.view
    let expected = PaneLocation.local(kept.standardizedFileURL)
    try waitForSmokeCondition("A restored pane whose saved folder was deleted did not fall back to its nearest ancestor: location=\(pane.navigation.location.displayString), status=\(pane.currentStatusText).") {
        pane.navigation.location == expected && pane.listingSnapshot.generation > 0 && !pane.isListingInProgress
            && pane.listingSnapshot.entries.contains { $0.name == "survivor.txt" }
    }
    try waitForSmokeCondition("The restore fallback did not explain the unavailable saved location: \(pane.currentStatusText).") {
        pane.currentStatusText.contains(removed.path)
    }

    let generation = pane.listingSnapshot.generation
    let missing = kept.appendingPathComponent("never-existed", isDirectory: true)
    pane.goToLocation(.local(missing))
    try waitForSmokeCondition("Ordinary navigation to a missing folder did not finish.") {
        !pane.isListingInProgress && pane.currentStatusText.contains(missing.path)
    }
    guard pane.navigation.location == expected, pane.listingSnapshot.generation == generation else {
        throw smokeError("Ordinary navigation failure moved the pane instead of keeping its location.")
    }
    try runPaneRestoreEligibilitySmoke(root: root, kept: kept)
}

/// Restore fallback only applies to genuinely missing locations and is tracked per restored tab.
@MainActor
private func runPaneRestoreEligibilitySmoke(root: URL, kept: URL) throws {
    func makePane(_ id: String, _ locations: [PaneLocation]) -> PaneViewController {
        let pane = PaneViewController(
            paneID: id, tabLocations: locations, activeTabIndex: 0, sort: .nameAscending, showHidden: false,
            recents: [], router: PaneLocationRouter(remote: RemotePaneLocationProvider(profiles: []))
        )
        _ = pane.view
        return pane
    }
    func settle(_ pane: PaneViewController, _ message: String) throws {
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
        try waitForSmokeCondition(message) { !pane.isListingInProgress }
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.2))
        try waitForSmokeCondition(message) { !pane.isListingInProgress }
    }
    let expectedKept = PaneLocation.local(kept.standardizedFileURL)

    // An existing but unreadable saved folder keeps its location and reports the error.
    let locked = root.appendingPathComponent("locked", isDirectory: true)
    try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
    let lockedPane = makePane("restore-locked-smoke", [.local(locked)])
    try settle(lockedPane, "The unreadable restored folder did not finish loading.")
    // A volume-capacity update arriving after the error recomposes the status; it must keep the listing error.
    lockedPane.updateStatus()
    guard lockedPane.navigation.location == .local(locked), lockedPane.currentStatusText.contains(locked.path) else {
        throw smokeError("An unreadable but existing restored folder moved the pane: location=\(lockedPane.navigation.location.displayString), status=\(lockedPane.currentStatusText).")
    }

    // Navigating tab A to tab B's folder and refreshing after B is deleted is ordinary navigation.
    let tabA = root.appendingPathComponent("tab-a", isDirectory: true)
    let tabB = root.appendingPathComponent("tab-b", isDirectory: true)
    try FileManager.default.createDirectory(at: tabA, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: tabB, withIntermediateDirectories: true)
    let navigatedPane = makePane("restore-navigated-smoke", [.local(tabA), .local(tabB)])
    try settle(navigatedPane, "The restored tab A did not load.")
    navigatedPane.goToLocation(.local(tabB))
    try waitForSmokeCondition("Tab A did not navigate to tab B's folder.") {
        navigatedPane.navigation.location == .local(tabB.standardizedFileURL) && !navigatedPane.isListingInProgress
    }
    try FileManager.default.removeItem(at: tabB)
    navigatedPane.refresh()
    try settle(navigatedPane, "Refreshing a deleted navigated folder did not finish.")
    guard navigatedPane.navigation.location == .local(tabB.standardizedFileURL) else {
        throw smokeError("Refreshing a deleted folder after ordinary navigation used restore fallback: location=\(navigatedPane.navigation.location.displayString).")
    }

    // Two restored tabs sharing a missing folder each fall back on their own first load.
    let shared = kept.appendingPathComponent("shared-missing", isDirectory: true)
    let sharedPane = makePane("restore-shared-smoke", [.local(shared), .local(shared)])
    try waitForSmokeCondition("The first restored tab with a missing folder did not fall back.") {
        sharedPane.navigation.location == expectedKept && !sharedPane.isListingInProgress
    }
    sharedPane.selectNextTab()
    try waitForSmokeCondition("The second restored tab sharing a missing folder did not fall back: location=\(sharedPane.navigation.location.displayString), status=\(sharedPane.currentStatusText).") {
        sharedPane.tabs.activeIndex == 1 && sharedPane.navigation.location == expectedKept && !sharedPane.isListingInProgress
    }
    print("SMOKE_RESTORE_FALLBACK permission-denied=kept navigated-refresh=kept shared-tabs=fallback")
}

/// Verifies that triggering update termination from inside a `@MainActor` Swift `Task` schedules
/// termination on `RunLoop.main` rather than blocking `DispatchQueue.main`, allowing nested
/// `.terminateLater` `MainActor` cleanup tasks to run without deadlocking.
@MainActor
private func verifyUpdateRelaunchDoesNotDeadlockMainActor(appDelegate: AppDelegate) throws {
    let originalHandler = appDelegate.terminateApplicationHandler
    defer { appDelegate.terminateApplicationHandler = originalHandler }

    var invoked = false
    var drainedInsideHandler = false
    appDelegate.terminateApplicationHandler = {
        invoked = true
        var drained = false
        Task { @MainActor in
            drained = true
        }
        let deadline = Date().addingTimeInterval(2)
        while !drained, Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        drainedInsideHandler = drained
    }

    Task { @MainActor in
        appDelegate.scheduleApplicationTermination()
    }
    try waitForSmokeCondition("Scheduled update termination did not invoke the handler.") { invoked }
    guard drainedInsideHandler else {
        throw smokeError("Update termination deadlocked MainActor while draining nested shutdown tasks.")
    }
    print("SMOKE ASSERT PASS: scheduled update termination drains MainActor tasks without deadlocking")
}

/// Verifies that the quit path writes the current workspace synchronously.
@MainActor
private func verifyWorkspacePersistenceOnQuit(appDelegate: AppDelegate, store: WorkspaceStore,
                                              defaultLocation: PaneLocation) throws {
    guard let leftPane = appDelegate.leftPane else { throw smokeError("Quit flush check could not access the left pane.") }
    let before = try store.load(defaultLocation: defaultLocation)
    let latest: DirectorySort = before.leftSort == .sizeDescending ? .dateDescending : .sizeDescending
    leftPane.sort = latest
    guard try store.load(defaultLocation: defaultLocation).leftSort != latest else {
        throw smokeError("Quit flush check expected the latest sort to be unsaved before quitting.")
    }
    _ = appDelegate.applicationShouldTerminate(NSApplication.shared)
    guard try store.load(defaultLocation: defaultLocation).leftSort == latest else {
        throw smokeError("Quitting did not flush the latest workspace state.")
    }
    print("SMOKE ASSERT PASS: closing the main window and then quitting flushes the workspace")
}

/// Opens the pane context menu on real rows in Full and Brief modes, checks registry-backed items and
/// validation, the marked-selection rule, the single-file, folder, and mixed-selection menus, the
/// empty-area menu, and invokes Copy Path and Open With.
@MainActor
private func runPaneContextMenuSmoke(appDelegate: AppDelegate, home: URL) throws {
    guard let pane = appDelegate.leftPane, let window = appDelegate.window else {
        throw smokeError("Context menu smoke could not access the left pane.")
    }
    let root = home.appendingPathComponent("context-menu-smoke", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let names = ["alpha.txt", "beta.txt", "gamma.txt"]
    for name in names { try Data(name.utf8).write(to: root.appendingPathComponent(name)) }
    let folderName = "delta-folder"
    try FileManager.default.createDirectory(at: root.appendingPathComponent(folderName, isDirectory: true),
                                            withIntermediateDirectories: true)
    let previousLocation = pane.navigation.location
    let previousMode = pane.viewMode
    if previousMode != .full { pane.setViewMode(.full) }
    pane.goToLocation(.local(root))
    func findView<T: NSView>(_ identifier: String, in view: NSView, as type: T.Type) -> T? {
        if view.accessibilityIdentifier() == identifier, let match = view as? T { return match }
        for child in view.subviews { if let found = findView(identifier, in: child, as: type) { return found } }
        return nil
    }
    guard let content = window.contentView,
          let table = findView("left-pane-table", in: content, as: CommanderTableView.self) else {
        throw smokeError("Context menu smoke could not find the left pane table.")
    }
    func tableNames() -> [String] {
        (0..<table.numberOfRows).compactMap { (table.view(atColumn: 0, row: $0, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue }
    }
    try waitForSmokeCondition("Context menu smoke fixture did not list: \(tableNames()).") {
        pane.navigation.location == .local(root.standardizedFileURL) && !pane.isListingInProgress
            && Set(names + [folderName]).isSubset(of: Set(tableNames()))
    }
    func row(_ name: String) throws -> Int {
        guard let index = tableNames().firstIndex(of: name) else { throw smokeError("Context menu row \(name) is missing.") }
        return index
    }
    func rightClick(_ view: NSView, at point: NSPoint) -> NSMenu? {
        guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: view.convert(point, to: nil),
                                             modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                             clickCount: 1, pressure: 1) else { return nil }
        return view.menu(for: event)
    }
    func commandIDs(_ menu: NSMenu) -> [String] { menu.items.compactMap { $0.representedObject as? String } }
    func item(_ id: String, in menu: NSMenu) -> NSMenuItem? { menu.items.first { ($0.representedObject as? String) == id } }
    func hasOpenWith(_ menu: NSMenu) -> Bool { menu.items.contains { $0.identifier?.rawValue == "pane.context.openWith" } }

    _ = pane.selectEntries(named: ["alpha.txt", "beta.txt"])
    let betaRect = table.rect(ofRow: try row("beta.txt"))
    guard let rowMenu = rightClick(table, at: NSPoint(x: betaRect.midX, y: betaRect.midY)) else {
        throw smokeError("Right-clicking a Full-mode row did not produce a context menu.")
    }
    guard Set(pane.selectedEntries.map(\.name)) == ["alpha.txt", "beta.txt"] else {
        throw smokeError("Right-clicking inside the marked selection changed it: \(pane.selectedEntries.map(\.name)).")
    }
    rowMenu.update()
    // Several entries: View File, Edit, and single-item Rename give way to Batch Rename.
    let multipleCommands = ["pane.open", "view.quickLook", "file.copy", "file.move", "file.batchRename",
                            "file.trash", "archive.pack", "mark.copyPaths", "file.revealFinder", "file.createFolder"]
    guard commandIDs(rowMenu) == multipleCommands else {
        throw smokeError("The multi-file context menu has unexpected commands: \(commandIDs(rowMenu)).")
    }
    guard ["pane.open", "file.copy", "file.batchRename", "file.trash", "mark.copyPaths", "file.revealFinder"].allSatisfy({ item($0, in: rowMenu)?.isEnabled == true }) else {
        throw smokeError("Row context menu items did not validate as enabled for a local selection.")
    }
    guard let openWith = rowMenu.items.first(where: { $0.identifier?.rawValue == "pane.context.openWith" }),
          let openWithMenu = openWith.submenu, openWith.isEnabled, openWithMenu.items.last?.action != nil else {
        throw smokeError("The row context menu has no usable Open With submenu.")
    }
    guard rowMenu.items.contains(where: { $0.identifier?.rawValue == "pane.context.share" }) else {
        throw smokeError("The row context menu has no Share submenu for local items.")
    }

    let pasteboard = NSPasteboard.general
    let savedPasteboard = pasteboard.string(forType: .string)
    defer {
        pasteboard.clearContents()
        if let savedPasteboard { pasteboard.setString(savedPasteboard, forType: .string) }
    }
    guard let copyPathIndex = rowMenu.items.firstIndex(where: { ($0.representedObject as? String) == "mark.copyPaths" }) else {
        throw smokeError("Copy Path is missing from the row context menu.")
    }
    rowMenu.performActionForItem(at: copyPathIndex)
    let copied = Set((pasteboard.string(forType: .string) ?? "").components(separatedBy: "\n"))
    let expectedPaths = Set(["alpha.txt", "beta.txt"].map { root.appendingPathComponent($0).path })
    guard copied == expectedPaths else {
        throw smokeError("Copy Path copied \(copied) instead of \(expectedPaths).")
    }

    if let appIndex = openWithMenu.items.firstIndex(where: { $0.representedObject is URL }),
       let recorder = pane.applicationLauncher as? RecordingApplicationLauncher {
        let appURL = openWithMenu.items[appIndex].representedObject as? URL
        openWithMenu.performActionForItem(at: appIndex)
        guard case .openWithApplication(let urls, let recordedApp)? = recorder.requests.last,
              Set(urls.map(\.lastPathComponent)) == ["alpha.txt", "beta.txt"], recordedApp == appURL else {
            throw smokeError("Open With did not hand the marked selection to the chosen application.")
        }
        print("SMOKE_CONTEXT_MENU open-with applications=\(openWithMenu.items.filter { $0.representedObject is URL }.count)")
    }

    let gammaRect = table.rect(ofRow: try row("gamma.txt"))
    let fileMenu = rightClick(table, at: NSPoint(x: gammaRect.midX, y: gammaRect.midY))
    guard pane.selectedEntries.map(\.name) == ["gamma.txt"], pane.cursorEntry?.name == "gamma.txt" else {
        throw smokeError("Right-clicking an unmarked row did not move the cursor and selection to it: \(pane.selectedEntries.map(\.name)).")
    }
    let singleFileCommands = ["pane.open", "file.inspect", "file.edit", "view.quickLook", "file.copy", "file.move", "file.rename",
                              "file.trash", "archive.pack", "mark.copyPaths", "file.revealFinder", "file.createFolder"]
    guard let fileMenu, commandIDs(fileMenu) == singleFileCommands, hasOpenWith(fileMenu) else {
        throw smokeError("The single-file context menu has unexpected items: \(fileMenu.map(commandIDs) ?? []).")
    }

    let folderRect = table.rect(ofRow: try row(folderName))
    guard let folderMenu = rightClick(table, at: NSPoint(x: folderRect.midX, y: folderRect.midY)),
          pane.selectedEntries.map(\.name) == [folderName] else {
        throw smokeError("Right-clicking a folder row did not select it: \(pane.selectedEntries.map(\.name)).")
    }
    folderMenu.update()
    let folderCommands = ["pane.open", "view.quickLook", "file.copy", "file.move", "file.rename",
                          "file.trash", "archive.pack", "mark.copyPaths", "file.revealFinder", "file.createFolder"]
    guard commandIDs(folderMenu) == folderCommands, !hasOpenWith(folderMenu),
          item("file.rename", in: folderMenu)?.isEnabled == true else {
        throw smokeError("The folder context menu must hide View File, Edit, and Open With: \(commandIDs(folderMenu)).")
    }

    _ = pane.selectEntries(named: ["alpha.txt", folderName])
    let mixedRect = table.rect(ofRow: try row("alpha.txt"))
    guard let mixedMenu = rightClick(table, at: NSPoint(x: mixedRect.midX, y: mixedRect.midY)),
          Set(pane.selectedEntries.map(\.name)) == ["alpha.txt", folderName] else {
        throw smokeError("Right-clicking inside a mixed selection changed it: \(pane.selectedEntries.map(\.name)).")
    }
    mixedMenu.update()
    guard commandIDs(mixedMenu) == multipleCommands, !hasOpenWith(mixedMenu),
          item("file.batchRename", in: mixedMenu)?.isEnabled == true else {
        throw smokeError("The mixed-selection context menu must offer Batch Rename and hide View File, Edit, Open With, and Rename: \(commandIDs(mixedMenu)).")
    }
    // Bulk labels name the item count, and Quick Look's command is labelled by what it does for folders.
    guard let bulkDelete = item("file.trash", in: mixedMenu)?.title, bulkDelete.contains("2"),
          bulkDelete != item("file.trash", in: fileMenu)?.title,
          item("archive.pack", in: mixedMenu)?.title.contains("2") == true,
          item("mark.copyPaths", in: mixedMenu)?.title != item("mark.copyPaths", in: fileMenu)?.title,
          item("view.quickLook", in: folderMenu)?.title != item("view.quickLook", in: fileMenu)?.title,
          item("view.quickLook", in: mixedMenu)?.title == item("view.quickLook", in: folderMenu)?.title else {
        throw smokeError("Selection-aware context menu titles are wrong: \(mixedMenu.items.map(\.title)).")
    }
    // Shortcut labels come from the active keyboard preset, exactly as the main menu shows them.
    func mainMenuItem(_ id: String, in menu: NSMenu?) -> NSMenuItem? {
        for candidate in menu?.items ?? [] {
            if (candidate.representedObject as? String) == id { return candidate }
            if let nested = mainMenuItem(id, in: candidate.submenu) { return nested }
        }
        return nil
    }
    for id in ["view.quickLook", "file.inspect", "file.edit", "file.rename", "file.trash"] {
        guard let main = mainMenuItem(id, in: NSApp.mainMenu), let context = item(id, in: fileMenu),
              context.keyEquivalent == main.keyEquivalent,
              context.keyEquivalentModifierMask == main.keyEquivalentModifierMask else {
            throw smokeError("The context menu shortcut for \(id) does not match the main menu's active binding.")
        }
    }
    guard let mainBatchRename = mainMenuItem("file.batchRename", in: NSApp.mainMenu),
          item("file.batchRename", in: mixedMenu)?.keyEquivalent == mainBatchRename.keyEquivalent,
          item("file.batchRename", in: mixedMenu)?.keyEquivalentModifierMask == mainBatchRename.keyEquivalentModifierMask else {
        throw smokeError("The context menu shortcut for Batch Rename does not match the main menu's active binding.")
    }
    print("SMOKE_CONTEXT_MENU selection-aware single-file=\(commandIDs(fileMenu).count) folder=\(commandIDs(folderMenu).count) mixed=\(commandIDs(mixedMenu).count)")
    // Leave alpha.txt unmarked so the Brief-mode right-click below moves the selection to it.
    _ = pane.selectEntries(named: ["gamma.txt"])

    guard let emptyMenu = pane.contextMenu(forRow: nil) else { throw smokeError("Empty-area context menu was not created.") }
    emptyMenu.update()
    guard commandIDs(emptyMenu) == ["file.createFolder", "file.pasteClipboard", "navigation.refresh", "view.toggleHiddenFiles"],
          item("view.toggleHiddenFiles", in: emptyMenu)?.state == (appDelegate.showHiddenFiles ? .on : .off),
          item("navigation.refresh", in: emptyMenu)?.isEnabled == true else {
        throw smokeError("The empty-area context menu has unexpected items: \(commandIDs(emptyMenu)).")
    }

    pane.setViewMode(.brief)
    guard let collection = findView("pane-left-collection-view", in: content, as: CommanderPaneCollectionView.self) else {
        throw smokeError("Context menu smoke could not find the Brief collection view.")
    }
    try waitForSmokeCondition("The Brief collection view did not lay out its items.") {
        collection.layoutSubtreeIfNeeded()
        return collection.numberOfItems(inSection: 0) >= names.count + 1
    }
    let alphaIndex = IndexPath(item: try row("alpha.txt"), section: 0)
    let alphaFrame = collection.layoutAttributesForItem(at: alphaIndex)?.frame ?? .zero
    guard let briefMenu = rightClick(collection, at: NSPoint(x: alphaFrame.midX, y: alphaFrame.midY)),
          commandIDs(briefMenu).first == "pane.open", pane.selectedEntries.map(\.name) == ["alpha.txt"] else {
        throw smokeError("Right-clicking a Brief-mode item did not select it and show the row context menu.")
    }

    pane.setViewMode(previousMode)
    pane.goToLocation(previousLocation)
    try waitForSmokeCondition("Context menu smoke could not return the pane to its previous location.") {
        pane.navigation.location == previousLocation && !pane.isListingInProgress
    }
    try? FileManager.default.removeItem(at: root)
}

actor SmokeInjectedCredentialStore: RemoteCredentialStore {
    private var storedPassword: String?
    init(password: String?) { storedPassword = password }
    func password(for profileID: String) async throws -> String? { storedPassword }
    func setPassword(_ password: String, for profileID: String) async throws { storedPassword = password }
    func removePassword(for profileID: String) async throws { storedPassword = nil }
}
private extension AppKitSmoke {
    func advanceArchiveSearchSmoke(panes: [PaneViewController], timer: Timer) {
        let fixtureBase = targetPath.appendingPathComponent("archive-search-smoke", isDirectory: true)
        let fixtureRoot = fixtureBase.appendingPathComponent("search", isDirectory: true)
        let source = fixtureBase.appendingPathComponent("source", isDirectory: true)
        let entry = source.appendingPathComponent("archive-smoke-marker.txt")
        let archive = fixtureRoot.appendingPathComponent("archive-search-smoke.zip")
        switch archiveSearchStage {
        case 0:
            do {
                try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
                try FileManager.default.createDirectory(at: fixtureRoot, withIntermediateDirectories: true)
                try Data("archive search smoke".utf8).write(to: entry)
                _ = try ZipArchiveWriter.create(from: [source], at: archive)
            } catch {
                fail("Could not create archive-search smoke fixture: \(error.localizedDescription)", timer: timer)
                return
            }
            panes[1].goToLocation(.local(fixtureRoot))
            archiveSearchStage = 1
        case 1:
            guard panes[1].navigation.location.localStandardizedURL == fixtureRoot.standardizedFileURL else { return }
            panes[1].onActivate?()
            guard let findItem = findMenuItem(title: "Find…", in: application.mainMenu),
                  let action = findItem.action,
                  application.sendAction(action, to: findItem.target, from: findItem) else {
                fail("Could not open Find Files for archive-search smoke.", timer: timer)
                return
            }
            archiveSearchStage = 2
        case 2:
            guard let searchWindow = application.windows.first(where: { $0.title == "Search" && $0.isVisible }),
                  let content = searchWindow.contentView,
                  let query = findView(content, identifier: "search-query-field", as: NSSearchField.self),
                  let archives = findView(content, identifier: "search-archives-checkbox", as: NSButton.self) else { return }
            archives.state = .on
            query.stringValue = "archive-smoke-marker.txt"
            searchWindow.makeFirstResponder(query)
            guard let action = query.action,
                  application.sendAction(action, to: query.target, from: query) else {
                fail("Could not start archive-search smoke.", timer: timer)
                return
            }
            archiveSearchRequestedAt = Date()
            archiveSearchStage = 3
        case 3:
            guard let searchWindow = application.windows.first(where: { $0.title == "Search" && $0.isVisible }),
                  let content = searchWindow.contentView,
                  let results = findView(content, identifier: "search-results-table", as: NSTableView.self),
                  let status = findView(content, identifier: "search-status-label", as: NSTextField.self),
                  let goToFile = findView(content, identifier: "search-go-to-file", as: NSButton.self) else { return }
            guard results.numberOfRows == 1, status.stringValue.contains("Complete results") else {
                if let archiveSearchRequestedAt, Date().timeIntervalSince(archiveSearchRequestedAt) > 10 {
                    fail("Archive search did not return one result; rows=\(results.numberOfRows), status=\(status.stringValue).", timer: timer)
                }
                return
            }
            guard let cell = results.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSTableCellView,
                  cell.textField?.stringValue == "archive-search-smoke.zip!/source/archive-smoke-marker.txt" else {
                fail("Archive search result did not show the archive!/entry path.", timer: timer)
                return
            }
            results.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            goToFile.performClick(nil)
            archiveSearchStage = 4
        case 4:
            guard case let .archive(currentArchive, innerPath) = panes[1].navigation.location,
                  currentArchive.standardizedFileURL == archive.standardizedFileURL,
                  innerPath == "source",
                  panes[1].selectedEntries.contains(where: { $0.name == "archive-smoke-marker.txt" }) else {
                if let archiveSearchRequestedAt, Date().timeIntervalSince(archiveSearchRequestedAt) > 15 {
                    fail("Go to File did not open the archive parent and select its entry.", timer: timer)
                }
                return
            }
            panes[1].goToLocation(.local(targetPath))
            archiveSearchStage = 5
        case 5:
            guard panes[1].navigation.location.localStandardizedURL == targetPath.standardizedFileURL else { return }
            do { try FileManager.default.removeItem(at: fixtureBase) }
            catch {
                fail("Could not remove archive-search smoke fixture: \(error.localizedDescription)", timer: timer)
                return
            }
            panes[0].onActivate?()
            didCompleteArchiveSearchSmoke = true
            print("SMOKE_ARCHIVE_SEARCH_PASS")
        default:
            fail("Archive-search smoke reached an unexpected stage.", timer: timer)
        }
    }

    func runCommanderIntentsSmoke(timer: Timer) {
        guard !appIntentsSmokeStarted else { return }
        appIntentsSmokeStarted = true
        Task { @MainActor in
            do {
                let root = targetPath.appendingPathComponent("commander-intents-smoke", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: root) }
                let opened = root.appendingPathComponent("opened", isDirectory: true)
                let searchRoot = root.appendingPathComponent("search", isDirectory: true)
                let nested = searchRoot.appendingPathComponent("nested", isDirectory: true)
                let cursorOnlyRoot = root.appendingPathComponent("cursor-only", isDirectory: true)
                try FileManager.default.createDirectory(at: opened, withIntermediateDirectories: true)
                try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
                try FileManager.default.createDirectory(at: cursorOnlyRoot, withIntermediateDirectories: true)
                try Data("cursor".utf8).write(to: cursorOnlyRoot.appendingPathComponent("cursor.txt"))
                let alpha = searchRoot.appendingPathComponent("alpha.txt")
                let beta = nested.appendingPathComponent("beta.txt")
                try Data("abc".utf8).write(to: alpha)
                try Data("needle".utf8).write(to: beta)
                @MainActor func waitForLocalFolder(_ pane: PaneViewController, _ folder: URL) async throws {
                    for _ in 0..<200 {
                        if pane.navigation.location.localStandardizedURL == folder.standardizedFileURL,
                           !pane.isListingInProgress { return }
                        try await Task.sleep(for: .milliseconds(50))
                    }
                    throw NSError(domain: "CommanderIntentsSmoke", code: 20, userInfo: [NSLocalizedDescriptionKey: "Pane did not reach the expected intent folder: \(folder.path)"])
                }
                let left = appDelegate.leftPane!
                let right = appDelegate.rightPane!
                let otherLocation = right.navigation.location
                let oldTabCount = left.tabs.navigations.count
                let openIntent = OpenFolderInWscommanderIntent()
                openIntent.folder = AppIntents.IntentFile(fileURL: opened)
                openIntent.targetPane = .left
                openIntent.newTab = false
                _ = try await openIntent.perform()
                try await waitForLocalFolder(left, opened)
                guard left.navigation.location.localStandardizedURL == opened.standardizedFileURL,
                      right.navigation.location == otherLocation else { throw NSError(domain: "CommanderIntentsSmoke", code: 1, userInfo: [NSLocalizedDescriptionKey: "Open Folder changed the wrong pane."]) }
                openIntent.newTab = true
                openIntent.folder = AppIntents.IntentFile(fileURL: searchRoot)
                _ = try await openIntent.perform()
                try await waitForLocalFolder(left, searchRoot)
                guard left.tabs.navigations.count == oldTabCount + 1,
                      left.navigation.location.localStandardizedURL == searchRoot.standardizedFileURL,
                      right.navigation.location == otherLocation else { throw NSError(domain: "CommanderIntentsSmoke", code: 2, userInfo: [NSLocalizedDescriptionKey: "Open Folder in a new tab changed the wrong tab or pane."]) }
                left.onActivate?()
                let reveal = RevealInWscommanderIntent()
                reveal.file = AppIntents.IntentFile(fileURL: alpha)
                _ = try await reveal.perform()
                for _ in 0..<200 {
                    if left.navigation.location.localStandardizedURL == searchRoot.standardizedFileURL,
                       !left.isListingInProgress,
                       left.selectedEntries.contains(where: { $0.name == "alpha.txt" }) { break }
                    try await Task.sleep(for: .milliseconds(50))
                }
                guard left.navigation.location.localStandardizedURL == searchRoot.standardizedFileURL,
                      left.cursorEntry?.name == "alpha.txt",
                      left.selectedEntries.contains(where: { $0.name == "alpha.txt" }) else { throw NSError(domain: "CommanderIntentsSmoke", code: 3, userInfo: [NSLocalizedDescriptionKey: "Reveal did not open the parent and put the cursor on the file."]) }
                let savedLeftPane = appDelegate.leftPane
                appDelegate.leftPane = nil
                var readinessErrors: [String] = []
                do { _ = try await GetCurrentFolderIntent().perform() } catch { readinessErrors.append(error.localizedDescription) }
                do { _ = try await GetSelectedFilesIntent().perform() } catch { readinessErrors.append(error.localizedDescription) }
                appDelegate.leftPane = savedLeftPane
                guard readinessErrors.count == 2, readinessErrors.allSatisfy({ $0.contains("Open a WS Commander window") }) else {
                    throw NSError(domain: "CommanderIntentsSmoke", code: 21, userInfo: [NSLocalizedDescriptionKey: "Pane-returning intents did not report the localized workspace-readiness error: \(readinessErrors)"])
                }
                var current = GetCurrentFolderIntent()
                current.targetPane = .left
                guard let currentResult = try await current.perform().value,
                      currentResult.fileURL?.standardizedFileURL == searchRoot.standardizedFileURL else { throw NSError(domain: "CommanderIntentsSmoke", code: 4, userInfo: [NSLocalizedDescriptionKey: "Get Current Folder returned the wrong URL."]) }
                left.markEntries(named: ["alpha.txt", ".."])
                let selected = GetSelectedFilesIntent()
                selected.targetPane = .left
                guard let selectedResult = try await selected.perform().value,
                      selectedResult.compactMap({ $0.fileURL?.standardizedFileURL }) == [alpha.standardizedFileURL] else { throw NSError(domain: "CommanderIntentsSmoke", code: 5, userInfo: [NSLocalizedDescriptionKey: "Get Selected Files returned an incorrect marked selection."]) }
                left.createTab(at: .local(cursorOnlyRoot))
                try await waitForLocalFolder(left, cursorOnlyRoot)
                left.selectEntries(named: [".."])
                guard let parentResult = try await selected.perform().value, parentResult.isEmpty else { throw NSError(domain: "CommanderIntentsSmoke", code: 17, userInfo: [NSLocalizedDescriptionKey: "Get Selected Files returned the parent navigation entry."]) }
                left.selectEntries(named: ["cursor.txt"])
                guard let cursorResult = try await selected.perform().value,
                      cursorResult.compactMap({ $0.fileURL?.standardizedFileURL }) == [cursorOnlyRoot.appendingPathComponent("cursor.txt").standardizedFileURL] else { throw NSError(domain: "CommanderIntentsSmoke", code: 6, userInfo: [NSLocalizedDescriptionKey: "Get Selected Files did not return the cursor item when nothing was marked."]) }
                let checksum = CalculateChecksumIntent()
                checksum.file = AppIntents.IntentFile(fileURL: alpha)
                checksum.algorithm = .sha256
                let checksumValue = try await checksum.perform().value
                guard checksumValue == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" else { throw NSError(domain: "CommanderIntentsSmoke", code: 7, userInfo: [NSLocalizedDescriptionKey: "Calculate Checksum returned an incorrect SHA-256 vector."]) }
                let find = FindFilesIntent()
                find.folder = AppIntents.IntentFile(fileURL: searchRoot)
                find.namePattern = "*.txt"
                find.containingText = nil
                find.includeSubfolders = true
                find.resultLimit = 200
                guard let foundFiles = try await find.perform().value else { throw NSError(domain: "CommanderIntentsSmoke", code: 16, userInfo: [NSLocalizedDescriptionKey: "Find Files did not return a result value."]) }
                let found = foundFiles.compactMap { $0.fileURL?.standardizedFileURL }
                guard found.count == 2, Set(found) == Set([alpha.standardizedFileURL, beta.standardizedFileURL]) else { throw NSError(domain: "CommanderIntentsSmoke", code: 8, userInfo: [NSLocalizedDescriptionKey: "Find Files returned unexpected fixture matches."]) }
                find.resultLimit = 1
                guard let limited = try await find.perform().value, limited.count == 1 else { throw NSError(domain: "CommanderIntentsSmoke", code: 9, userInfo: [NSLocalizedDescriptionKey: "Find Files ignored its result limit."]) }
                let archiveURL = root.appendingPathComponent("intent-fixture.zip")
                do { _ = try ZipArchiveWriter.create(from: [searchRoot], at: archiveURL) }
                catch { throw NSError(domain: "CommanderIntentsSmoke", code: 10, userInfo: [NSLocalizedDescriptionKey: "Could not build the archive-pane fixture: \(error.localizedDescription)"]) }
                left.goToLocation(.archive(archiveURL: archiveURL, innerPath: ""))
                for _ in 0..<200 {
                    if case .archive = left.navigation.location { break }
                    try await Task.sleep(for: .milliseconds(50))
                }
                guard case .archive = left.navigation.location else { throw NSError(domain: "CommanderIntentsSmoke", code: 13, userInfo: [NSLocalizedDescriptionKey: "The archive fixture did not load into the pane."]) }
                current.targetPane = .left
                do {
                    _ = try await current.perform()
                    throw NSError(domain: "CommanderIntentsSmoke", code: 11, userInfo: [NSLocalizedDescriptionKey: "Get Current Folder accepted an archive pane."])
                } catch let error as NSError where error.domain == "CommanderIntentsSmoke" { throw error }
                catch { guard error.localizedDescription.contains("local folder") else { throw NSError(domain: "CommanderIntentsSmoke", code: 12, userInfo: [NSLocalizedDescriptionKey: "Archive-pane error was not actionable."]) } }
                do {
                    _ = try await selected.perform()
                    throw NSError(domain: "CommanderIntentsSmoke", code: 14, userInfo: [NSLocalizedDescriptionKey: "Get Selected Files accepted an archive pane."])
                } catch let error as NSError where error.domain == "CommanderIntentsSmoke" { throw error }
                catch { guard error.localizedDescription.contains("local folder") else { throw NSError(domain: "CommanderIntentsSmoke", code: 15, userInfo: [NSLocalizedDescriptionKey: "Selected-files archive error was not actionable."]) } }
                while left.tabs.navigations.count > oldTabCount { left.closeTab() }
                left.goToLocation(.local(leftPath))
                right.goToLocation(.local(rightPath))
                try await waitForLocalFolder(left, leftPath)
                try await waitForLocalFolder(right, rightPath)
                appIntentsSmokeCompleted = true
                print("SMOKE_APP_INTENTS_PASS")
            } catch {
                fail("App Intents smoke failed: \(error.localizedDescription)", timer: timer)
            }
        }
    }

    private func runHelpSystemSmoke() throws {
        guard let helpMenu = NSApplication.shared.helpMenu else {
            throw smokeFailure("NSApp.helpMenu was not installed.")
        }
        let itemIDs = helpMenu.items.compactMap { $0.representedObject as? String }
        let expectedIDs = [
            "help.open", "help.keyboardShortcuts",
            "help.onlineDocs", "help.mcpGuide", "help.reportIssue", "help.releaseNotes"
        ]
        guard itemIDs == expectedIDs else {
            throw smokeFailure("Help menu commands mismatch: \(itemIDs)")
        }
        guard let onlineIndex = helpMenu.items.firstIndex(where: { ($0.representedObject as? String) == "help.onlineDocs" }),
              onlineIndex > 0, helpMenu.items[onlineIndex - 1].isSeparatorItem else {
            throw smokeFailure("Help menu is missing the separator before online documentation links.")
        }

        var openedURLs: [URL] = []
        appDelegate.externalURLOpener = { url in openedURLs.append(url) }
        defer { appDelegate.externalURLOpener = { NSWorkspace.shared.open($0) } }

        guard appDelegate.commandDispatcher.invoke("help.open"),
              let helpController = appDelegate.helpWindowController,
              let helpWindow = helpController.window,
              helpWindow.isVisible else {
            throw smokeFailure("Invoking help.open did not present HelpWindowController.")
        }

        helpController.selectTopic(.automationMcp)
        guard helpController.selectedTopicID == .automationMcp,
              helpController.renderedPlainText.contains("wsc mcp") else {
            throw smokeFailure("HelpWindowController did not render CLI & MCP content for .automationMcp.")
        }

        helpController.applySearchQuery("Direct Copy")
        guard helpController.visibleTopicIDs.contains(.transfersQueue) else {
            throw smokeFailure("Help search for 'Direct Copy' did not match .transfersQueue: \(helpController.visibleTopicIDs)")
        }

        guard appDelegate.commandDispatcher.invoke("help.keyboardShortcuts"),
              helpController.selectedTopicID == .keyboardShortcuts else {
            throw smokeFailure("Invoking help.keyboardShortcuts did not select .keyboardShortcuts.")
        }
        let shortcutsText = helpController.renderedPlainText
        guard shortcutsText.contains("F5"), shortcutsText.contains("F3") else {
            throw smokeFailure("Dynamic Keyboard Shortcuts view did not render expected live F3/F5 bindings.")
        }

        helpController.applySearchQuery("Batch Rename")
        guard helpController.visibleTopicIDs.contains(.keyboardShortcuts) else {
            throw smokeFailure("Searching 'Batch Rename' did not keep .keyboardShortcuts visible.")
        }
        helpController.applySearchQuery("")

        for (commandID, expectedURL) in [
            ("help.onlineDocs", HelpLinks.documentationURL),
            ("help.mcpGuide", HelpLinks.mcpGuideURL),
            ("help.reportIssue", HelpLinks.reportIssueURL),
            ("help.releaseNotes", HelpLinks.releasesURL)
        ] {
            guard appDelegate.commandDispatcher.invoke(commandID) else {
                throw smokeFailure("Could not invoke \(commandID).")
            }
            guard openedURLs.last == expectedURL else {
                throw smokeFailure("\(commandID) opened \(String(describing: openedURLs.last)) instead of \(expectedURL).")
            }
        }

        appDelegate.showSettings()
        guard let settingsController = appDelegate.settingsWindowController,
              let settingsWindow = settingsController.window,
              let settingsContent = settingsWindow.contentView,
              let settingsHelpButton = findView(settingsContent, identifier: "settings-help-button", as: NSButton.self) else {
            throw smokeFailure("Settings contextual ? help button was not found.")
        }
        settingsHelpButton.performClick(nil)
        guard helpController.selectedTopicID == .gettingStarted else {
            throw smokeFailure("Clicking Settings contextual ? on initial General tab selected \(String(describing: helpController.selectedTopicID)).")
        }
        settingsWindow.close()

        try runHelpSearchSmoke(helpController: helpController, helpWindow: helpWindow)
        helpWindow.close()
        print("SMOKE_HELP_SYSTEM_PASS")
    }

    /// ⌘F, inline match highlighting, the match counter, Next/Previous navigation, and section deep links.
    private func runHelpSearchSmoke(helpController: HelpWindowController, helpWindow: NSWindow) throws {
        guard let content = helpWindow.contentView,
              let searchField = findView(content, identifier: "help-search-field", as: NSSearchField.self),
              let topicsTable = findView(content, identifier: "help-topics-table", as: NSTableView.self),
              let contentText = findView(content, identifier: "help-content-text", as: NSTextView.self),
              let matchLabel = findView(content, identifier: "help-match-count-label", as: NSTextField.self),
              let previousButton = findView(content, identifier: "help-previous-match-button", as: NSButton.self),
              let nextButton = findView(content, identifier: "help-next-match-button", as: NSButton.self),
              let storage = contentText.textStorage,
              let layoutManager = contentText.layoutManager, let textContainer = contentText.textContainer else {
            throw smokeFailure("Help window is missing its search field, topic text, match counter, or match navigation buttons.")
        }
        func isVisible(_ range: NSRange) -> Bool {
            let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
                .offsetBy(dx: contentText.textContainerOrigin.x, dy: contentText.textContainerOrigin.y)
            return contentText.visibleRect.intersects(rect)
        }
        // The smoke app is not frontmost, so it has no key window and NSApp would offer a key press to
        // the main menu only. Deliver it the way NSApp does to a key window: as a key equivalent first,
        // then as a key-down event. Returns whether the window claimed it as a key equivalent.
        @discardableResult
        func sendKey(_ keyCode: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []) -> Bool {
            let event = functionMenuEvent(characters, keyCode: keyCode, modifiers: modifiers, window: helpWindow)
            if helpWindow.performKeyEquivalent(with: event) { return true }
            helpWindow.sendEvent(event)
            return false
        }
        func background(at range: NSRange) -> NSColor? {
            storage.attribute(.backgroundColor, at: range.location, effectiveRange: nil) as? NSColor
        }

        // With no query there is nothing to step through.
        helpController.applySearchQuery("")
        guard helpController.matchCount == 0, matchLabel.stringValue.isEmpty,
              !previousButton.isEnabled, !nextButton.isEnabled else {
            throw smokeFailure("Help match controls were active without a search query: '\(matchLabel.stringValue)'.")
        }
        for (control, name) in [(matchLabel as NSView, "match counter"), (previousButton, "Previous match"), (nextButton, "Next match")] {
            guard !(control.accessibilityLabel() ?? "").isEmpty else {
                throw smokeFailure("Help \(name) control has no accessibility label.")
            }
        }

        // ⌘F focuses the Help search field and selects its text. The window claims it as a key
        // equivalent, which is what keeps the main menu's Find Files (also ⌘F) from running.
        helpWindow.makeKeyAndOrderFront(nil)
        helpController.applySearchQuery("regular")
        guard helpWindow.makeFirstResponder(topicsTable), helpWindow.firstResponder === topicsTable else {
            throw smokeFailure("Could not move Help focus to the topics table before pressing Cmd+F.")
        }
        guard sendKey(3, "f", [.command]) else {
            throw smokeFailure("The Help window did not claim Cmd+F as a key equivalent, so the main menu would open Find Files.")
        }
        guard let editor = searchField.currentEditor(), helpWindow.firstResponder === editor,
              editor.selectedRange == NSRange(location: 0, length: ("regular" as NSString).length) else {
            throw smokeFailure("Cmd+F in the Help window did not focus the search field with its text selected: first responder \(String(describing: helpWindow.firstResponder)).")
        }

        // Every occurrence is highlighted, the first one in the best-matching section is active, and the counter says so.
        helpController.selectTopic(.searchUtilities)
        let expected = HelpCatalog.matchRanges(in: helpController.renderedPlainText, query: "regular")
        guard expected.count >= 2, helpController.matchCount == expected.count,
              helpController.matchCounterText == "1 / \(expected.count)", matchLabel.stringValue == helpController.matchCounterText,
              helpController.activeMatchRange == expected[0], previousButton.isEnabled, nextButton.isEnabled else {
            throw smokeFailure("Help search for 'regular' showed '\(helpController.matchCounterText)' for \(expected.count) expected matches.")
        }
        guard expected.allSatisfy({ background(at: $0) != nil }),
              background(at: expected[0]) == NSColor.findHighlightColor,
              expected.dropFirst().allSatisfy({ background(at: $0) != NSColor.findHighlightColor }) else {
            throw smokeFailure("Help search did not highlight every match with exactly one active match.")
        }
        guard helpWindow.firstResponder === searchField.currentEditor() else {
            throw smokeFailure("Selecting a Help topic moved focus out of the search field.")
        }

        // Return / Cmd+G go forward and wrap; Shift+Return / Shift+Cmd+G go back; the buttons do the same.
        let steps: [(String, () -> Void, Int)] = [
            ("Return", { sendKey(36, "\r") }, 1),
            ("Shift+Return", { sendKey(36, "\r", [.shift]) }, -1),
            ("Cmd+G", { sendKey(5, "g", [.command]) }, 1),
            ("Shift+Cmd+G", { sendKey(5, "G", [.command, .shift]) }, -1),
            ("Next match button", { nextButton.performClick(nil) }, 1),
            ("Previous match button", { previousButton.performClick(nil) }, -1),
            ("Previous match button (wrap)", { previousButton.performClick(nil) }, -1),
            ("Down Arrow", { sendKey(125, "\u{F701}", [.numericPad, .function]) }, 1)
        ]
        var active = 0
        for (name, press, offset) in steps {
            press()
            active = (active + offset + expected.count) % expected.count
            guard helpController.matchCounterText == "\(active + 1) / \(expected.count)",
                  helpController.activeMatchRange == expected[active],
                  background(at: expected[active]) == NSColor.findHighlightColor,
                  expected.indices.filter({ background(at: expected[$0]) == NSColor.findHighlightColor }) == [active] else {
                throw smokeFailure("\(name) in Help search left the counter at '\(helpController.matchCounterText)' instead of '\(active + 1) / \(expected.count)'.")
            }
            guard isVisible(expected[active]) else {
                throw smokeFailure("\(name) in Help search did not scroll the active match into view.")
            }
        }

        // A search result opens at the section that matched, not at the first occurrence in the title.
        helpController.applySearchQuery("Direct Copy")
        helpController.selectTopic(.transfersQueue)
        guard let result = HelpCatalog.search(query: "Direct Copy").first(where: { $0.topic.id == .transfersQueue }),
              let sectionAnchor = result.matchedSectionAnchor, let heading = result.matchedSnippet,
              let activeRange = helpController.activeMatchRange else {
            throw smokeFailure("Help search for 'Direct Copy' reported no matching section in .transfersQueue.")
        }
        let headingRange = (helpController.renderedPlainText as NSString).range(of: heading)
        guard headingRange.location != NSNotFound, activeRange.location >= headingRange.location,
              helpController.matchCounterText.hasSuffix(" / \(helpController.matchCount)"),
              helpController.isSectionHeadingVisible(sectionAnchor) else {
            throw smokeFailure("Help search for 'Direct Copy' did not start at the '\(heading)' section.")
        }

        // A query that occurs only in a topic's keywords selects the topic and reports no matches in its text.
        helpController.applySearchQuery("hotkeys")
        guard helpController.selectedTopicID == .keyboardShortcuts, helpController.matchCount == 0,
              !matchLabel.stringValue.isEmpty, !matchLabel.stringValue.contains("/"),
              !previousButton.isEnabled, !nextButton.isEnabled else {
            throw smokeFailure("Help search with no in-topic match showed '\(matchLabel.stringValue)'.")
        }

        // A query that matches no topic shows the empty message without highlighting words in it.
        helpController.applySearchQuery("zzzznonexistent12345")
        guard helpController.visibleTopicIDs.isEmpty, helpController.matchCount == 0, !nextButton.isEnabled,
              !matchLabel.stringValue.isEmpty, !matchLabel.stringValue.contains("/") else {
            throw smokeFailure("Help search with no matching topic showed '\(matchLabel.stringValue)' with \(helpController.matchCount) matches.")
        }

        // Deep link to a section: the last heading of a long topic scrolls into view in a small window.
        helpController.applySearchQuery("")
        let originalFrame = helpWindow.frame
        helpWindow.setContentSize(helpWindow.minSize)
        defer { helpWindow.setFrame(originalFrame, display: true) }
        guard let lastSection = HelpCatalog.topic(for: .navigationSelection).sections.last else {
            throw smokeFailure("The navigation Help topic has no sections.")
        }
        helpController.selectTopic(.navigationSelection, sectionAnchor: lastSection.anchor)
        guard helpController.selectedTopicID == .navigationSelection,
              helpController.isSectionHeadingVisible(lastSection.anchor), contentText.visibleRect.minY > 0 else {
            throw smokeFailure("Help deep link to '\(lastSection.heading)' did not scroll to the section heading.")
        }
        helpController.selectTopic(.navigationSelection)
        guard contentText.visibleRect.minY < 1 else {
            throw smokeFailure("Selecting a Help topic without a section did not return to the top of the topic.")
        }
        helpController.selectTopic(.navigationSelection, sectionAnchor: "no-such-section")
        guard helpController.selectedTopicID == .navigationSelection, contentText.visibleRect.minY < 1 else {
            throw smokeFailure("An unknown Help section anchor moved the topic away from its top.")
        }

        // The contextual ? of Batch Rename opens its own section.
        appDelegate.showHelp(topic: HelpSectionLink.batchRename.topic, sectionAnchor: HelpSectionLink.batchRename.sectionAnchor)
        guard helpController.selectedTopicID == .searchUtilities,
              helpController.isSectionHeadingVisible(HelpSectionLink.batchRename.sectionAnchor) else {
            throw smokeFailure("Contextual help for Batch Rename did not show its section heading.")
        }

        // Esc clears the query first and closes the window on the second press.
        helpController.applySearchQuery("regular")
        helpController.cancelOperation(nil)
        guard helpWindow.isVisible, searchField.stringValue.isEmpty, helpController.matchCount == 0, matchLabel.stringValue.isEmpty else {
            throw smokeFailure("The first Esc in Help did not clear the search query and its highlights.")
        }
        helpController.cancelOperation(nil)
        guard !helpWindow.isVisible else {
            throw smokeFailure("The second Esc in Help did not close the window.")
        }
        print("SMOKE ASSERT PASS: Help Cmd+F, match highlighting, counter, Next/Previous navigation, and section deep links.")
    }
}

@MainActor
private func runExternalArchiverPaneSmoke(home: URL) throws {
    let smokeRoot = home.appendingPathComponent("external-archiver-smoke", isDirectory: true)
    try FileManager.default.createDirectory(at: smokeRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: smokeRoot) }
    let executable = smokeRoot.appendingPathComponent("fake-archiver")
    let script = #"""
#!/bin/sh
if [ "$1" = "list" ]; then
  printf '%s' '{"lsarContents":[{"XADFileName":"nested","XADIsDirectory":true},{"XADFileName":"nested/archive payload.txt","XADFileSize":22}]}'
  exit 0
fi
shift
destination="$1"
shift
archive="$1"
shift
if [ "$1" = "--" ]; then shift; fi
for name in "$@"; do
  mkdir -p "$destination/$(dirname "$name")"
  printf 'smoke fake archive bytes' > "$destination/$name"
done
"""#
    try Data(script.utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    let archiveURL = smokeRoot.appendingPathComponent("fixture.smokearc")
    try Data("fake archive".utf8).write(to: archiveURL)

    let appSupport = home.appendingPathComponent("Library/Application Support/Wscommander", isDirectory: true)
    let store = ExternalArchiverStore(url: appSupport.appendingPathComponent("archivers.json"))
    let definition = ExternalArchiverDefinition(
        id: "smoke-fake-archiver", displayName: "Smoke fake archiver", extensions: ["smokearc"],
        executable: executable.path,
        templates: .init(list: ["list", "{archive}"],
                         extractAll: ["extract", "{destination}", "{archive}", "--", "{entries}"],
                         extractEntries: ["extract", "{destination}", "{archive}", "--", "{entries}"]),
        listParser: .init(kind: .lsarJSON)
    )
    try store.save([definition])
    let loaded = try store.load()
    let registry = ArchiveBackendRegistry(definitions: loaded.definitions)
    let remote = RemotePaneLocationProvider(profiles: [])
    let router = PaneLocationRouter(
        archive: ArchivePaneLocationProvider(cache: ArchiveDirectoryCache(backendRegistry: registry)),
        remote: remote
    )
    let sourcePane = PaneViewController(
        paneID: "external-archive-smoke-source", tabLocations: [.local(smokeRoot)],
        activeTabIndex: 0, sort: .nameAscending, showHidden: false, recents: [], router: router
    )
    let destination = smokeRoot.appendingPathComponent("other-pane", isDirectory: true)
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
    let destinationPane = PaneViewController(
        paneID: "external-archive-smoke-destination", tabLocations: [.local(destination)],
        activeTabIndex: 0, sort: .nameAscending, showHidden: false, recents: [], router: router
    )
    _ = sourcePane.view
    _ = destinationPane.view

    func waitUntil(_ condition: () -> Bool, _ message: String) throws {
        let deadline = Date().addingTimeInterval(8)
        while !condition(), Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        guard condition() else { throw smokeError(message) }
    }
    func open(_ location: PaneLocation, in pane: PaneViewController) throws {
        let generation = pane.listingSnapshot.generation
        pane.goToLocation(location)
        try waitUntil({
            pane.listingSnapshot.location == location
                && pane.listingSnapshot.generation > generation
                && !pane.isListingInProgress
        }, "The external archive pane did not finish navigation to \(location.displayString).")
    }

    try open(.archive(archiveURL: archiveURL, innerPath: ""), in: sourcePane)
    guard let nested = sourcePane.listingSnapshot.entries.first(where: { $0.name == "nested" && $0.kind == .directory }),
          let nestedLocation = sourcePane.router.childLocation(for: nested, in: sourcePane.navigation.location) else {
        throw smokeError("The fake archiver's nested directory was not browsable in a pane.")
    }
    try open(nestedLocation, in: sourcePane)
    guard let entry = sourcePane.listingSnapshot.entries.first(where: { $0.name == "archive payload.txt" }) else {
        throw smokeError("The nested external archive entry did not appear in the source pane.")
    }

    let operations = PaneFileOperations(remote: remote)
    var copyReport: PaneOperationReport?
    Task { @MainActor in
        copyReport = await operations.perform(.copy([entry.reference], to: .local(destination)))
    }
    try waitUntil({ copyReport != nil }, "F5-style extraction from the external archive did not finish.")
    guard copyReport?.succeeded == true,
          try Data(contentsOf: destination.appendingPathComponent(entry.name)) == Data("smoke fake archive bytes".utf8) else {
        throw smokeError("The external archive entry extracted to the other pane with incorrect bytes.")
    }

    var deleteReport: PaneOperationReport?
    Task { @MainActor in
        deleteReport = await operations.perform(.delete([entry.reference]))
    }
    try waitUntil({ deleteReport != nil }, "The external archive read-only delete check did not finish.")
    guard let outcome = deleteReport?.items.first?.outcome else {
        throw smokeError("The external archive delete check returned no operation result.")
    }
    switch outcome {
    case .failed(let message), .unsupported(let message):
        guard message.localizedCaseInsensitiveContains("read-only") else {
            throw smokeError("The external archive mutation error did not explain that the archive is read-only.")
        }
    default:
        throw smokeError("A read-only external archive accepted a delete mutation.")
    }
    print("SMOKE_EXTERNAL_ARCHIVER_PASS")
}

@MainActor
private func runAccessibilityAuditSmoke(home: URL, appDelegate: AppDelegate) throws {
    let auditRoot = home.appendingPathComponent("AccessibilityAudit", isDirectory: true)
    try FileManager.default.createDirectory(at: auditRoot, withIntermediateDirectories: true)
    let fixture = auditRoot.appendingPathComponent("accessible-result.txt")
    try Data("accessibility fixture".utf8).write(to: fixture)
    let registry = try CommandRegistry(definitions: BuiltInCommands.definitions)
    let settings = SettingsCoordinator(url: auditRoot.appendingPathComponent("settings.json"))
    let dispatcher = CommandDispatcher(registry: registry, settings: settings) { CommandAvailabilityContext() }
    let launcher = RecordingApplicationLauncher()
    let controllers: [NSWindowController] = [
        SettingsWindowController(settings: settings, registry: registry),
        CommandPaletteWindowController(registry: registry, dispatcher: dispatcher, settings: settings),
        SearchWindowController(root: auditRoot, commandDispatcher: dispatcher),
        FileInspectorWindowController(url: fixture, orderedFileURLs: [fixture], commandDispatcher: dispatcher),
        BatchRenameWindowController(selection: [fixture], undoDirectoryURL: auditRoot.appendingPathComponent("undo", isDirectory: true),
                                    presetFileURL: auditRoot.appendingPathComponent("presets.json"),
                                    lastSettingsFileURL: auditRoot.appendingPathComponent("rename.json")),
        NetworkConnectionWindowController(recentStore: RecentServersStore(fileURL: auditRoot.appendingPathComponent("recent.json")),
                                          mountOperation: { _, _ in [] }, nearbyBrowser: FakeNearbyServiceBrowser()),
        RemoteConnectionWindowController(profiles: []),
        HotlistEditorWindowController(storeURL: auditRoot.appendingPathComponent("hotlist.json")),
        UtilitySyncResultsWindowController(
            preview: UtilitySyncPreview(
                comparisons: [SyncComparison(relativePath: "accessible-result.txt", difference: .leftOnly,
                                              leftURL: fixture, rightURL: nil, isDirectory: false)],
                plan: SyncPlan(comparisons: [], actions: []), inaccessible: []
            ), onExecute: { _ in }
        ),
        UtilityTextDiffWindowController(
            left: fixture, right: fixture,
            lines: [TextDiffLine(kind: .changed, left: "old accessible value", right: "new accessible value")]
        ),
        UtilityDuplicateResultsWindowController(
            result: UtilityDuplicateResult(
                groups: [DuplicateGroup(files: [
                    DuplicateFile(url: fixture, name: fixture.lastPathComponent, size: 24, sha256: "smoke"),
                    DuplicateFile(url: fixture, name: fixture.lastPathComponent, size: 24, sha256: "smoke")
                ], wastedBytes: 24)], scannedFiles: 2, inaccessible: []
            ), trashURLs: { _, completion in completion() }, applicationLauncher: launcher,
            selectURLsInPane: { _ in (selectedCount: 0, missingNames: []) }
        ),
        UtilityChecksumResultsWindowController(
            ChecksumVerification(entries: [ChecksumEntryResult(name: fixture.lastPathComponent, status: .ok)], malformedLines: [])
        ),
        HelpWindowController(commandRegistry: registry, bindingsProvider: { dispatcher.effectiveBindings(for: $0) }, onOpenURL: { _ in })
    ]
    for controller in controllers { controller.showWindow(nil) }
    if let palette = controllers[1] as? CommandPaletteWindowController { palette.showPalette() }
    // Audit Help with an active search, so that its match navigation buttons are enabled controls.
    (controllers.last as? HelpWindowController)?.applySearchQuery("copy")

    let tree = try DirectoryTreeViewController(root: auditRoot)
    let treeWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 460),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
    treeWindow.title = String(localized: "Directory Tree", comment: "Directory tree window title used in the accessibility smoke audit.")
    treeWindow.contentView = tree.view
    treeWindow.initialFirstResponder = findSmokeView("directory-tree-filter", in: tree.view)
    treeWindow.makeKeyAndOrderFront(nil)

    let commandLine = CommandLineBarViewController(directory: auditRoot, applicationLauncher: launcher)
    let commandLineWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 90),
                                     styleMask: [.titled, .closable], backing: .buffered, defer: false)
    commandLineWindow.title = String(localized: "Command Line", comment: "Command line window title used in the accessibility smoke audit.")
    commandLineWindow.contentView = commandLine.view
    commandLineWindow.initialFirstResponder = commandLine.focusField
    commandLineWindow.makeKeyAndOrderFront(nil)

    let userBar = UserCommandBarViewController(storeURL: auditRoot.appendingPathComponent("user-commands.json"),
                                               commandDispatcher: dispatcher, applicationLauncher: launcher)
    let userBarWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 90),
                                 styleMask: [.titled, .closable], backing: .buffered, defer: false)
    userBarWindow.title = String(localized: "User Command Bar", comment: "User command bar window title used in the accessibility smoke audit.")
    userBarWindow.contentView = userBar.view
    userBarWindow.initialFirstResponder = findSmokeView("edit-user-command-buttons", in: userBar.view)
    userBarWindow.makeKeyAndOrderFront(nil)
    RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    if let editButton = findSmokeView("edit-user-command-buttons", in: userBarWindow.contentView!) as? NSButton {
        editButton.performClick(nil)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }

    let mainWindow = appDelegate.window!
    mainWindow.initialFirstResponder = appDelegate.leftPane.focusView
    mainWindow.makeKeyAndOrderFront(nil)
    mainWindow.contentView?.layoutSubtreeIfNeeded()
    _ = appDelegate.commandDispatcher.invoke("window.showOperations")
    RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    let operationsWindow = NSApplication.shared.windows.first { $0.title == String(localized: "Operations") }
    mainWindow.contentView?.layoutSubtreeIfNeeded()
    operationsWindow?.contentView?.layoutSubtreeIfNeeded()
    mainWindow.recalculateKeyViewLoop()
    let mainToolbarItems = mainWindow.toolbar?.items.filter {
        $0.itemIdentifier != .flexibleSpace && $0.itemIdentifier != .space
    } ?? []
    var auditWindows = controllers.compactMap(\.window) + [treeWindow, commandLineWindow, userBarWindow, mainWindow]
    if let operationsWindow { auditWindows.append(operationsWindow) }
    if let sheet = userBarWindow.attachedSheet { auditWindows.append(sheet) }
    var violationLines: [String] = []
    if let renameWindow = controllers[4].window, let content = renameWindow.contentView,
       let counterField = findSmokeView("batch-rename-counter-width", in: content) as? NSTextField,
       let counterLabel = counterField.superview?.subviews.compactMap({ $0 as? NSTextField }).first,
       let applyButton = findSmokeView("batch-rename-apply", in: content) as? NSButton,
       let rootStack = content.subviews.first(where: { $0 is NSStackView }) as? NSStackView,
       rootStack.arrangedSubviews.count >= 11 {
        let statusRow = rootStack.arrangedSubviews[9]
        let actionRow = rootStack.arrangedSubviews[10]
        let applyFrame = applyButton.convert(applyButton.bounds, to: content)
        let rightMargin = content.bounds.maxX - applyFrame.maxX
        if counterLabel.frame.width + 0.5 < counterLabel.fittingSize.width {
            violationLines.append("Batch Rename: counter width label is narrower than its intrinsic width")
        }
        if statusRow.frame.intersects(actionRow.frame) || statusRow.frame.height < 36 {
            violationLines.append("Batch Rename: wrapped status does not have its own row above the actions")
        }
        if rightMargin < 19.5 {
            violationLines.append("Batch Rename: Apply button has only \(rightMargin) pt trailing margin")
        }
        let pairedFields = [
            ("batch-rename-find", "batch-rename-replace"),
            ("batch-rename-name-mask", "batch-rename-extension-mask"),
            ("batch-rename-prefix", "batch-rename-suffix")
        ]
        var leftLabelOrigins: [CGFloat] = []
        var rightLabelOrigins: [CGFloat] = []
        var leftFieldOrigins: [CGFloat] = []
        var rightFieldOrigins: [CGFloat] = []
        for (leftID, rightID) in pairedFields {
            guard let leftField = findSmokeView(leftID, in: content),
                  let rightField = findSmokeView(rightID, in: content),
                  let leftGroup = leftField.superview as? NSStackView,
                  let rightGroup = rightField.superview as? NSStackView,
                  let leftLabel = leftGroup.arrangedSubviews.first as? NSTextField,
                  let rightLabel = rightGroup.arrangedSubviews.first as? NSTextField else {
                violationLines.append("Batch Rename: paired field group is missing its label or field")
                continue
            }
            let leftGroupFrame = leftGroup.convert(leftGroup.bounds, to: content)
            let rightGroupFrame = rightGroup.convert(rightGroup.bounds, to: content)
            let leftFieldFrame = leftField.convert(leftField.bounds, to: content)
            let rightFieldFrame = rightField.convert(rightField.bounds, to: content)
            let leftLabelFrame = leftLabel.convert(leftLabel.bounds, to: content)
            let rightLabelFrame = rightLabel.convert(rightLabel.bounds, to: content)
            if abs(leftGroupFrame.width - rightGroupFrame.width) > 0.5
                || abs(leftFieldFrame.width - rightFieldFrame.width) > 0.5 {
                violationLines.append("Batch Rename: paired fields \(leftID) and \(rightID) have unequal widths")
            }
            if abs(leftLabelFrame.width - rightLabelFrame.width) > 0.5 {
                violationLines.append("Batch Rename: paired field labels have unequal column widths")
            }
            leftLabelOrigins.append(leftLabelFrame.minX)
            rightLabelOrigins.append(rightLabelFrame.minX)
            leftFieldOrigins.append(leftFieldFrame.minX)
            rightFieldOrigins.append(rightFieldFrame.minX)
        }
        if let leftMinimum = leftLabelOrigins.min(), let leftMaximum = leftLabelOrigins.max(),
           leftMaximum - leftMinimum > 0.5 {
            violationLines.append("Batch Rename: left-column labels do not align")
        }
        if let rightMinimum = rightLabelOrigins.min(), let rightMaximum = rightLabelOrigins.max(),
           rightMaximum - rightMinimum > 0.5 {
            violationLines.append("Batch Rename: right-column labels do not align")
        }
        if let leftMinimum = leftFieldOrigins.min(), let leftMaximum = leftFieldOrigins.max(),
           leftMaximum - leftMinimum > 0.5 {
            violationLines.append("Batch Rename: left-column fields do not align")
        }
        if let rightMinimum = rightFieldOrigins.min(), let rightMaximum = rightFieldOrigins.max(),
           rightMaximum - rightMinimum > 0.5 {
            violationLines.append("Batch Rename: right-column fields do not align")
        }
    } else {
        violationLines.append("Batch Rename: layout controls required by the geometry audit are missing")
    }
    for window in auditWindows where window.contentView != nil {
        var controlCount = 0
        let violationStart = violationLines.count
        if window === mainWindow {
            for identifier in [
                "left-pane-table", "right-pane-table", "pane-left-tabs", "pane-right-tabs",
                "pane-left-status", "pane-right-status", "commander-function-key-bar"
            ] {
                let path = "\(window.title)/\(identifier)"
                if findSmokeView(identifier, in: window.contentView!) == nil {
                    violationLines.append("\(path): required main-window surface is missing")
                } else {
                    print("ACCESSIBILITY AUDIT PATH: \(path)")
                }
            }
            if mainToolbarItems.isEmpty {
                violationLines.append("\(window.title)/toolbar: no toolbar items are exposed")
            }
            for item in mainToolbarItems {
                let path = "\(window.title)/toolbar/\(item.itemIdentifier.rawValue)"
                let labels = [item.label, item.paletteLabel, item.toolTip ?? "",
                              item.image?.accessibilityDescription ?? ""]
                if labels.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                    violationLines.append("\(path): toolbar item has no accessible label, tooltip, or image description")
                } else {
                    print("ACCESSIBILITY AUDIT PATH: \(path)")
                }
            }
        }
        func isEffectivelyHidden(_ view: NSView) -> Bool {
            var node: NSView? = view
            while let current = node {
                if current.isHidden { return true }
                node = current.superview
            }
            return false
        }
        func isInsideTable(_ view: NSView) -> Bool {
            var node = view.superview
            while let current = node {
                if current is NSTableView || current is NSOutlineView { return true }
                node = current.superview
            }
            return false
        }
        func visit(_ view: NSView, path: String) {
            let identity = view.identifier?.rawValue ?? String(describing: type(of: view))
            let currentPath = "\(path)/\(identity)"
            let isNativeDisclosureControl = (view.identifier?.rawValue ?? "").contains("NSOutlineViewDisclosureButton")
                || String(describing: type(of: view)).contains("NSOutlineViewDisclosureButton")
            let isNativeScroller = view is NSScroller
            // File-type images repeat the accessible table row and column text rather than act as controls.
            let isDecorativeTableImage = view is NSImageView && isInsideTable(view)
            if let control = view as? NSControl, control.isEnabled, !isEffectivelyHidden(control),
               !isNativeDisclosureControl, !isNativeScroller, !isDecorativeTableImage {
                controlCount += 1
                let label = control.accessibilityLabel()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let buttonTitle = (control as? NSButton)?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let fieldTitle = (control as? NSTextField).flatMap { $0.isEditable ? nil : $0.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
                let title = buttonTitle.isEmpty ? fieldTitle : buttonTitle
                let imageDescription = (control as? NSButton)?.image?.accessibilityDescription ?? ""
                let isBlankTableCell = (control as? NSTextField).map {
                    $0.stringValue.isEmpty && isInsideTable($0)
                } ?? false
                if label.isEmpty && title.isEmpty && imageDescription.isEmpty && !isBlankTableCell {
                    violationLines.append("\(window.title): \(currentPath) enabled control has no label or title")
                }
                if let button = control as? NSButton, !isNativeDisclosureControl, button.title.isEmpty, button.image != nil, label.isEmpty, imageDescription.isEmpty {
                    violationLines.append("\(window.title): \(currentPath) icon-only button has no accessibility label")
                }
            }
            if view is NSTableView || view is NSOutlineView {
                let label = view.accessibilityLabel()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let columns = (view as? NSTableView)?.tableColumns ?? []
                let headers = columns.map(\.title).joined(separator: ", ")
                if label.isEmpty && headers.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    violationLines.append("\(window.title): \(currentPath) table has no accessible label or column headers")
                }
                if !columns.isEmpty && columns.contains(where: { $0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                    violationLines.append("\(window.title): \(currentPath) has a column without an exposed header")
                }
            }
            let isCustomAccessibilityElement = type(of: view) == NSView.self && view.isAccessibilityElement()
            if isCustomAccessibilityElement {
                let label = view.accessibilityLabel()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if label.isEmpty {
                    violationLines.append("\(window.title): \(currentPath) accessibility element has no label")
                }
            }
            if (view is NSControl && !isNativeDisclosureControl && !isNativeScroller && !isDecorativeTableImage)
                || view is NSTableView || view is NSOutlineView || isCustomAccessibilityElement,
               view.accessibilityRole() == nil {
                violationLines.append("\(window.title): \(currentPath) accessibility element has no role")
            }
            _ = view.accessibilityRole()
            _ = view.accessibilityChildren()
            for (index, child) in view.subviews.enumerated() { visit(child, path: "\(currentPath)[\(index)]") }
        }
        visit(window.contentView!, path: window.title)
        if window === mainWindow {
            for item in mainToolbarItems {
                if let itemView = item.view {
                    visit(itemView, path: "\(window.title)/toolbar/\(item.itemIdentifier.rawValue)")
                }
            }
        }

        var focusable: [NSView] = []
        func collectFocusable(_ node: NSView) {
            let isNativeOutlineDisclosure = String(describing: type(of: node)).contains("NSOutlineViewDisclosureButton")
            let isDecorativeTableImage = node is NSImageView && isInsideTable(node)
            if let control = node as? NSControl, control.isEnabled, !isEffectivelyHidden(control), control.acceptsFirstResponder,
               !(control is NSScroller), !isNativeOutlineDisclosure, !isDecorativeTableImage,
               !(node.identifier?.rawValue.contains("NSOutlineViewDisclosureButton") ?? false) {
                focusable.append(control)
            } else if node is NSTextView,
                      ["inspector-text-view", "command-output-text"].contains(node.identifier?.rawValue ?? ""),
                      node.acceptsFirstResponder, !isEffectivelyHidden(node) {
                focusable.append(node)
            }
            for child in node.subviews { collectFocusable(child) }
        }
        for child in window.contentView!.subviews { collectFocusable(child) }
        if window === userBarWindow {
            // The user-command bar is embedded in the main pane window; its standalone audit host is synthetic.
        } else if let first = window.initialFirstResponder, !focusable.isEmpty {
            var visited = Set<ObjectIdentifier>()
            var current: NSView? = first
            while let view = current, visited.insert(ObjectIdentifier(view)).inserted {
                current = view.nextKeyView
            }
            let missing = focusable.filter { !visited.contains(ObjectIdentifier($0)) }
            if !missing.isEmpty || current !== first {
                for view in missing {
                    violationLines.append("\(window.title): key-view loop misses \(view.identifier?.rawValue ?? String(describing: type(of: view)))")
                }
                if current !== first { violationLines.append("\(window.title): key-view loop does not return to its first responder") }
            }
        } else if !focusable.isEmpty {
            violationLines.append("\(window.title): no initial first responder for \(focusable.count) focusable controls")
        }
        print("ACCESSIBILITY AUDIT: \(window.title): \(controlCount) enabled controls, \(violationLines.count - violationStart) violation(s)")
    }
    for window in auditWindows where window !== mainWindow { window.close() }
    guard violationLines.isEmpty else {
        throw NSError(domain: "WscommanderAccessibilityAudit", code: violationLines.count,
                      userInfo: [NSLocalizedDescriptionKey: violationLines.joined(separator: "\n")])
    }
    print("ACCESSIBILITY AUDIT: main and secondary windows passed in-process AX and key-view checks")
}

@MainActor
func findSmokeView(_ identifier: String, in root: NSView) -> NSView? {
    if root.accessibilityIdentifier() == identifier { return root }
    for child in root.subviews {
        if let found = findSmokeView(identifier, in: child) { return found }
    }
    return nil
}

@MainActor
private final class FakeNearbyServiceBrowser: NearbyServiceBrowsing {
    let records = [
        BonjourServiceRecord(name: "SMB Server", domain: "local.", type: .smb),
        BonjourServiceRecord(name: "SSH Server", domain: "local.", type: .sftp)
    ]
    private(set) var stopped = false
    private(set) var startCount = 0
    func start(_ update: @escaping ([BonjourServiceRecord]) -> Void, onUnavailable: @escaping () -> Void) {
        startCount += 1
        update(records)
    }
    func stop() { stopped = true }
    func resolve(_ record: BonjourServiceRecord) async throws -> ResolvedNearbyService {
        ResolvedNearbyService(host: record.type == .smb ? "smb.example.local" : "sftp.example.local",
                              port: record.type == .smb ? 445 : 2222)
    }
}

@MainActor
private final class PendingNearbyServiceBrowser: NearbyServiceBrowsing {
    let records = [
        BonjourServiceRecord(name: "nas920", domain: "local.", type: .smb),
        BonjourServiceRecord(name: "nas920", domain: "local.", type: .sftp)
    ]
    private var pending: [CheckedContinuation<ResolvedNearbyService, Error>] = []
    private(set) var requestCount = 0
    private(set) var completedCount = 0
    private(set) var stopped = false

    func start(_ update: @escaping ([BonjourServiceRecord]) -> Void, onUnavailable: @escaping () -> Void) { update(records) }
    func stop() { stopped = true }

    func resolve(_ record: BonjourServiceRecord) async throws -> ResolvedNearbyService {
        requestCount += 1
        let resolved = try await withCheckedThrowingContinuation { pending.append($0) }
        completedCount += 1
        return resolved
    }

    func releaseNext(host: String, port: UInt16) throws {
        guard !pending.isEmpty else { throw smokeError("The fake Bonjour resolver had no pending continuation to release.") }
        pending.removeFirst().resume(returning: ResolvedNearbyService(host: host, port: port))
    }
}

private final class SmokeMountCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storedCount = 0

    func recordMount() {
        lock.lock()
        storedCount += 1
        lock.unlock()
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedCount
    }
}

@MainActor
private func auditConnectToServerAccessibility(_ window: NSWindow) throws {
    guard let content = window.contentView else { throw smokeError("Connect to Server has no content view to audit.") }
    var enabledControls = 0
    var violations: [String] = []

    func isEffectivelyHidden(_ view: NSView) -> Bool {
        var current: NSView? = view
        while let node = current {
            if node.isHidden { return true }
            current = node.superview
        }
        return false
    }

    func isInsideTable(_ view: NSView) -> Bool {
        var current = view.superview
        while let node = current {
            if node is NSTableView || node is NSOutlineView { return true }
            current = node.superview
        }
        return false
    }

    func visit(_ view: NSView, path: String) {
        let identity = view.identifier?.rawValue ?? String(describing: type(of: view))
        let currentPath = "\(path)/\(identity)"
        if let control = view as? NSControl, control.isEnabled, !isEffectivelyHidden(control) {
            enabledControls += 1
            let label = control.accessibilityLabel()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let buttonTitle = (control as? NSButton)?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let fieldTitle = (control as? NSTextField).flatMap {
                $0.isEditable ? nil : $0.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            } ?? ""
            let title = buttonTitle.isEmpty ? fieldTitle : buttonTitle
            let imageDescription = (control as? NSButton)?.image?.accessibilityDescription ?? ""
            let isBlankTableCell = (control as? NSTextField).map { $0.stringValue.isEmpty && isInsideTable($0) } ?? false
            if label.isEmpty && title.isEmpty && imageDescription.isEmpty && !isBlankTableCell {
                violations.append("\(currentPath): enabled control has no label or title")
            }
            if let button = control as? NSButton, button.title.isEmpty, button.image != nil,
               label.isEmpty, imageDescription.isEmpty {
                violations.append("\(currentPath): icon-only button has no accessibility label")
            }
        }
        if view is NSTableView || view is NSOutlineView {
            let label = view.accessibilityLabel()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let headers = ((view as? NSTableView)?.tableColumns ?? []).map(\.title).joined(separator: ", ")
            if label.isEmpty && headers.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                violations.append("\(currentPath): table has no accessible label or column headers")
            }
        }
        for child in view.subviews { visit(child, path: currentPath) }
    }

    visit(content, path: "Connect to Server")
    print("ACCESSIBILITY AUDIT: Connect to Server: \(enabledControls) enabled controls, \(violations.count) violation(s)")
    guard violations.isEmpty else { throw smokeError(violations.joined(separator: "\n")) }
}

@MainActor
private func runNetworkConnectSmoke(home: URL) throws {
    guard let executableURL = Bundle.main.executableURL,
          let appBundle = Bundle(url: executableURL.deletingLastPathComponent().appendingPathComponent("WS Commander.app")),
          let info = appBundle.infoDictionary,
          info["NSLocalNetworkUsageDescription"] as? String != nil,
          (info["NSBonjourServices"] as? [String]) == BonjourServerProtocol.allCases.map(\.rawValue) else {
        throw smokeError("The app bundle is missing local-network privacy keys or Bonjour service declarations.")
    }

    let fixtureDirectory = home.appendingPathComponent("NetworkConnect", isDirectory: true)
    try FileManager.default.createDirectory(at: fixtureDirectory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: fixtureDirectory) }
    let share = fixtureDirectory.appendingPathComponent("Downloads", isDirectory: true)
    let entry = PaneEntry(id: .local(share.path), reference: .local(share), name: "Downloads",
                          kind: .directory, size: 0, modifiedAt: nil, networkVolumeLabel: "Kristijan-m5 SMB")
    let presentation = FullPanePresentationAdapter()
    presentation.render(PanePresentationSnapshot(
        paneID: "network-label", location: .local(fixtureDirectory), entries: [entry], selectedIDs: [],
        cursorID: nil, recursiveSizes: [:], branchPaths: [:], cutEntryIDs: [], settings: PanelSettings(),
        mode: .full, isBranchView: false, rowHeight: 20, metadataValue: { _, _ in "" }
    ))
    let tableView = presentation.tableView
    let nameColumn = tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("name"))
    let cell = presentation.tableView(tableView, viewFor: nameColumn, row: 0) as? NSTableCellView
    guard cell?.textField?.stringValue == "Downloads (Kristijan-m5 SMB)",
          cell?.toolTip == cell?.textField?.stringValue,
          presentation.tableView(tableView, typeSelectStringFor: nameColumn, row: 0) == "Downloads" else {
        throw smokeError("The mounted share row did not show its server and protocol with its original name.")
    }
    guard cell?.imageView?.image?.accessibilityDescription == String(localized: "Network volume") else {
        throw smokeError("The mounted share row did not use the network volume icon.")
    }
    print("SMOKE NETWORK ASSERT PASS: mounted share row shows server and protocol")
    let recentStore = RecentServersStore(fileURL: fixtureDirectory.appendingPathComponent("recent.json"))
    try recentStore.record(try NetworkServerAddress("smb://recent.example/"))

    let fake = PendingNearbyServiceBrowser()
    let mountCounter = SmokeMountCounter()
    let controller = NetworkConnectionWindowController(
        recentStore: recentStore,
        mountOperation: { _, _ in
            mountCounter.recordMount()
            return []
        },
        nearbyBrowser: fake
    )
    var remoteController: RemoteConnectionWindowController?
    controller.onRemoteAddress = { address in
        let remote = RemoteConnectionWindowController(profiles: [], address: address)
        remoteController = remote
        remote.showWindow(nil)
    }
    let sheetParent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 540),
                               styleMask: [.titled], backing: .buffered, defer: false)
    sheetParent.makeKeyAndOrderFront(nil)
    defer {
        remoteController?.close()
        controller.window?.close()
        sheetParent.close()
    }
    controller.present(asSheetFor: sheetParent)
    guard let content = controller.window?.contentView,
          let browse = findSmokeView("network-browse-nearby", in: content) as? NSButton,
          let table = findSmokeView("network-nearby-servers", in: content) as? NSTableView,
          let servicePicker = findSmokeView("network-nearby-services", in: content) as? NSPopUpButton else {
        throw smokeError("Connect to Server did not expose the injected Nearby controls.")
    }
    guard controller.addressField.stringValue.isEmpty,
          !controller.connectButton.isEnabled,
          controller.validationMessage.stringValue.isEmpty else {
        throw smokeError("An empty Connect to Server address did not start in a clean, disabled state.")
    }
    try auditConnectToServerAccessibility(controller.window!)

    func waitFor(_ condition: () -> Bool, failure: String) throws {
        let deadline = Date().addingTimeInterval(3)
        while !condition() && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        guard condition() else { throw smokeError(failure) }
    }

    func selectServerAndWaitForRequest(_ expectedRequestCount: Int) throws {
        table.deselectAll(nil)
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        try waitFor({ fake.requestCount == expectedRequestCount },
                    failure: "Selecting a nearby SMB server did not start resolution request \(expectedRequestCount).")
    }

    func releaseAndDrain(_ expectedCompletionCount: Int, host: String, port: UInt16) throws {
        try fake.releaseNext(host: host, port: port)
        try waitFor({ fake.completedCount >= expectedCompletionCount },
                    failure: "Nearby resolution request \(expectedCompletionCount) did not resume.")
        let deadline = Date().addingTimeInterval(0.05)
        while Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
    }

    browse.performClick(nil)
    try waitFor({ table.numberOfRows == 1 }, failure: "The fake nas920 result was not published to Nearby.")

    try selectServerAndWaitForRequest(1)
    let typedAddress = "smb://typed.example/"
    controller.addressField.stringValue = typedAddress
    controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification,
                                                 object: controller.addressField))
    guard controller.parsedAddress?.url.absoluteString == typedAddress,
          controller.connectButton.isEnabled,
          controller.validationMessage.stringValue.isEmpty else {
        throw smokeError("Typing a valid address did not replace the pending Nearby status.")
    }
    try releaseAndDrain(1, host: "stale-manual.local.", port: 445)
    guard controller.addressField.stringValue == typedAddress,
          controller.parsedAddress?.url.absoluteString == typedAddress,
          controller.connectButton.isEnabled,
          controller.validationMessage.stringValue.isEmpty else {
        throw smokeError("A pending Nearby result overwrote the address typed by the user.")
    }
    print("SMOKE NETWORK ASSERT PASS: manual address survives pending resolution")

    try selectServerAndWaitForRequest(2)
    controller.recentServers.selectItem(at: 1)
    guard let recentAction = controller.recentServers.action,
          NSApp.sendAction(recentAction, to: controller, from: controller.recentServers) else {
        throw smokeError("The recent-server selection action could not be delivered.")
    }
    let recentAddress = "smb://recent.example/"
    guard controller.addressField.stringValue == recentAddress,
          controller.parsedAddress?.url.absoluteString == recentAddress,
          controller.connectButton.isEnabled,
          controller.validationMessage.stringValue.isEmpty else {
        throw smokeError("Selecting a recent server did not replace the pending Nearby status.")
    }
    try releaseAndDrain(2, host: "stale-recent.local.", port: 445)
    guard controller.addressField.stringValue == recentAddress,
          controller.parsedAddress?.url.absoluteString == recentAddress,
          controller.connectButton.isEnabled,
          controller.validationMessage.stringValue.isEmpty else {
        throw smokeError("A pending Nearby result overwrote the selected recent server.")
    }
    print("SMOKE NETWORK ASSERT PASS: recent-server selection survives pending resolution")

    try selectServerAndWaitForRequest(3)
    controller.connectButton.performClick(nil)
    try waitFor({ mountCounter.count == 1 && controller.connectButton.isEnabled },
                failure: "Connect did not route the selected address while Nearby resolution was pending.")
    let statusAfterConnect = controller.validationMessage.stringValue
    guard !statusAfterConnect.isEmpty else {
        throw smokeError("Connect did not report the injected mount result.")
    }
    try releaseAndDrain(3, host: "stale-connect.local.", port: 445)
    guard controller.addressField.stringValue == recentAddress,
          controller.parsedAddress?.url.absoluteString == recentAddress,
          controller.validationMessage.stringValue == statusAfterConnect else {
        throw smokeError("A pending Nearby result overwrote the address or status after Connect.")
    }
    print("SMOKE NETWORK ASSERT PASS: Connect cancels pending resolution before mounting")

    try selectServerAndWaitForRequest(4)
    try releaseAndDrain(4, host: "nas920.local.", port: 445)
    guard controller.addressField.stringValue == "smb://nas920.local/",
          controller.parsedAddress?.url.absoluteString == "smb://nas920.local/",
          controller.connectButton.isEnabled,
          controller.validationMessage.stringValue.isEmpty else {
        throw smokeError("An uninterrupted nearby resolution did not fill and validate smb://nas920.local/.")
    }
    print("SMOKE NETWORK ASSERT PASS: uninterrupted resolution fills smb://nas920.local/")

    try selectServerAndWaitForRequest(5)
    try releaseAndDrain(5, host: "nas920.local.", port: 445)
    servicePicker.selectItem(withTitle: "SFTP")
    guard servicePicker.selectedItem?.title == "SFTP",
          let serviceAction = servicePicker.action,
          NSApp.sendAction(serviceAction, to: controller, from: servicePicker) else {
        throw smokeError("The friendly SFTP service choice could not be selected.")
    }
    try waitFor({ fake.requestCount == 6 }, failure: "Selecting SFTP did not start its service resolution.")
    try releaseAndDrain(6, host: "nas920.local.", port: 22)
    guard controller.addressField.stringValue == "sftp://nas920.local",
          controller.connectButton.isEnabled,
          remoteController == nil else {
        throw smokeError("Selecting SFTP did not fill its address without opening the remote window.")
    }
    controller.connectButton.performClick(nil)
    try waitFor({ remoteController != nil && sheetParent.attachedSheet == nil },
                failure: "Connect did not hand the resolved SFTP address to the remote connection window.")
    guard let remoteController,
          let remoteContent = remoteController.window?.contentView,
          (findSmokeView("remote-host", in: remoteContent) as? NSTextField)?.stringValue == "nas920.local",
          (findSmokeView("remote-port", in: remoteContent) as? NSTextField)?.stringValue == "22" else {
        throw smokeError("The SFTP handoff did not prefill the host and port.")
    }
    remoteController.close()
    guard fake.stopped else { throw smokeError("Closing Connect to Server did not stop Nearby browsing.") }
    print("SMOKE NETWORK ASSERT PASS: SFTP handoff occurs only after Connect")
}
@MainActor
private func runListerSearchNavigationSmoke(appDelegate: AppDelegate, fixture: URL) throws {
    let windowState = NSApp.windows.map {
        "\($0.title){visible=\($0.isVisible), attachedSheet=\($0.attachedSheet?.title ?? "none")}"
    }.joined(separator: "; ")
    let firstResponder = NSApp.keyWindow?.firstResponder.map { String(describing: type(of: $0)) } ?? "none"
    fputs("LISTER_SMOKE_START windows=[\(windowState)] modal=\(NSApp.modalWindow?.title ?? "none") key=\(NSApp.keyWindow?.title ?? "none") firstResponder=\(firstResponder) activePane=\(appDelegate.activePane.navigation.location)\n", stderr)
    let expected = Data("tA tB tA-0123456789abcdef".utf8)
    let fixtureDirectory = fixture.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: fixtureDirectory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: fixtureDirectory) }
    try expected.write(to: fixture)
    guard (try? Data(contentsOf: fixture)) == expected else {
        throw smokeError("Lister search fixture bytes changed unexpectedly.")
    }
    let reader = try PagedFileReader(url: fixture)
    guard try reader.search("t", options: InspectorSearchOptions(encoding: .utf8))?.byteRange == (UInt64(0)..<UInt64(1)),
          try reader.search("t", from: 1, options: InspectorSearchOptions(encoding: .utf8))?.byteRange == (UInt64(3)..<UInt64(4)),
          try reader.search("t", from: 3, backwards: true, options: InspectorSearchOptions(encoding: .utf8))?.byteRange == (UInt64(0)..<UInt64(1)) else {
        throw smokeError("Lister Find, Find Next, or Find Previous returned an incorrect byte range.")
    }
    let controller = FileInspectorWindowController(url: fixture, commandDispatcher: appDelegate.commandDispatcher)
    defer { controller.closeInspector() }
    controller.showWindow(nil)
    func findListerView(_ identifier: String, in root: NSView) -> NSView? {
        if root.accessibilityIdentifier() == identifier { return root }
        if let scroll = root as? NSScrollView, let documentView = scroll.documentView,
           let found = findListerView(identifier, in: documentView) { return found }
        for child in root.subviews {
            if let found = findListerView(identifier, in: child) { return found }
        }
        return nil
    }
    guard let window = controller.window,
          let content = window.contentView,
          let textView = findListerView("inspector-text-view", in: content) as? NSTextView,
          let status = findListerView("inspector-prefix-status", in: content) as? NSTextField else {
        throw smokeError("Lister search smoke could not find the text or status view.")
    }
    func waitFor(_ predicate: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline && !predicate() {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return predicate()
    }
    guard waitFor({ textView.string.contains("tA tB tA") }) else {
        throw smokeError("Lister search fixture was not loaded into the text view.")
    }
    func matchStatus(at offset: UInt64) -> Bool {
        status.stringValue.contains("Match at byte \(offset)") || status.stringValue.contains("Podudaranje na bajtu \(offset)")
    }
    controller.performInspectorSearch("t")
    guard waitFor({ matchStatus(at: 0) && textView.selectedRange().length == 1 }) else {
        throw smokeError("Lister Find did not select the first text match at byte 0.")
    }
    controller.findNextInInspector()
    guard waitFor({ matchStatus(at: 3) && textView.selectedRange().length == 1 }) else {
        throw smokeError("Lister Find Next did not select the second text match at byte 3.")
    }
    controller.findNextInInspector(backwards: true)
    guard waitFor({ matchStatus(at: 0) && textView.selectedRange().length == 1 }) else {
        throw smokeError("Lister Find Previous did not return to byte 0.")
    }
    controller.setInspectorMode(1)
    guard let hexTable = findListerView("inspector-hex-table", in: content) as? NSTableView else {
        throw smokeError("Lister search smoke could not find the hexadecimal view.")
    }
    controller.performInspectorSearch("74", mode: .hexadecimal)
    guard waitFor({ matchStatus(at: 0) && hexTable.selectedRow == 0 }) else {
        throw smokeError("Lister hexadecimal Find did not select the matching byte row.")
    }
    guard controller.navigateInspector(toOffset: "0x10"),
          waitFor({ (status.stringValue.contains("Byte offset 16") || status.stringValue.contains("Pomak bajta 16")) && hexTable.selectedRow == 1 }) else {
        throw smokeError("Lister Go to Offset did not scroll to hexadecimal offset 0x10.")
    }
}
@MainActor
private func runListerFormatsSmoke(dispatcher: CommandDispatcher, root: URL) throws {
    let fixtureDirectory = root.appendingPathComponent("lister-formats", isDirectory: true)
    try FileManager.default.createDirectory(at: fixtureDirectory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: fixtureDirectory) }

    let jsonURL = fixtureDirectory.appendingPathComponent("data.json")
    let pngURL = fixtureDirectory.appendingPathComponent("image.png")
    let panoramaURL = fixtureDirectory.appendingPathComponent("panorama.png")
    let largeImageURL = fixtureDirectory.appendingPathComponent("oversize.png")
    let tooWideURL = fixtureDirectory.appendingPathComponent("too-wide.png")
    let brokenImageURL = fixtureDirectory.appendingPathComponent("broken.png")
    let pdfURL = fixtureDirectory.appendingPathComponent("document.pdf")
    let htmlURL = fixtureDirectory.appendingPathComponent("page.html")
    let markdownURL = fixtureDirectory.appendingPathComponent("notes.MD")
    let brokenMarkdownURL = fixtureDirectory.appendingPathComponent("broken.md")
    let binaryURL = fixtureDirectory.appendingPathComponent("unknown.bin")
    let binaryTextURL = fixtureDirectory.appendingPathComponent("unknown.txt")
    let svgURL = fixtureDirectory.appendingPathComponent("image.svg")
    let htmlSource = "<!doctype html><html><body><h1>Local HTML fixture</h1></body></html>"
    let binary = Data([0, 0xFF, 0x81])
    try Data("{\"message\":\"Lister format fixture\"}".utf8).write(to: jsonURL)
    func writePNG(width: Int, height: Int, to url: URL) throws {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                            isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0),
              let bytes = bitmap.bitmapData else { throw smokeError("Could not allocate fixture PNG.") }
        bytes.initialize(repeating: 0, count: bitmap.bytesPerPlane)
        bitmap.setColor(NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1), atX: width / 2, y: height / 2)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw smokeError("Could not encode fixture PNG.") }
        try png.write(to: url)
    }
    try writePNG(width: 1400, height: 800, to: pngURL)
    try writePNG(width: 5000, height: 64, to: panoramaURL)
    try writePNG(width: 33_000, height: 2, to: tooWideURL)
    try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]).write(to: brokenImageURL)
    try Data().write(to: largeImageURL)
    let sparseImage = try FileHandle(forWritingTo: largeImageURL)
    try sparseImage.truncate(atOffset: 64 * 1024 * 1024 + 1)
    try sparseImage.close()
    let pdfCanvas = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 50))
    try pdfCanvas.dataWithPDF(inside: pdfCanvas.bounds).write(to: pdfURL)
    try Data(htmlSource.utf8).write(to: htmlURL)
    let localMarkdownImageURL = fixtureDirectory.appendingPathComponent("local.png")
    try smokePNGData(width: 48, height: 24).write(to: localMarkdownImageURL)
    let markdownFixture = try SmokeMarkdownHTTPFixture(remotePNG: try smokePNGData(width: 64, height: 32))
    defer { markdownFixture.stop() }
    try Data(markdownFixture.source.utf8).write(to: markdownURL)
    try binary.write(to: brokenMarkdownURL)
    try binary.write(to: binaryURL)
    try binary.write(to: binaryTextURL)
    try Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="32" height="20"><rect width="32" height="20"/></svg>"#.utf8)
        .write(to: svgURL)

    let controller = FileInspectorWindowController(url: jsonURL, commandDispatcher: dispatcher)
    defer { controller.closeInspector() }
    controller.showWindow(nil)
    guard let window = controller.window, let content = window.contentView else {
        throw smokeError("Lister formats smoke could not open the inspector window.")
    }
    func findView(_ identifier: String, in root: NSView) -> NSView? {
        if root.accessibilityIdentifier() == identifier { return root }
        if let scroll = root as? NSScrollView, let document = scroll.documentView,
           let found = findView(identifier, in: document) { return found }
        for child in root.subviews {
            if let found = findView(identifier, in: child) { return found }
        }
        return nil
    }
    func waitFor(_ description: String, timeout: TimeInterval = 8, _ predicate: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline && !predicate() {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        guard predicate() else { throw smokeError("Timed out waiting for \(description).") }
    }
    guard let mode = findView("inspector-mode", in: content) as? NSSegmentedControl,
          let textView = findView("inspector-text-view", in: content) as? NSTextView,
          let scroll = findView("inspector-content-scroll", in: content) as? NSScrollView,
          let status = findView("inspector-prefix-status", in: content) as? NSTextField else {
        throw smokeError("Lister formats smoke could not find the mode control or text view.")
    }
    func clickMode(_ segment: Int) throws {
        mode.selectedSegment = segment
        guard let action = mode.action, mode.sendAction(action, to: mode.target) else {
            throw smokeError("Lister mode segment did not dispatch its action.")
        }
    }
    func quickLook() -> QLPreviewView? { scroll.documentView as? QLPreviewView }
    func image() -> NSImageView? { scroll.documentView as? NSImageView }
    try waitFor("JSON Text mode and loaded text") {
        mode.selectedSegment == 0
            && textView.string.contains("Lister format fixture")
            && smokeStorageHasMultipleColors(textView)
    }
    print("SMOKE ASSERT PASS: .json opens in Text mode with syntax highlighting")

    controller.inspect(pngURL)
    try waitFor("PNG Image mode and native pixels") { mode.selectedSegment == 2 && image()?.image != nil }
    func imageFitsViewport() -> Bool {
        guard let view = image(), let size = view.image?.size else { return false }
        let viewport = scroll.contentSize
        return abs(size.width / size.height - 1.75) < 0.01
            && abs(max(size.width / viewport.width, size.height / viewport.height) - 1) < 0.01
            && abs(view.frame.width - viewport.width) <= 1 && abs(view.frame.height - viewport.height) <= 1
    }
    try waitFor("fitted image dimensions") { imageFitsViewport() }
    window.setContentSize(NSSize(width: 720, height: 520))
    try waitFor("the fitted image to resize with its viewport") { imageFitsViewport() }
    controller.showImageActualSize()
    guard image()?.image?.size == NSSize(width: 1400, height: 800),
          image()?.frame.width == 1400, scroll.hasHorizontalScroller, scroll.hasVerticalScroller else {
        throw smokeError("Actual size did not provide a scrollable source-sized canvas.")
    }
    controller.zoomInspectorImage(by: 0.1)
    guard (image()?.image?.size.width ?? 0) > 1400 else { throw smokeError("Zoom did not enlarge the image.") }
    controller.fitInspectorImage()
    try waitFor("fit after zoom") { imageFitsViewport() && !scroll.hasHorizontalScroller && !scroll.hasVerticalScroller }
    controller.inspect(panoramaURL)
    try waitFor("display of a downsampled panorama") {
        image()?.image?.representations.first?.pixelsWide == 4096
    }
    controller.showImageActualSize()
    guard image()?.image?.size.width == 5000 else { throw smokeError("Downsampling changed the image's actual size.") }
    controller.inspect(largeImageURL)
    try waitFor("the encoded image size limit") { image()?.image == nil && status.stringValue.contains("exceeds the preview size limit") }
    controller.inspect(tooWideURL)
    try waitFor("the image dimension limit") { image()?.image == nil && status.stringValue.contains("exceeds the preview size limit") }
    controller.inspect(brokenImageURL)
    try waitFor("a malformed image failure") { image()?.image == nil && status.stringValue.contains("Unable to decode image") }
    controller.inspect(svgURL)
    try waitFor("SVG in Quick Look") { mode.selectedSegment == 3 && quickLook()?.previewItem?.previewItemURL == svgURL }
    print("SMOKE ASSERT PASS: Image fit, resize, actual-size and zoom work; downsampling and size limits bound raster decoding")

    controller.inspect(pdfURL)
    try waitFor("the mounted PDF Quick Look preview") { quickLook()?.previewItem?.previewItemURL == pdfURL }
    guard let firstPreview = quickLook(), firstPreview.window === window, firstPreview.frame.width > 0 else {
        throw smokeError("Quick Look was not mounted in the viewport.")
    }
    try clickMode(0)
    try clickMode(3)
    try waitFor("PDF Quick Look after segment changes") {
        quickLook() !== firstPreview && quickLook()?.previewItem?.previewItemURL == pdfURL
    }
    guard let closingPreview = quickLook() else { throw smokeError("Missing Quick Look view before closing.") }
    controller.closeInspector()
    guard !window.isVisible, closingPreview.window == nil else { throw smokeError("Closing the Lister retained its attached Quick Look view.") }
    controller.inspect(pdfURL)
    try clickMode(0)
    try clickMode(3)
    try waitFor("a fresh Quick Look view after reopening the same Lister") {
        window.isVisible && quickLook() !== closingPreview && quickLook()?.previewItem?.previewItemURL == pdfURL
    }
    try clickMode(0)
    try clickMode(3)
    window.orderOut(nil)
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    controller.showWindow(nil)
    try waitFor("the preview item after hiding and showing the Lister") {
        window.isVisible && quickLook()?.previewItem?.previewItemURL == pdfURL
    }
    print("SMOKE ASSERT PASS: PDF Preview survives segment changes and closing and reopening the same Lister")

    controller.inspect(htmlURL)
    try waitFor("HTML Web mode and mounted WKWebView") {
        mode.selectedSegment == 4 && findView("inspector-web-view", in: content) is WKWebView
    }
    let previousWeb = findView("inspector-web-view", in: content) as? WKWebView
    print("SMOKE ASSERT PASS: .html opens in Web mode with WKWebView")

    controller.setInspectorMode(0)
    try waitFor("HTML source after switching from Web to Text") {
        mode.selectedSegment == 0 && textView.string.contains("<h1>Local HTML fixture</h1>")
    }
    print("SMOKE ASSERT PASS: switching from Web to Text shows HTML source")

    controller.inspect(markdownURL)
    try waitFor("native Markdown preview with local and remote raster images") {
        let preview = findView("inspector-markdown-view", in: content) as? NSTextView
        return mode.selectedSegment == 5
            && smokeMarkdownAttachmentImages(in: preview).count == 2
            && !smokeMarkdownHasLinks(in: preview)
            && (preview.map(smokeStorageHasMultipleColors) ?? false)
    }
    let interactivePaths = markdownFixture.recordedPaths()
    guard !interactivePaths.isEmpty, interactivePaths.allSatisfy({ $0 == "/remote.png" }) else {
        throw smokeError("Markdown preview requested unsafe HTTP paths: \(interactivePaths)")
    }
    controller.changeInspectorFontSize(by: 2)
    controller.resetInspectorFontSize()
    controller.applyViewerSettings(markdownImagePolicy: .none, syntaxHighlightingEnabled: false)
    try waitFor("inert Markdown when image policy is disabled") {
        let preview = findView("inspector-markdown-view", in: content) as? NSTextView
        return mode.selectedSegment == 5 && isInertSmokeMarkdown(preview)
    }
    controller.applyViewerSettings(markdownImagePolicy: .all, syntaxHighlightingEnabled: true)
    guard !mode.isEnabled(forSegment: 3), !mode.isEnabled(forSegment: 4), quickLook() == nil,
          findView("inspector-web-view", in: content) == nil else {
        throw smokeError("A Markdown file could be handed to WebKit or Quick Look.")
    }
    if let previousWeb { controller.webViewWebContentProcessDidTerminate(previousWeb) }
    guard mode.selectedSegment == 5 else { throw smokeError("A stale WebKit delegate event changed the Markdown mode.") }
    try clickMode(0)
    guard textView.string == markdownFixture.source else { throw smokeError("Markdown source was changed by rendering.") }
    print("SMOKE ASSERT PASS: Markdown renders local/remote images and code colors with inert HTML and links")

    for bom in [Data(), Data([0xEF, 0xBB, 0xBF])] {
        let sample = fixtureDirectory.appendingPathComponent("utf8-\(bom.count).txt")
        let firstLine = "Čakovec 🐱\n"
        var contents = bom + Data(firstLine.utf8)
        let padding = LocalFileInspector.defaultPrefixLimit - contents.count - 1
        contents.append(Data(repeating: 0x61, count: padding))
        contents.append(Data("čitanje ostatka".utf8))
        try contents.write(to: sample)
        var usedFallback = false
        controller.inspect(sample) { _ in
            usedFallback = true
            return false
        }
        try waitFor("UTF-8 text ending at a character boundary") {
            mode.selectedSegment == 0 && textView.string == firstLine + String(repeating: "a", count: padding)
        }
        guard !usedFallback else { throw smokeError("A split UTF-8 character triggered automatic fallback.") }
    }
    let extensionless = fixtureDirectory.appendingPathComponent("extensionless")
    let extensionlessText = String(repeating: "a", count: 511) + "čitanje\n"
    try Data(extensionlessText.utf8).write(to: extensionless)
    controller.inspect(extensionless)
    try waitFor("an extensionless UTF-8 file in Text") {
        mode.selectedSegment == 0 && textView.string == extensionlessText
    }
    print("SMOKE ASSERT PASS: a split Unicode character keeps a large UTF-8 file in Text")

    var fallbackURLs: [URL] = []
    func recordFallback(_ url: URL) -> Bool { fallbackURLs.append(url); return false }
    controller.inspect(binaryURL, orderedFileURLs: [binaryURL, pngURL], initialFormat: .text, onAutomaticRenderFailure: recordFallback)
    try waitFor("forced Text for undecodable bytes") { mode.selectedSegment == 0 && textView.string.contains("�") }
    controller.moveToNextFile()
    try waitFor("the next file's own format") { mode.selectedSegment == 2 && image()?.image != nil }
    controller.inspect(markdownURL, initialFormat: .hex, onAutomaticRenderFailure: recordFallback)
    try waitFor("forced Hex for Markdown") { mode.selectedSegment == 1 && scroll.documentView is NSTableView }
    guard fallbackURLs.isEmpty else { throw smokeError("An explicit open format called the fallback handler.") }

    controller.inspect(brokenImageURL, onAutomaticRenderFailure: recordFallback)
    controller.inspect(jsonURL)
    try waitFor("JSON after superseding a failed image") { mode.selectedSegment == 0 && textView.string.contains("Lister format fixture") }
    controller.inspect(brokenImageURL, onAutomaticRenderFailure: recordFallback)
    try clickMode(2)
    try waitFor("an explicitly selected Image failure") { mode.selectedSegment == 2 && status.stringValue.contains("Unable to decode image") }
    guard fallbackURLs.isEmpty else { throw smokeError("A stale or manually selected renderer called the open fallback.") }
    controller.inspect(brokenImageURL, onAutomaticRenderFailure: recordFallback)
    try waitFor("automatic Image failure") { fallbackURLs == [brokenImageURL] }
    controller.inspect(brokenMarkdownURL, onAutomaticRenderFailure: recordFallback)
    try waitFor("automatic Markdown failure") { fallbackURLs == [brokenImageURL, brokenMarkdownURL] && mode.selectedSegment == 1 }
    controller.inspect(binaryTextURL, onAutomaticRenderFailure: recordFallback)
    try waitFor("automatic Text decode failure") { fallbackURLs == [brokenImageURL, brokenMarkdownURL, binaryTextURL] && mode.selectedSegment == 1 }
    controller.inspect(binaryURL) { url in
        fallbackURLs.append(url)
        controller.inspect(jsonURL)
        return true
    }
    try waitFor("an automatic fallback with a reentrant replacement") {
        fallbackURLs.last == binaryURL && window.isVisible && mode.selectedSegment == 0 && textView.string.contains("Lister format fixture")
    }
    controller.inspect(binaryURL) { url in
        controller.inspect(url)
        return true
    }
    try waitFor("the same file reopened by the fallback") { window.isVisible && mode.selectedSegment == 1 && scroll.documentView is NSTableView }
    controller.inspect(binaryURL) { url in fallbackURLs.append(url); return true }
    try waitFor("automatic Hex handing off and dismissing its Lister") { !window.isVisible && fallbackURLs.last == binaryURL }
    let callsBeforeAutomation = fallbackURLs.count
    ViewChangeTurn.automation { controller.inspect(pdfURL, onAutomaticRenderFailure: recordFallback) }
    try waitFor("an automation-selected PDF in Hex") { window.isVisible && mode.selectedSegment == 1 && scroll.documentView is NSTableView }
    ViewChangeTurn.automation { controller.inspect(htmlURL, onAutomaticRenderFailure: recordFallback) }
    try waitFor("an automation-selected HTML file in Text") { mode.selectedSegment == 0 && textView.string == htmlSource }
    guard controller.showsAutomationChosenFile, quickLook() == nil, findView("inspector-web-view", in: content) == nil,
          fallbackURLs.count == callsBeforeAutomation else { throw smokeError("Automation activated an external renderer or fallback.") }
    ViewChangeTurn.automation { controller.inspect(svgURL, onAutomaticRenderFailure: recordFallback) }
    try waitFor("an automation-selected SVG as inert source") {
        mode.selectedSegment == 0 && quickLook() == nil && textView.string.contains("<svg")
    }
    guard fallbackURLs.count == callsBeforeAutomation else { throw smokeError("An automation-selected SVG triggered a fallback app.") }
    markdownFixture.resetRecordedPaths()
    ViewChangeTurn.automation { controller.inspect(markdownURL, onAutomaticRenderFailure: recordFallback) }
    try waitFor("automation's inert Markdown preview") {
        mode.selectedSegment == 5 && isInertSmokeMarkdown(scroll.documentView as? NSTextView)
    }
    guard markdownFixture.recordedPaths().isEmpty else { throw smokeError("The native viewer requested a loopback asset under automation.") }
    print("SMOKE ASSERT PASS: request-scoped fallback honors forced modes, replacement requests and automation provenance")
}

private func smokePNGData(width: Int = 64, height: Int = 32) throws -> Data {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                        isPlanar: false, colorSpaceName: .deviceRGB,
                                        bytesPerRow: 0, bitsPerPixel: 0),
          let bytes = bitmap.bitmapData else { throw smokeError("Could not allocate fixture PNG.") }
    bytes.initialize(repeating: 0, count: bitmap.bytesPerPlane)
    bitmap.setColor(NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1), atX: width / 2, y: height / 2)
    guard let png = bitmap.representation(using: .png, properties: [:]) else { throw smokeError("Could not encode fixture PNG.") }
    return png
}

private final class SmokeMarkdownHTTPFixture: @unchecked Sendable {
    let source: String
    private let descriptor: Int32
    private let pngData: Data
    private let lock = NSLock()
    private var stopRequested = false
    private var paths: [String] = []
    private let acceptQueue = DispatchQueue(label: "wscommander.smoke.markdown-http")

    init(localImageName: String? = "local.png", remotePNG: Data) throws {
        let descriptor = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw smokeError("Could not create a loopback preview probe.") }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        var addressLength = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(descriptor, $0, addressLength) }
        }
        let resolved = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.getsockname(descriptor, $0, &addressLength) }
        }
        guard bound == 0, resolved == 0, Darwin.listen(descriptor, 8) == 0,
              fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0, address.sin_port != 0 else {
            Darwin.close(descriptor)
            throw smokeError("Could not listen on a loopback port for preview requests.")
        }
        self.descriptor = descriptor
        self.pngData = remotePNG
        let base = "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))"
        let localMarkdown = localImageName.map { " and ![local alt](\($0))" } ?? ""
        self.source = """
            # Native heading

            A **bold** word, [loopback link](\(base)/link), ![alt text](\(base)/remote.png)\(localMarkdown).

            - List item

            ```swift
            let code = 1
            ```

            <script>new Image().src = "\(base)/script";</script>
            <img src="\(base)/html-image">
            """
        startAcceptLoop()
    }

    private func startAcceptLoop() {
        acceptQueue.async { [weak self] in
            while let self, !self.isStopped() {
                var pfd = pollfd(fd: self.descriptor, events: Int16(POLLIN), revents: 0)
                let ready = Darwin.poll(&pfd, 1, 50)
                if ready <= 0 { continue }
                let client = Darwin.accept(self.descriptor, nil, nil)
                if client >= 0 { self.handle(client: client) }
            }
        }
    }

    private func handle(client: Int32) {
        defer { Darwin.close(client) }
        _ = fcntl(client, F_SETFL, 0)
        var buffer = [UInt8](repeating: 0, count: 4096)
        let readCount = Darwin.read(client, &buffer, buffer.count)
        guard readCount > 0 else { return }
        let request = String(decoding: buffer.prefix(readCount), as: UTF8.self)
        let firstLine = request.split(separator: "\r\n", maxSplits: 1).first ?? Substring(request)
        let parts = firstLine.split(separator: " ")
        let path = parts.count >= 2 ? String(parts[1]) : "/"
        lock.lock()
        let active = !stopRequested
        if active { paths.append(path) }
        lock.unlock()
        guard active else { return }

        let header: String
        let body: Data
        if path == "/remote.png" {
            body = pngData
            header = "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        } else {
            body = Data()
            header = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        }
        _ = Data(header.utf8).withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return -1 }
            return Darwin.write(client, base, raw.count)
        }
        if !body.isEmpty {
            _ = body.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.write(client, base, raw.count)
            }
        }
    }

    private func isStopped() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopRequested
    }

    func recordedPaths() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return paths
    }

    func resetRecordedPaths() {
        lock.lock()
        defer { lock.unlock() }
        paths.removeAll()
    }

    func stop() {
        lock.lock()
        let already = stopRequested
        stopRequested = true
        lock.unlock()
        guard !already else { return }
        Darwin.close(descriptor)
    }

    deinit { stop() }
}

@MainActor
private func smokeMarkdownAttachmentImages(in view: NSTextView?) -> [NSImage] {
    guard let storage = view?.textStorage else { return [] }
    var images: [NSImage] = []
    storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
        if let attachment = value as? NSTextAttachment, let image = attachment.image {
            images.append(image)
        }
    }
    return images
}

@MainActor
private func smokeMarkdownHasLinks(in view: NSTextView?) -> Bool {
    guard let storage = view?.textStorage else { return false }
    var found = false
    storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { value, _, stop in
        if value != nil { found = true; stop.pointee = true }
    }
    return found
}

@MainActor
private func smokeStorageHasMultipleColors(_ view: NSTextView) -> Bool {
    guard let storage = view.textStorage else { return false }
    var colors: Set<String> = []
    storage.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
        guard let color = (value as? NSColor)?.usingColorSpace(.sRGB) else { return }
        colors.insert("\(Int(round(color.redComponent * 255)))-\(Int(round(color.greenComponent * 255)))-\(Int(round(color.blueComponent * 255)))")
    }
    return colors.count >= 2
}

@MainActor
private func smokeEditorHasSyntaxHighlighting(in view: NSTextView) -> Bool {
    var colors: Set<String> = []
    if let textLayoutManager = view.textLayoutManager,
       let contentStorage = textLayoutManager.textContentManager as? NSTextContentStorage {
        textLayoutManager.enumerateRenderingAttributes(from: contentStorage.documentRange.location, reverse: false) { _, attributes, _ in
            if let color = (attributes[.foregroundColor] as? NSColor)?.usingColorSpace(.sRGB) {
                colors.insert("\(Int(round(color.redComponent * 255)))-\(Int(round(color.greenComponent * 255)))-\(Int(round(color.blueComponent * 255)))")
            }
            return true
        }
    }
    if colors.isEmpty, let layoutManager = view.layoutManager {
        let len = (view.string as NSString).length
        var index = 0
        while index < len {
            var effective = NSRange()
            let attrs = layoutManager.temporaryAttributes(atCharacterIndex: index, longestEffectiveRange: &effective, in: NSRange(location: 0, length: len))
            if let color = (attrs[.foregroundColor] as? NSColor)?.usingColorSpace(.sRGB) {
                colors.insert("\(Int(round(color.redComponent * 255)))-\(Int(round(color.greenComponent * 255)))-\(Int(round(color.blueComponent * 255)))")
            }
            index = max(index + 1, NSMaxRange(effective))
        }
    }
    return colors.count >= 2
}

@MainActor
private func isInertSmokeMarkdown(_ view: NSTextView?) -> Bool {
    guard let view, let storage = view.textStorage, !view.isEditable,
          storage.string.hasPrefix("Native heading"), storage.string.contains("• List item"),
          storage.string.contains("let code = 1"), storage.string.contains("loopback link"),
          storage.string.contains("alt text"), !storage.string.contains("**bold**") else { return false }
    let title = storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
    let bodyRange = (storage.string as NSString).range(of: "word")
    guard bodyRange.location != NSNotFound else { return false }
    let body = storage.attribute(.font, at: bodyRange.location, effectiveRange: nil) as? NSFont
    guard let title, let body, title.pointSize > body.pointSize else { return false }
    var hasActiveAttributes = false
    storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length)) { attributes, _, stop in
        if attributes[.link] != nil || attributes[.attachment] != nil { hasActiveAttributes = true; stop.pointee = true }
    }
    return !hasActiveAttributes
}
private struct SmokeTrashCapabilityProvider: TrashCapabilityProviding {
    let noTrashRoot: URL

    func trashDirectory(for itemURL: URL) throws -> URL {
        let root = noTrashRoot.standardizedFileURL.path
        let path = itemURL.standardizedFileURL.path
        if path == root || path.hasPrefix(root + "/") {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFeatureUnsupportedError)
        }
        return try SystemTrashCapabilityProvider().trashDirectory(for: itemURL)
    }
}
