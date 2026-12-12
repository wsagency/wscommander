import AppKit
import WscommanderCore
import UniformTypeIdentifiers

typealias EnqueueAPFSClones = (APFSClonePlan, @escaping (FileOperationReport) -> Void) -> Void

@MainActor
final class CommanderUtilityMenus: NSObject {
    private let activePane: () -> PaneViewController
    private let otherPane: () -> PaneViewController
    private let leftPane: () -> PaneViewController
    private let rightPane: () -> PaneViewController
    private let enqueueClones: EnqueueAPFSClones
    private let trashURLs: ([URL], @escaping () -> Void) -> Void
    private let applicationLauncher: any ExternalApplicationLaunching
    private init(activePane: @escaping () -> PaneViewController, otherPane: @escaping () -> PaneViewController,
                 leftPane: @escaping () -> PaneViewController, rightPane: @escaping () -> PaneViewController,
                 trashURLs: @escaping ([URL], @escaping () -> Void) -> Void,
                 enqueueClones: @escaping EnqueueAPFSClones,
                 applicationLauncher: any ExternalApplicationLaunching) {
        self.activePane = activePane
        self.otherPane = otherPane
        self.leftPane = leftPane
        self.rightPane = rightPane
        self.trashURLs = trashURLs
        self.enqueueClones = enqueueClones
        self.applicationLauncher = applicationLauncher
    }

    static func registerCommands(on dispatcher: CommandDispatcher,
                                 activePane: @escaping () -> PaneViewController,
                                 otherPane: @escaping () -> PaneViewController,
                                 leftPane: @escaping () -> PaneViewController,
                                 rightPane: @escaping () -> PaneViewController,
                                 trashURLs: @escaping ([URL], @escaping () -> Void) -> Void,
                                 enqueueClones: @escaping EnqueueAPFSClones,
                                 applicationLauncher: any ExternalApplicationLaunching) -> CommanderUtilityMenus {
        let controller = CommanderUtilityMenus(activePane: activePane, otherPane: otherPane,
                                               leftPane: leftPane, rightPane: rightPane, trashURLs: trashURLs,
                                               enqueueClones: enqueueClones, applicationLauncher: applicationLauncher)
        controller.registerHandlers(on: dispatcher)
        return controller
    }

    private func registerHandlers(on dispatcher: CommandDispatcher) {
        dispatcher.register("utility.splitFile", handler: { [weak self] in self?.splitFile($0) }) { [weak self] in self?.canPerform("utility.splitFile") ?? false }
        dispatcher.register("utility.combineFiles", handler: { [weak self] in self?.combineFiles($0) }) { [weak self] in self?.canPerform("utility.combineFiles") ?? false }
        dispatcher.register("utility.createChecksums", handler: { [weak self] in self?.createChecksums($0) }) { [weak self] in self?.canPerform("utility.createChecksums") ?? false }
        dispatcher.register("utility.verifyChecksums", handler: { [weak self] in self?.verifyChecksums($0) }) { [weak self] in self?.canPerform("utility.verifyChecksums") ?? false }
        dispatcher.register("utility.compareContent", handler: { [weak self] in self?.compareFiles($0) }) { [weak self] in self?.canPerform("utility.compareContent") ?? false }
        dispatcher.register("utility.changeAttributes", handler: { [weak self] in self?.changeAttributes($0) }) { [weak self] in self?.canPerform("utility.changeAttributes") ?? false }
        dispatcher.register("utility.createSymbolicLink", handler: { [weak self] in self?.createSymbolicLink($0) }) { [weak self] in self?.canPerform("utility.createSymbolicLink") ?? false }
        dispatcher.register("utility.createHardLink", handler: { [weak self] in self?.createHardLink($0) }) { [weak self] in self?.canPerform("utility.createHardLink") ?? false }
        dispatcher.register("utility.encodeFile", handler: { [weak self] in self?.encodeFile($0) }) { [weak self] in self?.canPerform("utility.encodeFile") ?? false }
        dispatcher.register("utility.decodeFile", handler: { [weak self] in self?.decodeFile($0) }) { [weak self] in self?.canPerform("utility.decodeFile") ?? false }
        dispatcher.register("utility.synchronizeDirectories", handler: { [weak self] in self?.synchronize($0) }) { [weak self] in self?.canPerform("utility.synchronizeDirectories") ?? false }
        dispatcher.register("utility.findDuplicates", handler: { [weak self] in self?.findDuplicates($0) }) { [weak self] in self?.canPerform("utility.findDuplicates") ?? false }
        dispatcher.register("utility.uninstallApplication", handler: { [weak self] in self?.uninstallApplication($0) }) { [weak self] in self?.canPerform("utility.uninstallApplication") ?? false }
        dispatcher.register("utility.safeCleaner", handler: { [weak self] in self?.openSafeCleaner($0) }) { [weak self] in self?.canPerform("utility.safeCleaner") ?? false }
        dispatcher.register("mark.copyNames", handler: { [weak self] in self?.copyNames($0) }) { [weak self] in self?.canPerform("mark.copyNames") ?? false }
        dispatcher.register("mark.copyPaths", handler: { [weak self] in self?.copyPaths($0) }) { [weak self] in self?.canPerform("mark.copyPaths") ?? false }
        dispatcher.register("mark.copyDetails", handler: { [weak self] in self?.copyDetails($0) }) { [weak self] in self?.canPerform("mark.copyDetails") ?? false }
        dispatcher.register("mark.saveSelection", handler: { [weak self] in self?.saveSelection($0) }) { [weak self] in self?.canPerform("mark.saveSelection") ?? false }
        dispatcher.register("mark.loadSelection", handler: { [weak self] in self?.loadSelection($0) }) { [weak self] in self?.canPerform("mark.loadSelection") ?? false }
        dispatcher.register("mark.restoreClipboardSelection", handler: { [weak self] in self?.restoreSelection($0) }) { [weak self] in self?.canPerform("mark.restoreClipboardSelection") ?? false }
    }

    private var pane: PaneViewController { activePane() }
    private var localDirectory: URL? { localDirectory(for: pane) }
    private func localDirectory(for pane: PaneViewController) -> URL? {
        guard case .local(let url) = pane.navigation.location else { return nil }
        return url
    }
    private var selectedLocalEntries: [PaneEntry] {
        guard case .local = pane.navigation.location else { return [] }
        return pane.selectedEntries.filter {
            if case .local = $0.reference { return true }
            return false
        }
    }
    private var files: [URL] {
        selectedLocalEntries.compactMap {
            if case .local(let url) = $0.reference { return url }
            return nil
        }
    }
    private var selectedFileEntries: [FileEntry] {
        selectedLocalEntries.compactMap { entry in
            guard case .local(let url) = entry.reference else { return nil }
            return FileEntry(url: url, name: entry.name, isDirectory: entry.isDirectory,
                             size: Int64(clamping: entry.size ?? 0), modifiedAt: entry.modifiedAt,
                             attributes: entry.attributes ?? "")
        }
    }

