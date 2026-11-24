import Foundation
import XCTest
import WscommanderCore

final class AppIconAndLocationColumnTests: XCTestCase {
    func testPanelSettingsDecodesLegacyWithoutAppIconAndRoundTripsAllStyles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("settings.json")
        let store = SettingsStore(url: url)

        var baseline = ApplicationSettings.default
        XCTAssertEqual(baseline.panels.appIcon, .metal)
        try store.save(baseline)

        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var settingsObject = try XCTUnwrap(document["settings"] as? [String: Any])
        var panelsObject = try XCTUnwrap(settingsObject["panels"] as? [String: Any])
        panelsObject.removeValue(forKey: "appIcon")
        settingsObject["panels"] = panelsObject
        document["settings"] = settingsObject
        try JSONSerialization.data(withJSONObject: document).write(to: url)
        XCTAssertEqual(try store.loadOrBackup().settings.panels.appIcon, .metal)

        for style in AppIconStyle.allCases {
            baseline.panels.appIcon = style
            try store.save(baseline)
            XCTAssertEqual(try store.loadOrBackup().settings.panels.appIcon, style)
        }

        XCTAssertEqual(AppIconStyle.metal.assetName(isDarkAppearance: false), "AppIconMetal")
        XCTAssertEqual(AppIconStyle.glassAuto.assetName(isDarkAppearance: false), "AppIconGlassWhite")
        XCTAssertEqual(AppIconStyle.glassAuto.assetName(isDarkAppearance: true), "AppIconGlassDark")
        XCTAssertEqual(AppIconStyle.glassWhite.assetName(isDarkAppearance: true), "AppIconGlassWhite")
        XCTAssertEqual(AppIconStyle.glassDark.assetName(isDarkAppearance: false), "AppIconGlassDark")
        XCTAssertEqual(AppIconStyle.glassRed.assetName(isDarkAppearance: false), "AppIconGlassRed")
        XCTAssertEqual(AppIconStyle.glassBlue.assetName(isDarkAppearance: true), "AppIconGlassBlue")
    }

    func testLocationColumnSortingInPaneVisibleRows() {
        let initial = DirectorySort.nameAscending
        let asc = initial.toggled(for: .location)
        XCTAssertEqual(asc, .locationAscending)
        XCTAssertTrue(asc.ascending)
        XCTAssertEqual(asc.column, .location)
        let desc = asc.toggled(for: .location)
        XCTAssertEqual(desc, .locationDescending)
        XCTAssertFalse(desc.ascending)

        let e1 = PaneEntry(id: .local("/a"), reference: .local(URL(fileURLWithPath: "/a")),
                           name: "alpha.txt", kind: .file, size: 10, modifiedAt: nil)
        let e2 = PaneEntry(id: .local("/b"), reference: .local(URL(fileURLWithPath: "/b")),
                           name: "beta.txt", kind: .file, size: 10, modifiedAt: nil)
        let e3 = PaneEntry(id: .local("/c"), reference: .local(URL(fileURLWithPath: "/c")),
                           name: "gamma.txt", kind: .file, size: 10, modifiedAt: nil)
        let locations: [PaneEntryID: String] = [
            e1.id: "X10Pro42",
            e2.id: "AppleTV · nas920 SMB",
            e3.id: "Macintosh HD"
        ]
        let sortedAsc = PaneVisibleRows.prepare(PaneVisibleRowsInput(
            sourceEntries: [e1, e2, e3],
            showHiddenFiles: true,
            showOnlySelected: false,
            selectedIDs: [],
            query: "",
            sort: .locationAscending,
            locale: Locale(identifier: "en_US_POSIX"),
            recursiveSizes: [:],
            metadataSortValues: locations,
            directoriesFirst: true,
            sortCaseSensitive: false,
            preserveInputOrder: false
        ))
        XCTAssertEqual(sortedAsc.entries.map(\.name), ["beta.txt", "gamma.txt", "alpha.txt"])

        let sortedDesc = PaneVisibleRows.prepare(PaneVisibleRowsInput(
            sourceEntries: [e1, e2, e3],
            showHiddenFiles: true,
            showOnlySelected: false,
            selectedIDs: [],
            query: "",
            sort: .locationDescending,
            locale: Locale(identifier: "en_US_POSIX"),
            recursiveSizes: [:],
            metadataSortValues: locations,
            directoriesFirst: true,
            sortCaseSensitive: false,
            preserveInputOrder: false
        ))
        XCTAssertEqual(sortedDesc.entries.map(\.name), ["alpha.txt", "gamma.txt", "beta.txt"])
    }

    func testLocationFormatterAcrossLocalNetworkICloudRemoteAndArchive() {
        let rootURL = URL(fileURLWithPath: "/", isDirectory: true).standardizedFileURL
        let externalURL = URL(fileURLWithPath: "/Volumes/X10Pro42", isDirectory: true).standardizedFileURL
        let appleTVURL = URL(fileURLWithPath: "/Volumes/AppleTV", isDirectory: true).standardizedFileURL
        let mountedVolumes = [
            MountedVolume(url: rootURL, isLocal: true, isBrowsable: true, availableCapacity: nil, networkVolume: nil, networkLabel: nil),
            MountedVolume(url: externalURL, isLocal: true, isBrowsable: true, availableCapacity: nil, networkVolume: nil, networkLabel: nil),
            MountedVolume(
                url: appleTVURL,
                isLocal: false,
                isBrowsable: true,
                availableCapacity: nil,
                networkVolume: NetworkVolumeInfo(name: "AppleTV", url: appleTVURL,
                                               serverURL: URL(string: "smb://nas920.local/AppleTV"),
                                               protocolName: "SMB"),
                networkLabel: "nas920 SMB"
            )
        ]
        let localNames: [URL: String] = [
            rootURL: "Macintosh HD",
            externalURL: "X10Pro42"
        ]
        let home = "/Users/klukacin"

        // 1. Local disk & external volume
        let localDoc = PaneEntry(id: .local("/Users/klukacin/Documents/note.txt"),
                                 reference: .local(URL(fileURLWithPath: "/Users/klukacin/Documents/note.txt")),
                                 name: "note.txt", kind: .file, size: 1, modifiedAt: nil)
        let localDisplay = PaneEntryLocationFormatter.format(
            entry: localDoc, paneLocation: .local(URL(fileURLWithPath: "/Users/klukacin/Documents")),
            mountedVolumes: mountedVolumes, localVolumeNames: localNames, remoteProfile: nil, homeDirectory: home
        )
        XCTAssertEqual(localDisplay, PaneEntryLocationDisplay(text: "Macintosh HD", toolTip: "/"))

        let extFile = PaneEntry(id: .local("/Volumes/X10Pro42/photo.jpg"),
                                reference: .local(URL(fileURLWithPath: "/Volumes/X10Pro42/photo.jpg")),
                                name: "photo.jpg", kind: .file, size: 1, modifiedAt: nil)
        XCTAssertEqual(
            PaneEntryLocationFormatter.format(
                entry: extFile, paneLocation: .local(externalURL),
                mountedVolumes: mountedVolumes, localVolumeNames: localNames, remoteProfile: nil, homeDirectory: home
            ),
            PaneEntryLocationDisplay(text: "X10Pro42", toolTip: "/Volumes/X10Pro42")
        )

        // 2. Inside mounted SMB volume
        let movieEntry = PaneEntry(id: .local("/Volumes/AppleTV/Filmovi/film.mkv"),
                                   reference: .local(URL(fileURLWithPath: "/Volumes/AppleTV/Filmovi/film.mkv")),
                                   name: "film.mkv", kind: .file, size: 1, modifiedAt: nil)
        XCTAssertEqual(
            PaneEntryLocationFormatter.format(
                entry: movieEntry, paneLocation: .local(URL(fileURLWithPath: "/Volumes/AppleTV/Filmovi")),
                mountedVolumes: mountedVolumes, localVolumeNames: localNames, remoteProfile: nil, homeDirectory: home
            ),
            PaneEntryLocationDisplay(text: "AppleTV · nas920 SMB", toolTip: "smb://nas920.local/AppleTV")
        )

        // 3. /Volumes root entries
        let volumesDir = URL(fileURLWithPath: "/Volumes", isDirectory: true)
        let networkMountEntry = PaneEntry(id: .local("/Volumes/AppleTV"),
                                          reference: .local(appleTVURL),
                                          name: "AppleTV", kind: .directory, size: nil, modifiedAt: nil, networkVolumeLabel: "nas920 SMB")
        XCTAssertEqual(
            PaneEntryLocationFormatter.format(
                entry: networkMountEntry, paneLocation: .local(volumesDir),
                mountedVolumes: mountedVolumes, localVolumeNames: localNames, remoteProfile: nil, homeDirectory: home
            ),
            PaneEntryLocationDisplay(text: "nas920 SMB", toolTip: "smb://nas920.local/AppleTV")
        )
        let localMountEntry = PaneEntry(id: .local("/Volumes/X10Pro42"),
                                        reference: .local(externalURL),
                                        name: "X10Pro42", kind: .directory, size: nil, modifiedAt: nil)
        XCTAssertEqual(
            PaneEntryLocationFormatter.format(
                entry: localMountEntry, paneLocation: .local(volumesDir),
                mountedVolumes: mountedVolumes, localVolumeNames: localNames, remoteProfile: nil, homeDirectory: home
            ),
            PaneEntryLocationDisplay(text: "X10Pro42", toolTip: "/Volumes/X10Pro42")
        )

        // 4. iCloud Drive & CloudStorage
        let icloudFile = PaneEntry(id: .local("/Users/klukacin/Library/Mobile Documents/com~apple~CloudDocs/spec.md"),
                                   reference: .local(URL(fileURLWithPath: "/Users/klukacin/Library/Mobile Documents/com~apple~CloudDocs/spec.md")),
                                   name: "spec.md", kind: .file, size: 1, modifiedAt: nil)
        XCTAssertEqual(
            PaneEntryLocationFormatter.format(
                entry: icloudFile, paneLocation: .local(URL(fileURLWithPath: "/Users/klukacin/Library/Mobile Documents/com~apple~CloudDocs")),
                mountedVolumes: mountedVolumes, localVolumeNames: localNames, remoteProfile: nil, homeDirectory: home
            ),
            PaneEntryLocationDisplay(text: "iCloud Drive", toolTip: "/Users/klukacin/Library/Mobile Documents/com~apple~CloudDocs/spec.md")
        )

        let cloudFile = PaneEntry(id: .local("/Users/klukacin/Library/CloudStorage/GoogleDrive-work/report.pdf"),
                                  reference: .local(URL(fileURLWithPath: "/Users/klukacin/Library/CloudStorage/GoogleDrive-work/report.pdf")),
                                  name: "report.pdf", kind: .file, size: 1, modifiedAt: nil)
        XCTAssertEqual(
            PaneEntryLocationFormatter.format(
                entry: cloudFile, paneLocation: .local(URL(fileURLWithPath: "/Users/klukacin/Library/CloudStorage/GoogleDrive-work")),
                mountedVolumes: mountedVolumes, localVolumeNames: localNames, remoteProfile: nil, homeDirectory: home
            ),
            PaneEntryLocationDisplay(text: "GoogleDrive-work", toolTip: "/Users/klukacin/Library/CloudStorage/GoogleDrive-work/report.pdf")
        )

        // 5. Remote SFTP & custom port
        let sftpProfile = RemoteConnectionProfile(id: "mirjam", host: "mirjam.nosco.hr", port: 22,
                                                  username: "klukacin", protocolKind: .sftp, initialPath: "/home/klukacin")
        let sftpEntry = PaneEntry(id: .remote("mirjam", "/home/klukacin/index.html"),
                                  reference: .remote(profileID: "mirjam", path: "/home/klukacin/index.html"),
                                  name: "index.html", kind: .file, size: 1, modifiedAt: nil)
        XCTAssertEqual(
            PaneEntryLocationFormatter.format(
                entry: sftpEntry, paneLocation: .remote(profileID: "mirjam", path: "/home/klukacin"),
                mountedVolumes: mountedVolumes, localVolumeNames: localNames, remoteProfile: sftpProfile, homeDirectory: home
            ),
            PaneEntryLocationDisplay(text: "mirjam.nosco.hr · SFTP", toolTip: "sftp://klukacin@mirjam.nosco.hr/home/klukacin/index.html")
        )

        let customPortProfile = RemoteConnectionProfile(id: "nas-sftp", host: "nas.example", port: 2222,
                                                        username: "admin", protocolKind: .sftp, initialPath: "/")
        let customEntry = PaneEntry(id: .remote("nas-sftp", "/data.bin"),
                                    reference: .remote(profileID: "nas-sftp", path: "/data.bin"),
                                    name: "data.bin", kind: .file, size: 1, modifiedAt: nil)
        XCTAssertEqual(
            PaneEntryLocationFormatter.format(
                entry: customEntry, paneLocation: .remote(profileID: "nas-sftp", path: "/"),
                mountedVolumes: mountedVolumes, localVolumeNames: localNames, remoteProfile: customPortProfile, homeDirectory: home
            ),
            PaneEntryLocationDisplay(text: "nas.example:2222 · SFTP", toolTip: "sftp://admin@nas.example:2222/data.bin")
        )

        // 6. Archive on mounted SMB volume & ".." entry
        let archiveURL = URL(fileURLWithPath: "/Volumes/AppleTV/backup.zip")
        let archiveEntry = PaneEntry(id: .archive(archiveURL.path, "docs/readme.txt"),
                                     reference: .archive(archiveURL: archiveURL, path: "docs/readme.txt"),
                                     name: "readme.txt", kind: .file, size: 1, modifiedAt: nil)
        XCTAssertEqual(
            PaneEntryLocationFormatter.format(
                entry: archiveEntry, paneLocation: .archive(archiveURL: archiveURL, innerPath: "docs"),
                mountedVolumes: mountedVolumes, localVolumeNames: localNames, remoteProfile: nil, homeDirectory: home
            ),
            PaneEntryLocationDisplay(text: "backup.zip · AppleTV · nas920 SMB", toolTip: "/Volumes/AppleTV/backup.zip!/docs/readme.txt")
        )

        let parent = PaneEntry(id: .local("/Volumes"), reference: .local(URL(fileURLWithPath: "/Volumes")),
                               name: "..", kind: .directory, size: 0, modifiedAt: nil)
        XCTAssertEqual(
            PaneEntryLocationFormatter.format(
                entry: parent, paneLocation: .local(appleTVURL),
                mountedVolumes: mountedVolumes, localVolumeNames: localNames, remoteProfile: nil, homeDirectory: home
            ),
            PaneEntryLocationDisplay(text: "", toolTip: nil)
        )
    }
}
