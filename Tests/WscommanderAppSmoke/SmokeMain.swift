import Darwin
import AppKit
import QuickLookUI
import Foundation
import WscommanderCore
import PDFKit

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

@MainActor
@main
enum WscommanderAppSmoke {
    static func main() {
        let exitStatus = run()
        if exitStatus != 0 { Darwin.exit(exitStatus) }
    }

    private static func run() -> Int32 {
        guard let ownedHome = OwnedSmokeHome.create() else {
            fputs("SMOKE FAIL: unable to create and verify an owned temporary home.\n", stderr)
            return 2
        }
        defer { ownedHome.remove(using: FileManager.default) }
        do {
            let home = URL(fileURLWithPath: ownedHome.path, isDirectory: true)
            let fixture = home.appendingPathComponent("Fixtures", isDirectory: true)
            let leftLocation = fixture.appendingPathComponent("left", isDirectory: true)
            let rightLocation = fixture.appendingPathComponent("right", isDirectory: true)
            let targetLocation = fixture.appendingPathComponent("target", isDirectory: true)
            for location in [leftLocation, rightLocation, targetLocation] {
                try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
            }
            try FileManager.default.createDirectory(at: leftLocation.appendingPathComponent("Projects", isDirectory: true), withIntermediateDirectories: false)
            try Data("left fixture".utf8).write(to: leftLocation.appendingPathComponent("left-marker.txt"))
            try Data("Project notes for visual review".utf8).write(to: leftLocation.appendingPathComponent("notes.md"))
            try Data("right fixture".utf8).write(to: rightLocation.appendingPathComponent("right-marker.txt"))
            try Data("target fixture".utf8).write(to: targetLocation.appendingPathComponent("target-marker.txt"))
            try runSearchCriteriaSmoke(home: home)

            let appSupport = home.appendingPathComponent("Library/Application Support/Wscommander", isDirectory: true)
            let workspace = WorkspaceStore(fileURL: appSupport.appendingPathComponent("workspace.json"))
            try workspace.save(WorkspaceState(leftPath: leftLocation.path, rightPath: rightLocation.path, windowWidth: 1100, windowHeight: 680))

            let application = NSApplication.shared
            let appDelegate = AppDelegate()
            application.delegate = appDelegate
            application.setActivationPolicy(.regular)
            let smoke = AppKitSmoke(application: application, appDelegate: appDelegate, leftPath: leftLocation, rightPath: rightLocation, targetPath: targetLocation)
            smoke.start()
            application.run()
            return smoke.succeeded ? 0 : 1
        } catch {
            fputs("SMOKE FAIL: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }
}
@MainActor
private final class AppKitSmoke {
    private let application: NSApplication
    private let appDelegate: AppDelegate
    private let leftPath: URL
    private let rightPath: URL
    private let targetPath: URL
    private let deadline = Date().addingTimeInterval(120)
    private var timer: Timer?
    private var didSwitchPane = false
    private var didCheckTrancheOneUI = false
    private var didStartF7Prompt = false
    private var didConfirmF7Prompt = false
    private var didVerifyF7Folder = false
    private var didVerifyHomeVolumeSelection = false
    private var didStartHomeSelection = false
    private var didRequestHomeRestore = false
    private var didObserveHomeSelection = false
    private var didPrepareCollision = false
    private var didStartCollisionPrompt = false
    private var didConfirmCollisionPrompt = false
    private var didRequestCollisionGoUp = false
    private var collisionGoUpStartedAt: Date?
    private var didFinishCollisionCheck = false
    private var didCreatePaneTab = false
    private var didVerifyActiveTabClick = false
    private var didNavigatePaneTab = false
    private var didReturnToOriginalTab = false
    private var didVerifyOriginalBack = false
    private var didVerifyOriginalForward = false
    private var didClosePaneTab = false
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
    private var didCreateQueueSources = false
    private var didOpenOperationsPanel = false
    private var didPauseQueue = false
    private var didStartFirstQueuedCopy = false
    private var didStartSecondQueuedCopy = false
    private var didCheckPausedDestinations = false
    private var didResumeQueue = false
    private var dismissedQueueSummaries = 0
    private var didVerifyQueuedCopies = false
    private var didVerifyExternalFSEvents = false
    private var didCompleteSupersededFailureRegression = false
    private var didCreateCancelConflict = false
    private var didStartCancelConflict = false
    private var didClickCancelActive = false
    private var didDismissCancelSummary = false
    private var didCreateTerminationConflict = false
    private var didStartTerminationConflict = false
    private var cancelConflictCreatedAt: Date?
    private var cancelConflictOperationStartedAt: Date?
    private var terminationConflictStartedAt: Date?
    private var didRequestTermination = false
    private var terminationOperationTable: NSTableView?
    private(set) var succeeded = false
    private var cancelSummaryDismissedAt: Date?

    init(application: NSApplication, appDelegate: AppDelegate, leftPath: URL, rightPath: URL, targetPath: URL) {
        self.application = application
        self.appDelegate = appDelegate
        self.leftPath = leftPath
        self.rightPath = rightPath
        self.targetPath = targetPath
    }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            MainActor.assumeIsolated { self.advance(timer) }
        }
        startSupersededFailureRegression()
    }

    private func advance(_ timer: Timer) {
        guard Date() < deadline else {
            let mainWindow = application.windows.first(where: { $0.title == "Wscommander" })
            let attachedSheetTitle = mainWindow?.attachedSheet?.title ?? "none"
            let leftRows = mainWindow?.contentView.flatMap {
                findView($0, identifier: "left-pane-table", as: CommanderTableView.self)?.numberOfRows
            } ?? -1
            let leftPane = (mainWindow?.contentViewController as? CommanderWorkspaceViewController)?.splitController.splitViewItems.compactMap { $0.viewController as? PaneViewController }.first
            let selectedNames = leftPane?.selectedEntries.map(\.name) ?? []
            let newFolderExists = FileManager.default.fileExists(atPath: leftPath.appendingPathComponent("smoke-created-folder").path)
            let leftStatus = mainWindow?.contentView.flatMap { findView($0, identifier: "pane-left-status", as: NSTextField.self)?.stringValue } ?? "missing"
            let rightTableRows = mainWindow?.contentView.flatMap {
                findView($0, identifier: "right-pane-table", as: CommanderTableView.self)?.numberOfRows
            } ?? -1
            let paneSnapshot = (mainWindow?.contentViewController as? CommanderWorkspaceViewController)?.splitController.splitViewItems.compactMap { $0.viewController as? PaneViewController } ?? []
            let paneLocations = paneSnapshot.map { $0.navigation.location.path }
            let paneTabs = paneSnapshot.map { "\($0.tabs.activeIndex)/\($0.tabs.navigations.count)" }
            let collisionStatus = mainWindow?.contentView.flatMap { findView($0, identifier: "pane-left-status", as: NSTextField.self)?.stringValue } ?? "missing"
            let markerUnchanged = (try? Data(contentsOf: targetPath.appendingPathComponent("target-marker.txt"))) == Data("target fixture".utf8)
            let diagnostic = "Timed out in native smoke: f7Prompt=\(didStartF7Prompt), f7Confirmed=\(didConfirmF7Prompt), f7Folder=\(didVerifyF7Folder), newFolderExists=\(newFolderExists), selected=\(selectedNames), leftStatus=\(leftStatus), collisionPrepared=\(didPrepareCollision), collisionPrompt=\(didStartCollisionPrompt), collisionConfirmed=\(didConfirmCollisionPrompt), collisionStatus=\(collisionStatus), sentinelUnchanged=\(markerUnchanged), parentRequest=\(didRequestCollisionGoUp), collisionDone=\(didFinishCollisionCheck), homeDone=\(didVerifyHomeVolumeSelection), quickLookOpen=\(didOpenQuickLook), quickLookClosed=\(didCloseQuickLook), indexed=\(didCompleteIndexedSearch), tabCreated=\(didCreatePaneTab), tabClosed=\(didClosePaneTab), paneLocations=\(paneLocations), paneTabs=\(paneTabs), leftRows=\(leftRows), rightRows=\(rightTableRows), sheet=\(attachedSheetTitle)"
            fail(diagnostic, timer: timer)
            return
        }
        if succeeded { return }
        guard let window = application.windows.first(where: { $0.title == "Wscommander" }),
              let workspace = window.contentViewController as? CommanderWorkspaceViewController else { return }
        let split = workspace.splitController
        let panes = split.splitViewItems.compactMap { $0.viewController as? PaneViewController }
        guard panes.count == 2, let content = window.contentView else { return }
        guard let leftTable = findView(content, identifier: "left-pane-table", as: CommanderTableView.self),
              let rightTable = findView(content, identifier: "right-pane-table", as: CommanderTableView.self) else { return }
        guard didCompleteSupersededFailureRegression else { return }
        if didVerifyQueuedCopies {
            advanceConflictCancellation(window: window, leftPane: panes[0], rightPane: panes[1], rightTable: rightTable, timer: timer)
            return
        }

        if !didStartF5Copy {
        if !didSwitchPane {
            if !didCheckTrancheOneUI {
                guard leftTable.numberOfRows == 4, rightTable.numberOfRows == 2 else { return }
                let initialPaneWidths = panes.map { $0.view.frame.width }
                guard initialPaneWidths.count == 2, abs(initialPaneWidths[0] - initialPaneWidths[1]) < 1 else {
                    fail("The default split panes are not equal width: \(initialPaneWidths).", timer: timer)
                    return
                }
                guard leftTable.tableColumns.map(\.identifier.rawValue) == ["name", "extension", "size", "date", "attributes"],
                      findView(content, identifier: "commander-f7-button", as: NSButton.self)?.action != nil,
                      rowIndex(named: "..", in: leftTable) == 0,
                      let volumeSelector = findView(content, identifier: "pane-left-volume-menu", as: NSPopUpButton.self),
                      volumeSelector.title != "Recent",
                      volumeSelector.image != nil,
                      let status = findView(content, identifier: "pane-left-status", as: NSTextField.self),
                      status.stringValue.contains("in 0 / 2 files") &&
                        status.stringValue.contains("0 / 1 folders ·") &&
                        !status.stringValue.contains("Zero KB") else {
                    fail("Rich pane UI missing: columns=\(leftTable.tableColumns.map(\.identifier.rawValue)), f7=\(findView(content, identifier: "commander-f7-button", as: NSButton.self)?.action != nil), parent=\(String(describing: rowIndex(named: "..", in: leftTable))), volume=\(findView(content, identifier: "pane-left-volume-menu", as: NSPopUpButton.self)?.title ?? "missing")/\(findView(content, identifier: "pane-left-volume-menu", as: NSPopUpButton.self)?.image != nil), status=\(findView(content, identifier: "pane-left-status", as: NSTextField.self)?.stringValue ?? "missing")", timer: timer)
                    return
                }
                guard let nameColumn = leftTable.tableColumns.first(where: { $0.identifier.rawValue == "name" }) else { return }
                clickHeader(nameColumn, in: leftTable, window: window)
                guard panes[0].sort == .nameDescending else {
                    fail("Clicking the Name header did not toggle its sort direction.", timer: timer)
                    return
                }
                panes[0].sort = .nameAscending
                guard let markerRow = rowIndex(named: "left-marker.txt", in: leftTable) else { return }
                leftTable.selectRowIndexes(IndexSet(integer: markerRow), byExtendingSelection: false)
                leftTable.keyDown(with: insertEvent(for: window))
                guard let noteRow = rowIndex(named: "notes.md", in: leftTable),
                      panes[0].selectedEntries.map(\.name) == ["notes.md"],
                      leftTable.selectedRow == noteRow else {
                    fail("Insert did not toggle the current mark off and advance to the next row.", timer: timer)
                    return
                }
                guard let selectGroup = findMenuItem(title: "Select Group…", in: application.mainMenu),
                      let action = selectGroup.action,
                      application.sendAction(action, to: selectGroup.target, from: selectGroup),
                      let sheet = window.attachedSheet,
                      containsLabel("Select Group", in: sheet.contentView),
                      let sheetContent = sheet.contentView,
                      let patternField = findEditableTextField(sheetContent),
                      let continueButton = findButton(sheetContent, title: "Continue") else {
                    fail("Select Group did not open its wildcard prompt.", timer: timer)
                    return
                }
                patternField.stringValue = "*.txt;*.md"
                continueButton.performClick(nil)
                guard panes[0].selectedEntries.map(\.name) == ["left-marker.txt", "notes.md"] else {
                    fail("Wildcard Select Group did not select all matching fixtures.", timer: timer)
                    return
                }
                let missingExactNames = panes[0].selectEntries(named: ["left-marker.txt", "NOTES.md", "missing.txt"])
                guard missingExactNames == ["NOTES.md", "missing.txt"],
                      panes[0].selectedEntries.map(\.name) == ["left-marker.txt"] else {
                    fail("Exact-name selection did not return missing names or preserve case sensitivity.", timer: timer)
                    return
                }
                let missingExtendedNames = panes[0].selectEntries(named: ["notes.md", "absent.txt"], extendSelection: true)
                guard missingExtendedNames == ["absent.txt"],
                      panes[0].selectedEntries.map(\.name) == ["left-marker.txt", "notes.md"],
                      findView(content, identifier: "pane-left-status", as: NSTextField.self)?.stringValue.contains("in 2 / 2 files") == true else {
                    fail("Extended exact-name selection did not add the visible match or update status.", timer: timer)
                    return
                }
                guard let swap = findMenuItem(title: "Swap Panes", in: application.mainMenu), let action = swap.action else { return }
                _ = application.sendAction(action, to: swap.target, from: swap)
                guard panes[0].navigation.location.standardizedFileURL == rightPath.standardizedFileURL,
                      panes[1].navigation.location.standardizedFileURL == leftPath.standardizedFileURL else {
                    fail("Swap Panes did not exchange the pane locations.", timer: timer)
                    return
                }
                _ = application.sendAction(action, to: swap.target, from: swap)
                window.makeFirstResponder(leftTable)
                didCheckTrancheOneUI = true
            }
            if !didVerifyF7Folder {
                if !didStartF7Prompt {
                    guard let button = findView(content, identifier: "commander-f7-button", as: NSButton.self) else { return }
                    button.performClick(nil)
                    guard let sheet = window.attachedSheet, containsLabel("New Folder", in: sheet.contentView) else {
                        fail("The F7 button did not open the New Folder prompt sheet.", timer: timer)
                        return
                    }
                    didStartF7Prompt = true
                    return
                }
                if !didConfirmF7Prompt {
                    guard let sheet = window.attachedSheet,
                          let sheetContent = sheet.contentView,
                          let field = findEditableTextField(sheetContent),
                          let continueButton = findButton(sheetContent, title: "Continue") else { return }
                    field.stringValue = "smoke-created-folder"
                    continueButton.performClick(nil)
                    didConfirmF7Prompt = true
                    return
                }
                let createdFolder = leftPath.appendingPathComponent("smoke-created-folder", isDirectory: true)
                guard FileManager.default.fileExists(atPath: createdFolder.path) else { return }
                if let summary = window.attachedSheet,
                   let summaryContent = summary.contentView,
                   let acknowledge = findView(summaryContent, identifier: "operation-summary-acknowledge", as: NSButton.self) {
                    acknowledge.performClick(nil)
                    return
                } else if window.attachedSheet != nil {
                    return
                }
                guard panes[0].selectedEntries.contains(where: { $0.name == "smoke-created-folder" }) else { return }
                didVerifyF7Folder = true
            }
            let createdFolder = leftPath.appendingPathComponent("smoke-created-folder", isDirectory: true)
            if !didFinishCollisionCheck {
                let collision = createdFolder.appendingPathComponent("New Text File.txt")
                let sentinel = targetPath.appendingPathComponent("target-marker.txt")
                if !didPrepareCollision {
                    do {
                        try FileManager.default.createSymbolicLink(at: collision, withDestinationURL: sentinel)
                    } catch {
                        fail("Could not create the isolated Shift-F4 collision symlink: \(error.localizedDescription)", timer: timer)
                        return
                    }
                    guard let row = rowIndex(named: "smoke-created-folder", in: leftTable) else { return }
                    leftTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                    leftTable.keyDown(with: returnEvent(for: window))
                    didPrepareCollision = true
                    return
                }
                if didRequestCollisionGoUp {
                    if panes[0].navigation.location.standardizedFileURL == leftPath.standardizedFileURL {
                        didFinishCollisionCheck = true
                    } else if let startedAt = collisionGoUpStartedAt, Date().timeIntervalSince(startedAt) > 2 {
                        let status = findView(content, identifier: "pane-left-status", as: NSTextField.self)?.stringValue ?? "missing"
                        fail("Parent Return did not commit: location=\(panes[0].navigation.location.path), status=\(status)", timer: timer)
                    }
                    return
                }
                if panes[0].navigation.location.standardizedFileURL == createdFolder.standardizedFileURL {
                    if !didStartCollisionPrompt {
                        leftTable.keyDown(with: shiftF4Event(for: window))
                        guard let sheet = window.attachedSheet, containsLabel("New Text File", in: sheet.contentView) else {
                            fail("Shift-F4 did not open its New Text File prompt.", timer: timer)
                            return
                        }
                        didStartCollisionPrompt = true
                        return
                    }
                    if !didConfirmCollisionPrompt {
                        guard let sheet = window.attachedSheet,
                              let sheetContent = sheet.contentView,
                              let continueButton = findButton(sheetContent, title: "Continue") else { return }
                        continueButton.performClick(nil)
                        didConfirmCollisionPrompt = true
                        return
                    }
                    let markerBytes = try? Data(contentsOf: sentinel)
                    guard markerBytes == Data("target fixture".utf8) else {
                        fail("Shift-F4 changed its existing symlink target: \(markerBytes.map { String(decoding: $0, as: UTF8.self) } ?? "missing").", timer: timer)
                        return
                    }
                    guard (try? FileManager.default.destinationOfSymbolicLink(atPath: collision.path)) == sentinel.path else {
                        fail("Shift-F4 replaced the existing symbolic link.", timer: timer)
                        return
                    }
                    guard let parentRow = rowIndex(named: "..", in: leftTable) else {
                        fail("The parent row was not shown for the current directory.", timer: timer)
                        return
                    }
                    leftTable.selectRowIndexes(IndexSet(integer: parentRow), byExtendingSelection: false)
                    leftTable.keyDown(with: returnEvent(for: window))
                    guard findView(content, identifier: "pane-left-status", as: NSTextField.self)?.stringValue.hasPrefix("Loading ") == true else {
                        fail("Return on the parent row did not start its directory load.", timer: timer)
                        return
                    }
                    didRequestCollisionGoUp = true
                    collisionGoUpStartedAt = Date()
                    return
                }
                return
            }
            if !didVerifyHomeVolumeSelection {
                guard let volumeMenu = findView(content, identifier: "pane-left-volume-menu", as: NSPopUpButton.self) else { return }
                if !didStartHomeSelection {
                    guard volumeMenu.menu?.items.contains(where: { $0.title == "Home" && $0.representedObject as? String == NSHomeDirectory() }) == true else {
                        fail("The volume popup did not offer Home.", timer: timer)
                        return
                    }
                    volumeMenu.selectItem(withTitle: "Home")
                    guard let action = volumeMenu.action,
                          application.sendAction(action, to: volumeMenu.target, from: volumeMenu) else {
                        fail("Selecting Home from the volume popup did not dispatch navigation.", timer: timer)
                        return
                    }
                    didStartHomeSelection = true
                    return
                }
                let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).standardizedFileURL
                if !didObserveHomeSelection {
                    guard panes[0].navigation.location.standardizedFileURL == home else { return }
                    didObserveHomeSelection = true
                    return
                }
                if !didRequestHomeRestore {
                    guard let pathField = findView(content, identifier: "pane-left-path", as: NSTextField.self),
                          let action = pathField.action else { return }
                    window.makeFirstResponder(pathField)
                    pathField.stringValue = leftPath.path
                    guard application.sendAction(action, to: pathField.target, from: pathField) else { return }
                    didRequestHomeRestore = true
                    return
                }
                guard panes[0].navigation.location.standardizedFileURL == leftPath.standardizedFileURL else { return }
                didVerifyHomeVolumeSelection = true
            }
            window.makeFirstResponder(leftTable)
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
              panes[0].navigation.location.standardizedFileURL == leftPath.standardizedFileURL else { return }
        if !didCreatePaneTab && panes[1].navigation.location.standardizedFileURL != targetPath.standardizedFileURL { return }
        guard panes[0].navigation.location.standardizedFileURL == leftPath.standardizedFileURL else {
            fail("Navigating a right-pane tab changed the left pane location.", timer: timer)
            return
        }
        if !didCreatePaneTab {
            guard let item = findMenuItem(title: "New Tab", in: application.mainMenu),
                  let action = item.action,
                  application.sendAction(action, to: item.target, from: item) else {
                fail("The New Tab menu command was not delivered.", timer: timer)
                return
            }
            guard panes[1].tabs.navigations.count == 2, panes[1].tabs.activeIndex == 1,
                  panes[1].navigation.location.standardizedFileURL == targetPath.standardizedFileURL else {
                fail("New Tab did not create an independent right-pane location.", timer: timer)
                return
            }
            didCreatePaneTab = true
            return
        }
        if !didVerifyActiveTabClick {
            guard let activeTab = findView(content, identifier: "pane-right-tab-1", as: NSButton.self) else { return }
            activeTab.performClick(nil)
            guard activeTab.state == .on,
                  panes[1].tabs.activeIndex == 1,
                  panes[1].navigation.location.standardizedFileURL == targetPath.standardizedFileURL else {
                fail("Clicking the active tab deselected its visual state or changed the model.", timer: timer)
                return
            }
            didVerifyActiveTabClick = true
            return
        }
        if !didNavigatePaneTab {
            guard let pathField = findView(content, identifier: "pane-right-path", as: NSTextField.self) else { return }
            window.makeFirstResponder(pathField)
            pathField.stringValue = rightPath.path
            guard let action = pathField.action,
                  application.sendAction(action, to: pathField.target, from: pathField) else {
                fail("The new tab path navigation action was not delivered.", timer: timer)
                return
            }
            didNavigatePaneTab = true
            return
        }
        if !didReturnToOriginalTab {
            guard panes[1].navigation.location.standardizedFileURL == rightPath.standardizedFileURL else { return }
            guard let tab = findView(content, identifier: "pane-right-tab-0", as: NSButton.self) else { return }
            tab.performClick(nil)
            didReturnToOriginalTab = true
            return
        }
        if !didVerifyOriginalBack {
            guard panes[1].tabs.activeIndex == 0,
                  panes[1].navigation.location.standardizedFileURL == targetPath.standardizedFileURL,
                  let item = findMenuItem(title: "Back", in: application.mainMenu),
                  let action = item.action,
                  application.sendAction(action, to: item.target, from: item) else { return }
            didVerifyOriginalBack = true
            return
        }
        if !didVerifyOriginalForward {
            guard panes[1].navigation.location.standardizedFileURL == rightPath.standardizedFileURL,
                  let item = findMenuItem(title: "Forward", in: application.mainMenu),
                  let action = item.action,
                  application.sendAction(action, to: item.target, from: item) else { return }
            didVerifyOriginalForward = true
            return
        }
        if !didClosePaneTab {
            guard panes[1].navigation.location.standardizedFileURL == targetPath.standardizedFileURL,
                  let tab = findView(content, identifier: "pane-right-tab-1", as: NSButton.self) else { return }
            tab.performClick(nil)
            guard panes[1].tabs.activeIndex == 1,
                  let item = findMenuItem(title: "Close Tab", in: application.mainMenu),
                  let action = item.action,
                  application.sendAction(action, to: item.target, from: item) else {
                fail("The created right-pane tab could not be closed.", timer: timer)
                return
            }
            didClosePaneTab = true
            return
        }
        guard panes[1].tabs.navigations.count == 1, panes[1].tabs.activeIndex == 0,
              panes[1].navigation.location.standardizedFileURL == targetPath.standardizedFileURL,
              leftTable.numberOfRows == 5, rightTable.numberOfRows == 2 else { return }
        if !didCloseQuickLook {
            window.makeFirstResponder(rightTable)
            guard let markerRow = rowIndex(named: "target-marker.txt", in: rightTable) else { return }
            rightTable.selectRowIndexes(IndexSet(integer: markerRow), byExtendingSelection: false)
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
                  let results = findView(content, identifier: "search-results-table", as: NSTableView.self),
                  let mode = findView(content, identifier: "search-mode-choice", as: NSSegmentedControl.self) else { return }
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
            guard let markerRow = rowIndex(named: "target-marker.txt", in: rightTable) else { return }
            rightTable.selectRowIndexes(IndexSet(integer: markerRow), byExtendingSelection: false)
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
            guard let markerRow = rowIndex(named: "target-marker.txt", in: rightTable) else { return }
            rightTable.selectRowIndexes(IndexSet(integer: markerRow), byExtendingSelection: false)
            rightTable.keyDown(with: f5Event(for: window))
            didStartF5Copy = true
            return
        }
        if !didDismissOperationSummary {
            guard let sheet = window.attachedSheet else { return }
            guard let content = sheet.contentView,
                  let okButton = findView(content, identifier: "operation-summary-acknowledge", as: NSButton.self)
                    ?? findButton(content, title: "OK") else {
                fail("The real file-operation summary sheet did not expose its OK button.", timer: timer)
                return
            }
            okButton.performClick(nil)
            if application.windows.first(where: { $0.title == "Operations" && $0.isVisible }) != nil,
               let item = findMenuItem(title: "Show/Hide Operations", in: application.mainMenu),
               let action = item.action {
                _ = application.sendAction(action, to: item.target, from: item)
            }
            didDismissOperationSummary = true
        }
        if !didCreateQueueSources { guard window.attachedSheet == nil else { return } }
        if !didStartExternalFileCreation {
            let copiedFile = leftPath.appendingPathComponent("target-marker.txt")
            guard leftTable.numberOfRows == 6,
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
        if !didVerifyExternalFSEvents {
            guard didCreateExternalFile,
                  FileManager.default.fileExists(atPath: externalFile.path),
                  leftTable.numberOfRows == 7 else { return }
            didVerifyExternalFSEvents = true
        }

        let firstSource = targetPath.appendingPathComponent("queue-one.txt")
        let secondSource = targetPath.appendingPathComponent("queue-two.txt")
        let firstDestination = leftPath.appendingPathComponent("queue-one.txt")
        let secondDestination = leftPath.appendingPathComponent("queue-two.txt")
        if !didCreateQueueSources {
            do {
                try Data("queue fixture one".utf8).write(to: firstSource)
                try Data("queue fixture two".utf8).write(to: secondSource)
                didCreateQueueSources = true
            } catch {
                fail("Could not create isolated operation-queue fixtures: \(error.localizedDescription)", timer: timer)
                return
            }
            return
        }
        guard let firstRow = rowIndex(named: "queue-one.txt", in: rightTable),
              let secondRow = rowIndex(named: "queue-two.txt", in: rightTable) else { return }
        if !didOpenOperationsPanel {
            guard let item = findMenuItem(title: "Show/Hide Operations", in: application.mainMenu),
                  let action = item.action,
                  application.sendAction(action, to: item.target, from: item) else {
                fail("The Show/Hide Operations menu command was not delivered.", timer: timer)
                return
            }
            didOpenOperationsPanel = true
            return
        }
        guard let operationsWindow = application.windows.first(where: { $0.title == "Operations" && $0.isVisible }),
              let pause = findView(operationsWindow.contentView!, identifier: "operation-queue-pause", as: NSButton.self),
              let resume = findView(operationsWindow.contentView!, identifier: "operation-queue-resume", as: NSButton.self),
              let operationTable = findView(operationsWindow.contentView!, identifier: "operation-queue-table", as: NSTableView.self) else { return }
        if !didPauseQueue {
            guard pause.isEnabled else { return }
            pause.performClick(nil)
            didPauseQueue = true
            return
        }
        if !didStartFirstQueuedCopy {
            window.makeFirstResponder(rightTable)
            rightTable.selectRowIndexes(IndexSet(integer: firstRow), byExtendingSelection: false)
            rightTable.keyDown(with: f5Event(for: window))
            didStartFirstQueuedCopy = true
            return
        }
        if !didStartSecondQueuedCopy {
            window.makeFirstResponder(rightTable)
            rightTable.selectRowIndexes(IndexSet(integer: secondRow), byExtendingSelection: false)
            rightTable.keyDown(with: f5Event(for: window))
            didStartSecondQueuedCopy = true
            return
        }
        if !didCheckPausedDestinations {
            guard operationTable.numberOfRows >= 3,
                  tableContainsRow(containing: "queue-one.txt", in: operationTable),
                  tableContainsRow(containing: "queue-two.txt", in: operationTable),
                  !FileManager.default.fileExists(atPath: firstDestination.path),
                  !FileManager.default.fileExists(atPath: secondDestination.path) else { return }
            didCheckPausedDestinations = true
        }
        if !didResumeQueue {
            guard resume.isEnabled else { return }
            resume.performClick(nil)
            didResumeQueue = true
            return
        }
        if dismissedQueueSummaries < 2 {
            guard let sheet = window.attachedSheet else { return }
            guard let content = sheet.contentView,
                  let okButton = findView(content, identifier: "operation-summary-acknowledge", as: NSButton.self) else {
                fail("The real queued-operation summary sheet did not expose its acknowledge button.", timer: timer)
                return
            }
            okButton.performClick(nil)
            dismissedQueueSummaries += 1
            return
        }
        let firstBytes = try? Data(contentsOf: firstDestination)
        let secondBytes = try? Data(contentsOf: secondDestination)
        guard firstBytes == Data("queue fixture one".utf8),
              secondBytes == Data("queue fixture two".utf8) else { return }
        if !didVerifyQueuedCopies {
            didVerifyQueuedCopies = true
            return
        }
        return
    }
    private func advanceConflictCancellation(window: NSWindow, leftPane: PaneViewController, rightPane: PaneViewController, rightTable: CommanderTableView, timer: Timer) {
        let cancelSource = targetPath.appendingPathComponent("cancel-conflict.txt")
        let cancelDestination = leftPath.appendingPathComponent("cancel-conflict.txt")
        if !didCreateCancelConflict {
            do {
                try Data("source remains".utf8).write(to: cancelSource)
                try Data("destination remains".utf8).write(to: cancelDestination)
                didCreateCancelConflict = true
                rightPane.refresh()
            } catch {
                fail("Could not create Cancel Active conflict fixtures: \(error.localizedDescription)", timer: timer)
            }
            return
        }
        if !didStartCancelConflict {
            guard let row = rowIndex(named: "cancel-conflict.txt", in: rightTable) else {
                let startedAt = cancelConflictCreatedAt ?? Date()
                cancelConflictCreatedAt = startedAt
                if Date().timeIntervalSince(startedAt) > 8 {
                    fail("Cancel Active fixture never appeared in the right table (rows=\(rightTable.numberOfRows), rightLocation=\(rightPane.navigation.location.path), exists=\(FileManager.default.fileExists(atPath: cancelSource.path))).", timer: timer)
                }
                return
            }
            rightTable.onActivate?()
            window.makeFirstResponder(rightTable)
            rightTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            rightTable.keyDown(with: f5Event(for: window))
            cancelConflictOperationStartedAt = Date()
            didStartCancelConflict = true
            return
        }
        if !didClickCancelActive {
            if Date().timeIntervalSince(cancelConflictOperationStartedAt ?? Date()) > 8 {
                let sheetText = window.attachedSheet?.contentView.flatMap { containsLabel("An item already exists", in: $0) } ?? false
                let operationWindow = application.windows.first(where: { $0.title == "Operations" })
                let operationTable = operationWindow.flatMap { owner in
                    owner.contentView.flatMap { findView($0, identifier: "operation-queue-table", as: NSTableView.self) }
                }
                let sourceUnchanged = (try? Data(contentsOf: cancelSource)) == Data("source remains".utf8)
                let destinationUnchanged = (try? Data(contentsOf: cancelDestination)) == Data("destination remains".utf8)
                fail("Cancel Active conflict did not present (sheet=\(window.attachedSheet?.title ?? "none"), sheetText=\(sheetText), operationRow=\(operationTable.map { tableContainsRow(containing: "cancel-conflict.txt", in: $0) } ?? false), sourceUnchanged=\(sourceUnchanged), destinationUnchanged=\(destinationUnchanged)).", timer: timer)
                return
            }
            guard let sheet = window.attachedSheet,
                  containsLabel("An item already exists", in: sheet.contentView),
                  let operations = application.windows.first(where: { $0.title == "Operations" }),
                  let cancel = findView(operations.contentView!, identifier: "operation-queue-cancel-active", as: NSButton.self) else { return }
            if !operations.isVisible {
                guard let item = findMenuItem(title: "Show/Hide Operations", in: application.mainMenu),
                      let action = item.action else {
                    fail("Could not open Operations to cancel the active conflict.", timer: timer)
                    return
                }
                _ = application.sendAction(action, to: item.target, from: item)
                return
            }
            guard cancel.isEnabled else { return }
            cancel.performClick(nil)
            didClickCancelActive = true
            return
        }
        if !didDismissCancelSummary {
            guard (try? Data(contentsOf: cancelSource)) == Data("source remains".utf8),
                  (try? Data(contentsOf: cancelDestination)) == Data("destination remains".utf8) else { return }
            guard let sheet = window.attachedSheet,
                  containsLabel("Operation cancelled", in: sheet.contentView),
                  let button = sheet.contentView.flatMap({
                      findView($0, identifier: "operation-summary-acknowledge", as: NSButton.self)
                  }) else { return }
            button.performClick(nil)
            didDismissCancelSummary = true
            cancelSummaryDismissedAt = Date()
            return
        }
        let terminationSource = targetPath.appendingPathComponent("termination-conflict.txt")
        guard let cancelSummaryDismissedAt,
              Date().timeIntervalSince(cancelSummaryDismissedAt) >= 1 else { return }
        let terminationDestination = leftPane.navigation.location.appendingPathComponent("termination-conflict.txt")
        if !didCreateTerminationConflict {
            guard window.attachedSheet == nil else { return }
            do {
                try Data("termination source".utf8).write(to: terminationSource)
                try Data("termination destination".utf8).write(to: terminationDestination)
                didCreateTerminationConflict = true
                rightPane.refresh()
            } catch {
                fail("Could not create termination conflict fixtures: \(error.localizedDescription)", timer: timer)
            }
            return
        }
        if !didStartTerminationConflict {
            guard let row = rowIndex(named: "termination-conflict.txt", in: rightTable) else { return }
            rightPane.onActivate?()
            window.makeFirstResponder(rightTable)
            rightTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            let selectedSources = rightPane.selectedEntries.map { $0.url.standardizedFileURL }
            guard rightPane.navigation.location.standardizedFileURL == targetPath.standardizedFileURL,
                  selectedSources == [terminationSource.standardizedFileURL] else {
                fail("Termination conflict source selection or destination pane was not deterministic: location=\(rightPane.navigation.location.path), selected=\(selectedSources.map(\.path)).", timer: timer)
                return
            }
            rightTable.keyDown(with: f5Event(for: window))
            didStartTerminationConflict = true
            terminationConflictStartedAt = Date()
            return
        }
        if didRequestTermination {
            guard window.attachedSheet == nil,
                  operationState(named: "termination-conflict.txt", in: terminationOperationTable) == "Cancelled",
                  (try? Data(contentsOf: terminationSource)) == Data("termination source".utf8),
                  (try? Data(contentsOf: terminationDestination)) == Data("termination destination".utf8) else { return }
            do { try runListerSmoke() } catch { fail("Lister smoke failed: \(error.localizedDescription)", timer: timer); return }
            succeeded = true
            print("SMOKE PASS: existing native regressions plus Cancel Active conflict dismissal and deferred termination during an open conflict passed.")
            fflush(stdout)
            timer.invalidate()
            stopApplication()
            return
        }
        guard let sheet = window.attachedSheet,
              containsLabel("An item already exists", in: sheet.contentView) else {
            if Date().timeIntervalSince(terminationConflictStartedAt ?? Date()) > 8 {
                let ops = application.windows.first(where: { $0.title == "Operations" })
                let table = ops.flatMap { owner in owner.contentView.flatMap { findView($0, identifier: "operation-queue-table", as: NSTableView.self) } }
                fail("Termination conflict did not remain open (sheetText=\(window.attachedSheet?.contentView.flatMap { containsLabel("An item already exists", in: $0) } ?? false), destination=\(terminationDestination.path), operationState=\(operationState(named: "termination-conflict.txt", in: table))).", timer: timer)
            }
            return
        }
        let ops = application.windows.first(where: { $0.title == "Operations" })
        let table = ops.flatMap { owner in owner.contentView.flatMap { findView($0, identifier: "operation-queue-table", as: NSTableView.self) } }
        let state = operationState(named: "termination-conflict.txt", in: table)
        guard state == "Running" || state == "Paused" else {
            if state == "Cancelled" {
                fail("Termination conflict copy was cancelled before its conflict sheet could be tested.", timer: timer)
            }
            return
        }
        guard (try? Data(contentsOf: terminationSource)) == Data("termination source".utf8),
              (try? Data(contentsOf: terminationDestination)) == Data("termination destination".utf8) else {
            fail("Termination conflict changed source or destination bytes before cancellation.", timer: timer)
            return
        }
        terminationOperationTable = table
        guard appDelegate.applicationShouldTerminate(application) == .terminateLater else {
            fail("applicationShouldTerminate did not defer termination while a conflict sheet was open.", timer: timer)
            return
        }
        didRequestTermination = true
    }
    private func operationState(named name: String, in table: NSTableView?) -> String {
        guard let table,
              let nameColumn = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == "operation-name" }),
              let stateColumn = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == "operation-state" }) else { return "unavailable" }
        for row in 0..<table.numberOfRows {
            let nameView = table.view(atColumn: nameColumn, row: row, makeIfNecessary: true)
            let nameText = (nameView as? NSTableCellView)?.textField?.stringValue ?? (nameView as? NSTextField)?.stringValue
            guard nameText?.contains(name) == true else { continue }
            let stateView = table.view(atColumn: stateColumn, row: row, makeIfNecessary: true)
            return (stateView as? NSTableCellView)?.textField?.stringValue ?? (stateView as? NSTextField)?.stringValue ?? "unknown"
        }
        return "not listed"
    }
    private func startSupersededFailureRegression() {
        let listing = SupersededFailureListing()
        let pane = PaneViewController(
            paneID: "superseded-regression",
            tabPaths: ["/tmp"],
            activeTabIndex: 0,
            sort: .nameAscending,
            showHidden: false,
            recents: [],
            listing: listing
        )
        let paneView = pane.view
        guard let timer else { return }
        guard let pathField = findView(paneView, identifier: "pane-superseded-regression-path", as: NSTextField.self),
              let status = findView(paneView, identifier: "pane-superseded-regression-status", as: NSTextField.self) else {
            fail("The superseded-listing regression pane did not expose its controls.", timer: timer)
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            pathField.stringValue = "/tmp/stale"
            guard let action = pathField.action,
                  application.sendAction(action, to: pathField.target, from: pathField) else {
                fail("Could not start the superseded listing failure regression.", timer: timer)
                return
            }
            await listing.waitForStaleRequest()
            pathField.stringValue = "/tmp/new"
            guard application.sendAction(action, to: pathField.target, from: pathField) else {
                fail("Could not supersede the blocked directory listing.", timer: timer)
                return
            }
            let deadline = Date().addingTimeInterval(2)
            while Date() < deadline && !status.stringValue.contains("in 0 / 2 files") {
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            guard status.stringValue.contains("in 0 / 2 files"),
                  pane.navigation.location.path == "/tmp/new" else {
                fail("The newer directory listing did not commit before the stale failure was released.", timer: timer)
                return
            }
            await listing.failStaleRequest()
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !status.stringValue.contains("STALE_SUPERSEDED_FAILURE"),
                  pane.navigation.location.path == "/tmp/new" else {
                fail("A cancelled stale listing error overwrote the current pane state.", timer: timer)
                return
            }
            didCompleteSupersededFailureRegression = true
        }
    }

    private func findMenuItem(title: String, in menu: NSMenu?) -> NSMenuItem? {
        guard let menu else { return nil }
        for item in menu.items {
            if item.title == title { return item }
            if let nested = findMenuItem(title: title, in: item.submenu) { return nested }
        }
        return nil
    }

    private func clickHeader(_ column: NSTableColumn, in table: NSTableView, window: NSWindow) {
        guard let header = table.headerView,
              let columnIndex = table.tableColumns.firstIndex(of: column) else { return }
        let x = table.tableColumns.prefix(columnIndex).reduce(0.0) { $0 + $1.width } + column.width / 2
        let location = header.convert(NSPoint(x: x, y: header.bounds.midY), to: nil)
        guard let down = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: location,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        ), let up = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: location,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        ) else { return }
        application.postEvent(up, atStart: true)
        header.mouseDown(with: down)
    }
    private func rowIndex(named name: String, in table: NSTableView) -> Int? {
        let nameColumn = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == "name" }) ?? 0
        for row in 0..<table.numberOfRows {
            guard let cell = table.view(atColumn: nameColumn, row: row, makeIfNecessary: true) as? NSTableCellView else { continue }
            let value = cell.textField?.stringValue.replacingOccurrences(of: "▸  ", with: "").replacingOccurrences(of: "↰  ", with: "") ?? ""
            if value == name { return row }
        }
        return nil
    }
    private func tableContainsRow(containing text: String, in table: NSTableView) -> Bool {
        guard let column = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == "operation-name" }) else { return false }
        return (0..<table.numberOfRows).contains { row in
            let view = table.view(atColumn: column, row: row, makeIfNecessary: true)
            let cell = (view as? NSTableCellView)?.textField ?? (view as? NSTextField)
            return cell?.stringValue.contains(text) == true
        }
    }
    private func returnEvent(for window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
    }
    private func shiftF4Event(for window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 118)!
    }
    private func insertEvent(for window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 114)!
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
    private func findEditableTextField(_ view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.isEditable { return field }
        if let scroll = view as? NSScrollView, let documentView = scroll.documentView,
           let field = findEditableTextField(documentView) { return field }
        for child in view.subviews {
            if let field = findEditableTextField(child) { return field }
        }
        return nil
    }
    private func containsLabel(_ text: String, in view: NSView?) -> Bool {
        guard let view else { return false }
        if let field = view as? NSTextField, field.stringValue == text { return true }
        return view.subviews.contains { containsLabel(text, in: $0) }
    }

    private func fail(_ message: String, timer: Timer) {
        succeeded = false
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
private actor SupersededFailureListing: DirectoryListing {
    private var staleContinuation: CheckedContinuation<[FileEntry], Error>?
    private var staleStarted = false
    private var staleWaiter: CheckedContinuation<Void, Never>?

    func list(_ directory: URL) async throws -> [FileEntry] {
        if directory.lastPathComponent == "stale" {
            return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[FileEntry], Error>) in
                staleContinuation = continuation
                staleStarted = true
                staleWaiter?.resume()
                staleWaiter = nil
            }
        }
        if directory.lastPathComponent == "new" {
            return [entry("new-one.txt"), entry("new-two.txt")]
        }
        return [entry("initial.txt")]
    }

    func waitForStaleRequest() async {
        if staleStarted { return }
        await withCheckedContinuation { staleWaiter = $0 }
    }

    func failStaleRequest() {
        staleContinuation?.resume(throwing: NSError(
            domain: "SupersededFailureListing",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "STALE_SUPERSEDED_FAILURE"]
        ))
        staleContinuation = nil
    }

    private func entry(_ name: String) -> FileEntry {
        FileEntry(
            url: URL(fileURLWithPath: "/tmp/\(name)"),
            name: name,
            isDirectory: false,
            size: 1,
            modifiedAt: nil
        )
    }
}
@MainActor
private extension AppKitSmoke {
    func runListerSmoke() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("wscommander-lister-smoke-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let textURL = directory.appendingPathComponent("text.txt")
        var bytes = Data(repeating: 0x61, count: 64 * 1024 - 5)
        bytes.append(Data("needleXYZ".utf8))
        try bytes.write(to: textURL)
        let reader = try PagedFileReader(url: textURL)
        guard try reader.find("needleXYZ", from: 64 * 1024 - 10, chunkSize: 16) == UInt64(64 * 1024 - 5) else {
            throw NSError(domain: "Lister smoke", code: 1, userInfo: [NSLocalizedDescriptionKey: "Text search failed across a page boundary."])
        }

        let pngURL = directory.appendingPathComponent("image.png")
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 12, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        _ = bitmap.colorAt(x: 1, y: 1)
        try bitmap.representation(using: .png, properties: [:])!.write(to: pngURL)

        let pdfURL = directory.appendingPathComponent("preview.pdf")
        let pdfCanvas = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        try pdfCanvas.dataWithPDF(inside: pdfCanvas.bounds).write(to: pdfURL)

        let controller = FileInspectorWindowController(url: textURL, orderedFileURLs: [textURL, pngURL, pdfURL])
        controller.showWindow(self)
        guard let window = controller.window else { throw NSError(domain: "Lister smoke", code: 2) }
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        guard let mode = findView(window.contentView!, identifier: "inspector-mode", as: NSSegmentedControl.self) else {
            throw NSError(domain: "Lister smoke", code: 3, userInfo: [NSLocalizedDescriptionKey: "Lister mode control is missing."])
        }

        func press(_ key: String) {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0) else { return }
            window.sendEvent(event)
        }
        press("w")
        guard findView(window.contentView!, identifier: "inspector-text-view", as: NSTextView.self)?.textContainer?.widthTracksTextView == false else {
            throw NSError(domain: "Lister smoke", code: 9, userInfo: [NSLocalizedDescriptionKey: "Word-wrap did not toggle."])
        }
        press("2")
        guard mode.selectedSegment == 1 else { throw NSError(domain: "Lister smoke", code: 4, userInfo: [NSLocalizedDescriptionKey: "Lister did not switch to Hex."]) }
        press("n")
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        guard window.title.contains("image.png") else { throw NSError(domain: "Lister smoke", code: 5, userInfo: [NSLocalizedDescriptionKey: "Next-file navigation failed."]) }
        press("3")
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        guard let scroll = findView(window.contentView!, identifier: "inspector-content-scroll", as: NSScrollView.self),
              scroll.documentView is NSImageView else {
            throw NSError(domain: "Lister smoke", code: 6, userInfo: [NSLocalizedDescriptionKey: "Image mode did not display an image view."])
        }
        press("n")
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        press("4")
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        guard window.title.contains("preview.pdf"),
              findView(window.contentView!, identifier: "inspector-content-scroll", as: NSScrollView.self)?.documentView is QLPreviewView else {
            throw NSError(domain: "Lister smoke", code: 7, userInfo: [NSLocalizedDescriptionKey: "Preview mode did not display Quick Look for the PDF."])
        }
        press("\u{1b}")
        guard !window.isVisible else { throw NSError(domain: "Lister smoke", code: 8, userInfo: [NSLocalizedDescriptionKey: "Escape did not close Lister."]) }
    }
}
@MainActor
private func runSearchCriteriaSmoke(home: URL) throws {
    let root = home.appendingPathComponent("Fixtures/search-criteria", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let matching = root.appendingPathComponent("match.txt")
    let excludedByName = root.appendingPathComponent("skip_exclude.txt")
    let excludedByContent = root.appendingPathComponent("contains.txt")
    try Data(repeating: 0x41, count: 1_500).write(to: matching)
    try Data(repeating: 0x42, count: 1_500).write(to: excludedByName)
    try Data(("forbidden " + String(repeating: "C", count: 1_500)).utf8).write(to: excludedByContent)

    let criteria = SearchCriteria(
        namePatterns: "*.txt | *_exclude.txt",
        minimumSize: SearchSizeLimit(value: 1, unit: .kibibytes),
        content: SearchContentCriteria(text: "forbidden", filesNotContaining: true)
    )
    let report = try SearchCriteria.walk(roots: [root], criteria: criteria)
    guard report.matches.map(\.url) == [matching] else {
        throw NSError(domain: "WscommanderAppSmoke.Search", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Search criteria smoke returned unexpected matches: \(report.matches.map(\.url.path))"
        ])
    }

    let store = try SearchTemplateStore.applicationSupportStore()
    try store.save(criteria, named: "Smoke search")
    try store.saveLast(criteria)
    guard try store.load(named: "Smoke search") == criteria,
          try store.loadLast() == criteria else {
        throw NSError(domain: "WscommanderAppSmoke.Search", code: 2, userInfo: [
            NSLocalizedDescriptionKey: "Search template smoke could not reload saved criteria."
        ])
    }
    let cancellation = SearchCancellationBox()
    let startGate = SearchStartGate()
    let finished = DispatchSemaphore(value: 0)
    let worker = Task.detached {
        defer { finished.signal() }
        await startGate.wait()
        do {
            let report = try SearchCriteria.walk(roots: [root], criteria: SearchCriteria()) { _ in
                cancellation.cancel()
            }
            cancellation.finish(.success(false))
            return report
        } catch is CancellationError {
            cancellation.finish(.success(true))
            throw CancellationError()
        } catch {
            cancellation.finish(.failure(error))
            throw error
        }
    }
    cancellation.install(worker)
    startGate.open()
    finished.wait()
    guard cancellation.cancellationObserved() == true else {
        throw NSError(domain: "WscommanderAppSmoke.Search", code: 3, userInfo: [
            NSLocalizedDescriptionKey: "Stop-search smoke did not cancel an in-progress walk."
        ])
    }
    let controller = SearchWindowController(root: root)
    let stopRoot = home.appendingPathComponent("Fixtures/search-stop", isDirectory: true)
    try FileManager.default.createDirectory(at: stopRoot, withIntermediateDirectories: true)
    let stopFileData = Data(repeating: 0x41, count: 512)
    for index in 0..<3_000 {
        try stopFileData.write(to: stopRoot.appendingPathComponent("stop-\(index).txt"))
    }
    var revealedURL: URL?
    controller.revealHandler = { revealedURL = $0.standardizedFileURL }
    controller.showWindow(nil)
    guard let window = controller.window,
          let content = window.contentView,
          let query = findSearchSmokeView("search-query-field", in: content) as? NSSearchField,
          let table = findSearchSmokeView("search-results-table", in: content) as? NSTableView,
          let goToFile = findSearchSmokeView("search-go-to-file", in: content) as? NSButton,
          let stop = findSearchSmokeView("search-stop-button", in: content) as? NSButton else {
        controller.close()
        throw NSError(domain: "WscommanderAppSmoke.Search", code: 4, userInfo: [
            NSLocalizedDescriptionKey: "Find Files smoke could not locate search controls."
        ])
    }
    query.stringValue = "match.txt"
    guard let searchAction = query.action else {
        controller.close()
        throw NSError(domain: "WscommanderAppSmoke.Search", code: 5, userInfo: [
            NSLocalizedDescriptionKey: "Find Files query action was unavailable."
        ])
    }
    _ = NSApp.sendAction(searchAction, to: query.target, from: query)
    let searchDeadline = Date().addingTimeInterval(10)
    while table.numberOfRows == 0 && Date() < searchDeadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
    guard table.numberOfRows == 1 else {
        controller.close()
        throw NSError(domain: "WscommanderAppSmoke.Search", code: 6, userInfo: [
            NSLocalizedDescriptionKey: "Find Files smoke did not display the expected result."
        ])
    }
    table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    goToFile.performClick(nil)
    guard revealedURL == matching.standardizedFileURL else {
        controller.close()
        throw NSError(domain: "WscommanderAppSmoke.Search", code: 7, userInfo: [
            NSLocalizedDescriptionKey: "Go to File smoke did not route the expected URL."
        ])
    }

    controller.setRoot(stopRoot)
    query.stringValue = "*"
    _ = NSApp.sendAction(searchAction, to: query.target, from: query)
    RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    stop.performClick(nil)
    let stopDeadline = Date().addingTimeInterval(5)
    while !((findSearchSmokeView("search-status-label", in: content) as? NSTextField)?.stringValue.contains("stopped") ?? false),
          Date() < stopDeadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
    guard (findSearchSmokeView("search-status-label", in: content) as? NSTextField)?.stringValue.contains("stopped") == true else {
        controller.close()
        throw NSError(domain: "WscommanderAppSmoke.Search", code: 8, userInfo: [
            NSLocalizedDescriptionKey: "Find Files Stop action did not cancel the search."
        ])
    }
    controller.close()
    try store.saveLast(SearchCriteria())
}

