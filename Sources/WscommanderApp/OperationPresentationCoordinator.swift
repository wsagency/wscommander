import AppKit
import WscommanderCore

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

    static func summary(for report: OperationReport) -> OperationSummary {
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
                case .copied(let message):
                    // The sentence names the item and says that its source was kept.
                    return message
                }
            }
            // A move that only copied is an issue the summary points out: the source is still there.
            let hasFailure = report.items.contains { item in
                switch item.outcome {
                case .failed, .unsupported, .copied: true
                default: false
                }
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
