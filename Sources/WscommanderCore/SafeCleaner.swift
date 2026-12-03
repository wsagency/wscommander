import Darwin
import Foundation

// MARK: - Public model

/// The three kinds of cleaner scans.
public enum CleanerSection: String, CaseIterable, Codable, Sendable {
    case caches
    case projectArtifacts
    case oldInstallers
}

/// What a cleaner item is. The AppKit layer presents localized names based on the case.
public enum CleanerCategory: String, CaseIterable, Codable, Sendable, Hashable {
    case xcodeDerivedData
    case xcodeArchives
    case xcodeDeviceSupport
    case homebrewCache
    case npmCache
    case pnpmCache
    case yarnCache
    case cargoCache
    case pythonCache
    case cocoaPodsCache
    case gradleCache
    case swiftPMCache
    case userAppCaches
    case orphanedAppLeftovers
    case projectArtifact
    case oldInstaller
}

/// `safe` items are rebuilt or downloaded again when needed; `review` items may hold something
/// the user wants to keep and are never selected by default.
public enum CleanerSafetyLevel: String, Codable, Sendable, Hashable {
    case safe
    case review
}

/// One file or folder the cleaner proposes to move to the Trash.
public struct CleanerItem: Identifiable, Equatable, Sendable, Hashable {
    public var id: String { url.standardizedFileURL.path }
    public let url: URL
    public let displayName: String
    public let detailPath: String
    public let section: CleanerSection
    public let category: CleanerCategory
    public let sizeBytes: UInt64
    public let modifiedAt: Date?
    public let safety: CleanerSafetyLevel
    public let reason: String
    public let isSelectedByDefault: Bool

    public init(
        url: URL,
        displayName: String,
        detailPath: String,
        section: CleanerSection,
        category: CleanerCategory,
        sizeBytes: UInt64,
        modifiedAt: Date?,
        safety: CleanerSafetyLevel,
        reason: String,
        isSelectedByDefault: Bool
    ) {
        self.url = url
        self.displayName = displayName
        self.detailPath = detailPath
        self.section = section
        self.category = category
        self.sizeBytes = sizeBytes
        self.modifiedAt = modifiedAt
        self.safety = safety
        self.reason = reason
        self.isSelectedByDefault = isSelectedByDefault
    }
}

/// The items of one scan.
public struct CleanerScanResult: Equatable, Sendable {
    public let section: CleanerSection
    public let items: [CleanerItem]
    public let inaccessibleLocations: [URL]
    public let skippedWhitelistedCount: Int
    public let totalBytes: UInt64

    public init(section: CleanerSection, items: [CleanerItem], inaccessibleLocations: [URL], skippedWhitelistedCount: Int) {
        self.section = section
        self.items = items
        self.inaccessibleLocations = inaccessibleLocations
        self.skippedWhitelistedCount = skippedWhitelistedCount
        totalBytes = items.reduce(0) { $0 &+ $1.sizeBytes }
    }
}

/// Paths the user never wants the cleaner to propose, with everything inside them.
public struct CleanerWhitelist: Codable, Equatable, Sendable {
    public var paths: [String]

    public init(paths: [String] = []) {
        var normalized: [String] = []
        for path in paths.map(Self.normalize) where !normalized.contains(path) { normalized.append(path) }
        self.paths = normalized
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(paths: try container.decodeIfPresent([String].self, forKey: .paths) ?? [])
    }

    static func normalize(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    /// Whether the URL or one of the folders containing it is whitelisted.
    public func contains(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return paths.contains { CleanupFileSystem.isPath(path, inside: Self.normalize($0)) }
    }

    public mutating func add(_ url: URL) {
        let path = url.standardizedFileURL.path
        if !paths.contains(path) { paths.append(path) }
    }

    public mutating func remove(_ url: URL) {
        let path = url.standardizedFileURL.path
        paths.removeAll { Self.normalize($0) == path }
    }
}

/// Reads and writes the whitelist as JSON.
public final class CleanerWhitelistStore: Sendable {
    public let fileURL: URL

