import AVFoundation
import AppKit
import CoreServices
import Darwin
import ImageIO
import UniformTypeIdentifiers
import WscommanderCore

@MainActor
final class PaneMetadataLoader {
    typealias Provider = @Sendable (URL, Set<PaneColumn>) -> PaneMetadataResult

    private var tasks: [PaneEntryID: Task<Void, Never>] = [:]
    private var cache = PaneMetadataCache<[PaneColumn: String]>(maximumEntries: 512)
    private var keyByEntry: [PaneEntryID: LocalMetadataCacheKey] = [:]
    private var entryOrder: [PaneEntryID] = []
    private let provider: Provider

    init(provider: @escaping Provider = { url, columns in
        loadPaneMetadata(url: url, columns: columns)
    }) {
        self.provider = provider
    }

    func value(for entry: PaneEntry, column: PaneColumn, columns: Set<PaneColumn>, generation: UUID,
               currentGeneration: @escaping @MainActor () -> UUID,
               visibleEntryIDs: @escaping @MainActor () -> Set<PaneEntryID>,
               didLoad: @escaping @MainActor (PaneEntryID, [PaneColumn: String]) -> Void) -> String {
        guard case .local(let url) = entry.reference, column != .name else { return "—" }
        if let key = keyByEntry[entry.id], let value = cache.value(for: key)?[column] { return value }
        guard tasks[entry.id] == nil, !columns.isEmpty else { return tasks[entry.id] == nil ? "—" : "…" }

        let provider = self.provider
        let providerTask = Task.detached(priority: .utility) { provider(url, columns) }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await withTaskCancellationHandler {
                await providerTask.value
            } onCancel: {
                providerTask.cancel()
            }
            guard !Task.isCancelled, case .local(let currentURL) = entry.reference, currentURL == url else {
                self.tasks.removeValue(forKey: entry.id)
                return
            }
            guard PaneMetadataRequestGate.shouldPublish(
                entryID: entry.id,
                requestGeneration: generation,
                currentGeneration: currentGeneration(),
                visibleEntryIDs: visibleEntryIDs()
            ) else {
                self.tasks.removeValue(forKey: entry.id)
                return
            }
            self.tasks.removeValue(forKey: entry.id)
            if self.keyByEntry[entry.id] == nil {
                self.entryOrder.append(entry.id)
                if self.entryOrder.count > 512 {
                    let expired = self.entryOrder.removeFirst()
                    self.keyByEntry.removeValue(forKey: expired)
                }
            }
            self.keyByEntry[entry.id] = result.key
            self.cache.insert(result.values, for: result.key)
            didLoad(entry.id, result.values)
        }
        tasks[entry.id] = task
        return "…"
    }

    func sortValues(for column: PaneColumn) -> [PaneEntryID: String] {
        Dictionary(uniqueKeysWithValues: keyByEntry.compactMap { id, key in
            guard let value = cache.value(for: key)?[column] else { return nil }
            return (id, value)
        })
    }

    func cancelOffscreenEntries(_ visibleEntryIDs: Set<PaneEntryID>) {
        for id in tasks.keys.filter({ !visibleEntryIDs.contains($0) }) {
            tasks[id]?.cancel()
            tasks.removeValue(forKey: id)
        }
    }

    func invalidateRequests() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        keyByEntry.removeAll()
        entryOrder.removeAll()
    }
}

struct PaneMetadataResult: Sendable {
    let key: LocalMetadataCacheKey
    let values: [PaneColumn: String]
}

