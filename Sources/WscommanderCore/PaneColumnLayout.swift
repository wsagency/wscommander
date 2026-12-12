import Foundation

public struct PaneColumnLayout: Codable, Equatable, Sendable {
    public struct Column: Codable, Equatable, Sendable {
        public let id: PaneColumn
        public fileprivate(set) var isVisible: Bool
        /// The user's preferred width in points. A missing width uses the normal presentation sizing.
        public fileprivate(set) var width: Double?
    }

    public private(set) var columns: [Column]

    public init(visibleColumns: [PaneColumn]) {
        let order = PanelSettings.normalized(visibleColumns)
        let visible = Set(order)
        columns = (order + PaneColumn.allCases.filter { !visible.contains($0) }).map {
            Column(id: $0, isVisible: visible.contains($0))
        }
    }

    public var visibleColumns: [PaneColumn] { columns.filter(\.isVisible).map(\.id) }

    public mutating func setVisibleColumns(_ visible: Set<PaneColumn>) {
        for index in columns.indices {
            let id = columns[index].id
            columns[index].isVisible = id == .name || visible.contains(id)
        }
    }

    public mutating func setWidth(_ width: Double, for column: PaneColumn) {
        guard width.isFinite, width > 0, let index = columns.firstIndex(where: { $0.id == column }) else { return }
        columns[index].width = width
    }

    /// Reorder the displayed subset in place, leaving hidden and responsively collapsed columns in their slots.
    public mutating func reorderDisplayedColumns(_ order: [PaneColumn]) {
        let displayed = Set(order)
        guard displayed.count == order.count, displayed.isSubset(of: visibleColumns) else { return }
        let columnsByID = Dictionary(uniqueKeysWithValues: columns.map { ($0.id, $0) })
        let slots = columns.indices.filter { displayed.contains(columns[$0].id) }
        for (slot, column) in zip(slots, order.compactMap({ columnsByID[$0] })) {
            columns[slot] = column
        }
    }

    private enum CodingKeys: String, CodingKey { case columns }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        var seen: Set<PaneColumn> = []
        columns = try values.decode([Column].self, forKey: .columns).filter { seen.insert($0.id).inserted }
        if !seen.contains(.name) { columns.insert(Column(id: .name, isVisible: true), at: 0) }
        columns += PaneColumn.allCases.filter { $0 != .name && !seen.contains($0) }.map { Column(id: $0, isVisible: false) }
        setVisibleColumns(Set(visibleColumns))
        for index in columns.indices {
            if let width = columns[index].width, !width.isFinite || width <= 0 { columns[index].width = nil }
        }
    }
}

private enum PaneColumnLocation: Codable, Hashable, Sendable {
    case local(path: String)
    case archive(filePath: String, nestedMembers: [String], innerPath: String)
    case remote(profileID: String, path: String)

    init(_ location: PaneLocation) {
        switch location {
        case .local(let url):
            self = .local(path: url.standardizedFileURL.path)
        case .archive(var url, let innerPath):
            var nestedMembers: [String] = []
            // A nested archive's materialized file has a new temporary name on each launch.
            while case .archive(let outer, let directory)? = NestedArchiveCache.containingLocation(for: url),
                  let name = NestedArchiveCache.containingEntryName(for: url) {
                nestedMembers.append(Self.archivePath(directory + "/" + name))
                url = outer
            }
            self = .archive(filePath: url.standardizedFileURL.path, nestedMembers: Array(nestedMembers.reversed()),
                            innerPath: Self.archivePath(innerPath))
        case .remote(let profileID, let path):
            self = .remote(profileID: profileID, path: RemotePaneLocationProvider.normalize(path))
        }
    }

    private static func archivePath(_ path: String) -> String { path.split(separator: "/").joined(separator: "/") }
}

extension PaneEntryReference {
    /// The stable, credential-free provider address used by Get Info and Copy Path.
    public var inspectorPath: String {
        switch self {
        case .local(let url): return url.path
        case .remote(let profileID, let path):
            return "remote:\(profileID):\(RemotePaneLocationProvider.normalize(path))"
        case .archive(let archive, let member):
            let location = PaneColumnLocation(.archive(archiveURL: archive, innerPath: member))
            guard case .archive(let file, let nested, let path) = location else { return "" }
            return "archive:" + ([file] + nested + [path]).joined(separator: "!/")
        }
    }
}

public struct PaneColumnLayouts: Codable, Equatable, Sendable {
    private var defaultLayout: PaneColumnLayout?
    private var overrides: [PaneColumnLocation: PaneColumnLayout] = [:]

    public init() {}

    public func layout(for location: PaneLocation, migrationColumns: [PaneColumn]) -> PaneColumnLayout {
        let key = PaneColumnLocation(location)
        let available = PaneColumn.available(in: location)
        guard var layout = overrides[key] ?? defaultLayout else {
            return PaneColumnLayout(visibleColumns: migrationColumns.filter { available.contains($0) })
        }
        layout.setVisibleColumns(Set(layout.visibleColumns).intersection(available))
        return layout
    }

    public func hasOverride(for location: PaneLocation) -> Bool { overrides[PaneColumnLocation(location)] != nil }

    mutating func setOverride(_ layout: PaneColumnLayout?, for location: PaneLocation) {
        overrides[PaneColumnLocation(location)] = layout
    }

    mutating func setDefault(_ layout: PaneColumnLayout) {
        defaultLayout = layout
    }
}
