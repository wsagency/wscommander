import Foundation
import XCTest
@testable import WscommanderCore

final class SafeCleanerTests: XCTestCase {
    private var root: URL!
    private var home: URL!
    private var library: URL!
    private var applications: URL!
    private let now = Date(timeIntervalSince1970: 2_000_000_000)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("wscommander-cleaner-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        home = root.appendingPathComponent("home", isDirectory: true)
        library = home.appendingPathComponent("Library", isDirectory: true)
        applications = root.appendingPathComponent("Applications", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: applications, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    // MARK: Helpers

    private func environment(installers: [URL]? = nil, homeDirectory: URL? = nil) -> SafeCleanerEnvironment {
        let fixedNow = now
        return SafeCleanerEnvironment(
            homeDirectory: home,
            userLibraryDirectory: library,
            applicationSearchDirectories: [applications],
            installerSearchDirectories: installers ?? [home.appendingPathComponent("Downloads")],
            protectedLocations: ProtectedLocations(homeDirectory: (homeDirectory ?? home).path),
            now: { fixedNow }
        )
    }

    @discardableResult
    private func makeFile(_ url: URL, bytes: Int = 10, modified: Date? = nil) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 3, count: bytes).write(to: url)
        if let modified { try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
        return url
    }

    @discardableResult
    private func makeDirectory(_ url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeApp(_ name: String, identifier: String) throws {
        let contents = applications.appendingPathComponent("\(name).app/Contents", isDirectory: true)
        try makeDirectory(contents)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": identifier], format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
    }

    private func item(_ result: CleanerScanResult, _ url: URL) -> CleanerItem? {
        result.items.first { $0.id == url.standardizedFileURL.path }
    }

    // MARK: Caches

    func testDevCachesAreFoundWithCategoriesAndSafety() throws {
        let derived = try makeFile(library.appendingPathComponent("Developer/Xcode/DerivedData/App-abc/x"), bytes: 500)
            .deletingLastPathComponent().deletingLastPathComponent()
        let archives = try makeDirectory(library.appendingPathComponent("Developer/Xcode/Archives"))
        let deviceSupport = try makeDirectory(library.appendingPathComponent("Developer/Xcode/iOS DeviceSupport"))
        let homebrew = try makeDirectory(library.appendingPathComponent("Caches/Homebrew"))
        let npm = try makeDirectory(home.appendingPathComponent(".npm"))
        let pnpm = try makeDirectory(library.appendingPathComponent("pnpm/store"))
        let yarn = try makeDirectory(library.appendingPathComponent("Caches/Yarn"))
        let cargo = try makeDirectory(home.appendingPathComponent(".cargo/registry/cache"))
        let pip = try makeDirectory(library.appendingPathComponent("Caches/pip"))
        let uv = try makeDirectory(library.appendingPathComponent("Caches/uv"))
        let pods = try makeDirectory(library.appendingPathComponent("Caches/CocoaPods"))
        let gradle = try makeDirectory(home.appendingPathComponent(".gradle/caches"))
        let swiftpm = try makeDirectory(library.appendingPathComponent("Caches/org.swift.swiftpm"))

        let result = SafeCleaner.scanSystemAndDevCaches(environment: environment())
        let expected: [(URL, CleanerCategory, CleanerSafetyLevel)] = [
            (derived, .xcodeDerivedData, .safe), (archives, .xcodeArchives, .review), (deviceSupport, .xcodeDeviceSupport, .review),
            (homebrew, .homebrewCache, .safe), (npm, .npmCache, .safe), (pnpm, .pnpmCache, .safe), (yarn, .yarnCache, .safe),
            (cargo, .cargoCache, .safe), (pip, .pythonCache, .safe), (uv, .pythonCache, .safe), (pods, .cocoaPodsCache, .safe),
            (gradle, .gradleCache, .safe), (swiftpm, .swiftPMCache, .safe)
        ]
        for (url, category, safety) in expected {
            let found = try XCTUnwrap(item(result, url), url.path)
            XCTAssertEqual(found.category, category, url.path)
            XCTAssertEqual(found.safety, safety, url.path)
            XCTAssertEqual(found.isSelectedByDefault, safety == .safe, url.path)
            XCTAssertEqual(found.section, .caches)
            XCTAssertTrue(found.detailPath.hasPrefix("~/"), found.detailPath)
        }
        XCTAssertEqual(result.items.count, expected.count, result.items.map(\.id).joined(separator: "\n"))
        XCTAssertEqual(item(result, derived)?.sizeBytes, 500)
        XCTAssertEqual(result.totalBytes, 500)
        XCTAssertEqual(result.section, .caches)
    }

    func testUserAppCachesExcludeAppleAndKnownFolders() throws {
        try makeApp("Present", identifier: "com.example.present")
        let present = try makeDirectory(library.appendingPathComponent("Caches/com.example.present"))
        let plain = try makeDirectory(library.appendingPathComponent("Caches/SomeTool"))
        try makeDirectory(library.appendingPathComponent("Caches/com.apple.Safari"))
        try makeDirectory(library.appendingPathComponent("Caches/CloudKit"))
        try makeDirectory(library.appendingPathComponent("Caches/GeoServices"))
        try makeFile(library.appendingPathComponent("Caches/loose-file"))

        let result = SafeCleaner.scanSystemAndDevCaches(environment: environment())
        XCTAssertEqual(Set(result.items.map(\.id)), Set([present.path, plain.path]))
        XCTAssertTrue(result.items.allSatisfy { $0.category == .userAppCaches && $0.isSelectedByDefault })
    }

    func testOrphanedLeftoversExcludeInstalledAndAppleIdentifiers() throws {
        try makeApp("Present", identifier: "com.example.Present")
        let utilities = try makeDirectory(applications.appendingPathComponent("Utilities"))
        try makeDirectory(utilities.appendingPathComponent("Nested.app/Contents"))
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "org.nested.tool"], format: .xml, options: 0)
            .write(to: utilities.appendingPathComponent("Nested.app/Contents/Info.plist"))

        let orphanSupport = try makeFile(library.appendingPathComponent("Application Support/com.gone.app/data"), bytes: 20).deletingLastPathComponent()
        let orphanPrefs = try makeFile(library.appendingPathComponent("Preferences/com.gone.app.plist"))
        let orphanState = try makeDirectory(library.appendingPathComponent("Saved Application State/com.gone.app.savedState"))
        let orphanContainer = try makeDirectory(library.appendingPathComponent("Containers/net.removed.Thing"))
        let orphanCache = try makeDirectory(library.appendingPathComponent("Caches/io.removed.cache"))
        // Not leftovers.
        try makeFile(library.appendingPathComponent("Preferences/com.example.present.plist"))
        try makeFile(library.appendingPathComponent("Preferences/com.example.present.helper.plist"))
        try makeDirectory(library.appendingPathComponent("Application Support/org.nested.tool"))
        try makeFile(library.appendingPathComponent("Preferences/com.apple.finder.plist"))
        try makeDirectory(library.appendingPathComponent("Application Support/com.apple.sharedfilelist"))
        try makeDirectory(library.appendingPathComponent("Application Support/AddressBook"))
        try makeDirectory(library.appendingPathComponent("Application Support/com.jetbrains.intellij"))
        try makeFile(library.appendingPathComponent("Preferences/.GlobalPreferences.plist"))

        let result = SafeCleaner.scanSystemAndDevCaches(environment: environment())
        let leftovers = result.items.filter { $0.category == .orphanedAppLeftovers }
        XCTAssertEqual(Set(leftovers.map(\.id)), Set([orphanSupport, orphanPrefs, orphanState, orphanContainer, orphanCache].map(\.path)))
        XCTAssertTrue(leftovers.allSatisfy { $0.safety == .review && !$0.isSelectedByDefault })
        XCTAssertEqual(item(result, orphanSupport)?.sizeBytes, 20)
        XCTAssertFalse(result.items.contains { $0.category == .userAppCaches && $0.id == orphanCache.path })
    }

