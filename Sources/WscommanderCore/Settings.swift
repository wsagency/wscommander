import Foundation

public enum QuickSearchMode: String, Codable, Sendable {
    case typeToFilter
    case typeSelect
}

public enum RowDensity: String, Codable, Sendable {
    case compact
    case regular
    case comfortable
}

public enum PanelDateFormat: String, CaseIterable, Codable, Sendable {
    case locale
    case iso8601
    case european
    case us
    case shortDateOnly
    case relative
    case custom
}

public enum FontWeightOption: String, CaseIterable, Codable, Equatable, Sendable {
    case light
    case regular
    case medium
    case semibold
    case bold
}

public enum ToolbarSizeOption: String, CaseIterable, Codable, Equatable, Sendable {
    case compact
    case regular
    case large
}

public enum ToolbarDisplayModeOption: String, CaseIterable, Codable, Equatable, Sendable {
    case iconAndLabel
    case iconOnly
    case hidden
}

public enum FunctionBarSizeOption: String, CaseIterable, Codable, Equatable, Sendable {
    case compact
    case regular
    case large
}

public enum FileSizeFormat: String, Codable, Sendable {
    case bytes
    case kilobytes
    case megabytes
    case dynamic
}

public enum DeleteBehavior: String, Codable, Sendable {
    case trash
    case permanent
}

public enum DeleteConfirmationDefault: String, Codable, Sendable {
    case delete
    case cancel
}

public enum InspectorBehavior: String, Codable, Sendable {
    case internalLister
    case externalApplication
}

public enum EditorBehavior: String, Codable, Sendable {
    case builtInEditor
    case externalApplication
}

public enum RemoteTLSDefault: String, Codable, Sendable {
    case tls
    case plainFTP
}

public enum ApplicationLogLevel: String, Codable, Sendable {
    case errors
    case warnings
    case information
    case debug
}

public struct GeneralSettings: Codable, Equatable, Sendable {
    public var startupLeft: PaneLocation?
    public var startupRight: PaneLocation?
    public var showHiddenFiles: Bool
    public var confirmDestructiveOperations: Bool
    public var quickSearchMode: QuickSearchMode
    public var automaticallyCheckForUpdates: Bool

    public init(startupLeft: PaneLocation? = nil, startupRight: PaneLocation? = nil,
                showHiddenFiles: Bool = false, confirmDestructiveOperations: Bool = true,
                quickSearchMode: QuickSearchMode = .typeToFilter,
                automaticallyCheckForUpdates: Bool = true) {
        self.startupLeft = startupLeft
        self.startupRight = startupRight
        self.showHiddenFiles = showHiddenFiles
        self.confirmDestructiveOperations = confirmDestructiveOperations
        self.quickSearchMode = quickSearchMode
        self.automaticallyCheckForUpdates = automaticallyCheckForUpdates
    }

    private enum CodingKeys: String, CodingKey {
        case startupLeft, startupRight, showHiddenFiles, confirmDestructiveOperations, quickSearchMode, automaticallyCheckForUpdates
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            startupLeft: try values.decodeIfPresent(PaneLocation.self, forKey: .startupLeft),
            startupRight: try values.decodeIfPresent(PaneLocation.self, forKey: .startupRight),
            showHiddenFiles: try values.decode(Bool.self, forKey: .showHiddenFiles),
            confirmDestructiveOperations: try values.decode(Bool.self, forKey: .confirmDestructiveOperations),
            quickSearchMode: try values.decode(QuickSearchMode.self, forKey: .quickSearchMode),
            automaticallyCheckForUpdates: try values.decodeIfPresent(Bool.self, forKey: .automaticallyCheckForUpdates) ?? true
        )
    }
}

public enum UbiquitousItemStatus: String, Codable, Sendable {
    case notUbiquitous, notDownloaded, downloading, downloaded, uploading, conflict

    public static func map(isUbiquitous: Bool, downloadingStatus: String?, isDownloading: Bool,
                           isUploaded: Bool, hasUnresolvedConflicts: Bool) -> Self {
        guard isUbiquitous else { return .notUbiquitous }
        if hasUnresolvedConflicts { return .conflict }
        if isDownloading { return .downloading }
        if !isUploaded { return .uploading }
        return switch downloadingStatus {
        case "notDownloaded": .notDownloaded
        case "current", "downloaded": .downloaded
        default: .downloaded
        }
    }
}
public struct LocalMetadataCacheKey: Hashable, Sendable {
    public let path: String
    public let inode: UInt64
    public let modificationTime: TimeInterval

    public init(path: String, inode: UInt64, modificationTime: TimeInterval) {
        self.path = path
        self.inode = inode
        self.modificationTime = modificationTime
    }
}

public struct PaneMetadataCache<Value: Sendable>: Sendable {
    private var values: [LocalMetadataCacheKey: Value] = [:]
    private var order: [LocalMetadataCacheKey] = []
    public let maximumEntries: Int

    public init(maximumEntries: Int = 512) {
        self.maximumEntries = max(1, maximumEntries)
    }

    public var count: Int { values.count }

    public mutating func value(for key: LocalMetadataCacheKey) -> Value? {
        guard let value = values[key] else { return nil }
        order.removeAll { $0 == key }
        order.append(key)
        return value
    }

    public mutating func insert(_ value: Value, for key: LocalMetadataCacheKey) {
        values[key] = value
        order.removeAll { $0 == key }
        order.append(key)
        if order.count > maximumEntries, let expired = order.first {
            order.removeFirst()
            values.removeValue(forKey: expired)
        }
    }

    public mutating func invalidate(path: String) {
        let invalidated = order.filter { $0.path == path }
        order.removeAll { $0.path == path }
        for key in invalidated { values.removeValue(forKey: key) }
    }

