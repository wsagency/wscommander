import AppKit
import Foundation
import WscommanderCore

struct PaneBranchRoot: Sendable {
    let url: URL
    let relativePrefix: String
}

@MainActor
final class PaneBranchViewAdapter: NSObject {
    private struct State {
        let selectedOnly: Bool
        let roots: [PaneBranchRoot]
        let requestID: UUID
        var entryCount = 0
        var isLoading = true
        var cancelled = false
        var truncated = false
        var inaccessibleDirectories: [URL] = []
    }

    private struct Completion: Sendable {
        let entryCount: Int
        let truncated: Bool
        let inaccessibleDirectories: [URL]
    }

    let cancelButton = NSButton(title: String(localized: "Cancel"), target: nil, action: nil)
    private(set) var paths: [PaneEntryID: String] = [:]
    private(set) var status: PaneBranchStatus?
    private(set) var isActive = false
    private(set) var isLoading = false
    private(set) var isSelectedOnly = false

    var onStart: (() -> Void)?
    var onBatch: (([PaneEntry], [PaneEntryID: String]) -> Void)?
    var onStateChange: (() -> Void)?
    var onFailure: ((Error) -> Void)?

    private var state: State? {
        didSet {
            isActive = state != nil
            isLoading = state?.isLoading == true
            isSelectedOnly = state?.selectedOnly == true
            status = state.map {
                PaneBranchStatus(selectedOnly: $0.selectedOnly, entryCount: $0.entryCount,
                                 isLoading: $0.isLoading, cancelled: $0.cancelled,
                                 truncated: $0.truncated,
                                 inaccessiblePaths: $0.inaccessibleDirectories.map(\.path))
            }
        }
    }
    private var task: Task<Completion, Error>?
    private var pendingEntries: [PaneEntry] = []
    private var pendingPaths: [PaneEntryID: String] = [:]
    private var lastFlush = Date.distantPast

    init(paneID: String) {
        super.init()
        cancelButton.bezelStyle = .rounded
        cancelButton.setAccessibilityIdentifier("pane-\(paneID)-branch-cancel")
        cancelButton.setAccessibilityLabel(String(localized: "Cancel Branch Listing"))
        cancelButton.target = self
        cancelButton.action = #selector(cancelFromButton(_:))
        cancelButton.isHidden = true
    }

    static func root(for entry: PaneEntry, under rootURL: URL) -> PaneBranchRoot? {
        guard entry.isDirectory, case .local(let url) = entry.reference else { return nil }
        let rootPath = rootURL.standardizedFileURL.path
        let selectedPath = url.standardizedFileURL.path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard selectedPath == rootPath || selectedPath.hasPrefix(rootPrefix) else { return nil }
        let prefix = selectedPath == rootPath ? "" : String(selectedPath.dropFirst(rootPrefix.count))
        return PaneBranchRoot(url: url.standardizedFileURL, relativePrefix: prefix)
    }

