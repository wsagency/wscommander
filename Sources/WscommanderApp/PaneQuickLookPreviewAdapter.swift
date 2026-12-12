import AppKit
import QuickLookUI

@MainActor
final class PaneQuickLookPreviewAdapter: NSObject, @preconcurrency QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    private var previewURLs: [URL] = []
    var onEndPreview: (() -> Void)?

    var isVisible: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared()?.isVisible == true
    }

    func show(_ urls: [URL]) {
        previewURLs = urls
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.updateController()
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
        if !panel.isVisible { panel.order(.above, relativeTo: 0) }
    }

    func dismiss() {
        guard let panel = QLPreviewPanel.shared() else { return }
        // Quick Look can ignore orderOut while its panel is visible but not key.
        panel.orderOut(nil)
        if panel.isVisible { panel.order(.out, relativeTo: 0) }
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel) {
        panel.dataSource = self
        panel.delegate = self
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel) {
        panel.dataSource = nil
        panel.delegate = nil
        previewURLs = []
        onEndPreview?()
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel) -> Int { previewURLs.count }

    func previewPanel(_ panel: QLPreviewPanel, previewItemAt index: Int) -> QLPreviewItem {
        previewURLs[index] as NSURL
    }
}