    public mutating func removeAll() {
        values.removeAll()
        order.removeAll()
    }
}
public enum PaneMetadataRequestGate {
    public static func shouldPublish(entryID: PaneEntryID, requestGeneration: UUID,
                                     currentGeneration: UUID, visibleEntryIDs: Set<PaneEntryID>) -> Bool {
        requestGeneration == currentGeneration && visibleEntryIDs.contains(entryID)
    }
}
public enum UbiquitousContainerPath {
    public static func isInside(path: String, homeDirectory: String) -> Bool {
        let ubiquitousRoot = homeDirectory + "/Library/Mobile Documents/com~apple~CloudDocs"
        let cloudStorageRoot = homeDirectory + "/Library/CloudStorage"
        return path == ubiquitousRoot || path.hasPrefix(ubiquitousRoot + "/")
            || path == cloudStorageRoot || path.hasPrefix(cloudStorageRoot + "/")
    }
}
public enum PaneColumn: String, Codable, Sendable, CaseIterable, Hashable {

    case name, `extension`, size, modified, attributes, location, created, accessed, dateAdded, kind, permissions
    case owner, group, finderTags, dimensions, duration, version, itemCount, iCloudStatus

    public var title: String {
        switch self {
        case .name: String(localized: "Name")
        case .extension: String(localized: "Extension")
        case .size: String(localized: "Size")
        case .modified: String(localized: "Date modified")
        case .created: String(localized: "Date created")
        case .accessed: String(localized: "Date accessed")
        case .dateAdded: String(localized: "Date added")
        case .kind: String(localized: "Kind")
        case .attributes: String(localized: "Attributes")
        case .location: String(localized: "Location")
        case .permissions: String(localized: "Permissions")
        case .owner: String(localized: "Owner")
        case .group: String(localized: "Group")
        case .finderTags: String(localized: "Finder Tags")
        case .dimensions: String(localized: "Dimensions")
        case .duration: String(localized: "Duration")
        case .version: String(localized: "Version")
        case .itemCount: String(localized: "Item count")
        case .iCloudStatus: String(localized: "iCloud Status")
        }
    }


    public static func available(in location: PaneLocation) -> Set<Self> {
        switch location {
        case .local: Set(allCases)
        case .archive, .remote: [.name, .extension, .size, .modified, .attributes, .location]
        }
    }
}

public enum AppIconStyle: String, Codable, CaseIterable, Sendable {
    case metal
    case glassAuto
    case glassWhite
    case glassDark
    case glassRed
    case glassBlue

    public func assetName(isDarkAppearance: Bool) -> String {
        switch self {
        case .metal: "AppIconMetal"
        case .glassAuto: isDarkAppearance ? "AppIconGlassDark" : "AppIconGlassWhite"
        case .glassWhite: "AppIconGlassWhite"
        case .glassDark: "AppIconGlassDark"
        case .glassRed: "AppIconGlassRed"
        case .glassBlue: "AppIconGlassBlue"
        }
    }
}

public enum WorkspaceTheme: String, Codable, CaseIterable, Sendable {
    case original, originalLight, originalDark
    case macSystem, macLight, macDark
    case glassSystem, glassLight, glassDark
    case commanderClassic, nord, dracula, solarizedLight
}

public enum WorkspaceThemeSelection: Equatable, Sendable {
    case builtIn(WorkspaceTheme)
    case custom(UUID)
}

/// Each sRGB override is stored as 0xRRGGBB. A missing color inherits from the base theme.
public struct WorkspaceThemeColors: Codable, Equatable, Sendable {
    public var chrome: UInt32?
    public var list: UInt32?
    public var alternate: UInt32?
    public var text: UInt32?
    public var accent: UInt32?
    public var folderText: UInt32?
    public var markedRow: UInt32?
    public var cursorBorder: UInt32?
    public var secondaryText: UInt32?

    public init(chrome: UInt32? = nil, list: UInt32? = nil, alternate: UInt32? = nil,
                text: UInt32? = nil, accent: UInt32? = nil, folderText: UInt32? = nil,
                markedRow: UInt32? = nil, cursorBorder: UInt32? = nil, secondaryText: UInt32? = nil) {
        self.chrome = chrome
        self.list = list
        self.alternate = alternate
        self.text = text
        self.accent = accent
        self.folderText = folderText
        self.markedRow = markedRow
        self.cursorBorder = cursorBorder
        self.secondaryText = secondaryText
    }

    fileprivate var validated: Self {
        func rgb(_ value: UInt32?) -> UInt32? {
            value.flatMap { $0 <= 0xFF_FF_FF ? $0 : nil }
        }
        return Self(chrome: rgb(chrome), list: rgb(list), alternate: rgb(alternate),
                    text: rgb(text), accent: rgb(accent), folderText: rgb(folderText),
                    markedRow: rgb(markedRow), cursorBorder: rgb(cursorBorder),
                    secondaryText: rgb(secondaryText))
    }
}

public struct CustomWorkspaceTheme: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var base: WorkspaceTheme
    public var colors: WorkspaceThemeColors
    public var fontName: String
    public var fontSize: Double
    public var fontWeight: FontWeightOption
    public var fontItalic: Bool

    public init(id: UUID = UUID(), name: String, base: WorkspaceTheme, colors: WorkspaceThemeColors = .init(),
                fontName: String, fontSize: Double, fontWeight: FontWeightOption = .regular,
                fontItalic: Bool = false) {
        self.id = id
        self.name = name
        self.base = base
        self.colors = colors
        self.fontName = fontName
        self.fontSize = fontSize
        self.fontWeight = fontWeight
        self.fontItalic = fontItalic
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, base, colors, fontName, fontSize, fontWeight, fontItalic
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try values.decode(UUID.self, forKey: .id),
            name: try values.decode(String.self, forKey: .name),
            base: try values.decode(WorkspaceTheme.self, forKey: .base),
            colors: try values.decodeIfPresent(WorkspaceThemeColors.self, forKey: .colors) ?? .init(),
            fontName: try values.decodeIfPresent(String.self, forKey: .fontName) ?? "system",
            fontSize: try values.decodeIfPresent(Double.self, forKey: .fontSize) ?? 12,
            fontWeight: try values.decodeIfPresent(FontWeightOption.self, forKey: .fontWeight) ?? .regular,
            fontItalic: try values.decodeIfPresent(Bool.self, forKey: .fontItalic) ?? false
        )
    }

    fileprivate var validated: Self? {
        var theme = self
        theme.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !theme.name.isEmpty else { return nil }
        theme.fontName = fontName.trimmingCharacters(in: .whitespacesAndNewlines)
        if theme.fontName.isEmpty { theme.fontName = "system" }
        theme.fontSize = fontSize.isFinite ? min(max(fontSize, 8), 32) : 12
        theme.colors = colors.validated
        return theme
    }
}