@MainActor
private func findSearchSmokeView(_ identifier: String, in root: NSView) -> NSView? {
    var pending = [root]
    var visited = Set<ObjectIdentifier>()
    while let view = pending.popLast() {
        guard visited.insert(ObjectIdentifier(view)).inserted else { continue }
        if view.accessibilityIdentifier() == identifier { return view }
        if let scroll = view as? NSScrollView, let documentView = scroll.documentView {
            pending.append(documentView)
        }
        pending.append(contentsOf: view.subviews)
    }
    return nil
}

private final class SearchCancellationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<SearchWalkReport, Error>?
    private var cancellationRequested = false
    private var result: Result<Bool, Error>?

    func install(_ task: Task<SearchWalkReport, Error>) {
        lock.lock()
        self.task = task
        let shouldCancel = cancellationRequested
        lock.unlock()
        if shouldCancel { task.cancel() }
    }

    func cancel() {
        lock.lock()
        cancellationRequested = true
        let task = self.task
        lock.unlock()
        task?.cancel()
    }

    func finish(_ result: Result<Bool, Error>) {
        lock.lock()
        self.result = result
        lock.unlock()
    }

    func cancellationObserved() -> Bool? {
        lock.lock()
        defer { lock.unlock() }
        guard let result else { return nil }
        return try? result.get()
    }
}

private final class SearchStartGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var isOpen = false

    func wait() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if isOpen {
                lock.unlock()
                continuation.resume()
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }

    func open() {
        lock.lock()
        isOpen = true
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume()
    }
}
