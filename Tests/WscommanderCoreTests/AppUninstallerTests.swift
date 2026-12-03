import Foundation
import XCTest
@testable import WscommanderCore

final class AppUninstallerTests: XCTestCase {
    private var root: URL!
    private var home: URL!
    private var library: URL!
    private var systemLibrary: URL!
    private var applications: URL!
    private var receipts: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("wscommander-uninstaller-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        home = root.appendingPathComponent("home", isDirectory: true)
        library = home.appendingPathComponent("Library", isDirectory: true)
        systemLibrary = root.appendingPathComponent("SystemLibrary", isDirectory: true)
        applications = root.appendingPathComponent("Applications", isDirectory: true)
        receipts = root.appendingPathComponent("receipts", isDirectory: true)
        for url in [library!, systemLibrary!, applications!, receipts!] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }

    override func tearDownWithError() throws {
        if let root {
            // Restore permissions changed by tests so cleanup succeeds.
            chmod(systemLibrary.appendingPathComponent("Caches").path, 0o755)
            try? FileManager.default.removeItem(at: root)
        }
    }

    // MARK: Helpers

    private func environment(
        processes: [RunningProcessMatch] = [],
        homeDirectory: URL? = nil
    ) -> AppUninstallerEnvironment {
        AppUninstallerEnvironment(
            homeDirectory: homeDirectory ?? home,
            userLibraryDirectory: library,
            systemLibraryDirectory: systemLibrary,
            applicationSearchDirectories: [applications],
            receiptsDirectory: receipts,
            protectedLocations: ProtectedLocations(homeDirectory: (homeDirectory ?? home).path),
            runningProcessesProvider: { processes }
        )
    }

    @discardableResult
    private func makeApp(
        _ name: String,
        in directory: URL? = nil,
        info: [String: Any]? = nil,
        executableBytes: Int = 100
    ) throws -> URL {
        let bundle = (directory ?? applications).appendingPathComponent("\(name).app", isDirectory: true)
        let macOS = bundle.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        let plist = info ?? [
            "CFBundleName": name,
            "CFBundleIdentifier": "com.example.\(name.lowercased())",
            "CFBundleExecutable": name,
            "CFBundleShortVersionString": "1.2.3"
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: bundle.appendingPathComponent("Contents/Info.plist"))
        try Data(repeating: 1, count: executableBytes).write(to: macOS.appendingPathComponent(name))
        return bundle
    }