public struct PanelSettings: Codable, Equatable, Sendable {
    public var fontName: String
    public var fontSize: Double
    public var fontWeight: FontWeightOption
    public var fontItalic: Bool
    public var uiFontName: String
    public var uiFontSize: Double
    public var uiFontWeight: FontWeightOption
    public var uiFontItalic: Bool
    public var rowDensity: RowDensity
    public var dateFormat: PanelDateFormat
    public var customDateFormat: String
    public var sizeFormat: FileSizeFormat
    public var iconsEnabled: Bool
    public var directoriesFirst: Bool
    public var sortCaseSensitive: Bool
    public var leftColumns: [PaneColumn]
    public var rightColumns: [PaneColumn]
    public var appIcon: AppIconStyle
    public var toolbarSize: ToolbarSizeOption
    public var toolbarDisplayMode: ToolbarDisplayModeOption
    public var showFunctionBar: Bool
    public var functionBarSize: FunctionBarSizeOption
    public var showCommandLine: Bool
    public private(set) var themeSelection: WorkspaceThemeSelection
    public private(set) var customThemes: [CustomWorkspaceTheme] = []

    /// The active built-in theme, or the base of the active custom theme.
    public var theme: WorkspaceTheme {
        get {
            switch themeSelection {
            case .builtIn(let theme): theme
            case .custom: selectedCustomTheme?.base ?? .original
            }
        }
        set { themeSelection = .builtIn(newValue) }
    }

    public var selectedCustomTheme: CustomWorkspaceTheme? {
        guard case .custom(let id) = themeSelection else { return nil }
        return customThemes.first { $0.id == id }
    }

    public init(fontName: String = "system", fontSize: Double = 12,
                fontWeight: FontWeightOption = .regular, fontItalic: Bool = false,
                uiFontName: String = "system", uiFontSize: Double = 13,
                uiFontWeight: FontWeightOption = .regular, uiFontItalic: Bool = false,
                rowDensity: RowDensity = .regular, dateFormat: PanelDateFormat = .locale,
                customDateFormat: String = PanelDateFormatting.defaultCustomPattern,
                sizeFormat: FileSizeFormat = .dynamic, iconsEnabled: Bool = true,
                directoriesFirst: Bool = true, sortCaseSensitive: Bool = false,
                leftColumns: [PaneColumn] = [.name, .extension, .size, .modified, .attributes],
                rightColumns: [PaneColumn] = [.name, .extension, .size, .modified, .attributes],
                theme: WorkspaceTheme = .original,
                appIcon: AppIconStyle = .metal,
                toolbarSize: ToolbarSizeOption = .regular,
                toolbarDisplayMode: ToolbarDisplayModeOption = .iconOnly,
                showFunctionBar: Bool = true,
                functionBarSize: FunctionBarSizeOption = .regular,
                showCommandLine: Bool = true) {
        self.fontName = fontName
        self.fontSize = fontSize
        self.fontWeight = fontWeight
        self.fontItalic = fontItalic
        self.uiFontName = uiFontName
        self.uiFontSize = uiFontSize
        self.uiFontWeight = uiFontWeight
        self.uiFontItalic = uiFontItalic
        self.rowDensity = rowDensity
        self.dateFormat = dateFormat
        self.customDateFormat = PanelDateFormatting.sanitizedCustomPattern(customDateFormat)
        self.sizeFormat = sizeFormat
        self.iconsEnabled = iconsEnabled
        self.directoriesFirst = directoriesFirst
        self.sortCaseSensitive = sortCaseSensitive
        self.leftColumns = Self.normalized(leftColumns)
        self.rightColumns = Self.normalized(rightColumns)
        self.appIcon = appIcon
        self.toolbarSize = toolbarSize
        self.toolbarDisplayMode = toolbarDisplayMode
        self.showFunctionBar = showFunctionBar
        self.functionBarSize = functionBarSize
        self.showCommandLine = showCommandLine
        themeSelection = .builtIn(theme)
    }

    public mutating func selectTheme(_ selection: WorkspaceThemeSelection) {
        if case .custom(let id) = selection, !customThemes.contains(where: { $0.id == id }) { return }
        themeSelection = selection
    }

    public mutating func saveCustomTheme(_ preset: CustomWorkspaceTheme) {
        guard let preset = preset.validated,
              !customThemes.contains(where: { $0.id != preset.id && $0.name.caseInsensitiveCompare(preset.name) == .orderedSame }) else { return }
        if let index = customThemes.firstIndex(where: { $0.id == preset.id }) {
            customThemes[index] = preset
        } else {
            customThemes.append(preset)
        }
    }

    public mutating func removeCustomTheme(id: UUID) {
        if themeSelection == .custom(id) { themeSelection = .builtIn(theme) }
        customThemes.removeAll { $0.id == id }
    }

    public func columns(forPaneID paneID: String) -> [PaneColumn] {
        paneID == "left" ? leftColumns : rightColumns
    }

    public static func normalized(_ columns: [PaneColumn]) -> [PaneColumn] {
        var seen = Set<PaneColumn>()
        let unique = columns.filter { seen.insert($0).inserted }
        return unique.contains(.name) ? unique : [.name] + unique
    }

