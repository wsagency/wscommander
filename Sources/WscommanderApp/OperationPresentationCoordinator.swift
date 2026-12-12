import AppKit
import WscommanderCore

struct OperationProgressDisplay {
    private let isTransfer: Bool
    let fraction: Double?
    let isIndeterminate: Bool
    let animates: Bool
    let byteText: String
    let detailText: String
    let percentageText: String?

    init(_ snapshots: [FileOperationProgress], isTransfer: Bool, isActive: Bool) {
        self.isTransfer = isTransfer
        let progress = snapshots.count == 1 ? snapshots[0] : FileOperationProgress.aggregate(snapshots)
        if isTransfer {
            fraction = progress.totalBytes.flatMap {
                $0 > 0 ? Self.clampedFraction(Double(progress.completedBytes), Double($0)) : nil
            }
            isIndeterminate = progress.totalBytes == nil
        } else {
            fraction = progress.totalItems > 0
                ? Self.clampedFraction(Double(progress.completedItems), Double(progress.totalItems)) : 0
            isIndeterminate = false
        }
        animates = isActive && isIndeterminate
        byteText = ByteCountFormatter.string(fromByteCount: progress.bytesCopied, countStyle: .file)
        detailText = String.localizedStringWithFormat(
            String(localized: "%1$lld of %2$lld items completed · %3$@"),
            Int64(progress.completedItems), Int64(progress.totalItems), byteText
        )
        percentageText = fraction.map { fraction in
            let percent = (fraction * 100).rounded(isTransfer ? .down : .toNearestOrAwayFromZero)
            return String.localizedStringWithFormat(String(localized: "%lld%%"), Int64(percent))
        }
    }

    var valueDescription: String {
        [percentageText, detailText].compactMap { $0 }.joined(separator: " · ")
    }

    func rowText(bytesPerSecond: Double?) -> String {
        var parts = [percentageText].compactMap { $0 }
        if isTransfer { parts.append(byteText) }
        if let bytesPerSecond, bytesPerSecond.isFinite {
            let speed = bytesPerSecond < Double(Int64.max) ? Int64(max(0, bytesPerSecond)) : Int64.max
            parts.append(String.localizedStringWithFormat(
                String(localized: "%@/s"),
                ByteCountFormatter.string(fromByteCount: speed, countStyle: .file)
            ))
        }
        return parts.joined(separator: " · ")
    }

    private static func clampedFraction(_ completed: Double, _ total: Double) -> Double {
        min(1, max(0, completed / total))
    }
}

@MainActor
final class OperationProgressIndicator: NSProgressIndicator {
    private(set) var isAnimatingProgress = false

    func show(_ display: OperationProgressDisplay?, allowsAnimation: Bool = true) {
        let indeterminate = display?.isIndeterminate == true
        if isIndeterminate != indeterminate {
            setAnimating(false)
            isIndeterminate = indeterminate
        }
        if !indeterminate { doubleValue = display?.fraction ?? 0 }
        setAnimating(display?.animates == true && allowsAnimation && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        let description = display?.valueDescription
        toolTip = description
        setAccessibilityValueDescription(description)
    }

    private func setAnimating(_ animate: Bool) {
        guard isAnimatingProgress != animate else { return }
        isAnimatingProgress = animate
        if animate { startAnimation(nil) } else { stopAnimation(nil) }
    }
}

@MainActor
struct OperationSummary {
    let alertStyle: NSAlert.Style
    let messageText: String
    let informativeText: String
}

enum OperationReport {
    case file(FileOperationReport)
    case pane(PaneOperationReport)
}

@MainActor
struct OperationContext {
    let afterDismissal: (@MainActor () -> Void)?

    init(afterDismissal: (@MainActor () -> Void)? = nil) {
        self.afterDismissal = afterDismissal
    }
}

@MainActor
protocol OperationSummaryPresenting {
    func present(
        _ summary: OperationSummary,
        in window: NSWindow,
        completion: @escaping @MainActor () -> Void
    )
}

@MainActor
private final class AppKitOperationSummaryPresenter: OperationSummaryPresenting {
    func present(
        _ summary: OperationSummary,
        in window: NSWindow,
        completion: @escaping @MainActor () -> Void
    ) {
        let alert = NSAlert()
        alert.alertStyle = summary.alertStyle
        alert.messageText = summary.messageText
        alert.informativeText = summary.informativeText
        alert.addButton(withTitle: String(localized: "OK")).setAccessibilityIdentifier("operation-summary-acknowledge")
        alert.beginSheetModal(for: window) { _ in completion() }
    }
}

@MainActor
final class OperationPresentationCoordinator {
    private struct PendingReport {
        let report: OperationReport
        let context: OperationContext
        let summary: OperationSummary?
    }

    private let presenter: any OperationSummaryPresenting
    private var fileReports: [PendingReport] = []
    private var paneReports: [PendingReport] = []
    private var isStopped = false
    private var presentingSheet = false

    var isPresenting: Bool { presentingSheet }
    var hasPendingReports: Bool { !fileReports.isEmpty || !paneReports.isEmpty }

    init() {
        presenter = AppKitOperationSummaryPresenter()
    }

    init(presenter: any OperationSummaryPresenting) {
        self.presenter = presenter
    }

    func accept(_ report: OperationReport, context: OperationContext, summary: OperationSummary? = nil) {
        guard !isStopped else { return }
        let pending = PendingReport(report: report, context: context, summary: summary)
        switch report {
        case .file:
            fileReports.append(pending)
        case .pane:
            paneReports.append(pending)
        }
    }

