import AppKit
import UniformTypeIdentifiers
import WscommanderCore

enum FileApplicationCatalog {
    static let systemPreview = FileOpenApplication(bundleIdentifier: FileOpenApplication.previewBundleIdentifier,
                                                   bundlePath: "/System/Applications/Preview.app")

    static var applicationDirectories: [URL] {
        let manager = FileManager.default
        return manager.urls(for: .applicationDirectory, in: [.systemDomainMask, .localDomainMask, .userDomainMask])
            + [URL(fileURLWithPath: "/System/Library/CoreServices/Applications", isDirectory: true)]
    }

    static func application(at url: URL) -> FileOpenApplication? {
        let url = url.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard url.isFileURL, url.pathExtension.lowercased() == "app",
              FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue,
              let bundle = Bundle(url: url), let identifier = bundle.bundleIdentifier, !identifier.isEmpty,
              let executable = bundle.executableURL, FileManager.default.isExecutableFile(atPath: executable.path) else { return nil }
        return .init(bundleIdentifier: identifier, bundlePath: url.path)
    }

    static func installedApplications(in directories: [URL] = applicationDirectories) -> [FileOpenApplication] {
        var applications: [FileOpenApplication] = []
        var seen = Set<URL>()
        for directory in directories {
            guard let entries = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isDirectoryKey],
                                                               options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in entries where url.pathExtension.lowercased() == "app" {
                entries.skipDescendants()
                guard seen.insert(url.resolvingSymlinksInPath().standardizedFileURL).inserted,
                      let application = application(at: url) else { continue }
                applications.append(application)
            }
        }
        return applications
    }

    @MainActor
    static func url(for application: FileOpenApplication) -> URL? {
        let url: URL
        if let path = application.bundlePath {
            guard path.hasPrefix("/") else { return nil }
            url = URL(fileURLWithPath: path)
        } else {
            let identifier = application.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !identifier.isEmpty, let registered = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else { return nil }
            url = registered
        }
        guard let found = Self.application(at: url),
              found.bundleIdentifier.caseInsensitiveCompare(application.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame else { return nil }
        return url.standardizedFileURL
    }

    @MainActor
    static func identifiesSameApplication(_ attempted: FileOpenApplication?, _ fallback: FileOpenApplication) -> Bool {
        guard let attempted else { return false }
        if attempted == fallback { return true }
        guard let first = url(for: attempted), let second = url(for: fallback) else { return false }
        return first.resolvingSymlinksInPath() == second.resolvingSymlinksInPath()
    }

    static func name(at url: URL) -> String {
        let name = FileManager.default.displayName(atPath: url.path)
        return name.lowercased().hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    @MainActor
    static func previewSupports(_ file: URL, applicationURL: URL) -> Bool {
        guard let type = try? file.resourceValues(forKeys: [.contentTypeKey]).contentType,
              !type.isDynamic else { return false }
        let selected = applicationURL.resolvingSymlinksInPath().standardizedFileURL
        return NSWorkspace.shared.urlsForApplications(toOpen: type).contains {
            $0.resolvingSymlinksInPath().standardizedFileURL == selected
        }
    }

    @MainActor
    static func displayName(of application: FileOpenApplication) -> String {
        if application == systemPreview {
            return String(localized: "Apple Preview", comment: "Apple's Preview app as a fallback viewer.")
        }
        if let url = url(for: application) { return name(at: url) }
        let name = application.bundlePath.map { Self.name(at: URL(fileURLWithPath: $0)) } ?? application.bundleIdentifier
        return String(localized: "\(name) (unavailable)", comment: "Selected application that is currently unavailable.")
    }
}

/// A pull-down so its label stays on the saved choice while the menu lists other choices and actions.
@MainActor
final class FileApplicationPicker: NSPopUpButton, NSMenuDelegate {
    private let builtInTitle: String?
    private let emptyTitle: String?
    private let offersPreview: Bool
    var onChange: ((FileOpenChoice?) -> Void)?
    var rememberedApplication: FileOpenApplication?
    var choice: FileOpenChoice? {
        didSet {
            item(at: 0)?.title = title(for: choice)
            synchronizeTitleAndSelectedItem()
        }
    }

    init(builtInTitle: String? = nil, emptyTitle: String? = nil, offersPreview: Bool = false) {
        self.builtInTitle = builtInTitle
        self.emptyTitle = emptyTitle
        self.offersPreview = offersPreview
        super.init(frame: .zero, pullsDown: true)
        menu?.autoenablesItems = false
        menu?.delegate = self
        addItem(withTitle: emptyTitle ?? builtInTitle ?? "")
        lineBreakMode = .byTruncatingTail
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func title(for choice: FileOpenChoice?) -> String {
        switch choice {
        case .builtIn: builtInTitle ?? ""
        case .application(let app): FileApplicationCatalog.displayName(of: app)
        case nil: emptyTitle ?? builtInTitle ?? ""
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        while menu.items.count > 1 { menu.removeItem(at: 1) }
        if let emptyTitle {
            addChoice(emptyTitle, action: #selector(chooseEmpty(_:)), to: menu).state = choice == nil ? .on : .off
        }
        if let builtInTitle {
            addChoice(builtInTitle, action: #selector(chooseBuiltIn(_:)), to: menu).state = choice == .builtIn ? .on : .off
        }
        let installed = FileApplicationCatalog.installedApplications().compactMap { application -> (FileOpenApplication, String)? in
            guard let path = application.bundlePath else { return nil }
            if offersPreview, path == FileApplicationCatalog.systemPreview.bundlePath { return nil }
            return (application, FileApplicationCatalog.name(at: URL(fileURLWithPath: path)))
        }.sorted { lhs, rhs in
            let order = lhs.1.localizedStandardCompare(rhs.1)
            if order == .orderedSame { return (lhs.0.bundlePath ?? "") < (rhs.0.bundlePath ?? "") }
            return order == .orderedAscending
        }
        if offersPreview || !installed.isEmpty {
            menu.addItem(.separator())
            if offersPreview { addApplication(FileApplicationCatalog.systemPreview, to: menu) }
            let nameCounts = Dictionary(grouping: installed, by: \.1).mapValues(\.count)
            for (application, name) in installed {
                let title = nameCounts[name, default: 0] > 1 ? "\(name) — \(application.bundlePath ?? "")" : name
                addApplication(application, title: title, to: menu)
            }
        }
        menu.addItem(.separator())
        if let remembered = rememberedApplication ?? selectedApplication,
           !installed.contains(where: { corresponds($0.0, to: remembered) }),
           !(offersPreview && corresponds(FileApplicationCatalog.systemPreview, to: remembered)) {
            addApplication(remembered, to: menu)
        }
        addChoice(String(localized: "Choose .app…", comment: "Browse for an application bundle."),
                  action: #selector(chooseBundle(_:)), to: menu)
        addChoice(String(localized: "Enter Bundle ID…", comment: "Manually enter an application bundle identifier."),
                  action: #selector(chooseBundleIdentifier(_:)), to: menu)
    }

    @discardableResult
    private func addChoice(_ title: String, action: Selector, to menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    private func addApplication(_ app: FileOpenApplication, title: String? = nil, to menu: NSMenu) {
        let item = addChoice(title ?? FileApplicationCatalog.displayName(of: app), action: #selector(chooseInstalled(_:)), to: menu)
        item.representedObject = app
        item.toolTip = app.bundlePath
        if let selectedApplication, corresponds(app, to: selectedApplication) { item.state = .on }
    }

    private var selectedApplication: FileOpenApplication? {
        if case .application(let app) = choice { return app }
        return nil
    }

    private func corresponds(_ listed: FileOpenApplication, to configured: FileOpenApplication) -> Bool {
        if configured.bundlePath != nil { return listed == configured }
        return listed.bundleIdentifier.caseInsensitiveCompare(configured.bundleIdentifier) == .orderedSame
    }

    private func applyChoice(_ value: FileOpenChoice?) {
        choice = value
        onChange?(value)
    }

    @objc private func chooseEmpty(_ sender: NSMenuItem) { applyChoice(nil) }
    @objc private func chooseBuiltIn(_ sender: NSMenuItem) { applyChoice(.builtIn) }

    @objc private func chooseInstalled(_ sender: NSMenuItem) {
        if let application = sender.representedObject as? FileOpenApplication { applyChoice(.application(application)) }
    }

    @objc private func chooseBundle(_ sender: NSMenuItem) {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let application = FileApplicationCatalog.application(at: url) else {
            let error = NSAlert()
            error.messageText = String(localized: "Choose a valid macOS application bundle.", comment: "Invalid application chosen in Settings.")
            error.runModal()
            return
        }
        applyChoice(.application(application))
    }

    @objc private func chooseBundleIdentifier(_ sender: NSMenuItem) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Application Bundle ID", comment: "Title of the custom bundle identifier dialog.")
        let field = NSTextField(string: "")
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        field.placeholderString = "com.example.App"
        field.setAccessibilityIdentifier("settings-application-bundle-id")
        field.setAccessibilityLabel(alert.messageText)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        while alert.runModal() == .alertFirstButtonReturn {
            let identifier = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-.")
            guard !identifier.isEmpty, identifier.rangeOfCharacter(from: allowed.inverted) == nil else {
                alert.informativeText = String(localized: "Enter a bundle ID such as com.example.App.", comment: "Validation message for a custom bundle ID.")
                continue
            }
            applyChoice(.application(.init(bundleIdentifier: identifier)))
            return
        }
    }
}