    private func canPerform(_ commandID: String) -> Bool {
        if commandID == "utility.uninstallApplication" || commandID == "utility.safeCleaner" {
            return true
        }
        guard localDirectory != nil else { return false }
        switch commandID {
        case "utility.synchronizeDirectories":
            return localDirectory(for: leftPane()) != nil && localDirectory(for: rightPane()) != nil
        case "utility.splitFile", "utility.combineFiles", "utility.createSymbolicLink",
             "utility.createHardLink", "utility.encodeFile", "utility.decodeFile":
            return localDirectory(for: otherPane()) != nil
        case "utility.compareContent":
            return selectedLocalEntries.count >= 2 || localDirectory(for: otherPane()) != nil
        default:
            return true
        }
    }
    private func showError(_ error: Error) { alert(String(localized: "Operation Failed", comment: "Alert title for a failed utility operation."), error.localizedDescription) }
    private func alert(_ title: String, _ message: String) {
        let alert = NSAlert(); alert.messageText = title; alert.informativeText = message; alert.alertStyle = .informational
        let button = alert.addButton(withTitle: String(localized: "OK", comment: "Dismiss a utility alert.")); button.setAccessibilityIdentifier("utility-alert-ok")
        alert.runModal()
    }
    private func prompt(_ title: String, message: String, value: String = "") -> String? {
        let alert = NSAlert(); alert.messageText = title; alert.informativeText = message; alert.alertStyle = .informational
        let field = NSTextField(string: value); field.frame = NSRect(x: 0, y: 0, width: 320, height: 24)
        field.setAccessibilityIdentifier("utility-prompt-field"); field.setAccessibilityLabel(title); alert.accessoryView = field
        let accept = alert.addButton(withTitle: String(localized: "OK", comment: "Confirm a utility prompt.")); accept.setAccessibilityIdentifier("utility-prompt-accept")
        alert.window.defaultButtonCell = accept.cell as? NSButtonCell
        let cancel = alert.addButton(withTitle: String(localized: "Cancel", comment: "Cancel a utility prompt.")); cancel.setAccessibilityIdentifier("utility-prompt-cancel")
        cancel.keyEquivalent = "\u{1b}"
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }; return field.stringValue
    }
    private func chooseSyncDirection() -> SyncDirection? {
        let alert = NSAlert(); alert.messageText = String(localized: "Synchronize Directories", comment: "Alert title for choosing a directory synchronization direction."); alert.informativeText = String(localized: "Choose the direction for planned operations.", comment: "Instructions for selecting a synchronization direction.")
        let leftToRight = alert.addButton(withTitle: String(localized: "Left to Right", comment: "Synchronization direction from the left pane to the right pane.")); leftToRight.setAccessibilityIdentifier("utility-sync-direction-left")
        let rightToLeft = alert.addButton(withTitle: String(localized: "Right to Left", comment: "Synchronization direction from the right pane to the left pane.")); rightToLeft.setAccessibilityIdentifier("utility-sync-direction-right")
        let both = alert.addButton(withTitle: String(localized: "Both", comment: "Synchronization direction for both panes.")); both.setAccessibilityIdentifier("utility-sync-direction-both")
        alert.addButton(withTitle: String(localized: "Cancel", comment: "Cancel choosing a synchronization direction."))
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .leftToRight
        case .alertSecondButtonReturn: return .rightToLeft
        case .alertThirdButtonReturn: return .both
        default: return nil
        }
    }
    private func chooseFile(_ title: String, directory: URL? = nil) -> URL? {
        guard let localDirectory else { return nil }
        let panel = NSOpenPanel(); panel.title = title; panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.directoryURL = directory ?? localDirectory
        return panel.runModal() == .OK ? panel.url : nil
    }
    private func run<T: Sendable>(_ title: String, operation: @escaping @Sendable () async throws -> T, completion: @escaping @MainActor (Result<T, Error>) -> Void) {
        guard let window = pane.view.window else {
            completion(.failure(NSError(domain: "CommanderUtilityMenus", code: 1, userInfo: [NSLocalizedDescriptionKey: String(localized: "The file manager window is not available.", comment: "Utility error when the file manager window cannot be found.") ])))
            return
        }
        let progress = NSProgressIndicator(); progress.style = .bar; progress.isIndeterminate = true; progress.startAnimation(nil)
        progress.frame = NSRect(x: 0, y: 0, width: 300, height: 18)
        progress.setAccessibilityLabel(String(localized: "Utility operation progress", comment: "Accessibility label for progress while a utility operation is running."))
        let alert = NSAlert(); alert.messageText = title; alert.informativeText = String(localized: "Working…", comment: "Progress alert status while a utility operation is running."); alert.accessoryView = progress
        let cancelButton = alert.addButton(withTitle: String(localized: "Cancel", comment: "Cancel a running utility operation.")); cancelButton.setAccessibilityIdentifier("utility-work-cancel")
        let closeButton = alert.addButton(withTitle: String(localized: "Close", comment: "Close the completed utility operation alert.")); closeButton.setAccessibilityIdentifier("utility-work-close")
        let task = Task.detached(priority: .userInitiated) { try await operation() }
        var cancelled = false
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn { cancelled = true; task.cancel() }
        }
        Task { @MainActor in
            do {
                let value = try await task.value
                alert.window.sheetParent?.endSheet(alert.window, returnCode: .alertSecondButtonReturn)
                completion(cancelled ? .failure(CancellationError()) : .success(value))
            } catch {
                alert.window.sheetParent?.endSheet(alert.window, returnCode: .alertSecondButtonReturn)
                completion(cancelled ? .failure(CancellationError()) : .failure(error))
            }
        }
    }
    private func completed(_ result: Result<String, Error>) {
        switch result {
        case .success(let text): NSAccessibility.post(element: NSApp!, notification: .announcementRequested, userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue]); alert(String(localized: "Complete", comment: "Alert title for a completed utility operation."), text)
        case .failure(let error) where error is CancellationError: NSAccessibility.post(element: NSApp!, notification: .announcementRequested, userInfo: [.announcement: String(localized: "The operation was cancelled.", comment: "Message shown when a utility operation is cancelled."), .priority: NSAccessibilityPriorityLevel.medium.rawValue]); alert(String(localized: "Cancelled", comment: "Alert title for a cancelled utility operation."), String(localized: "The operation was cancelled.", comment: "Message shown when a utility operation is cancelled."))
        case .failure(let error): showError(error)
        }
    }
    @objc private func splitFile(_ sender: Any?) {
        guard let file = files.first ?? chooseFile(String(localized: "Choose a file to split", comment: "File picker title for choosing a file to split.")) else { return }
        let choice = prompt(String(localized: "Split File", comment: "Utility prompt title for splitting a file."), message: String(localized: "Part size: 1.44 MB, 100 MB, 650 MB, 4 GB, or a custom byte count.", comment: "Instructions for choosing a split-file part size."), value: "100 MB")?.lowercased()
        guard let choice else { return }
        let size: UInt64
        switch choice {
        case "1.44 mb": size = 1_474_560
        case "100 mb": size = 100 * 1_024 * 1_024
        case "650 mb": size = 650 * 1_024 * 1_024
        case "4 gb": size = 4 * 1_024 * 1_024 * 1_024
        default: guard let custom = UInt64(choice), custom > 0 else { alert(String(localized: "Split File", comment: "Utility prompt title for splitting a file."), String(localized: "Enter a listed preset or a positive byte count.", comment: "Validation message for the split-file part size.")); return }; size = custom
        }
        guard let destination = localDirectory(for: otherPane()) else { return }
        run(String(localized: "Splitting File", comment: "Progress title while splitting a file.")) { _ = try FileUtilities.split(file, partSize: size, to: destination); return String(localized: "Split \(file.lastPathComponent) into \(destination.path).", comment: "Result message after splitting a file.") } completion: { [weak self] in self?.completed($0) }
    }

    @objc private func combineFiles(_ sender: Any?) {
        guard let part = files.first(where: { $0.path.hasSuffix(".001") || $0.path.hasSuffix(".crc") }) ?? chooseFile(String(localized: "Choose .001 or .crc file", comment: "File picker title for choosing the first file part.")) else { return }
        guard let directory = localDirectory(for: otherPane()),
              let name = prompt(String(localized: "Combine Files", comment: "Utility prompt title for combining split files."), message: String(localized: "Output filename in the other pane.", comment: "Prompt for the filename of the combined file."), value: part.deletingPathExtension().lastPathComponent) else { return }
        let output = directory.appendingPathComponent(name)
        let firstPart = part.pathExtension.lowercased() == "crc" ? part.deletingPathExtension().appendingPathExtension("001") : part
        run(String(localized: "Combining File", comment: "Progress title while combining split files.")) { _ = try FileUtilities.combine(firstPart: firstPart, to: output); return String(localized: "Combined file written to \(output.path).", comment: "Result message after combining file parts.") } completion: { [weak self] in self?.completed($0) }
    }

    @objc private func createChecksums(_ sender: Any?) {
        let selected = files
        guard !selected.isEmpty else { alert(String(localized: "Create Checksum Files", comment: "Utility title for creating checksum files."), String(localized: "Select one or more local files.", comment: "Validation message when no files are selected for checksumming.")); return }
        guard let directory = localDirectory else { return }
        guard let algorithmName = prompt(String(localized: "Create Checksum Files", comment: "Utility title for creating checksum files."), message: String(localized: "Algorithm: crc32 (SFV), md5, sha1, sha256, sha384, sha512, sha3-256, sha3-512, or blake3.", comment: "Prompt listing supported checksum algorithms."), value: "sha256"), let algorithm = Self.algorithm(algorithmName) else { return }
        let mode = prompt(String(localized: "Checksum Output", comment: "Utility prompt title for selecting checksum output."), message: String(localized: "Choose combined or per-file output.", comment: "Prompt for choosing combined or per-file checksum output."), value: "combined")?.lowercased()
        guard let mode, mode == "combined" || mode == "per-file" else { return }
        let base = directory
        if mode == "combined" {
            let outputExtension = algorithm == .crc32 ? "sfv" : algorithm.rawValue
            guard let name = prompt(String(localized: "Checksum Output", comment: "Utility prompt title for selecting checksum output."), message: String(localized: "Output filename.", comment: "Prompt for a checksum output filename."), value: "checksums.\(outputExtension)") else { return }
            let output = directory.appendingPathComponent(name)
            run(String(localized: "Creating Checksums", comment: "Progress title while creating checksum files.")) { try FileChecksums.write(selected, algorithm: algorithm, to: output, relativeTo: base); return String(localized: "Created \(output.path).", comment: "Result message after creating a checksum file.") } completion: { [weak self] in self?.completed($0) }
        } else {
            run(String(localized: "Creating Checksums", comment: "Progress title while creating checksum files.")) {
                for file in selected {
                    let outputExtension = algorithm == .crc32 ? "sfv" : algorithm.rawValue
                    let output = directory.appendingPathComponent(file.lastPathComponent + ".\(outputExtension)")
                    try FileChecksums.write([file], algorithm: algorithm, to: output, relativeTo: base)
                }
                return String(localized: "Created \(selected.count) checksum files in \(directory.path).", comment: "Result message with number of checksum files created.")
            } completion: { [weak self] in self?.completed($0) }
        }
    }
    @objc private func verifyChecksums(_ sender: Any?) {
        guard let file = files.first ?? chooseFile(String(localized: "Choose checksum file", comment: "File picker title for selecting a checksum file.")) else { return }
        run(String(localized: "Verifying Checksums", comment: "Progress title while verifying checksum files.")) { try FileChecksums.verify(file) } completion: { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let verification): UtilityChecksumResultsWindowController.open(verification)
            case .failure(let error): self.showError(error)
            }
        }
    }
    private static func algorithm(_ value: String) -> ChecksumAlgorithm? {
        switch value.lowercased() { case "crc32", "crc-32", "sfv": return .crc32; case "md5": return .md5; case "sha1", "sha-1": return .sha1; case "sha256", "sha-256": return .sha256; case "sha384", "sha-384": return .sha384; case "sha512", "sha-512": return .sha512; case "sha3-256", "sha3_256": return .sha3_256; case "sha3-512", "sha3_512": return .sha3_512; case "blake3": return .blake3; default: return nil }
    }

    @objc private func compareFiles(_ sender: Any?) {
        let selected = files
        let pair: [URL]
        if selected.count >= 2 { pair = Array(selected.prefix(2)) }
        else {
            let left = selected.first ?? chooseFile(String(localized: "Choose left file", comment: "File picker title for selecting the left comparison file."))
            guard let left, let directory = localDirectory(for: otherPane()),
                  let right = chooseFile(String(localized: "Choose right file", comment: "File picker title for selecting the right comparison file."), directory: directory) else { return }
            pair = [left, right]
        }
        run(String(localized: "Comparing Files", comment: "Progress title while comparing files.")) {
            do { return UtilityComparison.text(try FileComparison.text(pair[0], pair[1])) }
            catch FileComparisonError.invalidText { return UtilityComparison.binary(try FileComparison.binary(pair[0], pair[1])) }
        } completion: { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error): self.showError(error)
            case .success(.binary(let value)):
                self.alert(String(localized: "Compare by Content", comment: "Utility dialog title for comparing file contents."), value.identical ? String(localized: "Files are identical (\(value.leftSize) bytes).", comment: "Result shown when two files are identical.") : String(localized: "First difference at byte \(value.firstDifference ?? 0); sizes \(value.leftSize) and \(value.rightSize) bytes.", comment: "Result shown with the first differing byte and file sizes."))
            case .success(.text(let lines)):
                UtilityTextDiffWindowController.open(left: pair[0], right: pair[1], lines: lines)
            }
        }
    }
    @objc private func synchronize(_ sender: Any?) {
        guard let left = localDirectory(for: leftPane()), let right = localDirectory(for: rightPane()) else { return }
        guard let recursiveText = prompt(String(localized: "Synchronize Directories", comment: "Utility prompt title for directory synchronization."), message: String(localized: "Recursive comparison? Type yes or no.", comment: "Prompt for recursive directory comparison."), value: "yes")?.lowercased(), recursiveText == "yes" || recursiveText == "no" else { return }
        guard let compareText = prompt(String(localized: "Synchronize Directories", comment: "Utility prompt title for directory synchronization."), message: String(localized: "Compare file contents? Type yes or no.", comment: "Prompt for comparing file contents during synchronization."), value: "no")?.lowercased(), compareText == "yes" || compareText == "no" else { return }
        let recursive = recursiveText == "yes"; let compareContent = compareText == "yes"
        guard let toleranceText = prompt(String(localized: "Synchronize Directories", comment: "Utility prompt title for directory synchronization."), message: String(localized: "Date tolerance in seconds.", comment: "Prompt for allowed modification time difference."), value: "0"), let tolerance = TimeInterval(toleranceText) else { return }
        guard let patternText = prompt(String(localized: "Synchronize Directories", comment: "Utility prompt title for directory synchronization."), message: String(localized: "Include pattern (blank includes all).", comment: "Prompt for an optional filename inclusion pattern."), value: "") else { return }
        let pattern = patternText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let direction = chooseSyncDirection() else { return }
        run(String(localized: "Comparing Directories", comment: "Progress title while comparing directory contents.")) {
            let engine = DirectorySync()
            let comparison = try engine.compare(left: left, right: right, recursive: recursive, dateTolerance: tolerance, compareContents: compareContent, includePattern: pattern.isEmpty ? nil : pattern)
            let plan = engine.plan(comparisons: comparison.comparisons, leftRoot: left, rightRoot: right, direction: direction)
            return UtilitySyncPreview(comparisons: comparison.comparisons, plan: plan, inaccessible: comparison.inaccessiblePaths)
        } completion: { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error): self.showError(error)
            case .success(let preview):
                UtilitySyncResultsWindowController.open(preview: preview) { [weak self] selected in
                    guard let self else { return }
                    let plan = DirectorySync().plan(comparisons: selected, leftRoot: left, rightRoot: right, direction: direction)
                    self.run(String(localized: "Synchronizing Directories", comment: "Progress title while applying directory synchronization.")) {
                        let report = await DirectorySync().execute(plan)
                        let failures = report.outcomes.compactMap { item -> String? in
                            if case .failed(let message) = item.outcome { return "\(item.relativePath): \(message)" }
                            if case .skipped = item.outcome { return String(localized: "\(item.relativePath): skipped", comment: "Directory synchronization result for a skipped item.") }
                            return nil
                        }
                        return String(localized: "Completed \(report.outcomes.count) operations\(report.wasCancelled ? " (cancelled)" : "").", comment: "Directory synchronization completion status with operation count.") + (failures.isEmpty ? "" : "\n\n" + failures.joined(separator: "\n"))
                    } completion: { [weak self] result in
                        self?.leftPane().refresh(); self?.rightPane().refresh(); self?.completed(result)
                    }
                }
        }
    }
    }


    @objc private func findDuplicates(_ sender: Any?) {
        guard let localDirectory else { return }
        let roots = files.isEmpty ? [localDirectory] : files
        guard let sameNameAnswer = prompt(String(localized: "Find Duplicate Files", comment: "Utility prompt title for finding duplicate files."), message: String(localized: "Require the same filename? Type yes or no.", comment: "Prompt whether duplicate files must have the same filename."), value: "no")?.lowercased() else { return }
        guard let minimumText = prompt(String(localized: "Find Duplicate Files", comment: "Utility prompt title for finding duplicate files."), message: String(localized: "Minimum file size in bytes (0 includes empty files).", comment: "Prompt for the minimum size of duplicate files."), value: "1"), let minimumSize = UInt64(minimumText) else { return }
        run(String(localized: "Finding Duplicate Files", comment: "Progress title while searching for duplicate files.")) {
            let result = try DuplicateFinder.find(in: roots, options: DuplicateFinderOptions(requireSameName: sameNameAnswer == "yes", includeEmptyFiles: minimumSize == 0))
            return UtilityDuplicateResult(groups: result.groups.filter { $0.files.allSatisfy { $0.size >= minimumSize } }, scannedFiles: result.scannedFiles, inaccessible: result.inaccessibleDirectories.map(\.path))
        } completion: { [weak self] response in
            guard let self else { return }
            switch response {
            case .failure(let error): self.showError(error)
            case .success(let result):
                UtilityDuplicateResultsWindowController.open(result, trashURLs: self.trashURLs, enqueueClones: self.enqueueClones,
                    applicationLauncher: self.applicationLauncher, selectURLsInPane: { [weak self] urls in
                    guard let self, let directory = self.localDirectory else { return (0, urls.map(\.lastPathComponent)) }
                    let inPaneURLs = urls.filter { $0.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL }
                    let names = Set(inPaneURLs.map(\.lastPathComponent))
                    let missing = self.pane.selectEntries(named: names)
                    let outsidePane = urls.filter { $0.deletingLastPathComponent().standardizedFileURL != directory.standardizedFileURL }.map(\.lastPathComponent)
                    return (names.count - missing.count, Array(Set(missing + outsidePane)).sorted())
                })
            }
        }
    }

    @objc private func uninstallApplication(_ sender: Any?) {
        let selectedApp: URL? = (files.count == 1 && files[0].pathExtension.lowercased() == "app") ? files[0] : nil
        AppUninstallerWindowController.open(
            initialApplicationURL: selectedApp,
            trashURLs: trashURLs,
            applicationLauncher: applicationLauncher,
            onDidTrash: { [weak self] in
                self?.leftPane().refresh()
                self?.rightPane().refresh()
            }
        )
    }

    @objc private func openSafeCleaner(_ sender: Any?) {
        let initialDirectory = localDirectory ?? FileManager.default.homeDirectoryForCurrentUser
        SafeCleanerWindowController.open(
            initialProjectDirectory: initialDirectory,
            trashURLs: trashURLs,
            applicationLauncher: applicationLauncher,
            onDidTrash: { [weak self] in
                self?.leftPane().refresh()
                self?.rightPane().refresh()
            }
        )
    }

    @objc private func changeAttributes(_ sender: Any?) {
        let selected = files; guard !selected.isEmpty else { alert(String(localized: "Change Attributes", comment: "Utility title for changing file attributes."), String(localized: "Select one or more files.", comment: "Validation message when no files are selected for attribute changes.")); return }
        let alert = NSAlert(); alert.messageText = String(localized: "Change Attributes", comment: "Utility title for changing file attributes."); alert.informativeText = String(localized: "Choose Set, Clear, or Unchanged for each value.", comment: "Instructions for setting, clearing, or leaving file attributes unchanged.")
        let stack = NSStackView(); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 8
        func triStateButton(_ title: String) -> NSButton {
            let checkbox = NSButton(checkboxWithTitle: title, target: nil, action: nil)
            checkbox.allowsMixedState = true; checkbox.state = .mixed
            return checkbox
        }
        let bits: [(UInt16, String)] = [
            (0o400, String(localized: "Owner read", comment: "Unix permission for owner to read.")),
            (0o200, String(localized: "Owner write", comment: "Unix permission for owner to write.")),
            (0o100, String(localized: "Owner execute", comment: "Unix permission for owner to execute.")),
            (0o040, String(localized: "Group read", comment: "Unix permission for group to read.")),
            (0o020, String(localized: "Group write", comment: "Unix permission for group to write.")),
            (0o010, String(localized: "Group execute", comment: "Unix permission for group to execute.")),
            (0o004, String(localized: "Other read", comment: "Unix permission for others to read.")),
            (0o002, String(localized: "Other write", comment: "Unix permission for others to write.")),
            (0o001, String(localized: "Other execute", comment: "Unix permission for others to execute."))
        ]
        let permissionControls = bits.map { ($0.0, triStateButton($0.1)) }
        let permColumns = stride(from: 0, to: permissionControls.count, by: 3).map { start -> NSStackView in
            let col = NSStackView(views: Array(permissionControls[start..<min(start + 3, permissionControls.count)].map(\.1)))
            col.orientation = .vertical
            col.alignment = .leading
            col.spacing = 4
            return col
        }
        let permRow = NSStackView(views: permColumns)
        permRow.orientation = .horizontal
        permRow.alignment = .top
        permRow.spacing = 18
        stack.addArrangedSubview(permRow)

        let hidden = triStateButton(String(localized: "Hidden", comment: "Finder hidden attribute.")); hidden.setAccessibilityIdentifier("utility-attribute-hidden")
        let locked = triStateButton(String(localized: "Locked", comment: "Finder locked attribute."))
        let recursive = NSButton(checkboxWithTitle: String(localized: "Apply recursively", comment: "Apply attribute changes to items inside folders."), target: nil, action: nil)
        let flagsRow = NSStackView(views: [hidden, locked, recursive])
        flagsRow.orientation = .horizontal
        flagsRow.alignment = .centerY
        flagsRow.spacing = 16
        stack.addArrangedSubview(flagsRow)

        let modified = NSTextField(string: ""); modified.placeholderString = String(localized: "Modification date (ISO 8601; blank = unchanged)", comment: "Placeholder for modification date in attribute changes.")
        let created = NSTextField(string: ""); created.placeholderString = String(localized: "Creation date (ISO 8601; blank = unchanged)", comment: "Placeholder for creation date in attribute changes.")
        modified.identifier = NSUserInterfaceItemIdentifier("attribute-modified-date"); created.identifier = NSUserInterfaceItemIdentifier("attribute-created-date")
        let now = NSButton(title: String(localized: "Set both dates to now", comment: "Set creation and modification dates to the current time."), target: self, action: #selector(setAttributeDatesNow(_:)))
        let tags = NSTextField(string: ""); tags.placeholderString = String(localized: "Finder tags, comma separated", comment: "Placeholder for comma-separated Finder tags.")
        let tagMode = NSPopUpButton(); tagMode.addItems(withTitles: [String(localized: "Leave tags", comment: "Finder tag update mode."), String(localized: "Add tags", comment: "Finder tag update mode."), String(localized: "Remove tags", comment: "Finder tag update mode.")])
        for field in [modified, created, tags] {
            field.widthAnchor.constraint(equalToConstant: 360).isActive = true
        }
        stack.addArrangedSubview(modified); stack.addArrangedSubview(created); stack.addArrangedSubview(now)
        stack.addArrangedSubview(tagMode); stack.addArrangedSubview(tags)
        stack.layoutSubtreeIfNeeded()
        let fit = stack.fittingSize
        stack.frame = NSRect(x: 0, y: 0, width: max(360, ceil(fit.width)), height: ceil(fit.height))
        alert.accessoryView = stack
        let apply = alert.addButton(withTitle: String(localized: "Apply", comment: "Apply file attribute changes.")); apply.setAccessibilityIdentifier("utility-attribute-apply")
        alert.addButton(withTitle: String(localized: "Cancel", comment: "Cancel file attribute changes."))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        var setMask: UInt16 = 0, clearMask: UInt16 = 0
        for (mask, control) in permissionControls {
            if control.state == .on { setMask |= mask }
            if control.state == .off { clearMask |= mask }
        }
        let permissionChange = setMask == 0 && clearMask == 0 ? nil : PermissionBitChange(setMask: setMask, clearMask: clearMask)
        func boolChange(_ control: NSButton) -> Bool? { control.state == .mixed ? nil : control.state == .on }
        func date(_ field: NSTextField) -> Date? {
            guard !field.stringValue.isEmpty else { return nil }
            return ISO8601DateFormatter().date(from: field.stringValue)
        }
        if (!modified.stringValue.isEmpty && date(modified) == nil) || (!created.stringValue.isEmpty && date(created) == nil) {
            self.alert(String(localized: "Change Attributes", comment: "Utility title for changing file attributes."), String(localized: "Dates must use ISO 8601, for example 2026-10-20T12:00:00Z.", comment: "Validation message for date format.")); return
        }
        let tagValues = tags.stringValue.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let tagChange: FinderTagChange?
        if tagMode.indexOfSelectedItem == 1 { tagChange = .add(tagValues) }
        else if tagMode.indexOfSelectedItem == 2 { tagChange = .remove(tagValues) }
        else { tagChange = nil }
        let changes = FileAttributeChanges(permissions: permissionChange, modificationDate: date(modified), creationDate: date(created), hidden: boolChange(hidden), locked: boolChange(locked), tags: tagChange)
        let applyRecursively = recursive.state == .on
        run(String(localized: "Changing Attributes", comment: "Progress title while changing file attributes.")) {
            let report = try FileAttributesEditing.apply(to: selected, changes: changes, recursively: applyRecursively)
            let failed = report.outcomes.filter { !$0.succeeded }
            let details = failed.map { item in
                let messages = item.errors + item.skipped.map { "Skipped: \($0)" }
                return "\(item.url.path): \(messages.isEmpty ? "Not applied" : messages.joined(separator: ", "))"
            }.joined(separator: "\n")
            return "Updated \(report.outcomes.count - failed.count) of \(report.outcomes.count) items." + (details.isEmpty ? "" : "\n\n" + details)
        } completion: { [weak self] in self?.completed($0) }
    }
    @objc private func setAttributeDatesNow(_ sender: Any?) {
        guard let accessory = (sender as? NSButton)?.window?.contentView else { return }
        let now = ISO8601DateFormatter().string(from: Date())
        func findField(_ view: NSView, identifier: NSUserInterfaceItemIdentifier) -> NSTextField? {
            if view.identifier == identifier { return view as? NSTextField }
            for child in view.subviews {
                if let field = findField(child, identifier: identifier) { return field }
            }
            return nil
        }
        for identifier in [NSUserInterfaceItemIdentifier("attribute-modified-date"), NSUserInterfaceItemIdentifier("attribute-created-date")] {
            findField(accessory, identifier: identifier)?.stringValue = now
        }
    }

    @objc private func createSymbolicLink(_ sender: Any?) { createLink(hard: false) }
    @objc private func createHardLink(_ sender: Any?) { createLink(hard: true) }
    private func createLink(hard: Bool) {
        guard let source = files.first ?? chooseFile(String(localized: "Choose link target", comment: "File picker title for choosing a link target.")), let name = prompt(hard ? String(localized: "Create Hard Link", comment: "Prompt title for creating a hard link.") : String(localized: "Create Symbolic Link", comment: "Prompt title for creating a symbolic link."), message: String(localized: "Link name in the other pane.", comment: "Prompt for the new link name."), value: source.lastPathComponent) else { return }
        guard let destination = localDirectory(for: otherPane()) else { return }
        if hard {
            run(String(localized: "Creating Hard Link", comment: "Progress title while creating a hard link.")) { try LinkCreation.hardLink(to: source, named: name, in: destination).path } completion: { [weak self] in self?.completed($0) }
        } else {
            guard let styleText = prompt(String(localized: "Symbolic Link Target", comment: "Prompt title for selecting a symbolic-link target style."), message: String(localized: "Type relative or absolute.", comment: "Prompt asking whether a symbolic link should use a relative or absolute target."), value: "relative")?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return }
            guard ["relative", "relativno"].contains(styleText) || ["absolute", "apsolutno"].contains(styleText) else { return }
            let style: SymbolicLinkTargetStyle = ["absolute", "apsolutno"].contains(styleText) ? .absolute : .relative
            run(String(localized: "Creating Symbolic Link", comment: "Progress title while creating a symbolic link.")) { try LinkCreation.symbolicLink(to: source, named: name, in: destination, targetStyle: style).path } completion: { [weak self] in self?.completed($0) }
        }
    }
    @objc private func encodeFile(_ sender: Any?) { encode(decode: false) }
    @objc private func decodeFile(_ sender: Any?) { encode(decode: true) }
    private func encode(decode: Bool) {
        guard let source = files.first ?? chooseFile(decode ? String(localized: "Choose encoded file", comment: "File picker title for selecting an encoded file.") : String(localized: "Choose file to encode", comment: "File picker title for selecting a file to encode.")) else { return }
        guard let outputDirectory = localDirectory(for: otherPane()) else { return }
        guard let format = prompt(decode ? String(localized: "Decode File", comment: "Prompt title for decoding a file.") : String(localized: "Encode File", comment: "Prompt title for encoding a file."), message: String(localized: "Format: base64, uue, or xxe.", comment: "Prompt for selecting Base64, uuencode or XXencode format."), value: "base64")?.lowercased(), format == "base64" || format == "uue" || format == "xxe" else { return }
        let fallbackName = source.lastPathComponent + (decode ? ".decoded" : (format == "uue" ? ".uue" : (format == "xxe" ? ".xxe" : ".base64")))
        guard let outputName = prompt(decode ? String(localized: "Decode File", comment: "Prompt title for decoding a file.") : String(localized: "Encode File", comment: "Prompt title for encoding a file."), message: String(localized: "Output filename in the other pane.", comment: "Prompt for the name of an encoded or decoded output file."), value: fallbackName) else { return }
        let destination = outputDirectory.appendingPathComponent(outputName)
        run(decode ? String(localized: "Decoding File", comment: "Progress title while decoding a file.") : String(localized: "Encoding File", comment: "Progress title while encoding a file.")) {
            if format == "uue" {
                if decode { try FileEncoding.decodeUU(from: source, to: destination) }
                else { try FileEncoding.encodeUU(from: source, to: destination, filename: source.lastPathComponent) }
            } else if format == "xxe" {
                if decode { try FileEncoding.decodeXX(from: source, to: destination) }
                else { try FileEncoding.encodeXX(from: source, to: destination, filename: source.lastPathComponent) }
            } else if decode {
                try FileEncoding.decodeBase64(from: source, to: destination)
            } else {
                try FileEncoding.encodeBase64(from: source, to: destination)
            }
            return String(localized: "Wrote \(destination.path).", comment: "Result message after writing an encoded or decoded file.")
        } completion: { [weak self] in self?.completed($0) }
    }

    @objc private func copyNames(_ sender: Any?) { copy(style: .namesOnly) }
    @objc private func copyPaths(_ sender: Any?) { copy(style: .fullPaths) }
    @objc private func copyDetails(_ sender: Any?) { copy(style: .detailed) }
    private func copy(style: ListingExportStyle) {
        let selected = selectedFileEntries
        guard !selected.isEmpty else { alert(String(localized: "Copy Selection", comment: "Selection file utility title or message."), String(localized: "Select one or more local items.", comment: "Selection file utility title or message.")); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ListingExport.format(selected, style: style), forType: .string)
    }
    private func selectionURL(_ value: String) -> URL? {
        if value.hasPrefix("/") { return URL(fileURLWithPath: value) }
        guard let localDirectory else { return nil }
        return localDirectory.appendingPathComponent(value)
    }
    @objc private func saveSelection(_ sender: Any?) {
        let selected = selectedFileEntries
        guard !selected.isEmpty else { alert(String(localized: "Save Selection", comment: "Selection file utility title or message."), String(localized: "Select one or more local items.", comment: "Selection file utility title or message.")); return }
        guard let value = prompt(String(localized: "Save Selection", comment: "Selection file utility title or message."), message: String(localized: "Enter a selection filename in the current pane, or an absolute path.", comment: "Selection file utility title or message."), value: "selection.txt"),
              let url = selectionURL(value) else { return }
        run(String(localized: "Saving Selection", comment: "Selection file utility title or message.")) {
            try ListingExport.saveSelection(selected, to: url)
            return url.path
        } completion: { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let path): alert(String(localized: "Selection Saved", comment: "Selection file utility title or message."), path)
            case .failure(let error): showError(error)
            }
        }
    }
    @objc private func loadSelection(_ sender: Any?) {
        guard let directory = localDirectory,
              let value = prompt(String(localized: "Load Selection", comment: "Selection file utility title or message."), message: String(localized: "Enter a saved selection filename in the current pane, or an absolute path.", comment: "Selection file utility title or message.")),
              let url = selectionURL(value) else { return }
        run(String(localized: "Loading Selection", comment: "Selection file utility title or message.")) {
            try ListingExport.restoreSelection(from: url, availableEntries: readCurrentDirectoryEntries(at: directory))
        } completion: { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let selection): applySelection(selection, title: String(localized: "Load Selection", comment: "Selection file utility title or message."))
            case .failure(let error): showError(error)
            }
        }
    }
    @objc private func restoreSelection(_ sender: Any?) {
        guard let directory = localDirectory else { return }
        guard let text = NSPasteboard.general.string(forType: .string) else {
            alert(String(localized: "Restore Selection", comment: "Selection file utility title or message."), String(localized: "Clipboard does not contain text.", comment: "Selection file utility title or message."))
            return
        }
        run(String(localized: "Restoring Selection", comment: "Selection file utility title or message.")) {
            ListingExport.restoreSelection(fromText: text, availableEntries: try readCurrentDirectoryEntries(at: directory))
        } completion: { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let selection): applySelection(selection, title: String(localized: "Restore Selection", comment: "Selection file utility title or message."))
            case .failure(let error): showError(error)
            }
        }
    }
    private func applySelection(_ result: SelectionRestoreResult, title: String) {
        let names = Set(result.selectedEntries.map(\.name))
        let paneMissing = pane.selectEntries(named: names)
        let missing = Array(Set(result.missingNames + paneMissing)).sorted()
        let selectedCount = names.count - paneMissing.count
        let detail = missing.isEmpty ? "" : "\n\nMissing: " + missing.joined(separator: ", ")
        alert(title, "Selected \(selectedCount) entries; \(missing.count) missing.\(detail)")
    }
}