    private enum CodingKeys: String, CodingKey {
        case fontName, fontSize, fontWeight, fontItalic
        case uiFontName, uiFontSize, uiFontWeight, uiFontItalic
        case rowDensity, dateFormat, customDateFormat, sizeFormat, iconsEnabled
        case directoriesFirst, sortCaseSensitive, leftColumns, rightColumns, theme
        case appIcon, toolbarSize, toolbarDisplayMode, showFunctionBar, functionBarSize, showCommandLine
        case customThemes, selectedCustomThemeID
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let theme = try values.decodeIfPresent(String.self, forKey: .theme).flatMap(WorkspaceTheme.init(rawValue:))
        let appIcon = try values.decodeIfPresent(AppIconStyle.self, forKey: .appIcon) ?? .metal
        self.init(fontName: try values.decodeIfPresent(String.self, forKey: .fontName) ?? "system",
                  fontSize: try values.decodeIfPresent(Double.self, forKey: .fontSize) ?? 12,
                  fontWeight: try values.decodeIfPresent(FontWeightOption.self, forKey: .fontWeight) ?? .regular,
                  fontItalic: try values.decodeIfPresent(Bool.self, forKey: .fontItalic) ?? false,
                  uiFontName: try values.decodeIfPresent(String.self, forKey: .uiFontName) ?? "system",
                  uiFontSize: try values.decodeIfPresent(Double.self, forKey: .uiFontSize) ?? 13,
                  uiFontWeight: try values.decodeIfPresent(FontWeightOption.self, forKey: .uiFontWeight) ?? .regular,
                  uiFontItalic: try values.decodeIfPresent(Bool.self, forKey: .uiFontItalic) ?? false,
                  rowDensity: try values.decodeIfPresent(RowDensity.self, forKey: .rowDensity) ?? .regular,
                  dateFormat: try values.decodeIfPresent(PanelDateFormat.self, forKey: .dateFormat) ?? .locale,
                  customDateFormat: try values.decodeIfPresent(String.self, forKey: .customDateFormat) ?? PanelDateFormatting.defaultCustomPattern,
                  sizeFormat: try values.decodeIfPresent(FileSizeFormat.self, forKey: .sizeFormat) ?? .dynamic,
                  iconsEnabled: try values.decodeIfPresent(Bool.self, forKey: .iconsEnabled) ?? true,
                  directoriesFirst: try values.decodeIfPresent(Bool.self, forKey: .directoriesFirst) ?? true,
                  sortCaseSensitive: try values.decodeIfPresent(Bool.self, forKey: .sortCaseSensitive) ?? false,
                  leftColumns: try values.decodeIfPresent([PaneColumn].self, forKey: .leftColumns) ?? [.name, .extension, .size, .modified, .attributes],
                  rightColumns: try values.decodeIfPresent([PaneColumn].self, forKey: .rightColumns) ?? [.name, .extension, .size, .modified, .attributes],
                  theme: theme ?? .original,
                  appIcon: appIcon,
                  toolbarSize: try values.decodeIfPresent(ToolbarSizeOption.self, forKey: .toolbarSize) ?? .regular,
                  toolbarDisplayMode: try values.decodeIfPresent(ToolbarDisplayModeOption.self, forKey: .toolbarDisplayMode) ?? .iconOnly,
                  showFunctionBar: try values.decodeIfPresent(Bool.self, forKey: .showFunctionBar) ?? true,
                  functionBarSize: try values.decodeIfPresent(FunctionBarSizeOption.self, forKey: .functionBarSize) ?? .regular,
                  showCommandLine: try values.decodeIfPresent(Bool.self, forKey: .showCommandLine) ?? true)
        if var presets = try? values.nestedUnkeyedContainer(forKey: .customThemes) {
            var ids = Set<UUID>()
            var names = Set<String>()
            while !presets.isAtEnd {
                // A malformed or future preset should never discard other application preferences.
                guard let element = try? presets.superDecoder() else { break }
                guard let preset = (try? CustomWorkspaceTheme(from: element))?.validated,
                      !ids.contains(preset.id),
                      names.insert(preset.name.lowercased()).inserted else { continue }
                ids.insert(preset.id)
                customThemes.append(preset)
            }
        }
        if let id = try? values.decode(UUID.self, forKey: .selectedCustomThemeID) {
            selectTheme(.custom(id))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(fontName, forKey: .fontName)
        try values.encode(fontSize, forKey: .fontSize)
        try values.encode(fontWeight, forKey: .fontWeight)
        try values.encode(fontItalic, forKey: .fontItalic)
        try values.encode(uiFontName, forKey: .uiFontName)
        try values.encode(uiFontSize, forKey: .uiFontSize)
        try values.encode(uiFontWeight, forKey: .uiFontWeight)
        try values.encode(uiFontItalic, forKey: .uiFontItalic)
        try values.encode(rowDensity, forKey: .rowDensity)
        try values.encode(dateFormat, forKey: .dateFormat)
        try values.encode(customDateFormat, forKey: .customDateFormat)
        try values.encode(sizeFormat, forKey: .sizeFormat)
        try values.encode(iconsEnabled, forKey: .iconsEnabled)
        try values.encode(directoriesFirst, forKey: .directoriesFirst)
        try values.encode(sortCaseSensitive, forKey: .sortCaseSensitive)
        try values.encode(leftColumns, forKey: .leftColumns)
        try values.encode(rightColumns, forKey: .rightColumns)
        // Keep the built-in ID readable by releases that predate custom themes.
        try values.encode(theme, forKey: .theme)
        try values.encode(appIcon, forKey: .appIcon)
        try values.encode(toolbarSize, forKey: .toolbarSize)
        try values.encode(toolbarDisplayMode, forKey: .toolbarDisplayMode)
        try values.encode(showFunctionBar, forKey: .showFunctionBar)
        try values.encode(functionBarSize, forKey: .functionBarSize)
        try values.encode(showCommandLine, forKey: .showCommandLine)
        if !customThemes.isEmpty { try values.encode(customThemes, forKey: .customThemes) }
        if case .custom(let id) = themeSelection { try values.encode(id, forKey: .selectedCustomThemeID) }
    }
}

public struct OperationSettings: Codable, Equatable, Sendable {
    public var verifyCopiesWithChecksum: Bool
    public var cloneEnabled: Bool
    public var deleteBehavior: DeleteBehavior
    public var confirmPermanentDelete: Bool
    /// Whether F5/F6 first show an editable destination instead of transferring to the other pane immediately.
    public var confirmTransferDestination: Bool
    /// Which button is selected by default in interactive delete/trash confirmation dialogs.
    public var deleteConfirmationDefault: DeleteConfirmationDefault