    /// `~/Library/Application Support/Wscommander/cleaner-whitelist.json`.
    public static var defaultFileURL: URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Application Support/Wscommander", isDirectory: true)
            .appendingPathComponent("cleaner-whitelist.json")
    }

    public init(fileURL: URL = CleanerWhitelistStore.defaultFileURL) {
        self.fileURL = fileURL
    }

    /// The saved whitelist, or an empty one when none was saved or the file cannot be read.
    public func load() -> CleanerWhitelist {
        guard let data = try? Data(contentsOf: fileURL),
              let whitelist = try? JSONDecoder().decode(CleanerWhitelist.self, from: data) else {
            return CleanerWhitelist()
        }
        return whitelist
    }

    public func save(_ whitelist: CleanerWhitelist) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(whitelist).write(to: fileURL, options: .atomic)
    }
}

/// A folder name that build tools recreate, optionally only next to one of `markerFiles`.
public struct ProjectArtifactRule: Equatable, Sendable, Hashable {
    public let directoryName: String
    public let ecosystem: String
    public let markerFiles: [String]

    public init(directoryName: String, ecosystem: String, markerFiles: [String]) {
        self.directoryName = directoryName
        self.ecosystem = ecosystem
        self.markerFiles = markerFiles
    }

    public static let defaultRules: [ProjectArtifactRule] = [
        ProjectArtifactRule(directoryName: "node_modules", ecosystem: "Node.js", markerFiles: []),
        ProjectArtifactRule(directoryName: "target", ecosystem: "Rust/Maven", markerFiles: ["Cargo.toml", "pom.xml"]),
        ProjectArtifactRule(directoryName: ".build", ecosystem: "SwiftPM", markerFiles: ["Package.swift"]),
        ProjectArtifactRule(directoryName: "DerivedData", ecosystem: "Xcode", markerFiles: []),
        ProjectArtifactRule(directoryName: ".next", ecosystem: "Next.js", markerFiles: ["package.json"]),
        ProjectArtifactRule(directoryName: ".nuxt", ecosystem: "Nuxt", markerFiles: ["package.json"]),
        ProjectArtifactRule(directoryName: "dist", ecosystem: "Build Output", markerFiles: ["package.json", "tsconfig.json", "pyproject.toml"]),
        ProjectArtifactRule(directoryName: ".venv", ecosystem: "Python", markerFiles: []),
        ProjectArtifactRule(directoryName: "__pycache__", ecosystem: "Python", markerFiles: []),
        ProjectArtifactRule(directoryName: ".gradle", ecosystem: "Gradle", markerFiles: ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"]),
        ProjectArtifactRule(directoryName: "Pods", ecosystem: "CocoaPods", markerFiles: ["Podfile"])
    ]
}

/// The folders and clock the cleaner uses. Tests construct isolated environments.
public struct SafeCleanerEnvironment: Sendable {
    public let homeDirectory: URL
    public let userLibraryDirectory: URL
    public let applicationSearchDirectories: [URL]
    public let installerSearchDirectories: [URL]
    public let protectedLocations: ProtectedLocations
    public let now: @Sendable () -> Date

    public init(
        homeDirectory: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
        userLibraryDirectory: URL? = nil,
        applicationSearchDirectories: [URL]? = nil,
        installerSearchDirectories: [URL]? = nil,
        protectedLocations: ProtectedLocations? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.homeDirectory = homeDirectory
        self.userLibraryDirectory = userLibraryDirectory ?? homeDirectory.appendingPathComponent("Library", isDirectory: true)
        self.applicationSearchDirectories = applicationSearchDirectories ?? [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            homeDirectory.appendingPathComponent("Applications", isDirectory: true)
        ]
        self.installerSearchDirectories = installerSearchDirectories ?? ["Downloads", "Desktop", "Documents"].map {
            homeDirectory.appendingPathComponent($0, isDirectory: true)
        }
        self.protectedLocations = protectedLocations ?? ProtectedLocations(homeDirectory: homeDirectory.path)
        self.now = now
    }

