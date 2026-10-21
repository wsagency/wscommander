import AppKit
import WscommanderCore
import UniformTypeIdentifiers

@MainActor
final class CommanderUtilityMenus: NSObject {
    private let activePane: () -> PaneViewController
    private let otherPane: () -> PaneViewController
    private let leftPane: () -> PaneViewController
    private let rightPane: () -> PaneViewController
    private let trashURLs: ([URL], @escaping () -> Void) -> Void
    private let applicationLauncher: any ExternalApplicationLaunching
    private init(activePane: @escaping () -> PaneViewController, otherPane: @escaping () -> PaneViewController,
                 leftPane: @escaping () -> PaneViewController, rightPane: @escaping () -> PaneViewController,
                 trashURLs: @escaping ([URL], @escaping () -> Void) -> Void,
                 applicationLauncher: any ExternalApplicationLaunching) {
        self.activePane = activePane
        self.otherPane = otherPane
        self.leftPane = leftPane
        self.rightPane = rightPane
        self.trashURLs = trashURLs
        self.applicationLauncher = applicationLauncher
    }

    static func registerCommands(on dispatcher: CommandDispatcher,
                                 activePane: @escaping () -> PaneViewController,
                                 otherPane: @escaping () -> PaneViewController,
                                 leftPane: @escaping () -> PaneViewController,
                                 rightPane: @escaping () -> PaneViewController,
                                 trashURLs: @escaping ([URL], @escaping () -> Void) -> Void,
                                 applicationLauncher: any ExternalApplicationLaunching) -> CommanderUtilityMenus {
        let controller = CommanderUtilityMenus(activePane: activePane, otherPane: otherPane,
                                               leftPane: leftPane, rightPane: rightPane, trashURLs: trashURLs,
                                               applicationLauncher: applicationLauncher)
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
    private func showError(_ error: Error) { alert("Operation Failed", error.localizedDescription) }
    private func alert(_ title: String, _ message: String) {
        let alert = NSAlert(); alert.messageText = title; alert.informativeText = message; alert.alertStyle = .informational
        let button = alert.addButton(withTitle: "OK"); button.setAccessibilityIdentifier("utility-alert-ok")
        alert.runModal()
    }
    private func prompt(_ title: String, message: String, value: String = "") -> String? {
        let alert = NSAlert(); alert.messageText = title; alert.informativeText = message; alert.alertStyle = .informational
        let field = NSTextField(string: value); field.frame = NSRect(x: 0, y: 0, width: 320, height: 24)
        field.setAccessibilityIdentifier("utility-prompt-field"); alert.accessoryView = field
        let accept = alert.addButton(withTitle: "OK"); accept.setAccessibilityIdentifier("utility-prompt-accept")
        let cancel = alert.addButton(withTitle: "Cancel"); cancel.setAccessibilityIdentifier("utility-prompt-cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }; return field.stringValue
    }
    private func chooseSyncDirection() -> SyncDirection? {
        let alert = NSAlert(); alert.messageText = "Synchronize Directories"; alert.informativeText = "Choose the direction for planned operations."
        let leftToRight = alert.addButton(withTitle: "Left to Right"); leftToRight.setAccessibilityIdentifier("utility-sync-direction-left")
        let rightToLeft = alert.addButton(withTitle: "Right to Left"); rightToLeft.setAccessibilityIdentifier("utility-sync-direction-right")
        let both = alert.addButton(withTitle: "Both"); both.setAccessibilityIdentifier("utility-sync-direction-both")
        alert.addButton(withTitle: "Cancel")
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
            completion(.failure(NSError(domain: "CommanderUtilityMenus", code: 1, userInfo: [NSLocalizedDescriptionKey: "The file manager window is not available."])))
            return
        }
        let progress = NSProgressIndicator(); progress.style = .bar; progress.isIndeterminate = true; progress.startAnimation(nil)
        let alert = NSAlert(); alert.messageText = title; alert.informativeText = "Working…"; alert.accessoryView = progress
        let cancelButton = alert.addButton(withTitle: "Cancel"); cancelButton.setAccessibilityIdentifier("utility-work-cancel")
        let closeButton = alert.addButton(withTitle: "Close"); closeButton.setAccessibilityIdentifier("utility-work-close")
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
        case .success(let text): alert("Complete", text)
        case .failure(let error) where error is CancellationError: alert("Cancelled", "The operation was cancelled.")
        case .failure(let error): showError(error)
        }
    }
    @objc private func splitFile(_ sender: Any?) {
        guard let file = files.first ?? chooseFile("Choose a file to split") else { return }
        let choice = prompt("Split File", message: "Part size: 1.44 MB, 100 MB, 650 MB, 4 GB, or a custom byte count.", value: "100 MB")?.lowercased()
        guard let choice else { return }
        let size: UInt64
        switch choice {
        case "1.44 mb": size = 1_474_560
        case "100 mb": size = 100 * 1_024 * 1_024
        case "650 mb": size = 650 * 1_024 * 1_024
        case "4 gb": size = 4 * 1_024 * 1_024 * 1_024
        default: guard let custom = UInt64(choice), custom > 0 else { alert("Split File", "Enter a listed preset or a positive byte count."); return }; size = custom
        }
        guard let destination = localDirectory(for: otherPane()) else { return }
        run("Splitting File") { _ = try FileUtilities.split(file, partSize: size, to: destination); return "Split \(file.lastPathComponent) into \(destination.path)." } completion: { [weak self] in self?.completed($0) }
    }

