import AppIntents
import AppKit
import UniformTypeIdentifiers
import WscommanderCore

@MainActor
protocol CommanderIntentWorkspace: AnyObject {
    func pane(for destination: CommanderPane) -> PaneViewController
    var isReadyForPaneIntents: Bool { get }
    func handle(_ request: ExternalOpenRequest)
}

@MainActor
extension AppDelegate: CommanderIntentWorkspace {
    var isReadyForPaneIntents: Bool { leftPane != nil && rightPane != nil }

    func pane(for destination: CommanderPane) -> PaneViewController {
        switch destination {
        case .active: activePane
        case .left: leftPane
        case .right: rightPane
        }
    }
}

@MainActor
private func commanderWorkspace() throws -> any CommanderIntentWorkspace {
    guard let workspace = NSApp.delegate as? any CommanderIntentWorkspace else {
        throw IntentError(String(localized: "WS Commander is not ready to handle this action.", comment: "App Intent error when the app delegate is unavailable."))
    }
    return workspace
}

private func intentFileURL(_ file: IntentFile) throws -> URL {
    guard let url = file.fileURL else {
        throw IntentError(String(localized: "This action requires a file on disk.", comment: "App Intent error when an in-memory IntentFile is supplied."))
    }
    return url
}

private struct IntentError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

@MainActor
private func pane(for destination: CommanderPane, in workspace: any CommanderIntentWorkspace) -> PaneViewController {
    workspace.pane(for: destination)
}

@MainActor
private func readyPane(for destination: CommanderPane, in workspace: any CommanderIntentWorkspace) throws -> PaneViewController {
    guard workspace.isReadyForPaneIntents else {
        throw IntentError(String(localized: "Open a WS Commander window before requesting its current folder or selected files.", comment: "App Intent error when the workspace panes have not been initialized."))
    }
    return pane(for: destination, in: workspace)
}

@MainActor
private func localFolder(of pane: PaneViewController) throws -> URL {
    guard case let .local(url) = pane.navigation.location else {
        throw IntentError(String(localized: "Choose a local folder in WS Commander first; archive and remote locations cannot be returned as local folders.", comment: "App Intent guidance when the current pane is archive or remote."))
    }
    return url.standardizedFileURL
}

@MainActor
private func intentFiles(for pane: PaneViewController) throws -> [IntentFile] {
    guard case .local = pane.navigation.location else {
        throw IntentError(String(localized: "Selected files can only be returned from a local folder. Switch the pane to a local folder in WS Commander.", comment: "App Intent guidance when the selected pane is archive or remote."))
    }
    let entries = pane.selectedEntries.isEmpty ? [pane.cursorEntry].compactMap { $0 } : pane.selectedEntries
    return entries.compactMap { entry in
        guard entry.name != "..", case let .local(url) = entry.reference else { return nil }
        return IntentFile(fileURL: url)
    }
}

enum CommanderPane: String, AppEnum {
    case active, left, right
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Target pane")
    static var caseDisplayRepresentations: [CommanderPane: DisplayRepresentation] = [
        .active: "Active", .left: "Left", .right: "Right"
    ]
}

enum CommanderChecksumAlgorithm: String, AppEnum {
    case crc32, md5, sha1, sha256, sha384, sha512
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Checksum algorithm")
    static var caseDisplayRepresentations: [CommanderChecksumAlgorithm: DisplayRepresentation] = [
        .crc32: "CRC-32", .md5: "MD5", .sha1: "SHA-1", .sha256: "SHA-256", .sha384: "SHA-384", .sha512: "SHA-512"
    ]
    var core: ChecksumAlgorithm {
        switch self {
        case .crc32: .crc32
        case .md5: .md5
        case .sha1: .sha1
        case .sha256: .sha256
        case .sha384: .sha384
        case .sha512: .sha512
        }
    }
}

struct OpenFolderInWscommanderIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Folder in WS Commander"
    static let description = IntentDescription("Open a local folder in a selected WS Commander pane.")
    static let openAppWhenRun = true

    @Parameter(title: "Folder", description: "The local folder to open.", supportedTypeIdentifiers: ["public.folder"]) var folder: IntentFile
    @Parameter(title: "Target pane", description: "Choose which pane opens the folder.") var targetPane: CommanderPane?
    @Parameter(title: "New tab", description: "Open the folder in a new tab.", default: false) var newTab: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$folder) in \(\.$targetPane)") {
            \.$newTab
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let requestURL = try intentFileURL(folder).standardizedFileURL
        let destination: ExternalOpenRequest.Pane
        switch targetPane ?? .active {
        case .active: destination = .active
        case .left: destination = .left
        case .right: destination = .right
        }
        let request = ExternalOpenRequest(action: .open(path: requestURL.path, pane: destination, newTab: newTab))
        NSApp.activate(ignoringOtherApps: true)
        try commanderWorkspace().handle(request)
        return .result()
    }
}