private func loadPaneMetadata(url: URL, columns: Set<PaneColumn>) -> PaneMetadataResult {
    let path = url.standardizedFileURL.path
    let attributes = try? FileManager.default.attributesOfItem(atPath: path)
    var fileStat = stat()
    _ = lstat(path, &fileStat)
    let modificationTime = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970
        ?? TimeInterval(fileStat.st_mtimespec.tv_sec) + TimeInterval(fileStat.st_mtimespec.tv_nsec) / 1_000_000_000
    let key = LocalMetadataCacheKey(path: path, inode: UInt64(fileStat.st_ino), modificationTime: modificationTime)
    if Task.isCancelled { return PaneMetadataResult(key: key, values: [:]) }
    let inICloudDrive = UbiquitousContainerPath.isInside(path: path, homeDirectory: NSHomeDirectory())
    var resourceKeys: Set<URLResourceKey> = []
    if columns.contains(.created) { resourceKeys.insert(.creationDateKey) }
    if columns.contains(.accessed) { resourceKeys.insert(.contentAccessDateKey) }
    if columns.contains(.dateAdded) { resourceKeys.insert(.addedToDirectoryDateKey) }
    if columns.contains(.kind) { resourceKeys.insert(.localizedTypeDescriptionKey) }
    if columns.contains(.finderTags) { resourceKeys.insert(.tagNamesKey) }
    if inICloudDrive && columns.contains(.iCloudStatus) {
        resourceKeys.formUnion([.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey,
                                .ubiquitousItemIsDownloadingKey, .ubiquitousItemIsUploadedKey,
                                .ubiquitousItemHasUnresolvedConflictsKey])
    }
    let resources = resourceKeys.isEmpty ? nil : try? url.resourceValues(forKeys: resourceKeys)
    if Task.isCancelled { return PaneMetadataResult(key: key, values: [:]) }
    var values: [PaneColumn: String] = [:]
    if columns.contains(.modified) { values[.modified] = (attributes?[.modificationDate] as? Date).map(metadataDate) ?? "—" }
    if columns.contains(.created) { values[.created] = resources?.creationDate.map(metadataDate) ?? "—" }
    if columns.contains(.accessed) { values[.accessed] = resources?.contentAccessDate.map(metadataDate) ?? "—" }
    if columns.contains(.dateAdded) { values[.dateAdded] = resources?.addedToDirectoryDate.map(metadataDate) ?? "—" }
    if columns.contains(.kind) {
        let kindType: UTType? = fileStat.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
            ? .folder : UTType(filenameExtension: url.pathExtension)
        values[.kind] = kindType?.localizedDescription ?? resources?.localizedTypeDescription ?? "—"
    }
    if columns.contains(.attributes) { values[.attributes] = "" }
    if columns.contains(.permissions) {
        let mode = UInt32(fileStat.st_mode) & 0o7777
        values[.permissions] = String(format: "%04o (%@%@%@%@%@%@%@%@%@)", mode,
                                      mode & 0o400 != 0 ? "r" : "-", mode & 0o200 != 0 ? "w" : "-", mode & 0o100 != 0 ? "x" : "-",
                                      mode & 0o040 != 0 ? "r" : "-", mode & 0o020 != 0 ? "w" : "-", mode & 0o010 != 0 ? "x" : "-",
                                      mode & 0o004 != 0 ? "r" : "-", mode & 0o002 != 0 ? "w" : "-", mode & 0o001 != 0 ? "x" : "-")
    }
    if columns.contains(.owner) { values[.owner] = attributes?[.ownerAccountName] as? String ?? "—" }
    if columns.contains(.group) { values[.group] = attributes?[.groupOwnerAccountName] as? String ?? "—" }
    if columns.contains(.finderTags) {
        let tagNames = resources?.tagNames ?? []
        values[.finderTags] = tagNames.isEmpty ? "—" : tagNames.map { "● \($0)" }.joined(separator: " ")
    }
    if Task.isCancelled { return PaneMetadataResult(key: key, values: [:]) }
    if columns.contains(.dimensions) {
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? Int,
           let height = properties[kCGImagePropertyPixelHeight] as? Int {
            values[.dimensions] = "\(width) × \(height)"
        } else { values[.dimensions] = "—" }
    }
    if Task.isCancelled { return PaneMetadataResult(key: key, values: [:]) }
    if columns.contains(.duration) {
        let duration = metadataDuration(url: url)
        values[.duration] = duration.map { String(format: "%d:%02d", Int($0) / 60, Int($0) % 60) } ?? "—"
    }
    if Task.isCancelled { return PaneMetadataResult(key: key, values: [:]) }
    if columns.contains(.version) {
        let bundle = Bundle(url: url)
        values[.version] = bundle?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? bundle?.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
    }
    if columns.contains(.itemCount) {
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
           let children = try? FileManager.default.contentsOfDirectory(atPath: path) {
            values[.itemCount] = String(children.count)
        } else { values[.itemCount] = "—" }
    }
    if columns.contains(.iCloudStatus) { values[.iCloudStatus] = ubiquitousStatus(resources) }
    return PaneMetadataResult(key: key, values: values)
}

private func metadataDate(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = .current
    formatter.timeZone = .current
    formatter.dateStyle = .short
    formatter.timeStyle = .short
    return formatter.string(from: date)
}

private func metadataDuration(url: URL) -> Double? {
    if let item = MDItemCreate(kCFAllocatorDefault, url.path as CFString),
       let value = MDItemCopyAttribute(item, kMDItemDurationSeconds) as? NSNumber,
       value.doubleValue.isFinite {
        return value.doubleValue
    }
    let asset = AVURLAsset(url: url)
    let seconds = asset.duration.seconds
    return seconds.isFinite && seconds > 0 ? seconds : nil
}

private func ubiquitousStatus(_ resources: URLResourceValues?) -> String {
    let downloadingStatus: String?
    switch resources?.ubiquitousItemDownloadingStatus {
    case .current: downloadingStatus = "current"
    case .notDownloaded: downloadingStatus = "notDownloaded"
    case .downloaded: downloadingStatus = "downloaded"
    default: downloadingStatus = nil
    }
    let status = UbiquitousItemStatus.map(
        isUbiquitous: resources?.isUbiquitousItem == true,
        downloadingStatus: downloadingStatus,
        isDownloading: resources?.ubiquitousItemIsDownloading == true,
        isUploaded: resources?.ubiquitousItemIsUploaded ?? true,
        hasUnresolvedConflicts: resources?.ubiquitousItemHasUnresolvedConflicts == true)
    return switch status {
    case .notUbiquitous: "—"
    case .notDownloaded: String(localized: "Not downloaded")
    case .downloading: String(localized: "Downloading")
    case .downloaded: String(localized: "Downloaded")
    case .uploading: String(localized: "Uploading")
    case .conflict: String(localized: "Conflict")
    }
}