    public static var live: SafeCleanerEnvironment { SafeCleanerEnvironment() }
}

// MARK: - Cleaner

public enum SafeCleaner {
    /// Known cache locations relative to the home folder (`~` stands for `homeDirectory`, `Library/`
    /// for `userLibraryDirectory`).
    private struct KnownLocation {
        let relativePath: String
        let inLibrary: Bool
        let category: CleanerCategory
        let safety: CleanerSafetyLevel
        let reason: String
    }

    private static let knownLocations: [KnownLocation] = [
        KnownLocation(relativePath: "Developer/Xcode/DerivedData", inLibrary: true, category: .xcodeDerivedData, safety: .safe, reason: "Xcode rebuilds derived data when needed"),
        KnownLocation(relativePath: "Developer/Xcode/Archives", inLibrary: true, category: .xcodeArchives, safety: .review, reason: "Xcode archives may be needed to symbolicate or resubmit builds"),
        KnownLocation(relativePath: "Developer/Xcode/iOS DeviceSupport", inLibrary: true, category: .xcodeDeviceSupport, safety: .review, reason: "Xcode downloads device support again when a device connects"),
        KnownLocation(relativePath: "Developer/Xcode/watchOS DeviceSupport", inLibrary: true, category: .xcodeDeviceSupport, safety: .review, reason: "Xcode downloads device support again when a device connects"),
        KnownLocation(relativePath: "Caches/Homebrew", inLibrary: true, category: .homebrewCache, safety: .safe, reason: "Homebrew downloads packages again when needed"),
        KnownLocation(relativePath: ".npm", inLibrary: false, category: .npmCache, safety: .safe, reason: "npm downloads packages again when needed"),
        KnownLocation(relativePath: "pnpm/store", inLibrary: true, category: .pnpmCache, safety: .safe, reason: "pnpm downloads packages again when needed"),
        KnownLocation(relativePath: "Caches/Yarn", inLibrary: true, category: .yarnCache, safety: .safe, reason: "Yarn downloads packages again when needed"),
        KnownLocation(relativePath: ".cargo/registry/cache", inLibrary: false, category: .cargoCache, safety: .safe, reason: "Cargo downloads crates again when needed"),
        KnownLocation(relativePath: "Caches/pip", inLibrary: true, category: .pythonCache, safety: .safe, reason: "pip downloads packages again when needed"),
        KnownLocation(relativePath: "Caches/uv", inLibrary: true, category: .pythonCache, safety: .safe, reason: "uv downloads packages again when needed"),
        KnownLocation(relativePath: "Caches/CocoaPods", inLibrary: true, category: .cocoaPodsCache, safety: .safe, reason: "CocoaPods downloads pods again when needed"),
        KnownLocation(relativePath: ".gradle/caches", inLibrary: false, category: .gradleCache, safety: .safe, reason: "Gradle downloads dependencies again when needed"),
        KnownLocation(relativePath: "Caches/org.swift.swiftpm", inLibrary: true, category: .swiftPMCache, safety: .safe, reason: "Swift Package Manager downloads packages again when needed")
    ]

    /// Entries of `~/Library/Caches` that are never offered as user application caches.
    private static let excludedCacheNames: Set<String> = [
        "cloudkit", "geoservices", "homebrew", "yarn", "pip", "uv", "cocoapods", "org.swift.swiftpm",
        "familycircle", "metadata", "com.crashlytics.data"
    ]

    /// Library entries that belong to macOS or developer tools and are never called leftovers.
    private static let criticalLeftoverNames: Set<String> = [
        "apple", "addressbook", "callhistorydb", "callhistorytransactions", "cloudkit", "cloudstorage",
        "crashreporter", "dock", "familycircle", "filesystemtools", "geoservices", "icloud", "knowledge",
        "mobilesync", "networkserviceproxy", "spotlight", "syncservices", "ubiquity", "xcode",
        "developer", "homebrew", "cocoapods", "org.swift.swiftpm", "jetbrains", "metadata", "pip", "uv", "yarn",
        "wscommander", "io.wsagency.wscommander"
    ]

