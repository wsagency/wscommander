import Foundation
import XCTest
@testable import WscommanderCore

final class ExternalArchiverTests: XCTestCase {
    private final class FailingReplacementFileManager: FileManager {
        let replacementURL: URL
        var didFailReplacement = false

        init(replacementURL: URL) { self.replacementURL = replacementURL }

        override func moveItem(at srcURL: URL, to dstURL: URL) throws {
            if dstURL == replacementURL && !didFailReplacement {
                didFailReplacement = true
                throw CocoaError(.fileWriteUnknown)
            }
            try super.moveItem(at: srcURL, to: dstURL)
        }
    }

    func testReplaceRestoresOriginalWhenInstallingExtractedItemFails() throws {
        let (root, executable, archive, definition) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let target = destination.appendingPathComponent("dir/space name.txt")
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("original contents".utf8).write(to: target)
        let failingFileManager = FailingReplacementFileManager(replacementURL: target)
        let backend = try ExternalArchiveBackend(archiveURL: archive, definition: definition, executablePath: executable.path)

        XCTAssertThrowsError(try backend.extract(paths: ["dir/space name.txt"], to: destination, conflict: .replace,
                                                 progress: nil, fileManager: failingFileManager))

        XCTAssertTrue(failingFileManager.didFailReplacement)
        XCTAssertEqual(try Data(contentsOf: target), Data("original contents".utf8))
    }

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
    func testExtractAllFallbackValidatesUnselectedArchiveMembers() throws {
        let listing = #"{"lsarContents":[{"XADFileName":"safe.txt"},{"XADFileName":"../escape.txt"}]}"#
        let (root, executable, archive, definition) = try fixture(listingJSON: listing)
        defer { try? FileManager.default.removeItem(at: root) }
        let fallback = ExternalArchiverDefinition(id: definition.id, displayName: definition.displayName,
            extensions: definition.extensions, executable: definition.executable,
            templates: .init(list: definition.templates.list, extractAll: ["omit"]),
            listParser: definition.listParser)
        let backend = try ExternalArchiveBackend(archiveURL: archive, definition: fallback, executablePath: executable.path)
        XCTAssertThrowsError(try backend.extract(paths: ["safe.txt"], to: root.appendingPathComponent("out"),
                                                 conflict: .fail, progress: nil)) { error in
            XCTAssertTrue(error.localizedDescription.contains("../escape.txt"))
        }
    }

    func testLsarModificationDateIsParsed() throws {
        let json = #"{"lsarContents":[{"XADFileName":"dated.txt","XADFileSize":3,"XADLastModificationDate":"2026-10-22 12:34:56 +0000"}]}"#
        let (root, executable, archive, definition) = try fixture(listingJSON: json)
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = try ExternalArchiveBackend(archiveURL: archive, definition: definition, executablePath: executable.path)
        XCTAssertNotNil(backend.entries.first?.modificationDate)
    }