private extension String {
    static let separator = "<separator>"
}

private func readCurrentDirectoryEntries(at localDirectory: URL) throws -> [FileEntry] {
    let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
    return try FileManager.default.contentsOfDirectory(at: localDirectory, includingPropertiesForKeys: Array(keys))
        .map { url in
            let values = try url.resourceValues(forKeys: keys)
            return FileEntry(
                url: url,
                name: url.lastPathComponent,
                isDirectory: values.isDirectory ?? false,
                size: Int64(values.fileSize ?? 0),
                modifiedAt: values.contentModificationDate
            )
        }
}
struct UtilitySyncPreview: Sendable {
    let comparisons: [SyncComparison]
    let plan: SyncPlan
    let inaccessible: [String]
}
@MainActor
final class UtilitySyncResultsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    private static var retainedControllers: [UtilitySyncResultsWindowController] = []
    private let preview: UtilitySyncPreview
    private let onExecute: ([SyncComparison]) -> Void
    private let table = NSTableView()
    private var filters: [String: NSButton] = [:]
    private var executeButton: NSButton?
    private var cancelButton: NSButton?
    private var selectedRows: Set<Int>
    private var visibleRows: [Int] = []

    static func open(preview: UtilitySyncPreview, onExecute: @escaping ([SyncComparison]) -> Void) {
        let controller = UtilitySyncResultsWindowController(preview: preview, onExecute: onExecute)
        retainedControllers.append(controller); controller.showWindow(nil)
    }
    func windowWillClose(_ notification: Notification) { Self.retainedControllers.removeAll { $0 === self } }
    init(preview: UtilitySyncPreview, onExecute: @escaping ([SyncComparison]) -> Void) {
        self.preview = preview; self.onExecute = onExecute
        self.selectedRows = Set(preview.comparisons.indices.filter { preview.comparisons[$0].selected })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 620), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = String(localized: "Synchronize Directories", comment: "Directory synchronization window title.")
        super.init(window: window); window.delegate = self
        configure()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    private func configure() {
        guard let window else { return }
        let root = NSStackView(); root.orientation = .vertical; root.spacing = 8; root.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        let summary = NSTextField(labelWithString: String(localized: "\(preview.plan.actions.count) proposed actions · \(preview.comparisons.count) comparisons · \(preview.inaccessible.count) inaccessible", comment: "Summary of planned directory synchronization actions, comparisons, and inaccessible items."))
        let filtersRow = NSStackView(); filtersRow.orientation = .horizontal; filtersRow.spacing = 10
        let categoryTitles = ["Equal": String(localized: "Equal", comment: "Synchronization category for identical items."), "Different": String(localized: "Different", comment: "Synchronization category for differing items."), "Left only": String(localized: "Left only", comment: "Synchronization category for items present only in the left pane."), "Right only": String(localized: "Right only", comment: "Synchronization category for items present only in the right pane.")]
        for category in ["Equal", "Different", "Left only", "Right only"] {
            let control = NSButton(checkboxWithTitle: categoryTitles[category]!, target: self, action: #selector(filterChanged(_:)))
            control.state = .on; filters[category] = control; filtersRow.addArrangedSubview(control)
        }
        for (identifier, title, width) in [("selected", "Run", 45.0), ("category", "Difference", 160.0), ("path", "Relative Path", 650.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier)); column.title = title; column.width = CGFloat(width); table.addTableColumn(column)
        }
        table.dataSource = self; table.delegate = self; table.setAccessibilityIdentifier("utility-sync-results-table")
        table.setAccessibilityLabel(String(localized: "Directory synchronization preview", comment: "Accessibility label for planned directory synchronization changes."))
        summary.setAccessibilityLabel(String(localized: "Synchronization summary", comment: "Accessibility label for directory synchronization plan summary."))
        let scroll = NSScrollView(); scroll.documentView = table; scroll.hasVerticalScroller = true
        let buttons = NSStackView(); buttons.orientation = .horizontal; buttons.spacing = 8
        let executeButton = button("Synchronize", #selector(execute(_:))); executeButton.setAccessibilityIdentifier("utility-sync-execute")
        let cancelButton = button("Cancel", #selector(cancel(_:)))
        self.executeButton = executeButton
        self.cancelButton = cancelButton
        buttons.addArrangedSubview(executeButton)
        buttons.addArrangedSubview(cancelButton)
        root.addArrangedSubview(summary); root.addArrangedSubview(filtersRow); root.addArrangedSubview(scroll); root.addArrangedSubview(buttons)
        window.contentView = root; window.center(); reloadVisibleRows()
        window.initialFirstResponder = filters["Equal"]
        window.defaultButtonCell = executeButton.cell as? NSButtonCell
        refreshKeyViewLoop()
    }
    private func button(_ title: String, _ selector: Selector) -> NSButton { NSButton(title: title, target: self, action: selector) }
    private func category(_ difference: SyncDifference) -> String {
        switch difference {
        case .leftOnly: return "Left only"
        case .rightOnly: return "Right only"
        case .identical: return "Equal"
        case .different, .newerLeft, .newerRight, .typeMismatch: return "Different"
        }
    }
    private func reloadVisibleRows() {
        visibleRows = preview.comparisons.indices.filter { index in
            filters[category(preview.comparisons[index].difference)]?.state == .on
        }
        table.reloadData()
        refreshKeyViewLoop()
    }
    private func refreshKeyViewLoop() {
        let filterOrder = ["Equal", "Different", "Left only", "Right only"].compactMap { filters[$0] }
        let rowCheckBoxes = visibleRows.compactMap { table.view(atColumn: 0, row: $0, makeIfNecessary: true) as? NSButton }
        let focusOrder: [NSView] = filterOrder + [table] + rowCheckBoxes + [executeButton, cancelButton].compactMap { $0 }
        for (current, next) in zip(focusOrder, focusOrder.dropFirst()) { current.nextKeyView = next }
        focusOrder.last?.nextKeyView = focusOrder.first
    }
    func windowDidBecomeKey(_ notification: Notification) { refreshKeyViewLoop() }
    func numberOfRows(in tableView: NSTableView) -> Int { visibleRows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard visibleRows.indices.contains(row), let column = tableColumn?.identifier.rawValue else { return nil }
        let index = visibleRows[row]; let item = preview.comparisons[index]
        if column == "selected" {
            let check = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleRow(_:))); check.tag = index; check.state = selectedRows.contains(index) ? .on : .off
            check.setAccessibilityLabel(String(localized: "Synchronize \(item.relativePath)", comment: "Accessibility label for including a relative path in synchronization."))
            return check
        }
        let label: NSTextField
        if column == "category" {
            let categoryName = category(item.difference)
            let symbol: String
            switch categoryName {
            case "Equal": symbol = "✓"
            case "Left only": symbol = "←"
            case "Right only": symbol = "→"
            default: symbol = "≠"
            }
            let title: String
            switch categoryName {
            case "Equal": title = String(localized: "Equal", comment: "Synchronization category for identical items.")
            case "Left only": title = String(localized: "Left only", comment: "Synchronization category for items present only in the left pane.")
            case "Right only": title = String(localized: "Right only", comment: "Synchronization category for items present only in the right pane.")
            default: title = String(localized: "Different", comment: "Synchronization category for differing items.")
            }
            label = NSTextField(labelWithString: String.localizedStringWithFormat(String(localized: "%1$@ %2$@", comment: "A directory synchronization symbol followed by its category."), symbol, title))
            switch categoryName {
            case "Equal": label.textColor = .secondaryLabelColor
            case "Left only": label.textColor = .systemOrange
            case "Right only": label.textColor = .systemBlue
            default: label.textColor = .systemRed
            }
        } else {
            label = NSTextField(labelWithString: item.relativePath)
        }
        return label
    }
    @objc private func toggleRow(_ sender: NSButton) {
        if sender.state == .on { selectedRows.insert(sender.tag) } else { selectedRows.remove(sender.tag) }
    }
    @objc private func filterChanged(_ sender: Any?) { reloadVisibleRows() }
    @objc private func execute(_ sender: Any?) {
        let comparisons = preview.comparisons.enumerated().map { index, item in
            SyncComparison(relativePath: item.relativePath, difference: item.difference, leftURL: item.leftURL, rightURL: item.rightURL, isDirectory: item.isDirectory, selected: selectedRows.contains(index))
        }
        window?.close(); onExecute(comparisons)
    }
    @objc private func cancel(_ sender: Any?) { window?.close() }
}
private enum UtilityComparison: Sendable {
    case text([TextDiffLine])
    case binary(BinaryComparisonResult)
}