    /// Developer tool and Xcode caches, user application caches, and leftovers of removed applications.
    public static func scanSystemAndDevCaches(
        whitelist: CleanerWhitelist = CleanerWhitelist(),
        environment: SafeCleanerEnvironment = .live
    ) -> CleanerScanResult {
        var collector = Collector(section: .caches, whitelist: whitelist, environment: environment)
        var knownPaths = Set<String>()
        for location in knownLocations {
            let base = location.inLibrary ? environment.userLibraryDirectory : environment.homeDirectory
            let url = base.appendingPathComponent(location.relativePath, isDirectory: true)
            knownPaths.insert(url.standardizedFileURL.path)
            guard CleanupFileSystem.fileType(url.path) == S_IFDIR else { continue }
            collector.add(url, displayName: displayName(for: location), detailPath: tildePath(url, home: environment.homeDirectory),
                          category: location.category, safety: location.safety, reason: location.reason)
        }

        let caches = environment.userLibraryDirectory.appendingPathComponent("Caches", isDirectory: true)
        let installed = installedBundleIdentifiers(in: environment.applicationSearchDirectories)
        var leftoverPaths = Set<String>()

        // Leftovers first, so a leftover cache is reported as a leftover rather than as an application cache.
        for folder in ["Application Support", "Caches", "Preferences", "Containers", "Saved Application State"] {
            let root = environment.userLibraryDirectory.appendingPathComponent(folder, isDirectory: true)
            switch CleanupFileSystem.list(root.path) {
            case .missing: continue
            case .inaccessible: collector.inaccessible.append(root)
            case .entries(let names):
                for name in names {
                    let url = root.appendingPathComponent(name)
                    guard !knownPaths.contains(url.standardizedFileURL.path),
                          let identifier = leftoverIdentifier(name), !isInstalled(identifier, installed: installed) else { continue }
                    leftoverPaths.insert(url.standardizedFileURL.path)
                    collector.add(url, displayName: name, detailPath: tildePath(url, home: environment.homeDirectory),
                                  category: .orphanedAppLeftovers, safety: .review,
                                  reason: "No installed application has bundle identifier \(identifier)")
                }
            }
        }

        if case .entries(let names) = CleanupFileSystem.list(caches.path) {
            for name in names {
                let url = caches.appendingPathComponent(name, isDirectory: true)
                let path = url.standardizedFileURL.path
                let lower = name.lowercased()
                guard !knownPaths.contains(path), !leftoverPaths.contains(path), !name.hasPrefix("."),
                      !lower.hasPrefix("com.apple."), !excludedCacheNames.contains(lower),
                      CleanupFileSystem.fileType(url.path) == S_IFDIR else { continue }
                collector.add(url, displayName: name, detailPath: tildePath(url, home: environment.homeDirectory),
                              category: .userAppCaches, safety: .safe, reason: "Application cache folder; applications recreate caches when needed")
            }
        }
        return collector.result()
    }