    @objc private func combineFiles(_ sender: Any?) {
        guard let part = files.first(where: { $0.path.hasSuffix(".001") || $0.path.hasSuffix(".crc") }) ?? chooseFile("Choose .001 or .crc file") else { return }
        guard let directory = localDirectory(for: otherPane()),
              let name = prompt("Combine Files", message: "Output filename in the other pane.", value: part.deletingPathExtension().lastPathComponent) else { return }
        let output = directory.appendingPathComponent(name)
        let firstPart = part.pathExtension.lowercased() == "crc" ? part.deletingPathExtension().appendingPathExtension("001") : part
        run("Combining File") { _ = try FileUtilities.combine(firstPart: firstPart, to: output); return "Combined file written to \(output.path)." } completion: { [weak self] in self?.completed($0) }
    }

    @objc private func createChecksums(_ sender: Any?) {
        let selected = files
        guard !selected.isEmpty else { alert("Create Checksum Files", "Select one or more local files."); return }
        guard let directory = localDirectory else { return }
        guard let algorithmName = prompt("Create Checksum Files", message: "Algorithm: crc32 (SFV), md5, sha1, sha256, sha384, or sha512.", value: "sha256"), let algorithm = Self.algorithm(algorithmName) else { return }
        let mode = prompt("Checksum Output", message: "Choose combined or per-file output.", value: "combined")?.lowercased()
        guard let mode, mode == "combined" || mode == "per-file" else { return }
        let base = directory
        if mode == "combined" {
            let outputExtension = algorithm == .crc32 ? "sfv" : algorithm.rawValue
            guard let name = prompt("Checksum Output", message: "Output filename.", value: "checksums.\(outputExtension)") else { return }
            let output = directory.appendingPathComponent(name)
            run("Creating Checksums") { try FileChecksums.write(selected, algorithm: algorithm, to: output, relativeTo: base); return "Created \(output.path)." } completion: { [weak self] in self?.completed($0) }
        } else {
            run("Creating Checksums") {
                for file in selected {
                    let outputExtension = algorithm == .crc32 ? "sfv" : algorithm.rawValue
                    let output = directory.appendingPathComponent(file.lastPathComponent + ".\(outputExtension)")
                    try FileChecksums.write([file], algorithm: algorithm, to: output, relativeTo: base)
                }
                return "Created \(selected.count) checksum files in \(directory.path)."
            } completion: { [weak self] in self?.completed($0) }
        }
    }
    @objc private func verifyChecksums(_ sender: Any?) {
        guard let file = files.first ?? chooseFile("Choose checksum file") else { return }
        run("Verifying Checksums") { try FileChecksums.verify(file) } completion: { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let verification): UtilityChecksumResultsWindowController.open(verification)
            case .failure(let error): self.showError(error)
            }
        }
    }
    private static func algorithm(_ value: String) -> ChecksumAlgorithm? {
        switch value.lowercased() { case "crc32", "crc-32", "sfv": return .crc32; case "md5": return .md5; case "sha1", "sha-1": return .sha1; case "sha256", "sha-256": return .sha256; case "sha384", "sha-384": return .sha384; case "sha512", "sha-512": return .sha512; default: return nil }
    }

    @objc private func compareFiles(_ sender: Any?) {
        let selected = files
        let pair: [URL]
        if selected.count >= 2 { pair = Array(selected.prefix(2)) }
        else {
            let left = selected.first ?? chooseFile("Choose left file")
            guard let left, let directory = localDirectory(for: otherPane()),
                  let right = chooseFile("Choose right file", directory: directory) else { return }
            pair = [left, right]
        }
        run("Comparing Files") {
            do { return UtilityComparison.text(try FileComparison.text(pair[0], pair[1])) }
            catch FileComparisonError.invalidText { return UtilityComparison.binary(try FileComparison.binary(pair[0], pair[1])) }
        } completion: { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error): self.showError(error)
            case .success(.binary(let value)):
                self.alert("Compare by Content", value.identical ? "Files are identical (\(value.leftSize) bytes)." : "First difference at byte \(value.firstDifference ?? 0); sizes \(value.leftSize) and \(value.rightSize) bytes.")
            case .success(.text(let lines)):
                UtilityTextDiffWindowController.open(left: pair[0], right: pair[1], lines: lines)
            }
        }
    }
    @objc private func synchronize(_ sender: Any?) {
        guard let left = localDirectory(for: leftPane()), let right = localDirectory(for: rightPane()) else { return }
        guard let recursiveText = prompt("Synchronize Directories", message: "Recursive comparison? Type yes or no.", value: "yes")?.lowercased(), recursiveText == "yes" || recursiveText == "no" else { return }
        guard let compareText = prompt("Synchronize Directories", message: "Compare file contents? Type yes or no.", value: "no")?.lowercased(), compareText == "yes" || compareText == "no" else { return }
        let recursive = recursiveText == "yes"; let compareContent = compareText == "yes"
        guard let toleranceText = prompt("Synchronize Directories", message: "Date tolerance in seconds.", value: "0"), let tolerance = TimeInterval(toleranceText) else { return }
        guard let patternText = prompt("Synchronize Directories", message: "Include pattern (blank includes all).", value: "") else { return }
        let pattern = patternText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let direction = chooseSyncDirection() else { return }
        run("Comparing Directories") {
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
                    self.run("Synchronizing Directories") {
                        let report = await DirectorySync().execute(plan)
                        let failures = report.outcomes.compactMap { item -> String? in
                            if case .failed(let message) = item.outcome { return "\(item.relativePath): \(message)" }
                            if case .skipped = item.outcome { return "\(item.relativePath): skipped" }
                            return nil
                        }
                        return "Completed \(report.outcomes.count) operations\(report.wasCancelled ? " (cancelled)" : "")." + (failures.isEmpty ? "" : "\n\n" + failures.joined(separator: "\n"))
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
        guard let sameNameAnswer = prompt("Find Duplicate Files", message: "Require the same filename? Type yes or no.", value: "no")?.lowercased() else { return }
        guard let minimumText = prompt("Find Duplicate Files", message: "Minimum file size in bytes (0 includes empty files).", value: "1"), let minimumSize = UInt64(minimumText) else { return }
        run("Finding Duplicate Files") {
            let result = try DuplicateFinder.find(in: roots, options: DuplicateFinderOptions(requireSameName: sameNameAnswer == "yes", includeEmptyFiles: minimumSize == 0))
            return UtilityDuplicateResult(groups: result.groups.filter { $0.files.allSatisfy { $0.size >= minimumSize } }, scannedFiles: result.scannedFiles, inaccessible: result.inaccessibleDirectories.map(\.path))
        } completion: { [weak self] response in
            guard let self else { return }
            switch response {
            case .failure(let error): self.showError(error)
            case .success(let result):
                UtilityDuplicateResultsWindowController.open(result, trashURLs: self.trashURLs,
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

    @objc private func changeAttributes(_ sender: Any?) {
        let selected = files; guard !selected.isEmpty else { alert("Change Attributes", "Select one or more files."); return }
        let alert = NSAlert(); alert.messageText = "Change Attributes"; alert.informativeText = "Choose Set, Clear, or Unchanged for each value."
        let stack = NSStackView(); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 5
        func triState(_ title: String) -> NSButton {
            let checkbox = NSButton(checkboxWithTitle: title, target: nil, action: nil)
            checkbox.allowsMixedState = true; checkbox.state = .mixed
            stack.addArrangedSubview(checkbox); return checkbox
        }
        let bits: [(UInt16, String)] = [(0o400, "Owner read"), (0o200, "Owner write"), (0o100, "Owner execute"), (0o040, "Group read"), (0o020, "Group write"), (0o010, "Group execute"), (0o004, "Other read"), (0o002, "Other write"), (0o001, "Other execute")]
        let permissionControls = bits.map { ($0.0, triState($0.1)) }
        let hidden = triState("Hidden"); hidden.setAccessibilityIdentifier("utility-attribute-hidden")
        let locked = triState("Locked")
        let recursive = NSButton(checkboxWithTitle: "Apply recursively", target: nil, action: nil); stack.addArrangedSubview(recursive)
        let modified = NSTextField(string: ""); modified.placeholderString = "Modification date (ISO 8601; blank = unchanged)"
        let created = NSTextField(string: ""); created.placeholderString = "Creation date (ISO 8601; blank = unchanged)"
        modified.identifier = NSUserInterfaceItemIdentifier("attribute-modified-date"); created.identifier = NSUserInterfaceItemIdentifier("attribute-created-date")
        let now = NSButton(title: "Set both dates to now", target: self, action: #selector(setAttributeDatesNow(_:)))
        stack.addArrangedSubview(modified); stack.addArrangedSubview(created); stack.addArrangedSubview(now)
        let tags = NSTextField(string: ""); tags.placeholderString = "Finder tags, comma separated"
        let tagMode = NSPopUpButton(); tagMode.addItems(withTitles: ["Leave tags", "Add tags", "Remove tags"])
        stack.addArrangedSubview(tagMode); stack.addArrangedSubview(tags)
        alert.accessoryView = stack
        let apply = alert.addButton(withTitle: "Apply"); apply.setAccessibilityIdentifier("utility-attribute-apply")
        alert.addButton(withTitle: "Cancel")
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
            self.alert("Change Attributes", "Dates must use ISO 8601, for example 2026-10-20T12:00:00Z."); return
        }
        let tagValues = tags.stringValue.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let tagChange: FinderTagChange?
        if tagMode.indexOfSelectedItem == 1 { tagChange = .add(tagValues) }
        else if tagMode.indexOfSelectedItem == 2 { tagChange = .remove(tagValues) }
        else { tagChange = nil }
        let changes = FileAttributeChanges(permissions: permissionChange, modificationDate: date(modified), creationDate: date(created), hidden: boolChange(hidden), locked: boolChange(locked), tags: tagChange)
        let applyRecursively = recursive.state == .on
        run("Changing Attributes") {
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
        guard let source = files.first ?? chooseFile("Choose link target"), let name = prompt(hard ? "Create Hard Link" : "Create Symbolic Link", message: hard ? "Link name in the other pane." : "Link name in the other pane.", value: source.lastPathComponent) else { return }
        guard let destination = localDirectory(for: otherPane()) else { return }
        if hard {
            run("Creating Hard Link") { try LinkCreation.hardLink(to: source, named: name, in: destination).path } completion: { [weak self] in self?.completed($0) }
        } else {
            guard let styleText = prompt("Symbolic Link Target", message: "Type relative or absolute.", value: "relative")?.lowercased(), styleText == "relative" || styleText == "absolute" else { return }
            let style: SymbolicLinkTargetStyle = styleText == "absolute" ? .absolute : .relative
            run("Creating Symbolic Link") { try LinkCreation.symbolicLink(to: source, named: name, in: destination, targetStyle: style).path } completion: { [weak self] in self?.completed($0) }
        }
    }
    @objc private func encodeFile(_ sender: Any?) { encode(decode: false) }
    @objc private func decodeFile(_ sender: Any?) { encode(decode: true) }
    private func encode(decode: Bool) {
        guard let source = files.first ?? chooseFile(decode ? "Choose encoded file" : "Choose file to encode") else { return }
        guard let outputDirectory = localDirectory(for: otherPane()) else { return }
        guard let format = prompt(decode ? "Decode File" : "Encode File", message: "Format: base64 or uue.", value: "base64")?.lowercased(), format == "base64" || format == "uue" else { return }
        let fallbackName = source.lastPathComponent + (decode ? ".decoded" : (format == "uue" ? ".uue" : ".base64"))
        guard let outputName = prompt(decode ? "Decode File" : "Encode File", message: "Output filename in the other pane.", value: fallbackName) else { return }
        let destination = outputDirectory.appendingPathComponent(outputName)
        run(decode ? "Decoding File" : "Encoding File") {
            if format == "uue" {
                if decode { try FileEncoding.decodeUU(from: source, to: destination) }
                else { try FileEncoding.encodeUU(from: source, to: destination, filename: source.lastPathComponent) }
            } else if decode {
                try FileEncoding.decodeBase64(from: source, to: destination)
            } else {
                try FileEncoding.encodeBase64(from: source, to: destination)
            }
            return "Wrote \(destination.path)."
        } completion: { [weak self] in self?.completed($0) }
    }

    @objc private func copyNames(_ sender: Any?) { copy(style: .namesOnly) }
    @objc private func copyPaths(_ sender: Any?) { copy(style: .fullPaths) }
    @objc private func copyDetails(_ sender: Any?) { copy(style: .detailed) }
    private func copy(style: ListingExportStyle) {
        let selected = selectedFileEntries
        guard !selected.isEmpty else { alert("Copy Selection", "Select one or more local items."); return }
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
        guard !selected.isEmpty else { alert("Save Selection", "Select one or more local items."); return }
        guard let value = prompt("Save Selection", message: "Enter a selection filename in the current pane, or an absolute path.", value: "selection.txt"),
              let url = selectionURL(value) else { return }
        run("Saving Selection") {
            try ListingExport.saveSelection(selected, to: url)
            return url.path
        } completion: { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let path): alert("Selection Saved", path)
            case .failure(let error): showError(error)
            }
        }
    }
    @objc private func loadSelection(_ sender: Any?) {
        guard let directory = localDirectory,
              let value = prompt("Load Selection", message: "Enter a saved selection filename in the current pane, or an absolute path."),
              let url = selectionURL(value) else { return }
        run("Loading Selection") {
            try ListingExport.restoreSelection(from: url, availableEntries: readCurrentDirectoryEntries(at: directory))
        } completion: { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let selection): applySelection(selection, title: "Load Selection")
            case .failure(let error): showError(error)
            }
        }
    }
    @objc private func restoreSelection(_ sender: Any?) {
        guard let directory = localDirectory else { return }
        guard let text = NSPasteboard.general.string(forType: .string) else {
            alert("Restore Selection", "Clipboard does not contain text.")
            return
        }
        run("Restoring Selection") {
            ListingExport.restoreSelection(fromText: text, availableEntries: try readCurrentDirectoryEntries(at: directory))
        } completion: { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let selection): applySelection(selection, title: "Restore Selection")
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
private struct UtilitySyncPreview: Sendable {
    let comparisons: [SyncComparison]
    let plan: SyncPlan
    let inaccessible: [String]
}
@MainActor
private final class UtilitySyncResultsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    private static var retainedControllers: [UtilitySyncResultsWindowController] = []
    private let preview: UtilitySyncPreview
    private let onExecute: ([SyncComparison]) -> Void
    private let table = NSTableView()
    private var filters: [String: NSButton] = [:]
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
        window.title = "Synchronize Directories"
        super.init(window: window); window.delegate = self
        configure()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    private func configure() {
        guard let window else { return }
        let root = NSStackView(); root.orientation = .vertical; root.spacing = 8; root.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        let summary = NSTextField(labelWithString: "\(preview.plan.actions.count) proposed actions · \(preview.comparisons.count) comparisons · \(preview.inaccessible.count) inaccessible")
        let filtersRow = NSStackView(); filtersRow.orientation = .horizontal; filtersRow.spacing = 10
        for category in ["Equal", "Different", "Left only", "Right only"] {
            let control = NSButton(checkboxWithTitle: category, target: self, action: #selector(filterChanged(_:)))
            control.state = .on; filters[category] = control; filtersRow.addArrangedSubview(control)
        }
        for (identifier, title, width) in [("selected", "Run", 45.0), ("category", "Difference", 160.0), ("path", "Relative Path", 650.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier)); column.title = title; column.width = CGFloat(width); table.addTableColumn(column)
        }
        table.dataSource = self; table.delegate = self; table.setAccessibilityIdentifier("utility-sync-results-table")
        let scroll = NSScrollView(); scroll.documentView = table; scroll.hasVerticalScroller = true
        let buttons = NSStackView(); buttons.orientation = .horizontal; buttons.spacing = 8
        let executeButton = button("Synchronize", #selector(execute(_:))); executeButton.setAccessibilityIdentifier("utility-sync-execute")
        buttons.addArrangedSubview(executeButton)
        buttons.addArrangedSubview(button("Cancel", #selector(cancel(_:))))
        root.addArrangedSubview(summary); root.addArrangedSubview(filtersRow); root.addArrangedSubview(scroll); root.addArrangedSubview(buttons)
        window.contentView = root; window.center(); reloadVisibleRows()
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
    }
    func numberOfRows(in tableView: NSTableView) -> Int { visibleRows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard visibleRows.indices.contains(row), let column = tableColumn?.identifier.rawValue else { return nil }
        let index = visibleRows[row]; let item = preview.comparisons[index]
        if column == "selected" {
            let check = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleRow(_:))); check.tag = index; check.state = selectedRows.contains(index) ? .on : .off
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
            label = NSTextField(labelWithString: "\(symbol) \(categoryName)")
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
private final class UtilityTextDiffWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    private static var retainedControllers: [UtilityTextDiffWindowController] = []
    private let left: URL
    private let right: URL
    private let table = NSTableView()
    private let ignoreCase = NSButton(checkboxWithTitle: "Ignore case", target: nil, action: nil)
    private let ignoreWhitespace = NSButton(checkboxWithTitle: "Ignore whitespace", target: nil, action: nil)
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
        window.title = "Compare by Content"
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
        let scroll = NSScrollView(); scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true
        root.addArrangedSubview(controls); root.addArrangedSubview(scroll)
        window.contentView = root
        window.center()
        updateDifferences()
    }
    private func button(_ title: String, _ action: Selector) -> NSButton {
        let result = NSButton(title: title, target: self, action: action); result.bezelStyle = .rounded; return result
    }
    private func updateDifferences() {
        differences = lines.indices.filter { lines[$0].kind != .equal }; differenceCursor = differences.isEmpty ? -1 : 0
        status.stringValue = "\(differences.count) differences"
        table.reloadData()
        if let row = differences.first { table.scrollRowToVisible(row) }
    }
    func numberOfRows(in tableView: NSTableView) -> Int { lines.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard lines.indices.contains(row), let identifier = tableColumn?.identifier else { return nil }
        let line = lines[row]
        let label = NSTextField(labelWithString: identifier.rawValue == "left" ? (line.left ?? "") : (line.right ?? ""))
        label.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        if line.kind == .deleted && identifier.rawValue == "left" { label.textColor = .systemRed }
        if line.kind == .inserted && identifier.rawValue == "right" { label.textColor = .systemGreen }
        if line.kind == .changed { label.textColor = identifier.rawValue == "left" ? .systemRed : .systemGreen }
        return label
    }
    @objc private func nextDifference(_ sender: Any?) { moveDifference(1) }
    @objc private func previousDifference(_ sender: Any?) { moveDifference(-1) }
    private func moveDifference(_ direction: Int) {
        guard !differences.isEmpty else { return }
        differenceCursor = (differenceCursor + direction + differences.count) % differences.count
        let row = differences[differenceCursor]; table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false); table.scrollRowToVisible(row)
        status.stringValue = "Difference \(differenceCursor + 1) of \(differences.count)"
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
private struct UtilityDuplicateResult: Sendable {
    let groups: [DuplicateGroup]
    let scannedFiles: Int
    let inaccessible: [String]
}

@MainActor
private final class UtilityDuplicateResultsWindowController: NSWindowController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSWindowDelegate {
    private static var retainedControllers: [UtilityDuplicateResultsWindowController] = []
    private final class Item: NSObject {
        let groupIndex: Int
        let fileIndex: Int?
        init(groupIndex: Int, fileIndex: Int? = nil) { self.groupIndex = groupIndex; self.fileIndex = fileIndex }
    }
    private var result: UtilityDuplicateResult
    private var groupItems: [Item] = []
    private let table = NSOutlineView()
    private let trashURLs: ([URL], @escaping () -> Void) -> Void
    private let selectURLsInPane: ([URL]) -> (selectedCount: Int, missingNames: [String])
    private let applicationLauncher: any ExternalApplicationLaunching
    private let summary = NSTextField(labelWithString: "")

    static func open(_ result: UtilityDuplicateResult, trashURLs: @escaping ([URL], @escaping () -> Void) -> Void,
                     applicationLauncher: any ExternalApplicationLaunching,
                     selectURLsInPane: @escaping ([URL]) -> (selectedCount: Int, missingNames: [String])) {
        let controller = UtilityDuplicateResultsWindowController(result: result, trashURLs: trashURLs,
                                                                  applicationLauncher: applicationLauncher,
                                                                  selectURLsInPane: selectURLsInPane)
        retainedControllers.append(controller)
        controller.showWindow(nil)
    }
    func windowWillClose(_ notification: Notification) { Self.retainedControllers.removeAll { $0 === self } }
    init(result: UtilityDuplicateResult, trashURLs: @escaping ([URL], @escaping () -> Void) -> Void,
         applicationLauncher: any ExternalApplicationLaunching,
         selectURLsInPane: @escaping ([URL]) -> (selectedCount: Int, missingNames: [String])) {
        self.result = result
        self.trashURLs = trashURLs
        self.applicationLauncher = applicationLauncher
        self.selectURLsInPane = selectURLsInPane
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 560), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Duplicate Files"
        super.init(window: window)
        window.delegate = self
        configure()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    private func configure() {
        guard let window else { return }
        let root = NSStackView(); root.orientation = .vertical; root.spacing = 8; root.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        let reveal = NSButton(title: "Reveal Selected", target: self, action: #selector(revealSelected(_:))); reveal.bezelStyle = .rounded
        let select = NSButton(title: "Select in Pane", target: self, action: #selector(selectInPane(_:))); select.bezelStyle = .rounded
        select.setAccessibilityIdentifier("utility-duplicate-select-in-pane")
        let trash = NSButton(title: "Move to Trash…", target: self, action: #selector(moveToTrash(_:))); trash.bezelStyle = .rounded; trash.setAccessibilityIdentifier("utility-duplicate-trash")
        let toolbar = NSStackView(); toolbar.orientation = .horizontal; toolbar.addArrangedSubview(summary); toolbar.addArrangedSubview(reveal); toolbar.addArrangedSubview(select); toolbar.addArrangedSubview(trash)
        for (identifier, title, width) in [("group", "Group / Wasted", 170.0), ("name", "Name", 180.0), ("size", "Size", 100.0), ("path", "Location", 330.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier)); column.title = title; column.width = CGFloat(width); table.addTableColumn(column)
        }
        table.delegate = self; table.dataSource = self; table.allowsMultipleSelection = true
        table.setAccessibilityIdentifier("utility-duplicate-results-table")
        let scroll = NSScrollView(); scroll.documentView = table; scroll.hasVerticalScroller = true
        root.addArrangedSubview(toolbar); root.addArrangedSubview(scroll); window.contentView = root; window.center()
        if !result.inaccessible.isEmpty { summary.toolTip = "Inaccessible: " + result.inaccessible.joined(separator: "\n") }
        reload()
    }
    private func reload() {
        groupItems = result.groups.indices.map { Item(groupIndex: $0) }
        let wasted = result.groups.reduce(UInt64(0)) { $0 + $1.wastedBytes }
        summary.stringValue = "\(result.groups.count) duplicate groups · \(wasted) bytes wasted · \(result.scannedFiles) files scanned"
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
        summary.stringValue = "Selected \(result.selectedCount) in active pane · \(result.missingNames.count) unavailable"
        summary.toolTip = result.missingNames.isEmpty ? nil : "Not in the active pane: " + result.missingNames.joined(separator: "\n")
    }
    @objc private func moveToTrash(_ sender: Any?) {
        let urls = selectedURLs()
        guard !urls.isEmpty, let window else { return }
        let confirmation = NSAlert(); confirmation.alertStyle = .warning
        confirmation.messageText = "Move \(urls.count) duplicate file(s) to the Trash?"
        confirmation.informativeText = "Files can be restored from the Trash until it is emptied."
        let moveButton = confirmation.addButton(withTitle: "Move to Trash"); moveButton.setAccessibilityIdentifier("utility-duplicate-trash-confirm")
        confirmation.addButton(withTitle: "Cancel")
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
            case "group": value = "Group \(item.groupIndex + 1) · \(ByteCountFormatter.string(fromByteCount: Int64(clamping: group.wastedBytes), countStyle: .file)) wasted"
            case "name": value = "\(group.files.count) duplicate copies"
            default: value = ""
            }
        }
        let label = NSTextField(labelWithString: value)
        if item.fileIndex == nil { label.font = .boldSystemFont(ofSize: NSFont.systemFontSize) }
        return label
    }
    @objc private func revealSelected(_ sender: Any?) {
        let urls = selectedURLs()
        guard !urls.isEmpty else { return }
        applicationLauncher.revealInFinder(urls)
    }
}
@MainActor
private final class UtilityChecksumResultsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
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
        window.title = "Verify Checksums"
        super.init(window: window); window.delegate = self
        let root = NSStackView(); root.orientation = .vertical; root.spacing = 8; root.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        let summary = NSTextField(labelWithString: "\(verification.entries.filter { $0.status == .ok }.count) OK · \(verification.entries.filter { $0.status == .mismatch }.count) mismatch · \(verification.entries.filter { $0.status == .missing }.count) missing · \(verification.entries.filter { $0.status == .unreadable }.count) unreadable · \(verification.malformedLines.count) malformed")
        for (identifier, title, width) in [("name", "File / Line", 470.0), ("status", "Result", 180.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier)); column.title = title; column.width = CGFloat(width); table.addTableColumn(column)
        }
        table.dataSource = self; table.delegate = self
        table.setAccessibilityIdentifier("utility-checksum-results-table")
        let scroll = NSScrollView(); scroll.documentView = table; scroll.hasVerticalScroller = true
        root.addArrangedSubview(summary); root.addArrangedSubview(scroll); window.contentView = root; window.center()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row), let column = tableColumn?.identifier.rawValue else { return nil }
        let name: String; let status: String; let color: NSColor
        switch rows[row] {
        case .entry(let entry):
            name = entry.name; status = String(describing: entry.status)
            switch entry.status { case .ok: color = .systemGreen; case .mismatch, .unreadable: color = .systemRed; case .missing: color = .systemOrange }
        case .malformed(let line):
            name = "Line \(line)"; status = "malformed"; color = .systemOrange
        }
        let label = NSTextField(labelWithString: column == "name" ? name : status)
        if column == "status" { label.textColor = color }
        return label
    }
}