    public init(verifyCopiesWithChecksum: Bool = false, cloneEnabled: Bool = true,
                deleteBehavior: DeleteBehavior = .trash, confirmPermanentDelete: Bool = true,
                confirmTransferDestination: Bool = true,
                deleteConfirmationDefault: DeleteConfirmationDefault = .delete) {
        self.verifyCopiesWithChecksum = verifyCopiesWithChecksum
        self.cloneEnabled = cloneEnabled
        self.deleteBehavior = deleteBehavior
        self.confirmPermanentDelete = confirmPermanentDelete
        self.confirmTransferDestination = confirmTransferDestination
        self.deleteConfirmationDefault = deleteConfirmationDefault
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(verifyCopiesWithChecksum: try values.decode(Bool.self, forKey: .verifyCopiesWithChecksum),
                  cloneEnabled: try values.decode(Bool.self, forKey: .cloneEnabled),
                  deleteBehavior: try values.decode(DeleteBehavior.self, forKey: .deleteBehavior),
                  confirmPermanentDelete: try values.decode(Bool.self, forKey: .confirmPermanentDelete),
                  confirmTransferDestination: try values.decodeIfPresent(Bool.self, forKey: .confirmTransferDestination) ?? true,
                  deleteConfirmationDefault: try values.decodeIfPresent(DeleteConfirmationDefault.self, forKey: .deleteConfirmationDefault) ?? .delete)
    }
}

public struct FileOpenApplication: Codable, Equatable, Sendable {
    public static let previewBundleIdentifier = "com.apple.Preview"

    public let bundleIdentifier: String
    /// An explicitly selected bundle can live outside Launch Services' registered applications.
    public let bundlePath: String?

    public init(bundleIdentifier: String, bundlePath: String? = nil) {
        self.bundleIdentifier = bundleIdentifier
        self.bundlePath = bundlePath
    }
}

public enum FileOpenChoice: Codable, Equatable, Sendable {
    case builtIn
    case application(FileOpenApplication)
}

public enum ReadOnlyFileView: String, Codable, Sendable {
    case text
    case hex
}

public struct FileExtensionOverride: Codable, Equatable, Sendable {
    public var viewer: FileOpenChoice?
    public var editor: FileOpenChoice?

    public init(viewer: FileOpenChoice? = nil, editor: FileOpenChoice? = nil) {
        self.viewer = viewer
        self.editor = editor
    }
}

public struct ViewerEditorTerminalSettings: Codable, Equatable, Sendable {
    public var inspectorBehavior: InspectorBehavior
    public var externalViewerBundleIdentifier: String?
    public var externalViewerApplicationPath: String?
    public var editorBehavior: EditorBehavior
    public var editorBundleIdentifier: String?
    public var editorApplicationPath: String?
    public var terminalBundleIdentifier: String
    public var inspectorWordWrap: Bool
    public var inspectorFontSize: Double
    public var viewAsTextPatterns: String
    public private(set) var extensionOverrides: [String: FileExtensionOverride]
    public var externalViewerFallback: FileOpenApplication?
    /// A nil viewer fallback uses the Lister's normal automatic format selection.
    public var viewerReadOnlyFallback: ReadOnlyFileView?
    /// A nil editor fallback uses the built-in editor and its existing failure dialogs.
    public var editorReadOnlyFallback: ReadOnlyFileView?
    public var markdownLoadLocalImages: Bool
    public var markdownLoadRemoteImages: Bool
    public var syntaxHighlightingEnabled: Bool

    public init(inspectorBehavior: InspectorBehavior = .internalLister,
                externalViewerBundleIdentifier: String? = nil,
                editorBehavior: EditorBehavior = .builtInEditor,
                editorBundleIdentifier: String? = nil,
                terminalBundleIdentifier: String = "com.apple.Terminal",
                inspectorWordWrap: Bool = true, inspectorFontSize: Double = 12,
                externalViewerApplicationPath: String? = nil, editorApplicationPath: String? = nil,
                viewAsTextPatterns: String = "", extensionOverrides: [String: FileExtensionOverride] = [:],
                externalViewerFallback: FileOpenApplication? = nil,
                viewerReadOnlyFallback: ReadOnlyFileView? = nil, editorReadOnlyFallback: ReadOnlyFileView? = nil,
                markdownLoadLocalImages: Bool = true, markdownLoadRemoteImages: Bool = true,
                syntaxHighlightingEnabled: Bool = true) {
        self.inspectorBehavior = inspectorBehavior
        self.externalViewerBundleIdentifier = externalViewerBundleIdentifier
        self.externalViewerApplicationPath = externalViewerApplicationPath
        self.editorBehavior = editorBehavior
        self.editorBundleIdentifier = editorBundleIdentifier
        self.editorApplicationPath = editorApplicationPath
        self.terminalBundleIdentifier = terminalBundleIdentifier
        self.inspectorWordWrap = inspectorWordWrap
        self.inspectorFontSize = min(48, max(6, inspectorFontSize))
        self.externalViewerFallback = externalViewerFallback
        self.viewerReadOnlyFallback = viewerReadOnlyFallback
        self.editorReadOnlyFallback = editorReadOnlyFallback
        self.markdownLoadLocalImages = markdownLoadLocalImages
        self.markdownLoadRemoteImages = markdownLoadRemoteImages
        self.syntaxHighlightingEnabled = syntaxHighlightingEnabled
        self.viewAsTextPatterns = viewAsTextPatterns
        self.extensionOverrides = [:]
        for key in extensionOverrides.keys.sorted() {
            guard let ext = Self.normalizedExtension(key), let rule = extensionOverrides[key],
                  rule.viewer != nil || rule.editor != nil else { continue }
            if ext == key || self.extensionOverrides[ext] == nil { self.extensionOverrides[ext] = rule }
        }
    }

    public var markdownImagePolicy: MarkdownImagePolicy {
        MarkdownImagePolicy(loadLocalImages: markdownLoadLocalImages, loadRemoteImages: markdownLoadRemoteImages)
    }

    public var configuredViewerApplication: FileOpenApplication? {
        externalViewerBundleIdentifier.map { .init(bundleIdentifier: $0, bundlePath: externalViewerApplicationPath) }
    }

    public var configuredEditorApplication: FileOpenApplication? {
        editorBundleIdentifier.map { .init(bundleIdentifier: $0, bundlePath: editorApplicationPath) }
    }