    /// Build output and dependency folders under `rootDirectory`, at most `maxDepth` folders deep.
    /// Links are not followed, matched folders are not entered, and version control internals are skipped.
    public static func scanProjectArtifacts(
        in rootDirectory: URL,
        maxDepth: Int = 6,
        rules: [ProjectArtifactRule] = ProjectArtifactRule.defaultRules,
        whitelist: CleanerWhitelist = CleanerWhitelist(),
        environment: SafeCleanerEnvironment = .live
    ) -> CleanerScanResult {
        var collector = Collector(section: .projectArtifacts, whitelist: whitelist, environment: environment)
        let root = rootDirectory.standardizedFileURL
        let rulesByName = Dictionary(rules.map { ($0.directoryName, $0) }, uniquingKeysWith: { first, _ in first })
        let skippedNames: Set<String> = [".git", ".hg", ".svn", ".bzr", ".Trash"]
        var pending: [(url: URL, depth: Int)] = []
        switch CleanupFileSystem.list(root.path) {
        case .missing: return collector.result()
        case .inaccessible:
            collector.inaccessible.append(root)
            return collector.result()
        case .entries: pending.append((root, 0))
        }
        while let (directory, depth) = pending.popLast() {
            let names: [String]
            switch CleanupFileSystem.list(directory.path) {
            case .missing: continue
            case .inaccessible: collector.inaccessible.append(directory); continue
            case .entries(let entries): names = entries
            }
            let nameSet = Set(names)
            for name in names {
                let url = directory.appendingPathComponent(name, isDirectory: true)
                guard CleanupFileSystem.fileType(url.path) == S_IFDIR else { continue }
                if let rule = rulesByName[name], rule.markerFiles.isEmpty || rule.markerFiles.contains(where: nameSet.contains) {
                    collector.add(url, displayName: name, detailPath: relativePath(url, to: root),
                                  category: .projectArtifact, safety: .safe,
                                  reason: "\(rule.ecosystem) build or dependency folder; rebuilt by its tools")
                    continue
                }
                if skippedNames.contains(name) || name.hasPrefix(".") || url.pathExtension.lowercased() == "app" { continue }
                if depth + 1 < maxDepth { pending.append((url, depth + 1)) }
            }
        }
        return collector.result()
    }

    /// Disk images and installer packages in the installer folders and one folder level below them.
    /// With `minimumAgeDays > 0`, files modified more recently are left out.
    public static func scanOldInstallers(
        minimumAgeDays: Int = 0,
        whitelist: CleanerWhitelist = CleanerWhitelist(),
        environment: SafeCleanerEnvironment = .live
    ) -> CleanerScanResult {
        var collector = Collector(section: .oldInstallers, whitelist: whitelist, environment: environment)
        let extensions: Set<String> = ["dmg", "pkg", "xip", "iso"]
        let now = environment.now()
        func consider(_ url: URL, root: URL) {
            guard extensions.contains(url.pathExtension.lowercased()) else { return }
            let type = CleanupFileSystem.fileType(url.path)
            // Flat packages are files; bundle-style packages are folders.
            guard type == S_IFREG || (type == S_IFDIR && url.pathExtension.lowercased() == "pkg") else { return }
            let modified = CleanupFileSystem.modificationDate(url.path)
            if minimumAgeDays > 0 {
                guard let modified, now.timeIntervalSince(modified) >= TimeInterval(minimumAgeDays) * 86_400 else { return }
            }
            collector.add(url, displayName: url.lastPathComponent, detailPath: tildePath(url, home: environment.homeDirectory),
                          category: .oldInstaller, safety: .review, reason: "Installer file; keep it if you may install this software again",
                          selectedByDefault: false, modifiedAt: modified)
        }
        for root in environment.installerSearchDirectories.map(\.standardizedFileURL) {
            let names: [String]
            switch CleanupFileSystem.list(root.path) {
            case .missing: continue
            case .inaccessible: collector.inaccessible.append(root); continue
            case .entries(let entries): names = entries
            }
            for name in names where !name.hasPrefix(".") {
                let url = root.appendingPathComponent(name)
                consider(url, root: root)
                let ext = url.pathExtension.lowercased()
                guard CleanupFileSystem.fileType(url.path) == S_IFDIR, ext != "app", !extensions.contains(ext),
                      case .entries(let inner) = CleanupFileSystem.list(url.path) else { continue }
                for innerName in inner where !innerName.hasPrefix(".") {
                    consider(url.appendingPathComponent(innerName), root: root)
                }
            }
        }
        return collector.result()
    }

