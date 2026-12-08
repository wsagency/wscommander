import AppKit
import WscommanderCore

@MainActor
final class UpdateWindowController: NSWindowController, NSWindowDelegate {
    var onRequestInstallAndRelaunch: ((PendingUpdateRelaunch) -> Void)?
    var onSkipVersion: ((String) -> Void)?
    var onOpenURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
    var onRevealArchive: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }

    private let bundleURL: URL
    private let currentVersion: String
    private let currentBuild: Int?
    private let skippedVersionProvider: () -> String?
    private let manifestURL: URL

    private enum State {
        case checking
        case upToDate(currentVersion: String, currentBuild: Int?)
        case available(AppUpdateRelease)
        case downloading(AppUpdateRelease, received: Int64, expected: Int64)
        case verifyingSHA(AppUpdateRelease)
        case verifyingSignature(AppUpdateRelease)
        case staging(AppUpdateRelease)
        case manualInstall(AppUpdateRelease, archiveURL: URL)
        case incompatibleMacOS(AppUpdateRelease, required: String)
        case failed(String, AppUpdateRelease?)
    }

    private var state: State = .checking
    private var activeTask: Task<Void, Never>?
    private var activeDownloadSession: ArchiveDownloadSession?
    private var stagingRootURL: URL?
    private var manualArchiveURL: URL?
    private var handedOffForRelaunch = false

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private let metadataLabel = NSTextField(wrappingLabelWithString: "")
    private let progressBar = NSProgressIndicator()
    private let primaryButton = NSButton(title: "", target: nil, action: nil)
    private let secondaryButton = NSButton(title: "", target: nil, action: nil)
    private let tertiaryButton = NSButton(title: "", target: nil, action: nil)
    private let cancelButton = NSButton(title: "", target: nil, action: nil)

    init(
        bundle: Bundle = .main,
        manifestURL: URL = AppUpdateRelease.defaultManifestURL,
        skippedVersionProvider: @escaping () -> String? = {
            UserDefaults.standard.string(forKey: UpdateCheckPolicy.skippedVersionDefaultsKey)
        }
    ) {
        self.bundleURL = bundle.bundleURL
        self.currentVersion = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0.0"
        self.currentBuild = (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap(Int.init)
        self.manifestURL = manifestURL
        self.skippedVersionProvider = skippedVersionProvider

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 240),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = String(localized: "Software Update", comment: "Software update window title.")
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        buildUI(in: window)
        applyState()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func startCheck(userInitiated: Bool) {
        cancelOperationsAndCleanup(keepManualArchive: false)
        handedOffForRelaunch = false
        state = .checking
        applyState()

        let currentVer = currentVersion
        let currentBld = currentBuild
        let skipped = skippedVersionProvider()
        let url = manifestURL

        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let release = try await AppUpdateChecker.fetchRelease(from: url)
                try Task.checkCancellation()
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: UpdateCheckPolicy.lastCheckDefaultsKey)
                let outcome = AppUpdateChecker.evaluate(
                    release: release,
                    currentVersion: currentVer,
                    currentBuild: currentBld,
                    skippedVersion: skipped,
                    userInitiated: userInitiated
                )
                switch outcome {
                case .updateAvailable(let rel), .skipped(let rel):
                    self.state = .available(rel)
                case .upToDate(let cur, let bld, _):
                    self.state = .upToDate(currentVersion: cur, currentBuild: bld)
                case .incompatibleMacOS(let rel, let required):
                    self.state = .incompatibleMacOS(rel, required: required)
                }
                self.applyState()
            } catch is CancellationError {
                return
            } catch let error as AppUpdateError {
                self.state = .failed(Self.localizedErrorMessage(error), nil)
                self.applyState()
            } catch {
                self.state = .failed(Self.localizedGenericError(error.localizedDescription), nil)
                self.applyState()
            }
        }
    }

    func presentAvailableRelease(_ release: AppUpdateRelease) {
        cancelOperationsAndCleanup(keepManualArchive: false)
        handedOffForRelaunch = false
        state = .available(release)
        applyState()
    }

    func cancelPendingRelaunchAndClose() {
        handedOffForRelaunch = false
        cancelOperationsAndCleanup(keepManualArchive: false)
        close()
    }

    func windowWillClose(_ notification: Notification) {
        if !handedOffForRelaunch {
            cancelOperationsAndCleanup(keepManualArchive: false)
        }
    }

    private func cancelOperationsAndCleanup(keepManualArchive: Bool) {
        activeTask?.cancel()
        activeTask = nil
        activeDownloadSession?.cancel()
        activeDownloadSession = nil
        if !keepManualArchive, let root = stagingRootURL {
            try? FileManager.default.removeItem(at: root)
            stagingRootURL = nil
            manualArchiveURL = nil
        }
    }

    private func startInstall(release: AppUpdateRelease) {
        cancelOperationsAndCleanup(keepManualArchive: false)
        let rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wscommander-update-\(UUID().uuidString)", isDirectory: true)
        stagingRootURL = rootDir
        let archiveURL = rootDir.appendingPathComponent(release.downloadFile, isDirectory: false)

        state = .downloading(release, received: 0, expected: -1)
        applyState()

        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try FileManager.default.createDirectory(
                    at: rootDir,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
                let downloader = ArchiveDownloadSession()
                self.activeDownloadSession = downloader
                try await downloader.download(from: release.downloadURL, to: archiveURL) { [weak self] received, expected in
                    Task { @MainActor [weak self] in
                        guard let self, case .downloading(let activeRel, _, _) = self.state, activeRel == release else { return }
                        self.state = .downloading(release, received: received, expected: expected)
                        self.applyState()
                    }
                }
                self.activeDownloadSession = nil
                try Task.checkCancellation()

                self.state = .verifyingSHA(release)
                self.applyState()
                try await Self.runOffMain {
                    try AppUpdateVerifier.verifySHA256(of: archiveURL, expectedHex: release.sha256)
                }
                try Task.checkCancellation()

                self.state = .verifyingSignature(release)
                self.applyState()
                let extractDir = rootDir.appendingPathComponent("extracted", isDirectory: true)
                let extractedAppURL = try await Self.runOffMain {
                    let appURL = try AppUpdateVerifier.extractArchive(zipURL: archiveURL, into: extractDir)
                    try AppUpdateVerifier.verifyBundleMetadata(appURL: appURL, expectedVersion: release.version)
                    try AppUpdateVerifier.verifyCodeSignature(appURL: appURL)
                    return appURL
                }
                try Task.checkCancellation()

                if AppUpdateInstaller.canReplaceBundle(at: self.bundleURL) {
                    self.state = .staging(release)
                    self.applyState()
                    let targetURL = self.bundleURL
                    let pending = try await Self.runOffMain {
                        try AppUpdateInstaller.prepareReplacement(
                            verifiedAppURL: extractedAppURL,
                            targetAppURL: targetURL,
                            stagingRootURL: rootDir
                        )
                    }
                    try Task.checkCancellation()
                    self.stagingRootURL = pending.stagingRootURL
                    self.handedOffForRelaunch = true
                    self.onRequestInstallAndRelaunch?(pending)
                } else {
                    try? FileManager.default.removeItem(at: extractDir)
                    self.manualArchiveURL = archiveURL
                    self.state = .manualInstall(release, archiveURL: archiveURL)
                    self.applyState()
                }
            } catch is CancellationError {
                self.cancelOperationsAndCleanup(keepManualArchive: false)
            } catch let error as AppUpdateError {
                self.cancelOperationsAndCleanup(keepManualArchive: false)
                self.state = .failed(Self.localizedErrorMessage(error), release)
                self.applyState()
            } catch {
                self.cancelOperationsAndCleanup(keepManualArchive: false)
                self.state = .failed(Self.localizedGenericError(error.localizedDescription), release)
                self.applyState()
            }
        }
    }

    private static func runOffMain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try work()
        }.value
    }

    private func buildUI(in window: NSWindow) {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 220))
        root.translatesAutoresizingMaskIntoConstraints = false

        iconView.image = NSApplication.shared.applicationIconImage ?? NSImage(named: NSImage.applicationIconName)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 56),
            iconView.heightAnchor.constraint(equalToConstant: 56),
        ])

        titleLabel.font = .systemFont(ofSize: 15, weight: .bold)
        titleLabel.textColor = .labelColor

        detailLabel.font = .systemFont(ofSize: 13)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.maximumNumberOfLines = 4

        metadataLabel.font = .systemFont(ofSize: 11.5)
        metadataLabel.textColor = .tertiaryLabelColor
        metadataLabel.maximumNumberOfLines = 2

        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.controlSize = .regular
        progressBar.style = .bar

        let textStack = NSStackView(views: [titleLabel, detailLabel, metadataLabel, progressBar])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 6
        textStack.translatesAutoresizingMaskIntoConstraints = false
        progressBar.widthAnchor.constraint(equalTo: textStack.widthAnchor).isActive = true

        let bodyRow = NSStackView(views: [iconView, textStack])
        bodyRow.orientation = .horizontal
        bodyRow.alignment = .top
        bodyRow.spacing = 16
        bodyRow.translatesAutoresizingMaskIntoConstraints = false

        primaryButton.target = self
        primaryButton.action = #selector(primaryPressed(_:))
        primaryButton.bezelStyle = .rounded
        primaryButton.keyEquivalent = "\r"
        primaryButton.identifier = NSUserInterfaceItemIdentifier("update-primary-button")
        primaryButton.setAccessibilityIdentifier("update-primary-button")

        secondaryButton.target = self
        secondaryButton.action = #selector(secondaryPressed(_:))
        secondaryButton.bezelStyle = .rounded
        secondaryButton.identifier = NSUserInterfaceItemIdentifier("update-secondary-button")
        secondaryButton.setAccessibilityIdentifier("update-secondary-button")

        tertiaryButton.target = self
        tertiaryButton.action = #selector(tertiaryPressed(_:))
        tertiaryButton.bezelStyle = .rounded
        tertiaryButton.identifier = NSUserInterfaceItemIdentifier("update-tertiary-button")
        tertiaryButton.setAccessibilityIdentifier("update-tertiary-button")

        cancelButton.target = self
        cancelButton.action = #selector(cancelPressed(_:))
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.identifier = NSUserInterfaceItemIdentifier("update-cancel-button")
        cancelButton.setAccessibilityIdentifier("update-cancel-button")

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let buttonRow = NSStackView(views: [tertiaryButton, secondaryButton, spacer, cancelButton, primaryButton])
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.spacing = 8
        buttonRow.translatesAutoresizingMaskIntoConstraints = false

        let mainStack = NSStackView(views: [bodyRow, buttonRow])
        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 18
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        bodyRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
        buttonRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        root.addSubview(mainStack)
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: 520),
            mainStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 22),
            mainStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),
            mainStack.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            mainStack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18),
        ])

        window.contentView = root
        window.initialFirstResponder = primaryButton
        let buttonChain: [NSView] = [tertiaryButton, secondaryButton, cancelButton, primaryButton]
        for (current, next) in zip(buttonChain, buttonChain.dropFirst()) {
            current.nextKeyView = next
        }
        primaryButton.nextKeyView = tertiaryButton
    }

    private func applyState() {
        metadataLabel.isHidden = true
        metadataLabel.toolTip = nil
        progressBar.isHidden = true
        primaryButton.isHidden = true
        secondaryButton.isHidden = true
        tertiaryButton.isHidden = true
        cancelButton.isHidden = true
        primaryButton.isEnabled = true

        switch state {
        case .checking:
            titleLabel.stringValue = String(localized: "Checking for Updates…", comment: "Software update checking heading.")
            detailLabel.stringValue = String(localized: "Contacting wscommander.com for the latest notarized macOS release.", comment: "Software update checking subtitle.")
            progressBar.isHidden = false
            progressBar.isIndeterminate = true
            progressBar.startAnimation(nil)
            cancelButton.isHidden = false
            cancelButton.title = String(localized: "Cancel", comment: "Cancel button.")

        case .upToDate(let current, let build):
            let currentDisplay = Self.formatVersionDisplay(version: current, build: build)
            titleLabel.stringValue = String(localized: "WS Commander Is Up to Date", comment: "Software update up-to-date heading.")
            detailLabel.stringValue = String(localized: "You are running version \(currentDisplay), the latest available release.", comment: "Software update up-to-date detail.")
            primaryButton.isHidden = false
            primaryButton.title = String(localized: "OK", comment: "OK button.")

        case .available(let release):
            let releaseDisplay = Self.formatVersionDisplay(version: release.versionLabel, build: release.build)
            let currentDisplay = Self.formatVersionDisplay(version: currentVersion, build: currentBuild)
            titleLabel.stringValue = String(localized: "A New Version Is Available", comment: "Software update available heading.")
            detailLabel.stringValue = String(localized: "WS Commander \(releaseDisplay) is ready to install. You currently have \(currentDisplay).", comment: "Software update available detail.")
            metadataLabel.isHidden = false
            if let date = release.releaseDate {
                metadataLabel.stringValue = String(localized: "Release date: \(date)", comment: "Release date line in software update dialog.")
            } else {
                metadataLabel.stringValue = String(localized: "Verified download via HTTPS with SHA-256 checksum & Apple Developer ID check", comment: "Verification description in software update dialog.")
            }
            metadataLabel.toolTip = String(localized: "SHA-256: \(release.sha256)", comment: "Tooltip showing full release SHA-256.")
            primaryButton.isHidden = false
            primaryButton.title = String(localized: "Install & Relaunch", comment: "Primary software update action button.")
            if release.releaseNotesURL != nil {
                secondaryButton.isHidden = false
                secondaryButton.title = String(localized: "Release Notes", comment: "Button opening release notes in browser.")
            }
            tertiaryButton.isHidden = false
            tertiaryButton.title = String(localized: "Skip This Version", comment: "Button skipping the offered release version.")
            cancelButton.isHidden = false
            cancelButton.title = String(localized: "Later", comment: "Dismiss update dialog for now.")

        case .downloading(let release, let received, let expected):
            let label = release.versionLabel
            titleLabel.stringValue = String(localized: "Downloading WS Commander \(label)…", comment: "Software update downloading heading.")
            if expected > 0 {
                let recStr = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
                let expStr = ByteCountFormatter.string(fromByteCount: expected, countStyle: .file)
                detailLabel.stringValue = String(localized: "\(recStr) of \(expStr)", comment: "Downloaded byte progress count.")
                progressBar.isIndeterminate = false
                progressBar.minValue = 0
                progressBar.maxValue = Double(expected)
                progressBar.doubleValue = Double(received)
            } else if received > 0 {
                let recStr = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
                detailLabel.stringValue = String(localized: "Downloaded \(recStr)", comment: "Indeterminate downloaded byte count.")
                progressBar.isIndeterminate = true
                progressBar.startAnimation(nil)
            } else {
                detailLabel.stringValue = String(localized: "Connecting…", comment: "Download connection status.")
                progressBar.isIndeterminate = true
                progressBar.startAnimation(nil)
            }
            progressBar.isHidden = false
            cancelButton.isHidden = false
            cancelButton.title = String(localized: "Cancel", comment: "Cancel button.")

        case .verifyingSHA:
            titleLabel.stringValue = String(localized: "Verifying SHA-256 Checksum…", comment: "Software update checksum verification heading.")
            detailLabel.stringValue = String(localized: "Verified download via HTTPS with SHA-256 checksum & Apple Developer ID check", comment: "Verification description in software update dialog.")
            progressBar.isHidden = false
            progressBar.isIndeterminate = true
            progressBar.startAnimation(nil)
            cancelButton.isHidden = false
            cancelButton.title = String(localized: "Cancel", comment: "Cancel button.")

        case .verifyingSignature:
            titleLabel.stringValue = String(localized: "Extracting and Verifying Signature…", comment: "Software update code signature verification heading.")
            detailLabel.stringValue = String(localized: "Checking Apple Developer ID code signature and bundle version.", comment: "Software update code signature verification detail.")
            progressBar.isHidden = false
            progressBar.isIndeterminate = true
            progressBar.startAnimation(nil)
            cancelButton.isHidden = false
            cancelButton.title = String(localized: "Cancel", comment: "Cancel button.")

        case .staging:
            titleLabel.stringValue = String(localized: "Preparing Update…", comment: "Software update staging heading.")
            detailLabel.stringValue = String(localized: "Staging verified application bundle for relaunch.", comment: "Software update staging detail.")
            progressBar.isHidden = false
            progressBar.isIndeterminate = true
            progressBar.startAnimation(nil)

        case .manualInstall:
            titleLabel.stringValue = String(localized: "Update Verified (Manual Install)", comment: "Manual update install fallback heading.")
            detailLabel.stringValue = String(localized: "The archive passed SHA-256 and Apple Developer ID verification, but WS Commander is currently running from a read-only or translocated location. Reveal the verified archive and copy the app into Applications.", comment: "Manual update install fallback detail.")
            primaryButton.isHidden = false
            primaryButton.title = String(localized: "Reveal Verified Archive", comment: "Button revealing the verified update ZIP in Finder.")
            cancelButton.isHidden = false
            cancelButton.title = String(localized: "Close", comment: "Close button.")

        case .incompatibleMacOS(let release, let required):
            let label = release.versionLabel
            titleLabel.stringValue = String(localized: "Update Requires Newer macOS", comment: "Incompatible macOS version heading.")
            detailLabel.stringValue = String(localized: "WS Commander \(label) requires macOS \(required) or later.", comment: "Incompatible macOS version detail.")
            if release.releaseNotesURL != nil {
                secondaryButton.isHidden = false
                secondaryButton.title = String(localized: "Release Notes", comment: "Button opening release notes in browser.")
            }
            cancelButton.isHidden = false
            cancelButton.title = String(localized: "Close", comment: "Close button.")

        case .failed(let message, _):
            titleLabel.stringValue = String(localized: "Update Failed", comment: "Software update error heading.")
            detailLabel.stringValue = message
            primaryButton.isHidden = false
            primaryButton.title = String(localized: "Try Again", comment: "Retry software update button.")
            secondaryButton.isHidden = false
            secondaryButton.title = String(localized: "Open Releases Page", comment: "Fallback button opening GitHub releases page.")
            cancelButton.isHidden = false
            cancelButton.title = String(localized: "Close", comment: "Close button.")
        }

        if let window, let contentView = window.contentView {
            contentView.layoutSubtreeIfNeeded()
            let size = contentView.fittingSize
            if size.width > 0 && size.height > 0 {
                window.setContentSize(NSSize(width: 520, height: size.height))
            }
        }
    }

    @objc private func primaryPressed(_ sender: Any?) {
        switch state {
        case .upToDate:
            close()
        case .available(let release):
            startInstall(release: release)
        case .manualInstall(_, let archiveURL):
            onRevealArchive(archiveURL)
        case .failed(_, let release):
            if let release {
                startInstall(release: release)
            } else {
                startCheck(userInitiated: true)
            }
        default:
            break
        }
    }

    @objc private func secondaryPressed(_ sender: Any?) {
        switch state {
        case .available(let release), .incompatibleMacOS(let release, _):
            if let url = release.releaseNotesURL {
                onOpenURL(url)
            }
        case .failed(_, let release):
            onOpenURL(release?.releaseNotesURL ?? AppUpdateRelease.releasesPageURL)
        default:
            break
        }
    }

    @objc private func tertiaryPressed(_ sender: Any?) {
        if case .available(let release) = state {
            onSkipVersion?(release.version)
            close()
        }
    }

    @objc private func cancelPressed(_ sender: Any?) {
        cancelOperationsAndCleanup(keepManualArchive: false)
        close()
    }

    private static func formatVersionDisplay(version: String, build: Int?) -> String {
        guard let build else { return version }
        let buildLabel = String(localized: "build \(build)", comment: "Formatted build number tag inside version string.")
        return "\(version) (\(buildLabel))"
    }

    private static func localizedGenericError(_ detail: String) -> String {
        String(localized: "Update error: \(detail)", comment: "Generic update failure message.")
    }

    private static func localizedErrorMessage(_ error: AppUpdateError) -> String {
        switch error {
        case .invalidManifest(let detail):
            return String(localized: "The update manifest could not be read: \(detail)", comment: "Update error when release JSON is invalid.")
        case .untrustedDownloadURL(let url):
            return String(localized: "Untrusted download URL: \(url)", comment: "Update error when download host is not allowlisted.")
        case .invalidChecksumFormat:
            return String(localized: "The release manifest contains an invalid SHA-256 checksum.", comment: "Update error when manifest checksum format is invalid.")
        case .networkFailed(let detail):
            return String(localized: "Network request failed: \(detail)", comment: "Update error when HTTPS request fails.")
        case .httpStatus(let code):
            return String(localized: "The update server returned HTTP status \(code).", comment: "Update error when server returns non-2xx HTTP status.")
        case .checksumMismatch:
            return String(localized: "Downloaded archive failed SHA-256 checksum verification.", comment: "Update error when downloaded ZIP digest does not match.")
        case .extractionFailed(let detail):
            return String(localized: "Could not extract the downloaded archive: \(detail)", comment: "Update error when archive extraction fails.")
        case .missingAppBundleInArchive:
            return String(localized: "The downloaded archive does not contain a valid application bundle.", comment: "Update error when extracted archive has no .app bundle.")
        case .signatureVerificationFailed(let detail):
            return String(localized: "Apple Developer ID signature verification failed: \(detail)", comment: "Update error when codesign strict check fails.")
        case .bundleIdentifierMismatch:
            return String(localized: "The downloaded application bundle identifier did not match WS Commander.", comment: "Update error when downloaded CFBundleIdentifier mismatches.")
        case .versionMismatch:
            return String(localized: "The downloaded application version did not match the expected release.", comment: "Update error when downloaded version mismatches manifest.")
        case .stagingFailed(let detail):
            return String(localized: "Could not stage the verified update for replacement: \(detail)", comment: "Update error when staging replacement bundle fails.")
        case .launchHelperFailed(let detail):
            return String(localized: "Could not start the relaunch helper: \(detail)", comment: "Update error when relaunch helper script fails to spawn.")
        }
    }
}

