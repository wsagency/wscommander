import Foundation
import XCTest
@testable import WscommanderCore

final class ExternalArchiverTests: XCTestCase {
    func testFakeArchiverListsAndExtractsUnicodeSpacedAndLeadingDashNames() throws {
        let (root, executable, archive, definition) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = try ExternalArchiveBackend(archiveURL: archive, definition: definition, executablePath: executable.path)
        XCTAssertEqual(Set(backend.entries.map(\.path)), ["dir/space name.txt", "目录/é.txt", "-leading.txt"])
        let destination = root.appendingPathComponent("out", isDirectory: true)
        let result = try backend.extract(paths: ["dir/space name.txt", "目录/é.txt", "-leading.txt"],
                                         to: destination, conflict: .fail, progress: nil)
        XCTAssertEqual(Set(result.extracted), ["dir/space name.txt", "目录/é.txt", "-leading.txt"])
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("目录/é.txt"), encoding: .utf8), "fixture-bytes")
    }

    func testStoreMergesByIDAndReportsInvalidDefinitions() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ExternalArchiverStore(url: root.appendingPathComponent("archivers.json"))
        let builtIn = ExternalArchiverDefinition(id: "custom", displayName: "Built in", extensions: ["old"],
            executable: "/usr/bin/true", templates: .init(list: ["-l"], extractAll: ["-x"]),
            listParser: .init(kind: .regex, pattern: "(?<name>.+)"))
        let valid = ExternalArchiverDefinition(id: "custom", displayName: "Custom", extensions: ["custom"],
            executable: "/usr/bin/true", templates: .init(list: ["-l"], extractAll: ["-x"]),
            listParser: .init(kind: .regex, pattern: "(?<name>.+)"))
        let invalid = ExternalArchiverDefinition(id: "broken", displayName: "Broken", extensions: ["broken"],
            executable: "/usr/bin/true", templates: .init(list: [], extractAll: []),
            listParser: .init(kind: .regex, pattern: "(?<name>.+)"))
        try store.save([valid, invalid])
        let loaded = try store.load(builtIns: [builtIn])
        XCTAssertEqual(loaded.definitions.map(\.id), ["custom"])
        XCTAssertEqual(loaded.definitions.first?.displayName, "Custom")
        XCTAssertEqual(loaded.invalidDefinitions, ["broken: list and extractAll templates are required"])
    }

    func testDefinitionRequiresAddAndDeleteTogether() {
        let definition = ExternalArchiverDefinition(id: "partial", displayName: "Partial", extensions: ["p"],
            executable: "/usr/bin/true", templates: .init(list: ["-l"], extractAll: ["-x"], add: ["-a"]),
            listParser: .init(kind: .regex, pattern: "(?<name>.+)"))
        XCTAssertEqual(definition.validationError(), "add and delete templates must be provided together")
        XCTAssertFalse(definition.isWritable)
    }

    func testUnavailableExecutableNamesTheRequiredTool() throws {
        let (_, _, archive, definition) = try fixture(executableName: "missing-archiver-for-test")
        XCTAssertThrowsError(try ExternalArchiveBackend(archiveURL: archive, definition: definition)) { error in
            XCTAssertTrue(error.localizedDescription.contains("missing-archiver-for-test"))
        }
    }
    func testMagicOffsetAndMultipartExtensionMatchDefinitions() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let archive = root.appendingPathComponent("fixture.multi.part.arc")
        try Data([0, 0, 0, 0, 0x41, 0x52, 0x43, 0x21]).write(to: archive)
        let definition = ExternalArchiverDefinition(id: "magic", displayName: "Magic", extensions: ["multi.part.arc"],
            magic: .init(offset: 4, hexBytes: "41524321"), executable: "/usr/bin/true",
            templates: .init(list: ["list"], extractAll: ["extract"]),
            listParser: .init(kind: .lsarJSON))
        let registry = ArchiveBackendRegistry(definitions: [definition])
        XCTAssertTrue(registry.matchesFilename(archive))
        XCTAssertEqual(try registry.definition(for: archive)?.id, "magic")
        let signatureOnly = root.appendingPathComponent("signature-only.bin")
        try Data([0, 0, 0, 0, 0x41, 0x52, 0x43, 0x21]).write(to: signatureOnly)
        XCTAssertTrue(registry.matchesMagic(at: signatureOnly))
        XCTAssertEqual(try registry.definition(for: signatureOnly)?.id, "magic")
    }

    func testCorruptDefinitionsAreBackedUp() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("archivers.json")
        try Data("{".utf8).write(to: file)
        let result = try ExternalArchiverStore(url: file).load(builtIns: [])
        XCTAssertNotNil(result.diagnostic)
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.backupURL!.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testNonzeroListingExitSurfacesStderr() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let executable = root.appendingPathComponent("bad-archiver")
        try Data("#!/bin/sh\nprintf 'listing rejected' >&2\nexit 9\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let archive = root.appendingPathComponent("fixture.bad")
        try Data("archive".utf8).write(to: archive)
        let definition = ExternalArchiverDefinition(id: "bad", displayName: "Bad", extensions: ["bad"],
            executable: executable.path, templates: .init(list: ["list"], extractAll: ["extract"]),
            listParser: .init(kind: .lsarJSON))
        XCTAssertThrowsError(try ExternalArchiveBackend(archiveURL: archive, definition: definition)) { error in
            XCTAssertTrue(error.localizedDescription.contains("listing rejected"))
        }
    }

    func testReadOnlyDefinitionRejectsRewriteExplicitly() throws {
        let (root, executable, archive, definition) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = try ExternalArchiveBackend(archiveURL: archive, definition: definition, executablePath: executable.path)
        XCTAssertFalse(backend.isWritable)
        XCTAssertThrowsError(try backend.rewrite(archiveURL: archive, format: nil,
                                                  at: root.appendingPathComponent("staged"),
                                                  plan: ArchiveMutationPlan(), progress: nil)) { error in
            XCTAssertTrue(error.localizedDescription.localizedCaseInsensitiveContains("read-only"))
        }
    }

    func testWritableDefinitionInvokesDeleteTemplate() throws {
        let (root, executable, archive, base) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let definition = ExternalArchiverDefinition(id: "fake-writable", displayName: "Fake writable", extensions: ["fake"],
            executable: executable.path,
            templates: .init(list: base.templates.list, extractAll: base.templates.extractAll,
                             extractEntries: base.templates.extractEntries,
                             add: ["mutate", "{archive}", "{entries}"],
                             delete: ["mutate", "{archive}", "{entries}"]),
            listParser: base.listParser)
        let backend = try ExternalArchiveBackend(archiveURL: archive, definition: definition, executablePath: executable.path)
        XCTAssertTrue(backend.isWritable)
        let staged = root.appendingPathComponent("staged.fake")
        var plan = ArchiveMutationPlan()
        plan.removals.insert("dir/space name.txt")
        _ = try backend.rewrite(archiveURL: archive, format: nil, at: staged, plan: plan, progress: nil)
        XCTAssertEqual(try String(contentsOf: staged, encoding: .utf8), "mutated")
    }

    func testTraversalAndSymlinkEntriesAreRejectedBeforeExtraction() throws {
        for listing in [
            #"{"lsarContents":[{"XADFileName":"../escape.txt"}]}"#,
            #"{"lsarContents":[{"XADFileName":"link","XADFileType":"Symbolic Link"}]}"#
        ] {
            let (root, executable, archive, definition) = try fixture(listingJSON: listing)
            defer { try? FileManager.default.removeItem(at: root) }
            let backend = try ExternalArchiveBackend(archiveURL: archive, definition: definition, executablePath: executable.path)
            XCTAssertThrowsError(try backend.extract(paths: nil, to: root.appendingPathComponent("out"),
                                                      conflict: .fail, progress: nil)) { error in
                XCTAssertTrue(error.localizedDescription.contains("unsafe path"))
            }
        }
    }

    func testAvailableRealArchiverCanReadAndExtractTinyFixture() throws {
        let unar = ExternalArchiverExecutable.resolve("unar")
        let lsar = ExternalArchiverExecutable.resolve("lsar")
        let sevenZip = ExternalArchiverExecutable.resolve("7zz") ?? ExternalArchiverExecutable.resolve("7z")
        guard (unar != nil && lsar != nil) || sevenZip != nil else {
            throw XCTSkip("No supported real external archiver is installed.")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("real tool fixture.txt")
        try Data("real tool fixture bytes".utf8).write(to: source)
        let archive = root.appendingPathComponent("real-tool-fixture.zip")
        _ = try ZipArchiveWriter.create(from: [source], at: archive)
        let definition: ExternalArchiverDefinition
        let executable: String
        if let unar, let lsar {
            executable = unar
            definition = ExternalArchiverDefinition(id: "real-unarchiver", displayName: "The Unarchiver",
                extensions: ["zip"], executable: unar,
                templates: .init(list: ["-j", "{archive}"],
                                 extractAll: ["-o", "{destination}", "{archive}"],
                                 extractEntries: ["-o", "{destination}", "{archive}", "{entries}"],
                                 listExecutable: lsar),
                listParser: .init(kind: .lsarJSON))
        } else {
            executable = sevenZip!
            definition = ExternalArchiverDefinition(id: "real-7zip", displayName: "7-Zip",
                extensions: ["zip"], executable: executable,
                templates: .init(list: ["l", "-slt", "{archive}"],
                                 extractAll: ["x", "-y", "-o{destination}", "{archive}"],
                                 extractEntries: ["x", "-y", "-o{destination}", "{archive}", "--", "{entries}"]),
                listParser: .init(kind: .regex, pattern: "^Path = (?<name>.+)$"))
        }
        let backend = try ExternalArchiveBackend(archiveURL: archive, definition: definition, executablePath: executable)
        XCTAssertTrue(backend.entries.contains(where: { $0.path.hasSuffix(source.lastPathComponent) }))
        let output = root.appendingPathComponent("real-tool-output", isDirectory: true)
        _ = try backend.extract(paths: [source.lastPathComponent], to: output, conflict: .fail, progress: nil)
        XCTAssertEqual(try Data(contentsOf: output.appendingPathComponent(source.lastPathComponent)),
                       Data("real tool fixture bytes".utf8))
    }

    private func fixture(executableName: String? = nil,
                         listingJSON: String = #"{"lsarContents":[{"XADFileName":"dir/space name.txt","XADFileSize":13},{"XADFileName":"目录/é.txt","XADFileSize":13},{"XADFileName":"-leading.txt","XADFileSize":13}]}"#)
        throws -> (URL, URL, URL, ExternalArchiverDefinition) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let executable = root.appendingPathComponent("fake-archiver")
        let script = #"""
#!/bin/sh
if [ "$1" = "list" ]; then
  printf '%s' '\#(listingJSON)'
  exit 0
fi
if [ "$1" = "mutate" ]; then
  printf 'mutated' > "$2"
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
  printf 'fixture-bytes' > "$destination/$name"
done
"""#
        try Data(script.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let archive = root.appendingPathComponent("fixture.fake")
        try Data("archive".utf8).write(to: archive)
        let definition = ExternalArchiverDefinition(id: "fake", displayName: "Fake", extensions: ["fake"],
            executable: executableName ?? executable.path,
            templates: .init(list: ["list", "{archive}"],
                             extractAll: ["extract", "{destination}", "{archive}", "--", "{entries}"],
                             extractEntries: ["extract", "{destination}", "{archive}", "--", "{entries}"]),
            listParser: .init(kind: .lsarJSON))
        return (root, executable, archive, definition)
    }
}