    func presentNext(in window: NSWindow, advance: (() -> Void)? = nil) {
        guard !isStopped, !presentingSheet, window.attachedSheet == nil else { return }
        let pending: PendingReport
        if !paneReports.isEmpty {
            pending = paneReports.removeFirst()
        } else if !fileReports.isEmpty {
            pending = fileReports.removeFirst()
        } else {
            return
        }

        presentingSheet = true
        presenter.present(pending.summary ?? Self.summary(for: pending.report), in: window) { [weak self, weak window] in
            guard let self else { return }
            self.presentingSheet = false
            pending.context.afterDismissal?()
            guard !self.isStopped else { return }
            if let advance { advance(); return }
            guard let window else { return }
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window else { return }
                self.presentNext(in: window)
            }
        }
    }

    func stopPresentation() {
        isStopped = true
        paneReports.removeAll()
        fileReports.removeAll()
    }

    static func summary(for report: OperationReport, directCopyDestination: PaneLocation? = nil) -> OperationSummary {
        switch report {
        case .file(let report):
            let lines = report.items.map { result -> String in
                let name = result.source?.lastPathComponent ?? result.destination?.lastPathComponent ?? "Folder"
                switch result.outcome {
                case .completed:
                    return String.localizedStringWithFormat(String(localized: "%1$@ — Completed"), name)
                case .skipped:
                    return String.localizedStringWithFormat(String(localized: "%1$@ — Skipped"), name)
                case .cancelled:
                    return String.localizedStringWithFormat(String(localized: "%1$@ — Cancelled"), name)
                case .failed(let reason):
                    let cleanedReason = OperationResultLineFormatter.reasonWithoutRepeatedName(name, from: reason)
                    return String.localizedStringWithFormat(String(localized: "%1$@ — Failed: %2$@"), name, cleanedReason)
                case .partialOutput(let path, let reason):
                    let location = path?.path ?? String(localized: "unknown location")
                    return String.localizedStringWithFormat(
                        String(localized: "%1$@ — Partial at %2$@: %3$@"), name, location, reason
                    )
                }
            }
            let hasFailures = report.items.contains { result in
                if case .failed = result.outcome { return true }
                if case .partialOutput = result.outcome { return true }
                return false
            }
            return OperationSummary(
                alertStyle: hasFailures ? .warning : .informational,
                messageText: report.wasCancelled ? String(localized: "Operation cancelled")
                    : (hasFailures ? String(localized: "Operation finished with issues") : String(localized: "Operation complete")),
                informativeText: lines.isEmpty ? String(localized: "No items were selected.") : lines.joined(separator: "\n")
            )
        case .pane(let report):
            let lines = report.items.map { item -> String in
                let name: String
                switch item.source ?? item.destination {
                case .local(let url): name = url.lastPathComponent
                case .archive(_, let path), .remote(_, let path): name = (path as NSString).lastPathComponent
                case nil: name = "Folder"
                }
                switch item.outcome {
                case .completed:
                    return String.localizedStringWithFormat(String(localized: "%1$@ — Completed"), name)
                case .skipped:
                    return String.localizedStringWithFormat(String(localized: "%1$@ — Skipped"), name)
                case .cancelled:
                    return String.localizedStringWithFormat(String(localized: "%1$@ — Cancelled"), name)
                case .failed(let message):
                    let cleanedMessage = OperationResultLineFormatter.reasonWithoutRepeatedName(name, from: message)
                    return String.localizedStringWithFormat(String(localized: "%1$@ — Failed: %2$@"), name, cleanedMessage)
                case .unsupported(let message):
                    let cleanedMessage = OperationResultLineFormatter.reasonWithoutRepeatedName(name, from: message)
                    return String.localizedStringWithFormat(String(localized: "%1$@ — Unsupported: %2$@"), name, cleanedMessage)
                case .uploadUnconfirmed:
                    return String(localized: "Upload unconfirmed")
                case .copied(let message):
                    // The sentence names the item and says that its source was kept.
                    return message
                }
            }
            // A move that only copied is an issue the summary points out: the source is still there.
            let hasFailure = report.items.contains { item in
                switch item.outcome {
                case .failed, .unsupported, .copied, .uploadUnconfirmed: true
                default: false
                }
            }
            if let directCopyDestination {
                let destination = directCopyDestination.displayString
                let message = if report.wasCancelled { String(localized: "Direct Copy stop requested") }
                    else if hasFailure { String(localized: "Direct Copy failed") }
                    else { String(localized: "Direct Copy complete") }
                var details = [String(localized: "Direct Copy (SMB) to \(destination)\n")] + lines
                if report.wasCancelled, let item = report.items.first(where: { $0.outcome == .cancelled }),
                   case .local(let url) = item.destination {
                    details.append(String(localized: "Check for completed or incomplete output at \(url.path)."))
                }
                return OperationSummary(alertStyle: hasFailure || report.wasCancelled ? .warning : .informational,
                                        messageText: message, informativeText: details.joined(separator: "\n"))
            }
            return OperationSummary(
                alertStyle: hasFailure || report.wasCancelled ? .warning : .informational,
                messageText: report.wasCancelled ? String(localized: "Operation cancelled")
                    : (hasFailure ? String(localized: "Operation finished with issues") : String(localized: "Operation complete")),
                informativeText: lines.isEmpty ? String(localized: "No items were selected.") : lines.joined(separator: "\n")
            )
        }
    }
}