private final class ArchiveDownloadSession: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private var continuation: CheckedContinuation<Void, Error>?
    private var session: URLSession?
    private var downloadTask: URLSessionDownloadTask?
    private var destinationURL: URL?
    private var progressHandler: (@Sendable (Int64, Int64) -> Void)?
    private let lock = NSLock()
    private var completed = false

    func download(
        from url: URL,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                lock.lock()
                if completed {
                    lock.unlock()
                    cont.resume(throwing: CancellationError())
                    return
                }
                self.continuation = cont
                self.destinationURL = destinationURL
                self.progressHandler = onProgress
                let cfg = URLSessionConfiguration.ephemeral
                cfg.timeoutIntervalForRequest = 30
                cfg.timeoutIntervalForResource = 300
                let urlSession = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
                self.session = urlSession
                let task = urlSession.downloadTask(with: url)
                self.downloadTask = task
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            self.cancel()
        }
    }

    func cancel() {
        lock.lock()
        let task = downloadTask
        let sess = session
        let cont = continuation
        continuation = nil
        completed = true
        lock.unlock()
        task?.cancel()
        sess?.invalidateAndCancel()
        cont?.resume(throwing: CancellationError())
    }

    private func finish(with result: Result<Void, Error>) {
        lock.lock()
        let cont = continuation
        let sess = session
        continuation = nil
        completed = true
        lock.unlock()
        sess?.finishTasksAndInvalidate()
        switch result {
        case .success: cont?.resume(returning: ())
        case .failure(let error): cont?.resume(throwing: error)
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let targetURL = request.url, AppUpdateRelease.isTrustedDownloadURL(targetURL) {
            completionHandler(request)
        } else {
            completionHandler(nil)
            finish(with: .failure(AppUpdateError.untrustedDownloadURL(request.url?.absoluteString ?? "")))
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        lock.lock()
        let handler = progressHandler
        lock.unlock()
        handler?(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            finish(with: .failure(AppUpdateError.httpStatus(http.statusCode)))
            return
        }
        lock.lock()
        let dest = destinationURL
        lock.unlock()
        guard let dest else {
            finish(with: .failure(AppUpdateError.stagingFailed("Missing download destination.")))
            return
        }
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.moveItem(at: location, to: dest)
            finish(with: .success(()))
        } catch {
            finish(with: .failure(AppUpdateError.stagingFailed(error.localizedDescription)))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            finish(with: .failure(CancellationError()))
        } else {
            finish(with: .failure(AppUpdateError.networkFailed(error.localizedDescription)))
        }
    }
}