struct RevealInWscommanderIntent: AppIntent {
    static let title: LocalizedStringResource = "Reveal in WS Commander"
    static let description = IntentDescription("Open a file's parent folder in WS Commander and select the file.")
    static let openAppWhenRun = true
    @Parameter(title: "File", description: "The local file to reveal.") var file: IntentFile
    static var parameterSummary: some ParameterSummary { Summary("Reveal \(\.$file) in WS Commander") }

    @MainActor
    func perform() async throws -> some IntentResult {
        NSApp.activate(ignoringOtherApps: true)
        try commanderWorkspace().handle(ExternalOpenRequest(action: .reveal(path: try intentFileURL(file).standardizedFileURL.path)))
        return .result()
    }
}

struct GetCurrentFolderIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Current Folder"
    static let description = IntentDescription("Return the local folder shown in the active or selected pane.")
    @Parameter(title: "Target pane", description: "Choose the pane whose folder to return.") var targetPane: CommanderPane?
    static var parameterSummary: some ParameterSummary { Summary("Get the current folder in \(\.$targetPane)") }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let url = try localFolder(of: readyPane(for: targetPane ?? .active, in: commanderWorkspace()))
        return .result(value: IntentFile(fileURL: url))
    }
}

struct GetSelectedFilesIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Selected Files"
    static let description = IntentDescription("Return marked files in the active or selected pane, or the cursor item when nothing is marked.")
    @Parameter(title: "Target pane", description: "Choose the pane whose selected files to return.") var targetPane: CommanderPane?
    static var parameterSummary: some ParameterSummary { Summary("Get selected files in \(\.$targetPane)") }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        .result(value: try intentFiles(for: readyPane(for: targetPane ?? .active, in: commanderWorkspace())))
    }
}

struct CalculateChecksumIntent: AppIntent {
    static let title: LocalizedStringResource = "Calculate Checksum"
    static let description = IntentDescription("Calculate a lowercase hexadecimal checksum for a local file.")
    @Parameter(title: "File", description: "The file to checksum.") var file: IntentFile
    @Parameter(title: "Algorithm", description: "The checksum algorithm to use.") var algorithm: CommanderChecksumAlgorithm
    static var parameterSummary: some ParameterSummary { Summary("Calculate \(\.$algorithm) for \(\.$file)") }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let digest = try FileChecksums.digest(try intentFileURL(file), algorithm: algorithm.core)
        return .result(value: digest.lowercased())
    }
}

struct FindFilesIntent: AppIntent {
    static let title: LocalizedStringResource = "Find Files"
    static let description = IntentDescription("Find files and folders using WS Commander's wildcard search.")
    @Parameter(title: "Folder", description: "The folder to search.", supportedTypeIdentifiers: ["public.folder"]) var folder: IntentFile
    @Parameter(title: "Name pattern", description: "Total Commander wildcard pattern, such as *.txt.") var namePattern: String
    @Parameter(title: "Containing text", description: "Optionally match files containing this text.") var containingText: String?
    @Parameter(title: "Include subfolders", description: "Search recursively below the folder.", default: true) var includeSubfolders: Bool
    @Parameter(title: "Result limit", description: "Maximum number of results (1–10,000).", default: 200) var resultLimit: Int
    static var parameterSummary: some ParameterSummary {
        Summary("Find \(\.$namePattern) in \(\.$folder)") {
            \.$containingText
            \.$includeSubfolders
            \.$resultLimit
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        try Task.checkCancellation()
        let limit = min(max(resultLimit, 1), 10_000)
        let content = containingText.flatMap { $0.isEmpty ? nil : SearchContentCriteria(text: $0) }
        let criteria = SearchCriteria(
            namePatterns: namePattern,
            content: content,
            maximumDepth: includeSubfolders ? nil : 0,
            searchArchives: false
        )
        let report = try SearchCriteria.walk(roots: [try intentFileURL(folder)], criteria: criteria, maximumMatches: limit)
        try Task.checkCancellation()
        let values = report.matches.map { IntentFile(fileURL: $0.url) }
        return .result(value: values)
    }
}

struct CommanderShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenFolderInWscommanderIntent(),
            phrases: ["Open folder in \(.applicationName)"],
            shortTitle: "Open Folder",
            systemImageName: "folder"
        )
        AppShortcut(
            intent: GetSelectedFilesIntent(),
            phrases: ["Get selected files from \(.applicationName)"],
            shortTitle: "Get Selected Files",
            systemImageName: "checkmark.circle"
        )
    }
}