    public var defaultViewer: FileOpenChoice {
        get {
            guard inspectorBehavior == .externalApplication, let app = configuredViewerApplication else { return .builtIn }
            return .application(app)
        }
        set {
            switch newValue {
            case .builtIn: inspectorBehavior = .internalLister
            case .application(let app):
                inspectorBehavior = .externalApplication
                externalViewerBundleIdentifier = app.bundleIdentifier
                externalViewerApplicationPath = app.bundlePath
            }
        }
    }

    public var defaultEditor: FileOpenChoice {
        get {
            guard editorBehavior == .externalApplication, let app = configuredEditorApplication else { return .builtIn }
            return .application(app)
        }
        set {
            switch newValue {
            case .builtIn: editorBehavior = .builtInEditor
            case .application(let app):
                editorBehavior = .externalApplication
                editorBundleIdentifier = app.bundleIdentifier
                editorApplicationPath = app.bundlePath
            }
        }
    }

    /// A plain token matches a name or extension. Globs always match the whole basename.
    public func prefersText(for url: URL) -> Bool {
        guard !viewAsTextPatterns.isEmpty else { return false }
        let patterns = viewAsTextPatterns.split(separator: ";").map { part -> String in
            let token = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty, !token.contains("*"), !token.contains("?") else { return token }
            return token + ";*" + (token.hasPrefix(".") ? token : "." + token)
        }
        return FileNamePattern.Matcher(patterns: patterns.joined(separator: ";")).matches(url.lastPathComponent)
    }

    public func viewer(for url: URL) -> FileOpenChoice {
        prefersText(for: url) ? .builtIn : override(for: url)?.viewer ?? defaultViewer
    }

    public func editor(for url: URL) -> FileOpenChoice {
        prefersText(for: url) ? .builtIn : override(for: url)?.editor ?? defaultEditor
    }

    public mutating func setOverride(_ rule: FileExtensionOverride?, forExtension value: String) {
        guard let ext = Self.normalizedExtension(value) else { return }
        if let rule, rule.viewer != nil || rule.editor != nil { extensionOverrides[ext] = rule }
        else { extensionOverrides.removeValue(forKey: ext) }
    }

    public static func normalizedExtension(_ input: String) -> String? {
        var value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix(".") { value.removeFirst() }
        let invalid = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
            .union(CharacterSet(charactersIn: ".:/\\*?"))
        guard !value.isEmpty, value.rangeOfCharacter(from: invalid) == nil else { return nil }
        return value.lowercased().precomposedStringWithCanonicalMapping
    }

    private func override(for url: URL) -> FileExtensionOverride? {
        Self.normalizedExtension(url.pathExtension).flatMap { extensionOverrides[$0] }
    }

    private enum CodingKeys: String, CodingKey {
        case inspectorBehavior, externalViewerBundleIdentifier, editorBehavior, editorBundleIdentifier
        case terminalBundleIdentifier, inspectorWordWrap, inspectorFontSize
        case externalViewerApplicationPath, editorApplicationPath, viewAsTextPatterns, extensionOverrides
        case externalViewerFallback, viewerReadOnlyFallback, editorReadOnlyFallback
        case markdownLoadLocalImages, markdownLoadRemoteImages, syntaxHighlightingEnabled
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(inspectorBehavior: try values.decodeIfPresent(InspectorBehavior.self, forKey: .inspectorBehavior) ?? .internalLister,
                  externalViewerBundleIdentifier: try values.decodeIfPresent(String.self, forKey: .externalViewerBundleIdentifier),
                  // Settings written before the built-in editor existed migrate to it; a stored
                  // bundle ID is kept so choosing External application restores that editor.
                  editorBehavior: try values.decodeIfPresent(EditorBehavior.self, forKey: .editorBehavior) ?? .builtInEditor,
                  editorBundleIdentifier: try values.decodeIfPresent(String.self, forKey: .editorBundleIdentifier),
                  terminalBundleIdentifier: try values.decodeIfPresent(String.self, forKey: .terminalBundleIdentifier) ?? "com.apple.Terminal",
                  inspectorWordWrap: try values.decodeIfPresent(Bool.self, forKey: .inspectorWordWrap) ?? true,
                  inspectorFontSize: try values.decodeIfPresent(Double.self, forKey: .inspectorFontSize) ?? 12,
                  externalViewerApplicationPath: try values.decodeIfPresent(String.self, forKey: .externalViewerApplicationPath),
                  editorApplicationPath: try values.decodeIfPresent(String.self, forKey: .editorApplicationPath),
                  viewAsTextPatterns: try values.decodeIfPresent(String.self, forKey: .viewAsTextPatterns) ?? "",
                  extensionOverrides: try values.decodeIfPresent([String: FileExtensionOverride].self, forKey: .extensionOverrides) ?? [:],
                  externalViewerFallback: try values.decodeIfPresent(FileOpenApplication.self, forKey: .externalViewerFallback),
                  viewerReadOnlyFallback: try values.decodeIfPresent(ReadOnlyFileView.self, forKey: .viewerReadOnlyFallback),
                  editorReadOnlyFallback: try values.decodeIfPresent(ReadOnlyFileView.self, forKey: .editorReadOnlyFallback),
                  markdownLoadLocalImages: try values.decodeIfPresent(Bool.self, forKey: .markdownLoadLocalImages) ?? true,
                  markdownLoadRemoteImages: try values.decodeIfPresent(Bool.self, forKey: .markdownLoadRemoteImages) ?? true,
                  syntaxHighlightingEnabled: try values.decodeIfPresent(Bool.self, forKey: .syntaxHighlightingEnabled) ?? true)
    }
}

public struct RemoteSettings: Codable, Equatable, Sendable {
    public var tlsDefault: RemoteTLSDefault
    public var connectTimeout: Double
    public var readTimeout: Double
    public var writeTimeout: Double

    public init(tlsDefault: RemoteTLSDefault = .tls, connectTimeout: Double = 20,
                readTimeout: Double = 60, writeTimeout: Double = 60) {
        self.tlsDefault = tlsDefault
        self.connectTimeout = connectTimeout
        self.readTimeout = readTimeout
        self.writeTimeout = writeTimeout
    }
}

public struct AdvancedSettings: Codable, Equatable, Sendable {
    public var logLevel: ApplicationLogLevel

