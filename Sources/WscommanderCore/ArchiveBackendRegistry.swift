import Foundation

/// Selects one reader backend for an archive. Native ZIP/TAR and system bsdtar win when available.
public struct ArchiveBackendRegistry: Sendable {
    public let definitions: [ExternalArchiverDefinition]
    private let knownDefinitions: [ExternalArchiverDefinition]
    public init(definitions: [ExternalArchiverDefinition]) {
        self.definitions = definitions
        self.knownDefinitions = definitions
    }
    private init(definitions: [ExternalArchiverDefinition], knownDefinitions: [ExternalArchiverDefinition]) {
        self.definitions = definitions
        self.knownDefinitions = knownDefinitions
    }

    public static let shared: ArchiveBackendRegistry = {
        (try? load().registry) ?? ArchiveBackendRegistry(definitions: ExternalArchiverDefinition.builtIns)
    }()

    public static func userDefinitionsURL(fileManager: FileManager = .default) throws -> URL {
        guard let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw CocoaError(.fileNoSuchFile)
        }
        return support.appendingPathComponent("Wscommander", isDirectory: true).appendingPathComponent("archivers.json")
    }

    public static func load(from url: URL? = nil) throws -> (registry: Self, result: ExternalArchiverLoadResult) {
        let store = ExternalArchiverStore(url: try url ?? userDefinitionsURL())
        let result = try store.load()
        return (Self(definitions: result.definitions, knownDefinitions: result.knownDefinitions), result)
    }

    public func matchesFilename(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        return knownDefinitions.contains { definition in
            definition.extensions.contains { name.hasSuffix("." + $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))) }
        }
    }
    func matchesMagic(at url: URL) -> Bool {
        let signatures = knownDefinitions.compactMap { definition -> (Int, Data)? in
            guard let magic = definition.magic, let bytes = magic.bytes else { return nil }
            return (magic.offset, bytes)
        }
        guard !signatures.isEmpty, let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        for (offset, expected) in signatures {
            do {
                try file.seek(toOffset: UInt64(offset))
                if (try file.read(upToCount: expected.count) ?? Data()) == expected { return true }
            } catch { continue }
        }
        return false
    }


    public func definition(for url: URL) throws -> ExternalArchiverDefinition? {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let candidates = knownDefinitions
        let activeIDs = Set(definitions.map(\.id))
        let matchingMagic = candidates.filter { definition in
            guard let magic = definition.magic, let expected = magic.bytes else { return false }
            do {
                try file.seek(toOffset: UInt64(magic.offset))
                return (try file.read(upToCount: expected.count) ?? Data()) == expected
            } catch { return false }
        }
        if let activeMagic = matchingMagic.first(where: { activeIDs.contains($0.id) }) { return activeMagic }
        if let inactiveMagic = matchingMagic.first { return inactiveMagic }

        let name = url.lastPathComponent.lowercased()
        return candidates.filter { definition in
            definition.extensions.contains {
                name.hasSuffix("." + $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")))
            }
        }.sorted {
            let leftLength = $0.extensions.map(\.count).max() ?? 0
            let rightLength = $1.extensions.map(\.count).max() ?? 0
            if leftLength != rightLength { return leftLength > rightLength }
            let leftActive = activeIDs.contains($0.id)
            let rightActive = activeIDs.contains($1.id)
            if leftActive != rightActive { return leftActive }
            let leftPriority = Self.definitionPriority($0)
            let rightPriority = Self.definitionPriority($1)
            if leftPriority != rightPriority { return leftPriority < rightPriority }
            return $0.id < $1.id
        }.first
    }
    private static func definitionPriority(_ definition: ExternalArchiverDefinition) -> Int {
        switch definition.id {
        case "unar": 0
        case "unrar": 1
        case "7zz": 2
        case "7z": 3
        default: 4
        }
    }

    func backend(at url: URL) throws -> (any ArchiveBackend)? {
        let format = try ArchiveFormat.detect(at: url)
        let definition = try definition(for: url)
        if format == .zip { return ZipArchiveBackend(archive: try ZipArchive(url: url)) }
        if format == .tar {
            let tar = try TarArchive(url: url)
            if tar.entries.contains(where: { $0.path.contains("\u{fffd}") }) {
                return BsdtarArchiveBackend(archive: try BsdtarArchiveReader(url: url, format: .tar))
            }
            return TarArchiveBackend(archive: tar)
        }
        if let format, BsdtarArchiveReader.isProcessBacked(format) {
            do { return BsdtarArchiveBackend(archive: try BsdtarArchiveReader(url: url, format: format)) }
            catch {
                guard let definition else { throw error }
                guard ExternalArchiverExecutable.resolve(definition.executable) != nil else {
                    throw ExternalArchiveError.unavailable(definition.executable)
                }
            }
        }
        guard let definition else { return nil }
        return try ExternalArchiveBackend(archiveURL: url, definition: definition)
    }
    func writableBackend(at url: URL) throws -> (any ArchiveBackend)? {
        let format = try ArchiveFormat.detect(at: url)
        if format == .zip || format == .tar || format?.isModifiable == true {
            return try backend(at: url)
        }
        if let definition = try definition(for: url), definition.isWritable {
            return try ExternalArchiveBackend(archiveURL: url, definition: definition)
        }
        return try backend(at: url)
    }
}