    /// The selected items that may be moved to the Trash, without children of selected folders,
    /// and those left out because they are protected or whitelisted.
    public static func filterTrashableURLs(
        from items: [CleanerItem],
        selectedIDs: Set<String>,
        whitelist: CleanerWhitelist = CleanerWhitelist(),
        protectedLocations: ProtectedLocations = ProtectedLocations()
    ) -> (trashable: [URL], skippedProtected: [URL], skippedWhitelisted: [URL]) {
        // Protected and whitelisted entries are set aside first, so they do not hide the entries inside them.
        let selected = CleanupFileSystem.unique(items.filter { selectedIDs.contains($0.id) }.map(\.url))
        let refusals = protectedLocations.refusals(for: selected.map(\.path))
        var allowed: [URL] = [], protected: [URL] = [], whitelisted: [URL] = []
        for (url, refusal) in zip(selected, refusals) {
            if refusal != nil || isSystemPath(url.path) || CleanupFileSystem.isRestricted(url.path) {
                protected.append(url)
            } else if whitelist.contains(url) {
                whitelisted.append(url)
            } else {
                allowed.append(url)
            }
        }
        return (CleanupFileSystem.removingDescendants(allowed), protected, whitelisted)
    }

    // MARK: Helpers

    /// Gathers items while applying the whitelist and protected locations.
    private struct Collector {
        let section: CleanerSection
        let whitelist: CleanerWhitelist
        let environment: SafeCleanerEnvironment
        var items: [CleanerItem] = []
        var inaccessible: [URL] = []
        var skippedWhitelisted = 0
        var seen = Set<String>()

        init(section: CleanerSection, whitelist: CleanerWhitelist, environment: SafeCleanerEnvironment) {
            self.section = section
            self.whitelist = whitelist
            self.environment = environment
        }

        mutating func add(
            _ url: URL, displayName: String, detailPath: String, category: CleanerCategory,
            safety: CleanerSafetyLevel, reason: String, selectedByDefault: Bool? = nil, modifiedAt: Date?? = nil
        ) {
            let url = url.standardizedFileURL
            guard seen.insert(url.path).inserted else { return }
            if whitelist.contains(url) { skippedWhitelisted += 1; return }
            guard environment.protectedLocations.refusal(for: url.path) == nil,
                  !SafeCleaner.isSystemPath(url.path), !CleanupFileSystem.isRestricted(url.path) else { return }
            let size = CleanupFileSystem.size(atPath: url.path)
            if size.rootInaccessible { inaccessible.append(url) }
            items.append(CleanerItem(
                url: url,
                displayName: displayName,
                detailPath: detailPath,
                section: section,
                category: category,
                sizeBytes: size.bytes,
                modifiedAt: modifiedAt ?? CleanupFileSystem.modificationDate(url.path),
                safety: safety,
                reason: reason,
                isSelectedByDefault: selectedByDefault ?? (safety == .safe)
            ))
        }

        func result() -> CleanerScanResult {
            let removable = CleanupFileSystem.removingDescendants(items.map(\.url))
            let keep = Set(removable.map(\.path))
            let sorted = items.filter { keep.contains($0.id) }.sorted {
                $0.sizeBytes == $1.sizeBytes ? $0.id < $1.id : $0.sizeBytes > $1.sizeBytes
            }
            return CleanerScanResult(section: section, items: sorted, inaccessibleLocations: inaccessible, skippedWhitelistedCount: skippedWhitelisted)
        }
    }

    static func isSystemPath(_ path: String) -> Bool {
        AppUninstaller.systemPathPrefixes.contains { CleanupFileSystem.isPath(path, inside: $0) }
    }

    private static func displayName(for location: KnownLocation) -> String {
        location.relativePath.split(separator: "/").suffix(2).joined(separator: " ")
    }

    private static func tildePath(_ url: URL, home: URL) -> String {
        let path = url.standardizedFileURL.path, homePath = home.standardizedFileURL.path
        guard CleanupFileSystem.isPath(path, inside: homePath) else { return path }
        return "~" + path.dropFirst(homePath.count)
    }

