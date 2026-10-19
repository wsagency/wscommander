import Darwin
import AppKit
import QuickLookUI
import Foundation
import WscommanderCore

private struct OwnedSmokeHome {
    let path: String
    private let device: dev_t
    private let inode: ino_t

    static func create() -> OwnedSmokeHome? {
        let inheritedHome = getenv("HOME").map { String(cString: $0) }
        let inheritedFixedHome = getenv("CFFIXED_USER_HOME").map { String(cString: $0) }
        var template = Array("/tmp/wscommander-smoke.XXXXXX".utf8CString)
        guard let created = mkdtemp(&template) else { return nil }
        let path = String(cString: created)
        var directory = stat()
        guard path.hasPrefix("/tmp/wscommander-smoke."),
              path != "/",
              path != inheritedHome,
              path != inheritedFixedHome,
              geteuid() != 0,
              lstat(path, &directory) == 0,
              (directory.st_mode & S_IFMT) == S_IFDIR,
              directory.st_uid == geteuid(),
              directory.st_uid != 0,
              setenv("HOME", path, 1) == 0,
              setenv("CFFIXED_USER_HOME", path, 1) == 0,
              getenv("HOME").map({ String(cString: $0) }) == path,
              getenv("CFFIXED_USER_HOME").map({ String(cString: $0) }) == path
        else {
            _ = rmdir(path)
            return nil
        }
        print("SMOKE_OWNED_HOME=\(path)")
        return OwnedSmokeHome(path: path, device: directory.st_dev, inode: directory.st_ino)
    }

    func remove(using fileManager: FileManager) {
        var current = stat()
        guard lstat(path, &current) == 0,
              (current.st_mode & S_IFMT) == S_IFDIR,
              current.st_dev == device,
              current.st_ino == inode,
              current.st_uid == geteuid()
        else {
            fputs("SMOKE FAIL: owned home identity changed before cleanup.\n", stderr)
            return
        }
        do {
            try fileManager.removeItem(atPath: path)
        } catch {
            fputs("SMOKE FAIL: owned home cleanup failed.\n", stderr)
        }
    }
}

private enum SmokeFailure: Error {
    case failed
}

@MainActor
@main
enum WscommanderAppSmoke {
    static func main() throws {
        guard let ownedHome = OwnedSmokeHome.create() else {
            fputs("SMOKE FAIL: unable to create and verify an owned temporary home.\n", stderr)
            Darwin.exit(2)
        }
        defer { ownedHome.remove(using: FileManager.default) }
        let home = URL(fileURLWithPath: ownedHome.path, isDirectory: true)
        let fixture = home.appendingPathComponent("Fixtures", isDirectory: true)
        let leftLocation = fixture.appendingPathComponent("left", isDirectory: true)
        let rightLocation = fixture.appendingPathComponent("right", isDirectory: true)
        let targetLocation = fixture.appendingPathComponent("target", isDirectory: true)
        for location in [leftLocation, rightLocation, targetLocation] {
            try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
        }
        try Data("left fixture".utf8).write(to: leftLocation.appendingPathComponent("left-marker.txt"))
        try Data("right fixture".utf8).write(to: rightLocation.appendingPathComponent("right-marker.txt"))
        try Data("target fixture".utf8).write(to: targetLocation.appendingPathComponent("target-marker.txt"))

        let appSupport = home.appendingPathComponent("Library/Application Support/Wscommander", isDirectory: true)
        let workspace = WorkspaceStore(fileURL: appSupport.appendingPathComponent("workspace.json"))
        try workspace.save(WorkspaceState(leftPath: leftLocation.path, rightPath: rightLocation.path, windowWidth: 1000, windowHeight: 680))

        let application = NSApplication.shared
        let appDelegate = AppDelegate()
        application.delegate = appDelegate
        application.setActivationPolicy(.regular)
        let smoke = AppKitSmoke(application: application, leftPath: leftLocation, rightPath: rightLocation, targetPath: targetLocation)
        smoke.start()
        application.run()

        guard smoke.succeeded else { throw SmokeFailure.failed }
    }
}
@MainActor
private final class AppKitSmoke {
    private let application: NSApplication
    private let leftPath: URL
    private let rightPath: URL
    private let targetPath: URL
    private let deadline = Date().addingTimeInterval(120)
    private var timer: Timer?
    private var didSwitchPane = false
    private var didSubmitPath = false
    private var didOpenSearch = false
    private var didSubmitSearch = false
    private var didOpenQuickLook = false
    private var didCloseQuickLook = false
    private var didCompleteIndexedSearch = false
    private var indexedSearchWindow: SearchWindowController?
    private var didSubmitIndexedSearch = false
    private var indexedProbeStartedAt: Date?
    private var indexedSearchResultCount: Int?
    private var didOpenBatchRename = false
    private var didSetBatchPrefix = false
    private var didRepeatBatchOpen = false
    private var initialBatchWindowNumber: Int?
    private var didOpenInspector = false
    private var didStartDigest = false
    private var didStartVerify = false
    private var didPreviewInspectorText = false
    private var didStartF5Copy = false
    private var didDismissOperationSummary = false
    private var copySettledAt: Date?
    private var didStartExternalFileCreation = false
    private var didCreateExternalFile = false
    private(set) var succeeded = false