@MainActor
final class UtilityTextDiffWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    private static var retainedControllers: [UtilityTextDiffWindowController] = []
    private let left: URL
    private let right: URL
    private let table = NSTableView()
    private let ignoreCase = NSButton(checkboxWithTitle: String(localized: "Ignore case", comment: "Ignore capitalization in text comparison."), target: nil, action: nil)
    private let ignoreWhitespace = NSButton(checkboxWithTitle: String(localized: "Ignore whitespace", comment: "Ignore whitespace in text comparison."), target: nil, action: nil)
    private let status = NSTextField(labelWithString: "")
    private var lines: [TextDiffLine]
    private var differences: [Int] = []
    private var differenceCursor = -1
    private var comparisonGeneration = UUID()
    private var comparisonTask: Task<Void, Never>?

    static func open(left: URL, right: URL, lines: [TextDiffLine]) {
        let controller = UtilityTextDiffWindowController(left: left, right: right, lines: lines)
        retainedControllers.append(controller)
        controller.showWindow(nil)
    }
    func windowWillClose(_ notification: Notification) {
        comparisonTask?.cancel()
        comparisonGeneration = UUID()
        Self.retainedControllers.removeAll { $0 === self }
    }

    init(left: URL, right: URL, lines: [TextDiffLine]) {
        self.left = left; self.right = right; self.lines = lines
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 650), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = String(localized: "Compare by Content", comment: "Text comparison window title.")
        super.init(window: window)
        window.delegate = self
        configure()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func configure() {
        guard let window else { return }
        let root = NSStackView(); root.orientation = .vertical; root.spacing = 8; root.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        let controls = NSStackView(); controls.orientation = .horizontal; controls.spacing = 8
        ignoreCase.target = self; ignoreCase.action = #selector(optionsChanged(_:))
        ignoreWhitespace.target = self; ignoreWhitespace.action = #selector(optionsChanged(_:))
        controls.addArrangedSubview(ignoreCase); controls.addArrangedSubview(ignoreWhitespace)
        controls.addArrangedSubview(button("Previous Difference", #selector(previousDifference(_:))))
        controls.addArrangedSubview(button("Next Difference", #selector(nextDifference(_:))))
        controls.addArrangedSubview(status)
        let leftColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("left")); leftColumn.title = left.lastPathComponent; leftColumn.width = 480
        let rightColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("right")); rightColumn.title = right.lastPathComponent; rightColumn.width = 480
        table.addTableColumn(leftColumn); table.addTableColumn(rightColumn); table.rowHeight = 21; table.usesAlternatingRowBackgroundColors = true; table.delegate = self; table.dataSource = self
        table.setAccessibilityIdentifier("utility-diff-table")
        table.setAccessibilityLabel(String(localized: "Text differences", comment: "Accessibility label for the side-by-side text comparison table."))
        status.setAccessibilityLabel(String(localized: "Comparison status", comment: "Accessibility label for text comparison progress and difference count."))
        let scroll = NSScrollView(); scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true
        root.addArrangedSubview(controls); root.addArrangedSubview(scroll)
        window.contentView = root
        window.center()
        window.initialFirstResponder = ignoreCase
        ignoreCase.nextKeyView = ignoreWhitespace
        ignoreWhitespace.nextKeyView = controls.arrangedSubviews[2]
        controls.arrangedSubviews[2].nextKeyView = controls.arrangedSubviews[3]
        controls.arrangedSubviews[3].nextKeyView = table
        table.nextKeyView = ignoreCase
        updateDifferences()
    }
    private func button(_ title: String, _ action: Selector) -> NSButton {
        let result = NSButton(title: title, target: self, action: action); result.bezelStyle = .rounded; return result
    }
    private func updateDifferences() {
        differences = lines.indices.filter { lines[$0].kind != .equal }; differenceCursor = differences.isEmpty ? -1 : 0
        status.stringValue = String(localized: "\(differences.count) difference(s)", comment: "Number of differing lines in text comparison.")
        table.reloadData()
        if let row = differences.first { table.scrollRowToVisible(row) }
    }
    func numberOfRows(in tableView: NSTableView) -> Int { lines.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard lines.indices.contains(row), let identifier = tableColumn?.identifier else { return nil }
        let line = lines[row]
        let label = NSTextField(labelWithString: identifier.rawValue == "left" ? (line.left ?? "") : (line.right ?? ""))
        label.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        if line.kind == .deleted && identifier.rawValue == "left" {
            label.textColor = .systemRed
            label.stringValue = String(localized: "Removed: \(label.stringValue)", comment: "Text comparison row showing removed content; the text marker also conveys state without color.")
        } else if line.kind == .inserted && identifier.rawValue == "right" {
            label.textColor = .systemGreen
            label.stringValue = String(localized: "Added: \(label.stringValue)", comment: "Text comparison row showing added content; the text marker also conveys state without color.")
        } else if line.kind == .changed {
            label.textColor = identifier.rawValue == "left" ? .systemRed : .systemGreen
            label.stringValue = String(localized: "Changed: \(label.stringValue)", comment: "Text comparison row showing changed content; the text marker also conveys state without color.")
        }
        return label
    }
    @objc private func nextDifference(_ sender: Any?) { moveDifference(1) }
    @objc private func previousDifference(_ sender: Any?) { moveDifference(-1) }
    private func moveDifference(_ direction: Int) {
        guard !differences.isEmpty else { return }
        differenceCursor = (differenceCursor + direction + differences.count) % differences.count
        let row = differences[differenceCursor]; table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false); table.scrollRowToVisible(row)
        status.stringValue = String(localized: "Difference \(differenceCursor + 1) of \(differences.count)", comment: "Current differing line and total differences.")
        NSAccessibility.post(element: status, notification: .announcementRequested, userInfo: [.announcement: status.stringValue, .priority: NSAccessibilityPriorityLevel.low.rawValue])
    }
    @objc private func optionsChanged(_ sender: Any?) {
        comparisonTask?.cancel()
        let generation = UUID()
        comparisonGeneration = generation
        let left = self.left, right = self.right
        let options = TextComparisonOptions(ignoreWhitespace: ignoreWhitespace.state == .on, ignoreCase: ignoreCase.state == .on)
        let worker = Task.detached(priority: .userInitiated) {
            try FileComparison.text(left, right, options: options)
        }
        comparisonTask = Task { [weak self] in
            do {
                let result = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
                guard let self, !Task.isCancelled, self.comparisonGeneration == generation else { return }
                self.lines = result
                self.updateDifferences()
                self.comparisonTask = nil
            } catch {
                guard let self, !Task.isCancelled, self.comparisonGeneration == generation else { return }
                self.status.stringValue = error.localizedDescription
                self.comparisonTask = nil
            }
        }
    }
}
struct UtilityDuplicateResult: Sendable {
    let groups: [DuplicateGroup]
    let scannedFiles: Int
    let inaccessible: [String]
}