    @discardableResult
    private func makeFile(_ url: URL, bytes: Int = 10) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: bytes).write(to: url)
        return url
    }

    @discardableResult
    private func makeDirectory(_ url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func artifact(_ plan: AppUninstallPlan, _ url: URL) -> AppArtifact? {
        plan.artifacts.first { $0.id == url.standardizedFileURL.path }
    }

    // MARK: Metadata

    func testInspectReadsInfoPlistAndAppGroups() throws {
        let bundle = try makeApp("Widget", info: [
            "CFBundleDisplayName": "Widget Pro",
            "CFBundleName": "Widget",
            "CFBundleIdentifier": "com.example.widget",
            "CFBundleExecutable": "WidgetExec",
            "CFBundleVersion": "42",
            "com.apple.security.application-groups": ["TEAM123456.com.example.shared"]
        ])
        let metadata = try AppUninstaller.inspectApplication(at: bundle, environment: environment())
        XCTAssertEqual(metadata.displayName, "Widget Pro")
        XCTAssertEqual(metadata.bundleIdentifier, "com.example.widget")
        XCTAssertEqual(metadata.executableName, "WidgetExec")
        XCTAssertEqual(metadata.version, "42")
        XCTAssertEqual(metadata.appGroupIdentifiers, ["TEAM123456.com.example.shared"])
        XCTAssertFalse(metadata.isSystemProtected)
        XCTAssertNil(metadata.systemProtectionReason)
    }

    func testInspectFallsBackToBundleNameWithoutInfoPlist() throws {
        let bundle = try makeDirectory(applications.appendingPathComponent("Bare Thing.app"))
        let metadata = try AppUninstaller.inspectApplication(at: bundle, environment: environment())
        XCTAssertEqual(metadata.displayName, "Bare Thing")
        XCTAssertNil(metadata.bundleIdentifier)
        XCTAssertNil(metadata.version)
    }

    // MARK: Validation

    func testScanRejectsMissingAndNonBundleTargets() throws {
        let missing = applications.appendingPathComponent("Nope.app")
        XCTAssertThrowsError(try AppUninstaller.scan(applicationAt: missing, environment: environment())) {
            XCTAssertEqual($0 as? AppUninstallerError, .applicationDoesNotExist(missing))
        }
        let folder = try makeDirectory(applications.appendingPathComponent("Folder"))
        XCTAssertThrowsError(try AppUninstaller.scan(applicationAt: folder, environment: environment())) {
            XCTAssertEqual($0 as? AppUninstallerError, .notAnApplicationBundle(folder))
        }
        let file = try makeFile(applications.appendingPathComponent("Fake.app"))
        XCTAssertThrowsError(try AppUninstaller.scan(applicationAt: file, environment: environment())) {
            XCTAssertEqual($0 as? AppUninstallerError, .notAnApplicationBundle(file))
        }
        let brokenLink = applications.appendingPathComponent("Broken.app")
        try FileManager.default.createSymbolicLink(atPath: brokenLink.path, withDestinationPath: root.appendingPathComponent("gone").path)
        XCTAssertThrowsError(try AppUninstaller.scan(applicationAt: brokenLink, environment: environment())) {
            XCTAssertEqual($0 as? AppUninstallerError, .applicationDoesNotExist(brokenLink))
        }
        XCTAssertNotNil(AppUninstallerError.notAnApplicationBundle(folder).errorDescription)
    }

    func testSystemApplicationsAreProtected() throws {
        XCTAssertTrue(AppUninstaller.isSystemProtectedApplication(URL(fileURLWithPath: "/System/Applications/Calculator.app")).protected)
        XCTAssertTrue(AppUninstaller.isSystemProtectedApplication(URL(fileURLWithPath: "/Applications/Safari.app")).protected)
        XCTAssertTrue(AppUninstaller.isSystemProtectedApplication(URL(fileURLWithPath: "/usr/local/Thing.app")).protected)
        XCTAssertTrue(AppUninstaller.isSystemProtectedApplication(URL(fileURLWithPath: "/bin/Thing.app")).protected)
        XCTAssertTrue(AppUninstaller.isSystemProtectedApplication(URL(fileURLWithPath: "/sbin/Thing.app")).protected)
        XCTAssertNotNil(AppUninstaller.isSystemProtectedApplication(URL(fileURLWithPath: "/Applications/Safari.app")).reason)

        let normal = try makeApp("Normal")
        XCTAssertFalse(AppUninstaller.isSystemProtectedApplication(normal).protected)
        // An Apple identifier outside /System and /Applications/Utilities is not protected by itself.
        let appleLike = try makeApp("AppleLike", info: ["CFBundleIdentifier": "com.apple.fake"])
        XCTAssertFalse(AppUninstaller.isSystemProtectedApplication(appleLike).protected)

        let calculator = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        guard FileManager.default.fileExists(atPath: calculator.path) else { return }
        XCTAssertThrowsError(try AppUninstaller.scan(applicationAt: calculator, environment: environment())) { error in
            guard case .protectedSystemApplication(let url, _)? = error as? AppUninstallerError else {
                return XCTFail("Unexpected error \(error)")
            }
            XCTAssertEqual(url, calculator)
        }
    }

    func testScanRefusesBundleInProtectedLocation() throws {
        // A bundle-named folder that contains the home folder is a protected location.
        let container = try makeDirectory(root.appendingPathComponent("Container.app"))
        let nestedHome = try makeDirectory(container.appendingPathComponent("home"))
        XCTAssertThrowsError(try AppUninstaller.scan(applicationAt: container, environment: environment(homeDirectory: nestedHome))) { error in
            guard case .protectedLocation? = error as? AppUninstallerError else { return XCTFail("Unexpected error \(error)") }
        }
    }

    // MARK: Discovery

    func testDiscoverFindsTopLevelAndOneLevelDeepSortedAndDeduplicated() throws {
        try makeApp("Zeta")
        try makeApp("alpha")
        let utilities = try makeDirectory(applications.appendingPathComponent("Utilities"))
        try makeApp("Middle", in: utilities)
        // Too deep and nested inside a bundle: not listed.
        try makeApp("Deep", in: try makeDirectory(utilities.appendingPathComponent("More")))
        let host = try makeApp("Host")
        try makeApp("Embedded", in: host.appendingPathComponent("Contents"))

        var env = environment()
        env = AppUninstallerEnvironment(
            homeDirectory: home, userLibraryDirectory: library, systemLibraryDirectory: systemLibrary,
            applicationSearchDirectories: [applications, applications], receiptsDirectory: receipts,
            protectedLocations: ProtectedLocations(homeDirectory: home.path), runningProcessesProvider: { [] }
        )
        let names = AppUninstaller.discoverInstalledApplications(environment: env).map(\.metadata.displayName)
        XCTAssertEqual(names, ["alpha", "Host", "Middle", "Zeta"])
        let zeta = try XCTUnwrap(AppUninstaller.discoverInstalledApplications(environment: env).first { $0.metadata.displayName == "Zeta" })
        XCTAssertGreaterThanOrEqual(zeta.bundleSizeBytes, 100)
        XCTAssertEqual(zeta.id, applications.appendingPathComponent("Zeta.app").standardizedFileURL.path)
    }

    // MARK: Scanning

    func testScanFindsUserLibraryArtifactsByBundleIdentifier() throws {
        let bundle = try makeApp("Widget", info: [
            "CFBundleName": "Widget",
            "CFBundleIdentifier": "com.example.widget",
            "CFBundleExecutable": "Widget",
            "com.apple.security.application-groups": ["group.com.example.shared"]
        ])
        let support = try makeFile(library.appendingPathComponent("Application Support/com.example.widget/data.db"), bytes: 1000)
            .deletingLastPathComponent()
        let caches = try makeFile(library.appendingPathComponent("Caches/com.example.widget/cache.bin"), bytes: 50).deletingLastPathComponent()
        let preferences = try makeFile(library.appendingPathComponent("Preferences/com.example.widget.plist"))
        let byHost = try makeFile(library.appendingPathComponent("Preferences/ByHost/com.example.widget.0A1B2C3D-0000-1111-2222-333344445555.plist"))
        let container = try makeFile(library.appendingPathComponent("Containers/com.example.widget/Data/x")).deletingLastPathComponent().deletingLastPathComponent()
        let teamGroup = try makeDirectory(library.appendingPathComponent("Group Containers/ABCDE12345.com.example.widget"))
        let declaredGroup = try makeDirectory(library.appendingPathComponent("Group Containers/group.com.example.shared"))
        let logs = try makeDirectory(library.appendingPathComponent("Logs/com.example.widget"))
        let agent = try makeFile(library.appendingPathComponent("LaunchAgents/com.example.widget.helper.plist"))
        let saved = try makeDirectory(library.appendingPathComponent("Saved Application State/com.example.widget.savedState"))
        let http = try makeDirectory(library.appendingPathComponent("HTTPStorages/com.example.widget"))
        let cookies = try makeFile(library.appendingPathComponent("HTTPStorages/com.example.widget.binarycookies"))
        let webKit = try makeDirectory(library.appendingPathComponent("WebKit/com.example.widget"))
        let scripts = try makeDirectory(library.appendingPathComponent("Application Scripts/com.example.widget"))
        // Unrelated entries.
        try makeDirectory(library.appendingPathComponent("Caches/com.example.widgetry"))
        try makeDirectory(library.appendingPathComponent("Caches/com.other.app"))
        try makeFile(library.appendingPathComponent("Preferences/com.example.widgets.plist"))

        let plan = try AppUninstaller.scan(applicationAt: bundle, environment: environment())
        let expected: [(URL, AppArtifactCategory)] = [
            (bundle, .applicationBundle), (support, .applicationSupport), (caches, .caches), (preferences, .preferences),
            (byHost, .preferences), (container, .containers), (teamGroup, .groupContainers), (declaredGroup, .groupContainers),
            (logs, .logs), (agent, .launchAgents), (saved, .savedState), (http, .httpStorage), (cookies, .httpStorage),
            (webKit, .webKit), (scripts, .applicationScripts)
        ]
        for (url, category) in expected {
            let found = try XCTUnwrap(artifact(plan, url), "Missing \(url.path)")
            XCTAssertEqual(found.category, category, url.path)
            XCTAssertTrue(found.isSelectedByDefault, url.path)
            XCTAssertFalse(found.requiresElevation, url.path)
        }
        XCTAssertEqual(plan.artifacts.count, expected.count, plan.artifacts.map(\.id).joined(separator: "\n"))
        XCTAssertEqual(artifact(plan, support)?.sizeBytes, 1000)
        XCTAssertEqual(plan.totalBytes, plan.artifacts.reduce(0) { $0 + $1.sizeBytes })
        XCTAssertEqual(plan.defaultSelectedBytes, plan.totalBytes)
        XCTAssertFalse(plan.isRunning)
        XCTAssertTrue(plan.inaccessibleLocations.isEmpty)
    }

    func testNameOnlyMatchesAreUnselectedAndGenericNamesIgnored() throws {
        let bundle = try makeApp("Frobnicator")
        let named = try makeDirectory(library.appendingPathComponent("Application Support/Frobnicator"))
        let app = try makeApp("Helper", info: ["CFBundleName": "Helper", "CFBundleExecutable": "app"])
        try makeDirectory(library.appendingPathComponent("Application Support/Helper"))
        try makeDirectory(library.appendingPathComponent("Application Support/app"))

        let plan = try AppUninstaller.scan(applicationAt: bundle, environment: environment())
        let found = try XCTUnwrap(artifact(plan, named))
        XCTAssertFalse(found.isSelectedByDefault)
        XCTAssertTrue(found.matchReason.contains("frobnicator"), found.matchReason)
        XCTAssertTrue(try XCTUnwrap(artifact(plan, bundle)).isSelectedByDefault)

        let genericPlan = try AppUninstaller.scan(applicationAt: app, environment: environment())
        XCTAssertEqual(genericPlan.artifacts.map(\.category), [.applicationBundle])
    }

    func testShortNamesAreNotMatched() throws {
        let bundle = try makeApp("Foo", info: ["CFBundleName": "Foo"])
        try makeDirectory(library.appendingPathComponent("Application Support/Foo"))
        let plan = try AppUninstaller.scan(applicationAt: bundle, environment: environment())
        XCTAssertEqual(plan.artifacts.count, 1)
    }

    func testSystemLibraryArtifactsAreUnselectedWhenElevationIsNeeded() throws {
        let bundle = try makeApp("Widget")
        let daemon = try makeFile(systemLibrary.appendingPathComponent("LaunchDaemons/com.example.widget.daemon.plist"))
        let support = try makeDirectory(systemLibrary.appendingPathComponent("Application Support/com.example.widget"))
        chmod(daemon.deletingLastPathComponent().path, 0o555)
        defer { chmod(daemon.deletingLastPathComponent().path, 0o755) }

        let plan = try AppUninstaller.scan(applicationAt: bundle, environment: environment())
        let daemonArtifact = try XCTUnwrap(artifact(plan, daemon))
        XCTAssertEqual(daemonArtifact.category, .launchDaemons)
        XCTAssertTrue(daemonArtifact.requiresElevation)
        XCTAssertFalse(daemonArtifact.isSelectedByDefault)
        // The shared library is never selected by default, even when writable.
        let supportArtifact = try XCTUnwrap(artifact(plan, support))
        XCTAssertFalse(supportArtifact.requiresElevation)
        XCTAssertFalse(supportArtifact.isSelectedByDefault)
    }

    func testUnreadableLocationsAreReportedNotThrown() throws {
        let bundle = try makeApp("Widget")
        let caches = try makeDirectory(systemLibrary.appendingPathComponent("Caches"))
        chmod(caches.path, 0o000)
        defer { chmod(caches.path, 0o755) }
        let plan = try AppUninstaller.scan(applicationAt: bundle, environment: environment())
        if getuid() != 0 {
            XCTAssertEqual(plan.inaccessibleLocations.map(\.standardizedFileURL), [caches.standardizedFileURL])
        }
    }

    func testRunningProcessesAreDetectedAndPlanIsStillReturned() throws {
        let bundle = try makeApp("Widget")
        try makeDirectory(library.appendingPathComponent("Caches/com.example.widget"))
        let processes = [
            RunningProcessMatch(pid: 10, executablePath: bundle.appendingPathComponent("Contents/MacOS/Widget").path),
            RunningProcessMatch(pid: 11, executablePath: applications.appendingPathComponent("Widget.appendix/Contents/MacOS/X").path),
            RunningProcessMatch(pid: 12, executablePath: "/usr/bin/true")
        ]
        let plan = try AppUninstaller.scan(applicationAt: bundle, environment: environment(processes: processes))
        XCTAssertTrue(plan.isRunning)
        XCTAssertEqual(plan.runningProcesses.map(\.pid), [10])
        XCTAssertEqual(plan.artifacts.count, 2)
    }

    func testLiveRunningProcessesIncludesThisProcess() {
        let processes = AppUninstallerEnvironment.liveRunningProcesses()
        XCTAssertTrue(processes.contains { $0.pid == getpid() })
    }

    func testSymlinksAreNotFollowedForSizes() throws {
        let bundle = try makeApp("Widget")
        let big = try makeFile(root.appendingPathComponent("outside/big.bin"), bytes: 10_000).deletingLastPathComponent()
        let support = try makeFile(library.appendingPathComponent("Application Support/com.example.widget/small.bin"), bytes: 5)
            .deletingLastPathComponent()
        try FileManager.default.createSymbolicLink(at: support.appendingPathComponent("link"), withDestinationURL: big)
        try FileManager.default.createSymbolicLink(atPath: support.appendingPathComponent("broken").path, withDestinationPath: "/nonexistent/x")
        try makeDirectory(library.appendingPathComponent("Caches"))
        try FileManager.default.createSymbolicLink(at: library.appendingPathComponent("Caches/com.example.widget", isDirectory: true), withDestinationURL: big)

        let plan = try AppUninstaller.scan(applicationAt: bundle, environment: environment())
        XCTAssertEqual(artifact(plan, support)?.sizeBytes, 5)
        let link = try XCTUnwrap(artifact(plan, library.appendingPathComponent("Caches/com.example.widget")))
        XCTAssertEqual(link.sizeBytes, 0)
    }

    func testProtectedLocationsAreNeverArtifacts() throws {
        let bundle = try makeApp("Widget")
        // The home folder lives inside a matching folder, which makes that folder protected.
        let matching = try makeDirectory(library.appendingPathComponent("Caches/com.example.widget"))
        let nestedHome = try makeDirectory(matching.appendingPathComponent("home"))
        let prefs = try makeFile(library.appendingPathComponent("Preferences/com.example.widget.plist"))
        let plan = try AppUninstaller.scan(applicationAt: bundle, environment: environment(homeDirectory: nestedHome))
        XCTAssertNil(artifact(plan, matching))
        XCTAssertNotNil(artifact(plan, prefs))
    }

    // MARK: Receipts

    func testReceiptsAndBOMPathsAreFoundAndUnselected() throws {
        let bundle = try makeApp("Widget")
        let installRoot = try makeDirectory(root.appendingPathComponent("installroot"))
        let payload = try makeDirectory(root.appendingPathComponent("payload"))
        try makeFile(payload.appendingPathComponent("opt/widget/lib.dylib"), bytes: 30)
        try makeFile(installRoot.appendingPathComponent("opt/widget/lib.dylib"), bytes: 30)

        let bom = receipts.appendingPathComponent("com.example.widget.pkg.bom")
        let mkbom = Process()
        mkbom.executableURL = URL(fileURLWithPath: "/usr/bin/mkbom")
        mkbom.arguments = [payload.path, bom.path]
        try mkbom.run()
        mkbom.waitUntilExit()
        try XCTSkipUnless(mkbom.terminationStatus == 0, "mkbom is unavailable")

        let receipt: [String: Any] = ["PackageIdentifier": "com.example.widget.pkg", "InstallPrefixPath": installRoot.path]
        try PropertyListSerialization.data(fromPropertyList: receipt, format: .xml, options: 0)
            .write(to: receipts.appendingPathComponent("com.example.widget.pkg.plist"))
        // Unrelated receipts are not read.
        try makeFile(receipts.appendingPathComponent("com.other.thing.plist"))

        let plan = try AppUninstaller.scan(applicationAt: bundle, environment: environment())
        let receiptArtifacts = plan.artifacts.filter { $0.category == .pkgReceiptFiles }
        let paths = Set(receiptArtifacts.map(\.id))
        XCTAssertTrue(paths.contains(bom.path))
        XCTAssertTrue(paths.contains(receipts.appendingPathComponent("com.example.widget.pkg.plist").path))
        XCTAssertTrue(paths.contains(installRoot.appendingPathComponent("opt/widget/lib.dylib").path), paths.sorted().joined(separator: "\n"))
        XCTAssertFalse(paths.contains { $0.contains("com.other.thing") })
        XCTAssertTrue(receiptArtifacts.allSatisfy { !$0.isSelectedByDefault })
    }

    func testBOMListingRejectsTraversalSystemPathsAndMissingTargets() throws {
        let base = try makeDirectory(root.appendingPathComponent("prefix"))
        try makeFile(base.appendingPathComponent("ok/file"))
        let listing = """
        .
        ./ok
        ./ok/file\t100644\t0/0
        ./../escape
        ./ok/../../escape
        ./missing/file
        """
        XCTAssertEqual(AppUninstaller.parseBOMListing(listing, installPrefix: base.path), [
            base.appendingPathComponent("ok").path, base.appendingPathComponent("ok/file").path
        ])
        XCTAssertEqual(AppUninstaller.parseBOMListing("./usr/bin/true\n./System/Library\n./bin/ls\n./sbin/mount\n"), [])
    }

    // MARK: Deduplication and trash filtering

    func testParentAndChildMatchesKeepOnlyParent() throws {
        let bundle = try makeApp("Widget")
        let parent = try makeDirectory(library.appendingPathComponent("Application Support/com.example.widget"))
        try makeDirectory(parent.appendingPathComponent("com.example.widget.sub"))
        let plan = try AppUninstaller.scan(applicationAt: bundle, environment: environment())
        XCTAssertNotNil(artifact(plan, parent))
        XCTAssertEqual(plan.artifacts.filter { $0.id.hasPrefix(parent.path + "/") }.count, 0)
    }

    func testFilterTrashableURLsDeduplicatesAndSkipsProtected() throws {
        let parent = try makeDirectory(library.appendingPathComponent("Caches/com.example.widget"))
        let child = try makeFile(parent.appendingPathComponent("x"))
        let other = try makeFile(library.appendingPathComponent("Preferences/com.example.widget.plist"))
        let unselected = try makeFile(library.appendingPathComponent("Logs/com.example.widget.log"))
        func item(_ url: URL) -> AppArtifact {
            AppArtifact(url: url, category: .other, sizeBytes: 0, matchReason: "", isSelectedByDefault: true, requiresElevation: false)
        }
        let system = item(URL(fileURLWithPath: "/System/Applications/Calculator.app"))
        let homeItem = item(home)
        let artifacts = [item(parent), item(child), item(other), item(unselected), system, homeItem]
        let selected = Set([parent, child, other, URL(fileURLWithPath: "/System/Applications/Calculator.app"), home].map(\.standardizedFileURL.path))
        let result = AppUninstaller.filterTrashableURLs(
            from: artifacts, selectedIDs: selected, protectedLocations: ProtectedLocations(homeDirectory: home.path)
        )
        XCTAssertEqual(Set(result.trashable.map(\.path)), Set([parent.path, other.path]))
        XCTAssertEqual(Set(result.skippedProtected.map(\.path)), Set(["/System/Applications/Calculator.app", home.standardizedFileURL.path]))
    }

    func testArtifactIdentityUsesStandardizedPath() {
        let artifact = AppArtifact(url: URL(fileURLWithPath: "/tmp/a/../b"), category: .other, sizeBytes: 0,
                                   matchReason: "", isSelectedByDefault: false, requiresElevation: false)
        XCTAssertEqual(artifact.id, "/tmp/b")
    }
}