    func start(selectedOnly: Bool, roots: [PaneBranchRoot]) {
        cancelView()
        let requestID = UUID()
        state = State(selectedOnly: selectedOnly, roots: roots, requestID: requestID)
        paths.removeAll()
        pendingEntries.removeAll()
        pendingPaths.removeAll()
        lastFlush = .distantPast
        cancelButton.isHidden = false
        onStart?()

        let receiveBatch: @MainActor @Sendable ([PaneEntry], [PaneEntryID: String], Int) -> Void = { [weak self] entries, paths, total in
            guard let self, var state = self.state, state.requestID == requestID, state.isLoading else { return }
            self.pendingEntries.append(contentsOf: entries)
            self.pendingPaths.merge(paths, uniquingKeysWith: { _, new in new })
            state.entryCount = total
            self.state = state
            if self.pendingEntries.count >= 512 || Date().timeIntervalSince(self.lastFlush) >= 0.2 {
                self.flushPendingEntries()
            } else {
                self.onStateChange?()
            }
        }
        let listingTask = Task.detached(priority: .userInitiated) { () throws -> Completion in
            var seen = Set<String>()
            var entryCount = 0
            var truncated = false
            var inaccessibleDirectories: [URL] = []
            for root in roots {
                try Task.checkCancellation()
                let remaining = 100_000 - entryCount
                guard remaining > 0 else { truncated = true; break }
                let result = try BranchListing.list(root: root.url, includeDirectories: true,
                                                    maxEntries: remaining, batchSize: 128) { batch in
                    var paneEntries: [PaneEntry] = []
                    var paths: [PaneEntryID: String] = [:]
                    for branchEntry in batch {
                        let url = branchEntry.url.standardizedFileURL
                        guard seen.insert(url.path).inserted else { continue }
                        entryCount += 1
                        let relativePath = root.relativePrefix.isEmpty
                            ? branchEntry.relativePath
                            : root.relativePrefix + "/" + branchEntry.relativePath
                        let parentPath = (relativePath as NSString).deletingLastPathComponent
                        let path = parentPath == "." ? "" : parentPath
                        let id = PaneEntryID.local(url.path)
                        paneEntries.append(PaneEntry(
                            id: id,
                            reference: .local(url),
                            name: branchEntry.name,
                            kind: branchEntry.isDirectory ? .directory : .file,
                            size: UInt64(max(0, branchEntry.size)),
                            modifiedAt: branchEntry.modifiedAt,
                            localIdentity: branchEntry.localIdentity
                        ))
                        paths[id] = path
                    }
                    guard !paneEntries.isEmpty else { return }
                    DispatchQueue.main.sync {
                        MainActor.assumeIsolated {
                            receiveBatch(paneEntries, paths, entryCount)
                        }
                    }
                }
                truncated = truncated || result.truncated
                inaccessibleDirectories.append(contentsOf: result.inaccessibleDirectories)
            }
            return Completion(entryCount: entryCount, truncated: truncated,
                              inaccessibleDirectories: inaccessibleDirectories)
        }
        task = listingTask
        Task { @MainActor [weak self] in
            do {
                let completion = try await listingTask.value
                guard let self, var state = self.state, state.requestID == requestID else { return }
                self.flushPendingEntries()
                state.entryCount = completion.entryCount
                state.truncated = completion.truncated
                state.inaccessibleDirectories = completion.inaccessibleDirectories
                state.isLoading = false
                self.state = state
                self.task = nil
                self.cancelButton.isHidden = true
                self.onStateChange?()
            } catch is CancellationError {
                guard let self, var state = self.state, state.requestID == requestID, state.isLoading else { return }
                self.flushPendingEntries()
                state.isLoading = false
                state.cancelled = true
                self.state = state
                self.task = nil
                self.cancelButton.isHidden = true
                self.onStateChange?()
            } catch {
                guard let self, var state = self.state, state.requestID == requestID else { return }
                self.flushPendingEntries()
                state.isLoading = false
                self.state = state
                self.task = nil
                self.cancelButton.isHidden = true
                self.onFailure?(error)
            }
        }
    }

    func restart() {
        guard let state else { return }
        start(selectedOnly: state.selectedOnly, roots: state.roots)
    }

    func cancelView() {
        task?.cancel()
        task = nil
        state = nil
        paths.removeAll()
        pendingEntries.removeAll()
        pendingPaths.removeAll()
        cancelButton.isHidden = true
    }

    @discardableResult
    func cancelListing() -> Bool {
        guard var state, state.isLoading else { return false }
        task?.cancel()
        task = nil
        flushPendingEntries()
        state.isLoading = false
        state.cancelled = true
        self.state = state
        cancelButton.isHidden = true
        onStateChange?()
        return true
    }

    @objc private func cancelFromButton(_ sender: Any?) { _ = cancelListing() }

    private func flushPendingEntries() {
        guard !pendingEntries.isEmpty else { return }
        let entries = pendingEntries
        pendingEntries.removeAll(keepingCapacity: true)
        let newPaths = pendingPaths
        pendingPaths.removeAll(keepingCapacity: true)
        paths.merge(newPaths, uniquingKeysWith: { _, new in new })
        lastFlush = Date()
        onBatch?(entries, newPaths)
        onStateChange?()
    }
}