@MainActor
final class UtilityDuplicateResultsWindowController: NSWindowController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSWindowDelegate {
    private static var retainedControllers: [UtilityDuplicateResultsWindowController] = []
    private final class Item: NSObject {
        let groupIndex: Int
        let fileIndex: Int?
        init(groupIndex: Int, fileIndex: Int? = nil) { self.groupIndex = groupIndex; self.fileIndex = fileIndex }
    }
    private var result: UtilityDuplicateResult
    private var groupItems: [Item] = []
    private let table = NSOutlineView()
    private let enqueueClones: EnqueueAPFSClones
    private let trashURLs: ([URL], @escaping () -> Void) -> Void
    private let selectURLsInPane: ([URL]) -> (selectedCount: Int, missingNames: [String])
    private let applicationLauncher: any ExternalApplicationLaunching
    private let summary = NSTextField(labelWithString: "")

    private let cloneButton = NSButton()
    private let trashButton = NSButton()
    private var preview: Task<APFSClonePlan, Error>?

    static func open(_ result: UtilityDuplicateResult, trashURLs: @escaping ([URL], @escaping () -> Void) -> Void,
                     enqueueClones: @escaping EnqueueAPFSClones,
                     applicationLauncher: any ExternalApplicationLaunching,
                     selectURLsInPane: @escaping ([URL]) -> (selectedCount: Int, missingNames: [String])) {
        let controller = UtilityDuplicateResultsWindowController(result: result, trashURLs: trashURLs, enqueueClones: enqueueClones,
                                                                  applicationLauncher: applicationLauncher,
                                                                  selectURLsInPane: selectURLsInPane)
        retainedControllers.append(controller)
        controller.showWindow(nil)
    }
    func windowWillClose(_ notification: Notification) {
        preview?.cancel()
        Self.retainedControllers.removeAll { $0 === self }
    }
    init(result: UtilityDuplicateResult, trashURLs: @escaping ([URL], @escaping () -> Void) -> Void,
         enqueueClones: @escaping EnqueueAPFSClones,
         applicationLauncher: any ExternalApplicationLaunching,
         selectURLsInPane: @escaping ([URL]) -> (selectedCount: Int, missingNames: [String])) {
        self.result = result
        self.trashURLs = trashURLs
        self.enqueueClones = enqueueClones
        self.applicationLauncher = applicationLauncher
        self.selectURLsInPane = selectURLsInPane
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 560), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = String(localized: "Duplicate Files", comment: "Duplicate file results window title.")
        super.init(window: window)
        window.delegate = self
        configure()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    private func configure() {
        guard let window else { return }
        let root = NSStackView(); root.orientation = .vertical; root.spacing = 8; root.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        let reveal = NSButton(title: String(localized: "Reveal Selected", comment: "Reveal selected duplicate files in the file manager."), target: self, action: #selector(revealSelected(_:))); reveal.bezelStyle = .rounded
        reveal.setAccessibilityLabel(reveal.title)
        let select = NSButton(title: String(localized: "Select in Pane", comment: "Select duplicate files in the active pane."), target: self, action: #selector(selectInPane(_:))); select.bezelStyle = .rounded
        select.setAccessibilityLabel(select.title)
        select.setAccessibilityIdentifier("utility-duplicate-select-in-pane")
        let trash = trashButton
        trash.title = String(localized: "Move to Trash…")
        trash.target = self
        trash.action = #selector(moveToTrash(_:))
        trash.bezelStyle = .rounded
        trash.setAccessibilityIdentifier("utility-duplicate-trash")
        cloneButton.title = String(localized: "Deduplicate via APFS Clone")
        cloneButton.target = self
        cloneButton.action = #selector(deduplicate(_:))
        cloneButton.bezelStyle = .rounded
        cloneButton.setAccessibilityIdentifier("utility-duplicate-clone")
        cloneButton.setAccessibilityLabel(cloneButton.title)
        cloneButton.toolTip = String(localized: "Select a group or at least two files from the same group on a local APFS volume.")
        trash.setAccessibilityLabel(trash.title)
        summary.setAccessibilityLabel(String(localized: "Duplicate search summary", comment: "Accessibility label for duplicate search group and wasted-space summary."))
        let toolbar = NSStackView(views: [reveal, select, cloneButton, trash])
        toolbar.orientation = .horizontal
        window.contentMinSize = NSSize(width: max(750, toolbar.fittingSize.width + 24), height: 260)
        summary.setAccessibilityIdentifier("utility-duplicate-summary")
        summary.lineBreakMode = .byTruncatingTail
        for (identifier, title, width) in [("group", String(localized: "Group / Duplicate data", comment: "Duplicate results table column for group and wasted space."), 170.0), ("name", String(localized: "Name", comment: "Duplicate results table column for item name."), 180.0), ("size", String(localized: "Size", comment: "Duplicate results table column for item size."), 100.0), ("path", String(localized: "Location", comment: "Duplicate results table column for item location."), 330.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier)); column.title = title; column.width = CGFloat(width); table.addTableColumn(column)
        }
        table.delegate = self; table.dataSource = self; table.allowsMultipleSelection = true
        table.setAccessibilityIdentifier("utility-duplicate-results-table")
        table.setAccessibilityLabel(String(localized: "Duplicate search results", comment: "Accessibility label for the duplicate files outline table."))
        let scroll = NSScrollView(); scroll.documentView = table; scroll.hasVerticalScroller = true
        root.addArrangedSubview(summary); root.addArrangedSubview(toolbar); root.addArrangedSubview(scroll); window.contentView = root; window.center()
        window.initialFirstResponder = table
        table.nextKeyView = reveal
        reveal.nextKeyView = select
        select.nextKeyView = cloneButton
        cloneButton.nextKeyView = trash
        trash.nextKeyView = table
        if !result.inaccessible.isEmpty { summary.toolTip = String(localized: "Inaccessible: \(result.inaccessible.joined(separator: "\n"))", comment: "Tooltip listing inaccessible duplicate-search paths.") }
        reload()
    }
    private func reload() {
        groupItems = result.groups.indices.map { Item(groupIndex: $0) }
        let wasted = result.groups.reduce(UInt64(0)) { $0 + $1.wastedBytes }
        summary.stringValue = String.localizedStringWithFormat(
            String(localized: "%1$lld duplicate group(s) · %2$lld duplicate bytes · %3$lld files scanned", comment: "Duplicate search summary with group, wasted-byte and scanned-file counts."),
            Int64(result.groups.count), Int64(clamping: wasted), Int64(result.scannedFiles)
        )
        table.reloadData()
        for item in groupItems { table.expandItem(item, expandChildren: true) }
    }
    private func selectedURLs() -> [URL] {
        var selected = Set<URL>()
        for row in table.selectedRowIndexes {
            guard let item = table.item(atRow: row) as? Item else { continue }
            if let fileIndex = item.fileIndex {
                selected.insert(result.groups[item.groupIndex].files[fileIndex].url)
            } else {
                result.groups[item.groupIndex].files.forEach { selected.insert($0.url) }
            }
        }
        return Array(selected)
    }
    @objc private func selectInPane(_ sender: Any?) {
        let urls = selectedURLs()
        guard !urls.isEmpty else { return }
        let result = selectURLsInPane(urls)
        summary.stringValue = String(localized: "Selected \(result.selectedCount) in active pane · \(result.missingNames.count) unavailable", comment: "Selected duplicate count and unavailable duplicate count in the active pane.")
        summary.toolTip = result.missingNames.isEmpty ? nil : String(localized: "Not in the active pane: \(result.missingNames.joined(separator: "\n"))", comment: "Tooltip listing duplicate paths missing from the active pane.")
    }
    private func setBusy(_ busy: Bool) {
        cloneButton.isEnabled = !busy
        trashButton.isEnabled = !busy
        table.isEnabled = !busy
    }

    @objc private func deduplicate(_ sender: Any?) {
        let selection = Set(selectedURLs())
        guard selection.count >= 2 else {
            summary.stringValue = cloneButton.toolTip ?? ""
            return
        }
        let groups = result.groups
        summary.setAccessibilityIdentifier("utility-duplicate-summary")
        setBusy(true)
        summary.stringValue = String(localized: "Checking APFS files…")
        let recoveryMessage = String(localized: "Check the item at the recovery path for changes before removing it.")
        let task = Task.detached(priority: .userInitiated) {
            try APFSClonePlan(groups: groups, selected: selection, recoveryMessage: recoveryMessage)
        }
        preview = task
        Task { [weak self] in
            let plan = try? await task.value
            guard let self, !task.isCancelled, let window = self.window else { return }
            self.preview = nil
            guard let plan, !plan.pairs.isEmpty else {
                self.setBusy(false)
                self.summary.stringValue = String(localized: "No eligible copies. Select matching, unchanged files on the same local APFS volume. Shared and protected files are skipped.")
                self.summary.toolTip = self.summary.stringValue
                return
            }
            self.confirm(plan, in: window)
        }
    }

    private func confirm(_ plan: APFSClonePlan, in window: NSWindow) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = cloneButton.title
        let amount = ByteCountFormatter.string(fromByteCount: Int64(clamping: plan.estimatedBytes), countStyle: .file)
        alert.informativeText = String.localizedStringWithFormat(
            String(localized: "Files to replace: %1$lld · Estimated savings after emptying Trash: %2$@"), Int64(plan.pairs.count), amount
        ) + "\n\n" + String(localized: "Close editors first. Each file on the left stays in place. Its clone replaces the file on the right. You can edit both independently. The replaced file moves to a WS Commander folder in Trash. If Trash is unavailable, the operation stops for that pair. Check for late edits there before emptying Trash.")
        let list = NSTextView()
        list.isEditable = false
        list.isRichText = false
        list.string = plan.pairs.map { "\($0.keeper.url.path) → \($0.target.url.path)" }.joined(separator: "\n")
        list.setAccessibilityLabel(cloneButton.title)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 480, height: 120))
        scroll.hasVerticalScroller = true
        list.frame = scroll.contentView.bounds
        list.autoresizingMask = [.width]
        list.isVerticallyResizable = true
        list.textContainer?.widthTracksTextView = true
        scroll.documentView = list
        alert.accessoryView = scroll
        alert.addButton(withTitle: String(localized: "Cancel"))
        let confirm = alert.addButton(withTitle: cloneButton.title)
        confirm.setAccessibilityIdentifier("utility-duplicate-clone-confirm")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            guard response == .alertSecondButtonReturn else {
                self.setBusy(false)
                self.reload()
                return
            }
            self.summary.stringValue = String(localized: "Deduplicating…")
            self.enqueueClones(plan) { [weak self] report in self?.finished(plan, report: report) }
        }
    }

    private func finished(_ plan: APFSClonePlan, report: FileOperationReport) {
        setBusy(false)
        let completed = zip(plan.pairs, report.items).compactMap { pair, item in item.outcome == .completed ? pair : nil }
        let saved = completed.reduce(UInt64(0)) { $0 + $1.estimatedBytes }
        let amount = ByteCountFormatter.string(fromByteCount: Int64(clamping: saved), countStyle: .file)
        summary.stringValue = String.localizedStringWithFormat(
            String(localized: "Cloned: %1$lld · Not completed: %2$lld · Estimated savings after emptying Trash: %3$@"),
            Int64(completed.count), Int64(plan.pairs.count - completed.count), amount
        )
        summary.toolTip = summary.stringValue
        summary.setAccessibilityIdentifier("utility-duplicate-clone-result")
        NSAccessibility.post(element: summary, notification: .valueChanged)
    }

    @objc private func moveToTrash(_ sender: Any?) {
        let urls = selectedURLs()
        guard !urls.isEmpty, let window else { return }
        let confirmation = NSAlert(); confirmation.alertStyle = .warning
        confirmation.messageText = String(localized: "Move \(urls.count) duplicate file(s) to the Trash?", comment: "Confirmation before moving selected duplicate files to the Trash.")
        confirmation.informativeText = String(localized: "Files can be restored from the Trash until it is emptied.", comment: "Information about restoring files from the Trash.")
        let moveButton = confirmation.addButton(withTitle: String(localized: "Move to Trash", comment: "Confirm moving selected duplicate files to the Trash.")); moveButton.setAccessibilityIdentifier("utility-duplicate-trash-confirm")
        confirmation.addButton(withTitle: String(localized: "Cancel", comment: "Cancel moving duplicate files to the Trash."))
        confirmation.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            self.trashURLs(urls) { [weak self] in self?.refreshAfterTrash(urls) }
        }
    }
    private func refreshAfterTrash(_ urls: [URL]) {
        let paths = Set(urls.map { $0.standardizedFileURL.path })
        let groups = result.groups.compactMap { group -> DuplicateGroup? in
            let remaining = group.files.filter { !paths.contains($0.url.standardizedFileURL.path) || FileManager.default.fileExists(atPath: $0.url.path) }
            guard remaining.count > 1 else { return nil }
            let wastedBytes = (remaining.first?.size ?? 0) * UInt64(remaining.count - 1)
            return DuplicateGroup(files: remaining, wastedBytes: wastedBytes)
        }
        result = UtilityDuplicateResult(groups: groups, scannedFiles: result.scannedFiles, inaccessible: result.inaccessible)
        reload()
    }
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let item = item as? Item else { return groupItems.count }
        return item.fileIndex == nil ? result.groups[item.groupIndex].files.count : 0
    }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let item = item as? Item else { return groupItems[index] }
        return Item(groupIndex: item.groupIndex, fileIndex: index)
    }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let item = item as? Item else { return false }
        return item.fileIndex == nil
    }
    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let item = item as? Item, let identifier = tableColumn?.identifier.rawValue else { return nil }
        let value: String
        if let fileIndex = item.fileIndex {
            let file = result.groups[item.groupIndex].files[fileIndex]
            switch identifier {
            case "name": value = file.name
            case "size": value = ByteCountFormatter.string(fromByteCount: Int64(clamping: file.size), countStyle: .file)
            case "path": value = file.url.deletingLastPathComponent().path
            default: value = ""
            }
        } else {
            let group = result.groups[item.groupIndex]
            switch identifier {
            case "group": value = String.localizedStringWithFormat(
                String(localized: "Group %1$lld · %2$@ duplicated", comment: "Duplicate group row and wasted-space amount."),
                Int64(item.groupIndex + 1), ByteCountFormatter.string(fromByteCount: Int64(clamping: group.wastedBytes), countStyle: .file)
            )
            case "name": value = String.localizedStringWithFormat(
                String(localized: "%1$lld duplicate copies", comment: "Number of identical copies within a duplicate group."),
                Int64(group.files.count)
            )
            default: value = ""
            }
        }
        let label = NSTextField(labelWithString: value)
        label.setAccessibilityLabel(value)
        if item.fileIndex == nil { label.font = .boldSystemFont(ofSize: NSFont.systemFontSize) }
        guard !value.isEmpty else { return nil }
        return label
    }
    @objc private func revealSelected(_ sender: Any?) {
        let urls = selectedURLs()
        guard !urls.isEmpty else { return }
        applicationLauncher.revealInFinder(urls)
    }
}
@MainActor
final class UtilityChecksumResultsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    private static var retainedControllers: [UtilityChecksumResultsWindowController] = []
    private enum Row { case entry(ChecksumEntryResult); case malformed(Int) }
    private let rows: [Row]
    private let table = NSTableView()

    static func open(_ verification: ChecksumVerification) {
        let controller = UtilityChecksumResultsWindowController(verification)
        retainedControllers.append(controller); controller.showWindow(nil)
    }
    func windowWillClose(_ notification: Notification) { Self.retainedControllers.removeAll { $0 === self } }
    init(_ verification: ChecksumVerification) {
        rows = verification.entries.map(Row.entry) + verification.malformedLines.map(Row.malformed)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 460), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = String(localized: "Verify Checksums", comment: "Checksum verification results window title.")
        super.init(window: window); window.delegate = self
        let root = NSStackView(); root.orientation = .vertical; root.spacing = 8; root.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        let summary = NSTextField(labelWithString: String(localized: "OK: \(verification.entries.filter { $0.status == .ok }.count) · mismatches: \(verification.entries.filter { $0.status == .mismatch }.count) · missing: \(verification.entries.filter { $0.status == .missing }.count) · unreadable: \(verification.entries.filter { $0.status == .unreadable }.count) · malformed: \(verification.malformedLines.count)", comment: "Summary counts for each checksum verification result."))
        summary.setAccessibilityLabel(String(localized: "Checksum verification summary", comment: "Accessibility label for checksum verification result counts."))
        for (identifier, title, width) in [("name", String(localized: "File / Line", comment: "Checksum verification table column for file or line."), 470.0), ("status", String(localized: "Result", comment: "Checksum verification table result column."), 180.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier)); column.title = title; column.width = CGFloat(width); table.addTableColumn(column)
        }
        table.dataSource = self; table.delegate = self
        table.setAccessibilityIdentifier("utility-checksum-results-table")
        table.setAccessibilityLabel(String(localized: "Checksum verification results", comment: "Accessibility label for checksum verification table."))
        let scroll = NSScrollView(); scroll.documentView = table; scroll.hasVerticalScroller = true
        root.addArrangedSubview(summary); root.addArrangedSubview(scroll); window.contentView = root; window.center()
        window.initialFirstResponder = table
        table.nextKeyView = table
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row), let column = tableColumn?.identifier.rawValue else { return nil }
        let name: String; let status: String; let color: NSColor
        switch rows[row] {
        case .entry(let entry):
            name = entry.name
            switch entry.status {
            case .ok: status = String(localized: "OK", comment: "Checksum verification result when a file matches its digest."); color = .systemGreen
            case .mismatch: status = String(localized: "Mismatch", comment: "Checksum verification result when a file digest differs."); color = .systemRed
            case .missing: status = String(localized: "Missing", comment: "Checksum verification result when a file is missing."); color = .systemOrange
            case .unreadable: status = String(localized: "Unreadable", comment: "Checksum verification result when a file cannot be read."); color = .systemRed
            }
        case .malformed(let line):
            name = String.localizedStringWithFormat(
                String(localized: "Line %1$lld", comment: "Malformed checksum manifest line number."), Int64(line)
            )
            status = String(localized: "Malformed", comment: "Checksum verification result for an invalid manifest line."); color = .systemOrange
        }
        let label = NSTextField(labelWithString: column == "name" ? name : status)
        label.setAccessibilityLabel(column == "name" ? String(localized: "File or line: \(name)", comment: "Checksum result row file or line label.") : String(localized: "Result: \(status)", comment: "Checksum result row status label."))
        if column == "status" { label.textColor = color }
        return label
    }
}