    public init(logLevel: ApplicationLogLevel = .warnings) { self.logLevel = logLevel }
}

/// Local automation API preferences. Everything is off until the user turns it on.
public struct AutomationSettings: Codable, Equatable, Sendable {
    /// Whether the app listens on its local automation socket.
    public var enabled: Bool
    /// Whether API clients may queue file operations.
    public var allowMutations: Bool
    /// Whether API clients may trash, delete, or overwrite without the user's confirmation.
    public var allowUnattendedDestructive: Bool

    public init(enabled: Bool = false, allowMutations: Bool = false, allowUnattendedDestructive: Bool = false) {
        self.enabled = enabled
        self.allowMutations = allowMutations
        self.allowUnattendedDestructive = allowUnattendedDestructive
    }
}

public struct KeyboardSettings: Codable, Equatable, Sendable {
    public var preset: KeyBindingPreset
    public var bindings: [CommandID: [KeyBinding]]
    public var recentCommands: [CommandID]
    public var automaticStandardFunctionKeys: Bool

    public init(preset: KeyBindingPreset = .totalCommander,
                bindings: [CommandID: [KeyBinding]] = [:], recentCommands: [CommandID] = [],
                automaticStandardFunctionKeys: Bool = true) {
        self.preset = preset
        self.bindings = bindings
        self.recentCommands = recentCommands
        self.automaticStandardFunctionKeys = automaticStandardFunctionKeys
    }

    private enum CodingKeys: String, CodingKey {
        case preset, bindings, recentCommands, automaticStandardFunctionKeys
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(preset: try values.decode(KeyBindingPreset.self, forKey: .preset),
                  bindings: try values.decode([CommandID: [KeyBinding]].self, forKey: .bindings),
                  recentCommands: try values.decode([CommandID].self, forKey: .recentCommands),
                  automaticStandardFunctionKeys: try values.decodeIfPresent(Bool.self, forKey: .automaticStandardFunctionKeys) ?? true)
    }
}

public struct ApplicationSettings: Codable, Equatable, Sendable {
    public var general: GeneralSettings
    public var panels: PanelSettings
    public var operations: OperationSettings
    public var viewerEditorTerminal: ViewerEditorTerminalSettings
    public var keyboard: KeyboardSettings
    public var remote: RemoteSettings
    public var advanced: AdvancedSettings
    public var automation: AutomationSettings
    public var paneColumnLayouts: PaneColumnLayouts

    public init(general: GeneralSettings = GeneralSettings(), panels: PanelSettings = PanelSettings(),
                operations: OperationSettings = OperationSettings(),
                viewerEditorTerminal: ViewerEditorTerminalSettings = ViewerEditorTerminalSettings(),
                keyboard: KeyboardSettings = KeyboardSettings(), remote: RemoteSettings = RemoteSettings(),
                advanced: AdvancedSettings = AdvancedSettings(),
                automation: AutomationSettings = AutomationSettings(),
                paneColumnLayouts: PaneColumnLayouts = PaneColumnLayouts()) {
        self.general = general
        self.panels = panels
        self.operations = operations
        self.viewerEditorTerminal = viewerEditorTerminal
        self.keyboard = keyboard
        self.remote = remote
        self.advanced = advanced
        self.automation = automation
        self.paneColumnLayouts = paneColumnLayouts
    }

    private enum CodingKeys: String, CodingKey {
        case general, panels, operations, viewerEditorTerminal, keyboard, remote, advanced, automation, paneColumnLayouts
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // Settings files written before the automation API existed have no automation key: it stays off.
        self.init(general: try values.decode(GeneralSettings.self, forKey: .general),
                  panels: try values.decode(PanelSettings.self, forKey: .panels),
                  operations: try values.decode(OperationSettings.self, forKey: .operations),
                  viewerEditorTerminal: try values.decode(ViewerEditorTerminalSettings.self, forKey: .viewerEditorTerminal),
                  keyboard: try values.decode(KeyboardSettings.self, forKey: .keyboard),
                  remote: try values.decode(RemoteSettings.self, forKey: .remote),
                  advanced: try values.decode(AdvancedSettings.self, forKey: .advanced),
                  automation: try values.decodeIfPresent(AutomationSettings.self, forKey: .automation) ?? AutomationSettings(),
                  paneColumnLayouts: try values.decodeIfPresent(PaneColumnLayouts.self, forKey: .paneColumnLayouts) ?? PaneColumnLayouts())
    }

    public static let `default` = ApplicationSettings()