    func testBuiltInUnarNoDirectoryExtractionSemantics() throws {
        guard let builtin = ExternalArchiverDefinition.builtIns.first(where: { $0.id == "unar" }) else {
            XCTFail("Missing unar built-in")
            return
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = root.appendingPathComponent("fixture.rar")
        try Data("archive".utf8).write(to: archive)
        let executable = root.appendingPathComponent("fake-unar")
        let fixtureURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/ExternalArchivers/lsar.json")
        let script = #"""
#!/bin/sh
if [ "$1" = "-j" ]; then
  /bin/cat '\#(fixtureURL.path)'
  exit 0
fi
if [ "$1" != "-D" ] || [ "$2" != "-q" ] || [ "$3" != "-o" ] || [ "$5" != "--" ] || [ "$6" != '\#(archive.path)' ]; then exit 21; fi
destination="$4"
entry="$7"
mkdir -p "$destination/$(dirname "$entry")"
printf 'unar-fixture' > "$destination/$entry"
"""#
        try Data(script.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let templates = ExternalArchiverDefinition.Templates(list: builtin.templates.list,
            extractAll: builtin.templates.extractAll, extractEntries: builtin.templates.extractEntries,
            listExecutable: executable.path)
        let definition = ExternalArchiverDefinition(id: builtin.id, displayName: builtin.displayName,
            extensions: builtin.extensions, executable: executable.path, templates: templates, listParser: builtin.listParser)
        let backend = try ExternalArchiveBackend(archiveURL: archive, definition: definition, executablePath: executable.path)
        XCTAssertEqual(backend.children(of: "nested").map(\.path), ["nested/deeper/"])
        let destination = root.appendingPathComponent("out", isDirectory: true)
        let entry = "nested/deeper/space name.txt"
        let result = try backend.extract(paths: [entry], to: destination, conflict: .fail, progress: nil)
        XCTAssertEqual(result.extracted, [entry])
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent(entry), encoding: .utf8), "unar-fixture")
    }
    func testArchivePathWithPlaceholderLiteralsIsNotRescanned() throws {
        let (root, executable, archive, definition) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let literalArchive = root.appendingPathComponent("archive-{destination}-{password}.fake")
        try FileManager.default.copyItem(at: archive, to: literalArchive)
        let backend = try ExternalArchiveBackend(archiveURL: literalArchive, definition: definition,
                                                 executablePath: executable.path)
        let destination = root.appendingPathComponent("out-{archive}-{password}", isDirectory: true)
        let result = try backend.extract(paths: ["目录/é.txt"], to: destination, conflict: .fail, progress: nil)
        XCTAssertEqual(result.extracted, ["目录/é.txt"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent("目录/é.txt").path))
    }

    func testRequestedEntryMissingFromStagingFailsByName() throws {
        let (root, executable, archive, definition) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let omission = ExternalArchiverDefinition(id: definition.id, displayName: definition.displayName,
            extensions: definition.extensions, executable: definition.executable,
            templates: .init(list: definition.templates.list, extractAll: ["omit"],
                             extractEntries: ["omit"]), listParser: definition.listParser)
        let backend = try ExternalArchiveBackend(archiveURL: archive, definition: omission, executablePath: executable.path)
        XCTAssertThrowsError(try backend.extract(paths: ["目录/é.txt"], to: root.appendingPathComponent("out"),
                                                 conflict: .fail, progress: nil)) { error in
            XCTAssertTrue(error.localizedDescription.contains("目录/é.txt"))
        }
    }

    func testRecordedUnrarAndSevenZipListingsExposeStructuredMetadataAndChildren() throws {
        for (tool, fixtureName, builtInID, firstArgument, secondArgument) in [
            ("unrar", "unrar-lt.txt", "unrar", "lt", "--"),
            ("7zz", "7zz-slt.txt", "7zz", "l", "-slt")
        ] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let archive = root.appendingPathComponent("fixture")
            try Data("archive".utf8).write(to: archive)
            let fixtureURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("Fixtures/ExternalArchivers/\(fixtureName)")
            let executable = root.appendingPathComponent("fake-\(tool)")
            let script = #"""
#!/bin/sh
if [ "$1" = "x" ]; then
  if [ '\#(tool)' = "unrar" ]; then
    if [ "$2" != "-y" ] || [ "$3" != "-p-" ] || [ "$4" != "--" ] || [ "$5" != '\#(archive.path)' ]; then exit 10; fi
    entry="$6"
    destination="$7"
    case "$destination" in */) ;; *) exit 11 ;; esac
  else
    if [ "$2" != "-y" ] || [ "$4" != '\#(archive.path)' ] || [ "$5" != "--" ]; then exit 12; fi
    case "$3" in -o*) destination="${3#-o}" ;; *) exit 13 ;; esac
    entry="$6"
  fi
  mkdir -p "$destination/$(dirname "$entry")"
  printf 'recorded-fixture' > "$destination/$entry"
  exit 0
fi
if [ "$1" != '\#(firstArgument)' ] || [ "$2" != '\#(secondArgument)' ]; then exit 8; fi
if [ '\#(tool)' = "unrar" ]; then
  if [ "$3" != '\#(archive.path)' ]; then exit 9; fi
else
  if [ "$3" != "--" ] || [ "$4" != '\#(archive.path)' ]; then exit 9; fi
fi
/bin/cat '\#(fixtureURL.path)'
"""#
            try Data(script.utf8).write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
            guard let builtin = ExternalArchiverDefinition.builtIns.first(where: { $0.id == builtInID }) else {
                XCTFail("Missing built-in \(builtInID)")
                continue
            }
            let definition = ExternalArchiverDefinition(id: builtin.id, displayName: builtin.displayName,
                extensions: builtin.extensions, executable: executable.path, templates: builtin.templates,
                listParser: builtin.listParser)
            let backend = try ExternalArchiveBackend(archiveURL: archive, definition: definition, executablePath: executable.path)
            XCTAssertTrue(backend.entries.contains(where: { $0.path == "nested/deeper" && $0.isDirectory }))
            XCTAssertEqual(backend.children(of: "nested").first?.path, "nested/deeper")
            XCTAssertEqual(backend.entries.first(where: { $0.path == "nested/deeper/space name.txt" })?.size, 42)
            XCTAssertNotNil(backend.entries.first(where: { $0.path == "nested/deeper/space name.txt" })?.modificationDate)
            XCTAssertTrue(backend.entries.first(where: { $0.path == "protected.bin" })?.isEncrypted ?? false)
            XCTAssertTrue(backend.entries.first(where: { $0.path == "link" })?.isSymlink ?? false)
            let destination = root.appendingPathComponent("out", isDirectory: true)
            let extracted = try backend.extract(paths: ["nested/deeper/space name.txt"], to: destination,
                                                conflict: .fail, progress: nil)
            XCTAssertEqual(extracted.extracted, ["nested/deeper/space name.txt"])
            XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("nested/deeper/space name.txt"),
                                       encoding: .utf8), "recorded-fixture")
        }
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
        let unknown = ExternalArchiverDefinition(id: "unknown", displayName: "Unknown", extensions: ["u"],
            executable: "/usr/bin/true", templates: .init(list: ["{archive}", "{surprise}"], extractAll: ["-x"]),
            listParser: .init(kind: .lsarJSON))
        XCTAssertEqual(unknown.validationError(), "template contains an unknown placeholder")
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
if [ "$1" = "omit" ]; then exit 0; fi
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