    private static func relativePath(_ url: URL, to root: URL) -> String {
        let path = url.standardizedFileURL.path, rootPath = root.standardizedFileURL.path
        guard CleanupFileSystem.isPath(path, inside: rootPath), path != rootPath else { return url.lastPathComponent }
        return String(path.dropFirst(rootPath == "/" ? 1 : rootPath.count + 1))
    }

    /// The lowercased reverse-DNS bundle identifier an entry name stands for, when it looks like one
    /// that is not Apple's or a protected tool's. `com.example.App.plist`, `com.example.App.savedState`,
    /// and `ABCDE12345.com.example.App` give `com.example.app`.
    static func leftoverIdentifier(_ name: String) -> String? {
        var base = name
        for suffix in [".plist", ".savedState", ".binarycookies"] where base.lowercased().hasSuffix(suffix.lowercased()) {
            base = String(base.dropLast(suffix.count))
        }
        let parts = base.lowercased().split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 3, !parts.contains(where: \.isEmpty) else { return nil }
        let validCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        guard parts.allSatisfy({ $0.unicodeScalars.allSatisfy(validCharacters.contains) }) else { return nil }
        let topLevel: Set<String> = ["com", "org", "net", "io", "de", "co", "app", "dev", "me", "uk", "fr", "us", "ch", "jp", "hr", "eu", "info", "tv", "ru", "cn", "nl", "se", "at", "it", "es", "pl", "ca", "au", "ai"]
        guard topLevel.contains(parts[0]) else { return nil }
        let identifier = parts.joined(separator: ".")
        if identifier.hasPrefix("com.apple.") || criticalLeftoverNames.contains(identifier) { return nil }
        if parts.contains(where: { criticalLeftoverNames.contains($0) && $0 != parts[0] && $0 != "developer" }) { return nil }
        return identifier
    }

    /// Bundle identifiers of the application bundles in the folders and one level below, lowercased.
    static func installedBundleIdentifiers(in directories: [URL]) -> Set<String> {
        var identifiers = Set<String>()
        for bundle in AppUninstaller.applicationBundles(in: directories) {
            if let id = AppUninstaller.readInfoPlist(bundle)?["CFBundleIdentifier"] as? String { identifiers.insert(id.lowercased()) }
        }
        return identifiers
    }

    /// Whether the identifier belongs to an installed application: equal to its bundle identifier,
    /// an extension of it (`id.helper`, `id.UUID`), or the prefix of one (`com.example.app` for `com.example.app.mac`).
    static func isInstalled(_ identifier: String, installed: Set<String>) -> Bool {
        installed.contains { id in
            identifier == id || identifier.hasPrefix(id + ".") || id.hasPrefix(identifier + ".")
        }
    }
}

// MARK: - External tools

public struct ExternalCleanerToolInfo: Equatable, Sendable {
    public let name: String
    public let executableURL: URL

    public init(name: String, executableURL: URL) {
        self.name = name
        self.executableURL = executableURL
    }
}

/// Finds external cleaner tools by checking whether their executables exist. Nothing is run.
public enum ExternalCleanerToolDetector {
    public static func defaultSearchPaths(homeDirectory: String = NSHomeDirectory()) -> [String] {
        ["/opt/homebrew/bin/mo", "/usr/local/bin/mo", (homeDirectory as NSString).appendingPathComponent(".local/bin/mo")]
    }

    /// The first executable Mole command among the search paths.
    public static func detectMole(searchPaths: [String]? = nil, homeDirectory: String = NSHomeDirectory()) -> ExternalCleanerToolInfo? {
        let paths = searchPaths ?? defaultSearchPaths(homeDirectory: homeDirectory)
        for path in paths where FileManager.default.isExecutableFile(atPath: path) {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else { continue }
            return ExternalCleanerToolInfo(name: "Mole", executableURL: URL(fileURLWithPath: path))
        }
        return nil
    }
}