    init(application: NSApplication, leftPath: URL, rightPath: URL, targetPath: URL) {
        self.application = application
        self.leftPath = leftPath
        self.rightPath = rightPath
        self.targetPath = targetPath
    }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            MainActor.assumeIsolated { self.advance(timer) }
        }
    }

    private func advance(_ timer: Timer) {
        guard Date() < deadline else {
            let inspectorContent = application.windows.first(where: { $0.title.hasPrefix("File Inspector") && $0.isVisible })?.contentView
            let digest = inspectorContent.flatMap { findView($0, identifier: "inspector-digest-result", as: NSTextField.self)?.stringValue } ?? "no Inspector window"
            let fixtureURL = targetPath.appendingPathComponent("target-marker.txt")
            let fixtureExists = FileManager.default.fileExists(atPath: fixtureURL.path)
            let fixtureUnchanged = (try? Data(contentsOf: fixtureURL)) == Data("target fixture".utf8)
            let mainWindow = application.windows.first(where: { $0.title == "Wscommander" })
            let attachedSheetTitle = mainWindow?.attachedSheet?.title ?? "none"
            let externalExists = FileManager.default.fileExists(atPath: leftPath.appendingPathComponent("external-added.txt").path)
            let leftRows = mainWindow?.contentView.flatMap {
                findView($0, identifier: "left-pane-table", as: CommanderTableView.self)?.numberOfRows
            } ?? -1
            fail("Timed out in native smoke: digestStatus=\(digest), didStartDigest=\(didStartDigest), didStartVerify=\(didStartVerify), didStartF5Copy=\(didStartF5Copy), didDismissOperationSummary=\(didDismissOperationSummary), didCreateExternalFile=\(didCreateExternalFile), attachedSheet=\(attachedSheetTitle), externalExists=\(externalExists), fixtureExists=\(fixtureExists), fixtureUnchanged=\(fixtureUnchanged), leftRows=\(leftRows).", timer: timer)
            return
        }
        guard let window = application.windows.first(where: { $0.title == "Wscommander" }),
              let split = window.contentViewController as? NSSplitViewController else { return }
        let panes = split.splitViewItems.compactMap { $0.viewController as? PaneViewController }
        guard panes.count == 2, let content = window.contentView else { return }
        guard let leftTable = findView(content, identifier: "left-pane-table", as: CommanderTableView.self),
              let rightTable = findView(content, identifier: "right-pane-table", as: CommanderTableView.self) else { return }

        if !didStartF5Copy {
        if !didSwitchPane {
            guard leftTable.numberOfRows == 1, rightTable.numberOfRows == 1 else { return }
            guard window.frame.width >= 920, window.frame.height >= 520 else {
                fail("Native window minimum frame was not applied: \(window.frame).", timer: timer)
                return
            }
            guard window.firstResponder === leftTable else {
                fail("The left file table was not initially first responder.", timer: timer)
                return
            }
            let tab = NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: "\t",
                charactersIgnoringModifiers: "\t",
                isARepeat: false,
                keyCode: 48
            )!
            leftTable.keyDown(with: tab)
            guard window.firstResponder === rightTable,
                  panes[0].view.accessibilityLabel() == "Inactive pane",
                  panes[1].view.accessibilityLabel() == "Active pane" else {
                fail("Tab did not move first-responder and active-pane state to the right table.", timer: timer)
                return
            }
            didSwitchPane = true
        }

        if !didSubmitPath {
            guard let pathField = findView(content, identifier: "pane-right-path", as: NSTextField.self) else { return }
            window.makeFirstResponder(pathField)
            pathField.stringValue = targetPath.path
            guard let action = pathField.action,
                  application.sendAction(action, to: pathField.target, from: pathField) else {
                fail("The real path field action was not delivered.", timer: timer)
                return
            }
            didSubmitPath = true
        }

        guard didSubmitPath,
              panes[0].navigation.location.standardizedFileURL == leftPath.standardizedFileURL,
              panes[1].navigation.location.standardizedFileURL == targetPath.standardizedFileURL else { return }
        if !didStartF5Copy && (leftTable.numberOfRows != 1 || rightTable.numberOfRows != 1) { return }
        if !didCloseQuickLook {
            window.makeFirstResponder(rightTable)
            rightTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            guard let panel = QLPreviewPanel.shared() else {
                fail("Quick Look did not provide its system preview panel.", timer: timer)
                return
            }
            if !didOpenQuickLook {
                rightTable.keyDown(with: spaceEvent(for: window))
                didOpenQuickLook = true
            } else if panel.isVisible {
                rightTable.keyDown(with: spaceEvent(for: window))
                didCloseQuickLook = true
            } else {
                fail("Space did not open the system Quick Look panel.", timer: timer)
                return
            }
            if didCloseQuickLook && (panel.isVisible || window.firstResponder !== rightTable) { return }
            if !didCloseQuickLook { return }
        }
        if !didStartF5Copy {
            guard let closedPanel = QLPreviewPanel.shared(),
                  didCloseQuickLook, !closedPanel.isVisible,
                  window.firstResponder === rightTable else { return }
        }
        if !didCompleteIndexedSearch {
            if indexedSearchWindow == nil {
                let controller = SearchWindowController(root: URL(fileURLWithPath: "/System/Volumes/Preboot", isDirectory: true))
                indexedSearchWindow = controller
                controller.showWindow(self)
            }
            guard let controller = indexedSearchWindow,
                  let searchWindow = controller.window,
                  let content = searchWindow.contentView,
                  let query = findView(content, identifier: "search-query-field", as: NSSearchField.self),
                  let mode = findView(content, identifier: "search-mode-choice", as: NSSegmentedControl.self),
                  let results = findView(content, identifier: "search-results-table", as: NSTableView.self) else { return }
            if !didSubmitIndexedSearch {
                mode.selectedSegment = 1
                searchWindow.makeFirstResponder(query)
                query.stringValue = "boot"
                guard let action = query.action,
                      application.sendAction(action, to: query.target, from: query) else {
                    fail("The indexed Spotlight search action was not delivered.", timer: timer)
                    return
                }
                indexedProbeStartedAt = Date()
                didSubmitIndexedSearch = true
            }
            let status = findView(content, identifier: "search-status-label", as: NSTextField.self)?.stringValue ?? ""
            let finished = status.contains("Indexed results (eventually consistent)")
            if results.numberOfRows > 0 || finished {
                indexedSearchResultCount = results.numberOfRows
            } else if let indexedProbeStartedAt, Date().timeIntervalSince(indexedProbeStartedAt) >= 5 {
                indexedSearchResultCount = 0
            } else {
                return
            }
            indexedSearchResultCount = results.numberOfRows
            didCompleteIndexedSearch = true
            indexedSearchWindow?.close()
            indexedSearchWindow = nil
        }
        if !didOpenSearch {
            guard let findItem = findMenuItem(title: "Find…", in: application.mainMenu) else {
                fail("The Cmd-F search menu command was not installed.", timer: timer)
                return
            }
            guard findItem.keyEquivalent == "f", findItem.keyEquivalentModifierMask.contains(.command),
                  let action = findItem.action,
                  application.sendAction(action, to: findItem.target, from: findItem) else {
                fail("Cmd-F did not open the native search window.", timer: timer)
                return
            }
            didOpenSearch = true
        }
        if !didOpenInspector {
        if !didOpenBatchRename {
            guard let searchWindow = application.windows.first(where: { $0.title == "Search" && $0.isVisible }),
                  let searchContent = searchWindow.contentView,
                  let queryField = findView(searchContent, identifier: "search-query-field", as: NSSearchField.self),
                  let resultsTable = findView(searchContent, identifier: "search-results-table", as: NSTableView.self) else { return }
            if !didSubmitSearch {
                searchWindow.makeFirstResponder(queryField)
                queryField.stringValue = "target-marker"
                guard let action = queryField.action,
                      application.sendAction(action, to: queryField.target, from: queryField) else {
                    fail("The native search query action was not delivered.", timer: timer)
                    return
                }
                didSubmitSearch = true
            }
            guard didSubmitSearch, resultsTable.numberOfRows == 1 else { return }
            searchWindow.close()
            guard let batchItem = findMenuItem(title: "Batch Rename…", in: application.mainMenu),
                  batchItem.keyEquivalent == "m",
                  batchItem.keyEquivalentModifierMask.contains([.command, .shift]),
                  let action = batchItem.action,
                  application.sendAction(action, to: batchItem.target, from: batchItem) else {
                fail("Cmd-Shift-M did not open the native batch rename preview.", timer: timer)
                return
            }
            didOpenBatchRename = true
        }
        guard let batchWindow = application.windows.first(where: { $0.title == "Batch Rename" && $0.isVisible }),
              let batchContent = batchWindow.contentView,
              let prefixField = findView(batchContent, identifier: "batch-rename-prefix", as: NSTextField.self),
              let previewTable = findView(batchContent, identifier: "batch-rename-preview-table", as: NSTableView.self),
              let applyButton = findView(batchContent, identifier: "batch-rename-apply", as: NSButton.self) else { return }
        if !didSetBatchPrefix {
            batchWindow.makeFirstResponder(prefixField)
            prefixField.stringValue = "preview-"
            NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: prefixField)
            didSetBatchPrefix = true
        }
        if !didRepeatBatchOpen {
            guard let batchItem = findMenuItem(title: "Batch Rename…", in: application.mainMenu),
                  let action = batchItem.action,
                  application.sendAction(action, to: batchItem.target, from: batchItem) else {
                fail("Reopening Batch Rename did not reuse its active preview.", timer: timer)
                return
            }
            initialBatchWindowNumber = batchWindow.windowNumber
            didRepeatBatchOpen = true
            return
        }
        guard batchWindow.windowNumber == initialBatchWindowNumber else {
            fail("Repeating Cmd-Shift-M replaced the active Batch Rename window.", timer: timer)
            return
        }
        guard previewTable.numberOfRows == 1,
              let newNameCell = previewTable.view(atColumn: 1, row: 0, makeIfNecessary: true) as? NSTableCellView,
              newNameCell.textField?.stringValue == "preview-target-marker.txt",
              applyButton.isEnabled,
              FileManager.default.fileExists(atPath: targetPath.appendingPathComponent("target-marker.txt").path) else { return }
            batchWindow.close()
            window.makeFirstResponder(rightTable)
            rightTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            rightTable.keyDown(with: f3Event(for: window))
            didOpenInspector = true
        }
            guard let inspectorWindow = application.windows.first(where: { $0.title.hasPrefix("File Inspector") && $0.isVisible }),
                  let inspectorContent = inspectorWindow.contentView,
                  let textView = findView(inspectorContent, identifier: "inspector-text-view", as: NSTextView.self),
                  let digestStatus = findView(inspectorContent, identifier: "inspector-digest-result", as: NSTextField.self),
                  let computeButton = findView(inspectorContent, identifier: "inspector-compute-hash", as: NSButton.self),
                  let expectedField = findView(inspectorContent, identifier: "inspector-expected-hash", as: NSTextField.self),
                  let verifyButton = findView(inspectorContent, identifier: "inspector-verify-hash", as: NSButton.self) else { return }
            if textView.string.contains("target fixture") { didPreviewInspectorText = true }
            guard didPreviewInspectorText else { return }
            let fixtureDigest = "f84a28d332c70e240fda936ecbd8adeb4abbcbc1a7d3de744d0cbe60e3df7cdc"
            if !didStartDigest {
                guard digestStatus.stringValue.contains("has not been computed") else {
                    fail("The Inspector computed SHA-256 before the explicit command.", timer: timer)
                    return
                }
                guard computeButton.isEnabled else { return }
                computeButton.performClick(nil)
                didStartDigest = true
            }
            guard didPreviewInspectorText else { return }
            if !didStartVerify {
                guard digestStatus.stringValue.contains(fixtureDigest),
                      digestStatus.stringValue.contains("14 bytes read") else { return }
                expectedField.stringValue = fixtureDigest
                guard verifyButton.isEnabled else { return }
                verifyButton.performClick(nil)
                didStartVerify = true
                return
            }
            let digestMatches = digestStatus.stringValue.contains("matches the expected digest")
            let fixtureURL = targetPath.appendingPathComponent("target-marker.txt")
            let fixtureExists = FileManager.default.fileExists(atPath: fixtureURL.path)
            let fixtureUnchanged = (try? Data(contentsOf: fixtureURL)) == Data("target fixture".utf8)
            guard digestMatches, fixtureExists, fixtureUnchanged else { return }
            inspectorWindow.close()
            window.makeFirstResponder(rightTable)
            rightTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            rightTable.keyDown(with: f5Event(for: window))
            didStartF5Copy = true
            return
        }
        if !didDismissOperationSummary {
            guard let sheet = window.attachedSheet else { return }
            guard let content = sheet.contentView, let okButton = findButton(content, title: "OK") else {
                fail("The real file-operation summary sheet did not expose its OK button.", timer: timer)
                return
            }
            okButton.performClick(nil)
            didDismissOperationSummary = true
            return
        }
        guard window.attachedSheet == nil else { return }
        if !didStartExternalFileCreation {
            let copiedFile = leftPath.appendingPathComponent("target-marker.txt")
            guard leftTable.numberOfRows == 2,
                  (try? Data(contentsOf: copiedFile)) == Data("target fixture".utf8) else { return }
            guard let copySettledAt else {
                copySettledAt = Date()
                return
            }
            guard Date().timeIntervalSince(copySettledAt) >= 0.75 else { return }
            didStartExternalFileCreation = true
            let externalFile = leftPath.appendingPathComponent("external-added.txt")
            let writeTask = Task.detached(priority: .utility) {
                try Data("created outside the pane".utf8).write(to: externalFile)
            }
            Task { @MainActor [weak self] in
                do {
                    try await writeTask.value
                    self?.didCreateExternalFile = true
                } catch {
                    guard let self else { return }
                    self.fail("Could not create the isolated external FSEvents fixture: \(error.localizedDescription)", timer: timer)
                }
            }
            return
        }
        let externalFile = leftPath.appendingPathComponent("external-added.txt")
        guard didCreateExternalFile,
              FileManager.default.fileExists(atPath: externalFile.path),
              leftTable.numberOfRows == 3 else { return }
        succeeded = true
        print("SMOKE PASS: F3 text/SHA-256 inspection, F5 copy with summary dismissal/exact bytes, and external file arrival through FSEvents without pane refresh; fixture files remained unchanged after inspection.")
        timer.invalidate()
        stopApplication()
    }

    private func findMenuItem(title: String, in menu: NSMenu?) -> NSMenuItem? {
        guard let menu else { return nil }
        for item in menu.items {
            if item.title == title { return item }
            if let nested = findMenuItem(title: title, in: item.submenu) { return nested }
        }
        return nil
    }
    private func spaceEvent(for window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: " ",
            charactersIgnoringModifiers: " ",
            isARepeat: false,
            keyCode: 49
        )!
    }
    private func f3Event(for window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: 99
        )!
    }
    private func f5Event(for window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: 96
        )!
    }

    private func findView<T: NSView>(_ view: NSView, identifier: String, as type: T.Type) -> T? {
        if let match = view as? T, match.accessibilityIdentifier() == identifier { return match }
        if let scroll = view as? NSScrollView, let documentView = scroll.documentView,
           let match = findView(documentView, identifier: identifier, as: type) { return match }
        for child in view.subviews {
            if let match = findView(child, identifier: identifier, as: type) { return match }
        }
        return nil
    }
    private func findButton(_ view: NSView, title: String) -> NSButton? {
        if let button = view as? NSButton, button.title == title { return button }
        for child in view.subviews {
            if let match = findButton(child, title: title) { return match }
        }
        return nil
    }

    private func fail(_ message: String, timer: Timer) {
        timer.invalidate()
        fputs("SMOKE FAIL: \(message)\n", stderr)
        stopApplication()
    }
    private func stopApplication() {
        application.stop(nil)
        if let event = NSEvent.otherEvent(
            with: .applicationDefined,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            subtype: 0,
            data1: 0,
            data2: 0
        ) {
            application.postEvent(event, atStart: true)
        }
    }
}