    public func applying(_ mutation: SettingsMutation, revision: SettingsRevision) throws -> SettingsChange {
        var result = self
        let changedKey: SettingsChangedKey
        switch mutation {
        case .setPaneColumnLayout(let location, let layout):
            result.paneColumnLayouts.setOverride(layout, for: location)
            changedKey = .paneColumnLayouts
        case .setDefaultPaneColumnLayout(let layout):
            result.paneColumnLayouts.setDefault(layout)
            changedKey = .paneColumnLayouts
        case .setShowHiddenFiles(let value):
            guard result.general.showHiddenFiles != value else {
                return SettingsChange(settings: self, revision: revision, changedKeys: [])
            }
            result.general.showHiddenFiles = value
            changedKey = .showHiddenFiles
        case .setKeyboardPreset(let value):
            guard result.keyboard.preset != value else {
                return SettingsChange(settings: self, revision: revision, changedKeys: [])
            }
            result.keyboard.preset = value
            changedKey = .keyboardPreset
        case .setBindings(let value):
            guard result.keyboard.bindings != value else {
                return SettingsChange(settings: self, revision: revision, changedKeys: [])
            }
            result.keyboard.bindings = value
            changedKey = .keyBindings
        case .setWorkspaceTheme(let value):
            guard result.panels.themeSelection != .builtIn(value) else {
                return SettingsChange(settings: self, revision: revision, changedKeys: [])
            }
            result.panels.theme = value
            changedKey = .workspaceTheme
        case .setAutomaticStandardFunctionKeys(let value):
            guard result.keyboard.automaticStandardFunctionKeys != value else {
                return SettingsChange(settings: self, revision: revision, changedKeys: [])
            }
            result.keyboard.automaticStandardFunctionKeys = value
            changedKey = .automaticFunctionKeys
        case .setShowFunctionBar(let value):
            guard result.panels.showFunctionBar != value else {
                return SettingsChange(settings: self, revision: revision, changedKeys: [])
            }
            result.panels.showFunctionBar = value
            changedKey = .panels
        case .setShowCommandLine(let value):
            guard result.panels.showCommandLine != value else {
                return SettingsChange(settings: self, revision: revision, changedKeys: [])
            }
            result.panels.showCommandLine = value
            changedKey = .panels
        }
        guard result != self else { return SettingsChange(settings: self, revision: revision, changedKeys: []) }
        return SettingsChange(settings: result, revision: SettingsRevision(revision.rawValue + 1), changedKeys: [changedKey])
    }
}

public enum SettingsMutation: Sendable {
    case setPaneColumnLayout(PaneLocation, PaneColumnLayout?)
    case setDefaultPaneColumnLayout(PaneColumnLayout)
    case setShowHiddenFiles(Bool)
    case setKeyboardPreset(KeyBindingPreset)
    case setBindings([CommandID: [KeyBinding]])
    case setWorkspaceTheme(WorkspaceTheme)
    case setAutomaticStandardFunctionKeys(Bool)
    case setShowFunctionBar(Bool)
    case setShowCommandLine(Bool)
}

public enum SettingsChangedKey: String, Hashable, Sendable {
    case showHiddenFiles
    case keyboardPreset
    case keyBindings
    case recentCommands
    case automaticFunctionKeys
    case startupLocations
    case confirmations
    case quickSearchMode
    case paneColumnLayouts
    case panels
    case workspaceTheme
    case operations
    case viewerEditorTerminal
    case remote
    case logging
    case automation
    case updates
}

public struct SettingsRevision: RawRepresentable, Codable, Equatable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public init(_ value: Int) { rawValue = value }
}

public struct SettingsChange: Equatable, Sendable {
    public let settings: ApplicationSettings
    public let revision: SettingsRevision
    public let changedKeys: Set<SettingsChangedKey>

    public init(settings: ApplicationSettings, revision: SettingsRevision, changedKeys: Set<SettingsChangedKey>) {
        self.settings = settings
        self.revision = revision
        self.changedKeys = changedKeys
    }
}

public enum SettingsStoreError: Error, LocalizedError, Equatable, Sendable {
    case unsupportedSchemaVersion(Int)
    case backupFailed

    public var errorDescription: String? {
        switch self {
        case .unsupportedSchemaVersion(let version): String(localized: "Unsupported settings schema version: \(version).", bundle: .main, comment: "Settings load diagnostic.")
        case .backupFailed: String(localized: "The invalid settings file could not be backed up; it was left untouched.", bundle: .main, comment: "Settings load diagnostic.")
        }
    }
}

public struct SettingsLoadResult: Equatable, Sendable {
    public let settings: ApplicationSettings
    public let diagnostic: String?
    public let backupURL: URL?
    public let wasMissing: Bool

    public init(settings: ApplicationSettings, diagnostic: String? = nil, backupURL: URL? = nil,
                wasMissing: Bool = false) {
        self.settings = settings
        self.diagnostic = diagnostic
        self.backupURL = backupURL
        self.wasMissing = wasMissing
    }
}

/// Versioned JSON settings persistence. Invalid or unknown-version documents are preserved as backups.
public struct SettingsStore: Sendable {
    public static let currentSchemaVersion = 1
    public let url: URL

    public init(url: URL) { self.url = url }

    public func loadOrBackup() throws -> SettingsLoadResult {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return SettingsLoadResult(settings: .default, wasMissing: true)
        }
        do {
            let data = try Data(contentsOf: url)
            let documentObject = try JSONSerialization.jsonObject(with: data)
            guard let root = documentObject as? [String: Any], let version = root["schemaVersion"] as? Int else {
                return try backupInvalidDocument(diagnostic: String(localized: "The settings document has no schema version.", bundle: .main, comment: "Settings load diagnostic."))
            }
            guard version == Self.currentSchemaVersion else {
                return try backupInvalidDocument(diagnostic: String(localized: "Unsupported settings schema version: \(version).", bundle: .main, comment: "Settings load diagnostic."))
            }
            do {
                let document = try JSONDecoder().decode(Document.self, from: data)
                let panels = (root["settings"] as? [String: Any])?["panels"] as? [String: Any]
                let rawPresets = panels?["customThemes"]
                let savedCount = (rawPresets as? [Any])?.count
                let skippedPresets = rawPresets != nil && !(rawPresets is NSNull)
                    && savedCount != document.settings.panels.customThemes.count
                let diagnostic = skippedPresets
                    ? String(localized: "Some custom themes could not be loaded.", bundle: .main, comment: "Settings load diagnostic when invalid presets are skipped.")
                    : nil
                return SettingsLoadResult(settings: document.settings, diagnostic: diagnostic)
            } catch {
                return try backupInvalidDocument(diagnostic: String(localized: "The settings document is malformed: \(error.localizedDescription)", bundle: .main, comment: "Settings load diagnostic."))
            }
        } catch {
            return try backupInvalidDocument(diagnostic: String(localized: "The settings document could not be read: \(error.localizedDescription)", bundle: .main, comment: "Settings load diagnostic."))
        }
    }

    public func save(_ settings: ApplicationSettings) throws {
        let document = Document(schemaVersion: Self.currentSchemaVersion, settings: settings)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(document)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    private func backupInvalidDocument(diagnostic: String) throws -> SettingsLoadResult {
        let backup = url.appendingPathExtension("backup-\(UUID().uuidString)")
        do {
            try FileManager.default.moveItem(at: url, to: backup)
        } catch {
            throw SettingsStoreError.backupFailed
        }
        return SettingsLoadResult(settings: .default, diagnostic: diagnostic, backupURL: backup)
    }

    private struct Document: Codable {
        let schemaVersion: Int
        let settings: ApplicationSettings
    }
}