    func testWhitelistSkipsItemsAndCountsThem() throws {
        let npm = try makeDirectory(home.appendingPathComponent(".npm"))
        try makeDirectory(library.appendingPathComponent("Caches/Yarn"))
        let homebrew = try makeDirectory(library.appendingPathComponent("Caches/Homebrew"))
        var whitelist = CleanerWhitelist()
        whitelist.add(npm)
        whitelist.add(library.appendingPathComponent("Caches"))  // ancestor of Yarn and Homebrew
        let result = SafeCleaner.scanSystemAndDevCaches(whitelist: whitelist, environment: environment())
        XCTAssertTrue(result.items.isEmpty, result.items.map(\.id).joined(separator: "\n"))
        XCTAssertEqual(result.skippedWhitelistedCount, 3)
        XCTAssertTrue(whitelist.contains(homebrew))
    }

    func testSymlinksAreNotFollowedForSizes() throws {
        let outside = try makeFile(root.appendingPathComponent("outside/big"), bytes: 9_000).deletingLastPathComponent()
        let npm = try makeFile(home.appendingPathComponent(".npm/small"), bytes: 4).deletingLastPathComponent()
        try FileManager.default.createSymbolicLink(at: npm.appendingPathComponent("link"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(atPath: npm.appendingPathComponent("broken").path, withDestinationPath: "/nonexistent")
        let result = SafeCleaner.scanSystemAndDevCaches(environment: environment())
        XCTAssertEqual(item(result, npm)?.sizeBytes, 4)
    }

    func testProtectedLocationsAreNeverItems() throws {
        let npm = try makeDirectory(home.appendingPathComponent(".npm"))
        let nestedHome = try makeDirectory(npm.appendingPathComponent("home"))
        let result = SafeCleaner.scanSystemAndDevCaches(environment: environment(homeDirectory: nestedHome))
        XCTAssertNil(item(result, npm))
    }

    func testUnreadableCacheRootsAreReported() throws {
        try XCTSkipIf(getuid() == 0, "root can read everything")
        let containers = try makeDirectory(library.appendingPathComponent("Containers"))
        chmod(containers.path, 0o000)
        defer { chmod(containers.path, 0o755) }
        let result = SafeCleaner.scanSystemAndDevCaches(environment: environment())
        XCTAssertEqual(result.inaccessibleLocations.map(\.standardizedFileURL.path), [containers.standardizedFileURL.path])
    }

    // MARK: Project artifacts

    func testProjectArtifactsWithAndWithoutMarkers() throws {
        let projects = try makeDirectory(root.appendingPathComponent("projects"))
        let web = try makeDirectory(projects.appendingPathComponent("web"))
        try makeFile(web.appendingPathComponent("package.json"))
        let nodeModules = try makeFile(web.appendingPathComponent("node_modules/react/index.js"), bytes: 100)
            .deletingLastPathComponent().deletingLastPathComponent()
        // Nested artifact inside a match is not reported separately.
        try makeDirectory(nodeModules.appendingPathComponent("react/node_modules"))
        try makeDirectory(nodeModules.appendingPathComponent("pkg/dist"))
        let dist = try makeDirectory(web.appendingPathComponent("dist"))
        let next = try makeDirectory(web.appendingPathComponent(".next"))

        // Folders that need a marker are ignored without one.
        let plain = try makeDirectory(projects.appendingPathComponent("plain"))
        try makeDirectory(plain.appendingPathComponent("dist"))
        try makeDirectory(plain.appendingPathComponent("target"))
        try makeDirectory(plain.appendingPathComponent("Pods"))

        let rust = try makeDirectory(projects.appendingPathComponent("rust"))
        try makeFile(rust.appendingPathComponent("Cargo.toml"))
        let target = try makeDirectory(rust.appendingPathComponent("target"))
        let swift = try makeDirectory(projects.appendingPathComponent("swift"))
        try makeFile(swift.appendingPathComponent("Package.swift"))
        let build = try makeDirectory(swift.appendingPathComponent(".build"))
        let python = try makeDirectory(projects.appendingPathComponent("py"))
        let venv = try makeDirectory(python.appendingPathComponent(".venv"))
        let pycache = try makeDirectory(python.appendingPathComponent("pkg/__pycache__"))
        // Version control internals are not entered.
        try makeDirectory(projects.appendingPathComponent("web/.git/node_modules"))

        let result = SafeCleaner.scanProjectArtifacts(in: projects, environment: environment())
        XCTAssertEqual(Set(result.items.map(\.id)), Set([nodeModules, dist, next, target, build, venv, pycache].map(\.path)))
        XCTAssertEqual(item(result, nodeModules)?.detailPath, "web/node_modules")
        XCTAssertEqual(item(result, pycache)?.detailPath, "py/pkg/__pycache__")
        XCTAssertEqual(item(result, nodeModules)?.sizeBytes, 100)
        XCTAssertTrue(result.items.allSatisfy { $0.section == .projectArtifacts && $0.category == .projectArtifact && $0.isSelectedByDefault })
    }

    func testProjectScanRespectsDepthSymlinksAndWhitelist() throws {
        let projects = try makeDirectory(root.appendingPathComponent("projects"))
        let deep = try makeDirectory(projects.appendingPathComponent("a/b/c/node_modules"))
        let shallow = try makeDirectory(projects.appendingPathComponent("a/node_modules"))
        let outside = try makeDirectory(root.appendingPathComponent("outside/proj/node_modules"))
        try FileManager.default.createSymbolicLink(at: projects.appendingPathComponent("linked"), withDestinationURL: outside.deletingLastPathComponent())

        let limited = SafeCleaner.scanProjectArtifacts(in: projects, maxDepth: 2, environment: environment())
        XCTAssertEqual(limited.items.map(\.id), [shallow.path])

        let all = SafeCleaner.scanProjectArtifacts(in: projects, environment: environment())
        XCTAssertEqual(Set(all.items.map(\.id)), Set([deep.path, shallow.path]))

        let whitelisted = SafeCleaner.scanProjectArtifacts(in: projects, whitelist: CleanerWhitelist(paths: [projects.appendingPathComponent("a/b").path]), environment: environment())
        XCTAssertEqual(whitelisted.items.map(\.id), [shallow.path])
        XCTAssertEqual(whitelisted.skippedWhitelistedCount, 1)
    }

    // MARK: Installers

    func testOldInstallersAndAgeFilter() throws {
        let downloads = try makeDirectory(home.appendingPathComponent("Downloads"))
        let day: TimeInterval = 86_400
        let old = try makeFile(downloads.appendingPathComponent("Old.dmg"), bytes: 70, modified: now.addingTimeInterval(-40 * day))
        let recent = try makeFile(downloads.appendingPathComponent("New.pkg"), modified: now.addingTimeInterval(-2 * day))
        let nested = try makeFile(downloads.appendingPathComponent("Sub/Tool.XIP"), modified: now.addingTimeInterval(-100 * day))
        let iso = try makeFile(downloads.appendingPathComponent("disk.iso"), modified: now.addingTimeInterval(-31 * day))
        try makeFile(downloads.appendingPathComponent("Sub/Deeper/Too.dmg"), modified: now.addingTimeInterval(-100 * day))
        try makeFile(downloads.appendingPathComponent("Thing.app/Inner.dmg"), modified: now.addingTimeInterval(-100 * day))
        try makeFile(downloads.appendingPathComponent(".hidden/Hidden.dmg"), modified: now.addingTimeInterval(-100 * day))
        try makeFile(downloads.appendingPathComponent("notes.txt"), modified: now.addingTimeInterval(-100 * day))

        let all = SafeCleaner.scanOldInstallers(environment: environment())
        XCTAssertEqual(Set(all.items.map(\.id)), Set([old, recent, nested, iso].map(\.path)))
        XCTAssertTrue(all.items.allSatisfy { $0.category == .oldInstaller && $0.section == .oldInstallers })
        XCTAssertEqual(item(all, old)?.sizeBytes, 70)
        XCTAssertEqual(item(all, old)?.modifiedAt?.timeIntervalSince1970 ?? 0, now.addingTimeInterval(-40 * day).timeIntervalSince1970, accuracy: 1)

        let aged = SafeCleaner.scanOldInstallers(minimumAgeDays: 30, environment: environment())
        XCTAssertEqual(Set(aged.items.map(\.id)), Set([old, nested, iso].map(\.path)))

        let whitelisted = SafeCleaner.scanOldInstallers(minimumAgeDays: 30, whitelist: CleanerWhitelist(paths: [old.path]), environment: environment())
        XCTAssertEqual(Set(whitelisted.items.map(\.id)), Set([nested, iso].map(\.path)))
        XCTAssertEqual(whitelisted.skippedWhitelistedCount, 1)
    }

    // MARK: Whitelist

    func testWhitelistNormalizesAndMatchesAncestors() {
        var whitelist = CleanerWhitelist(paths: ["/tmp/a/../b/", "/tmp/b"])
        XCTAssertEqual(whitelist.paths, ["/tmp/b"])
        XCTAssertTrue(whitelist.contains(URL(fileURLWithPath: "/tmp/b")))
        XCTAssertTrue(whitelist.contains(URL(fileURLWithPath: "/tmp/b/c/d")))
        XCTAssertFalse(whitelist.contains(URL(fileURLWithPath: "/tmp/bc")))
        whitelist.add(URL(fileURLWithPath: "/tmp/x/./y"))
        whitelist.add(URL(fileURLWithPath: "/tmp/x/y"))
        XCTAssertEqual(whitelist.paths, ["/tmp/b", "/tmp/x/y"])
        whitelist.remove(URL(fileURLWithPath: "/tmp/b"))
        XCTAssertEqual(whitelist.paths, ["/tmp/x/y"])
    }

    func testWhitelistStoreRoundTrip() throws {
        let file = root.appendingPathComponent("nested/dir/cleaner-whitelist.json")
        let store = CleanerWhitelistStore(fileURL: file)
        XCTAssertEqual(store.load(), CleanerWhitelist())
        let whitelist = CleanerWhitelist(paths: ["/tmp/keep", "/tmp/also"])
        try store.save(whitelist)
        XCTAssertEqual(CleanerWhitelistStore(fileURL: file).load(), whitelist)
        try Data("not json".utf8).write(to: file)
        XCTAssertEqual(store.load(), CleanerWhitelist())
        XCTAssertTrue(CleanerWhitelistStore.defaultFileURL.path.hasSuffix("Library/Application Support/Wscommander/cleaner-whitelist.json"))
    }

    // MARK: Trash filtering

    func testFilterTrashableURLs() throws {
        let parent = try makeDirectory(home.appendingPathComponent(".npm"))
        let child = try makeFile(parent.appendingPathComponent("child"))
        let kept = try makeDirectory(home.appendingPathComponent("keep"))
        let unselected = try makeDirectory(home.appendingPathComponent("unselected"))
        func cleanerItem(_ url: URL) -> CleanerItem {
            CleanerItem(url: url, displayName: url.lastPathComponent, detailPath: url.path, section: .caches, category: .npmCache,
                        sizeBytes: 0, modifiedAt: nil, safety: .safe, reason: "", isSelectedByDefault: true)
        }
        let items = [parent, child, kept, unselected, home, URL(fileURLWithPath: "/usr/lib")].map(cleanerItem)
        let selected = Set([parent, child, kept, home, URL(fileURLWithPath: "/usr/lib")].map(\.standardizedFileURL.path))
        let result = SafeCleaner.filterTrashableURLs(
            from: items, selectedIDs: selected,
            whitelist: CleanerWhitelist(paths: [kept.path]),
            protectedLocations: ProtectedLocations(homeDirectory: home.path)
        )
        XCTAssertEqual(result.trashable.map(\.path), [parent.path])
        XCTAssertEqual(Set(result.skippedProtected.map(\.path)), Set([home.standardizedFileURL.path, "/usr/lib"]))
        XCTAssertEqual(result.skippedWhitelisted.map(\.path), [kept.path])
    }

    // MARK: External tools

    func testDetectMoleChecksExecutablesOnly() throws {
        let bin = try makeDirectory(root.appendingPathComponent("bin"))
        let notExecutable = try makeFile(bin.appendingPathComponent("mo-plain"))
        let executable = try makeFile(bin.appendingPathComponent("mo"))
        chmod(executable.path, 0o755)
        let directory = try makeDirectory(bin.appendingPathComponent("mo-dir"))
        chmod(directory.path, 0o755)

        XCTAssertNil(ExternalCleanerToolDetector.detectMole(searchPaths: [notExecutable.path, directory.path, bin.appendingPathComponent("missing").path]))
        let found = try XCTUnwrap(ExternalCleanerToolDetector.detectMole(searchPaths: [notExecutable.path, executable.path]))
        XCTAssertEqual(found.name, "Mole")
        XCTAssertEqual(found.executableURL.path, executable.path)
        XCTAssertEqual(ExternalCleanerToolDetector.defaultSearchPaths(homeDirectory: "/Users/x"),
                       ["/opt/homebrew/bin/mo", "/usr/local/bin/mo", "/Users/x/.local/bin/mo"])
        XCTAssertNil(ExternalCleanerToolDetector.detectMole(searchPaths: [], homeDirectory: home.path))
    }
}
