import AppKit
import WscommanderCore
import WscommanderLister

@MainActor
extension AppDelegate {
    func registerFileOperationCommandFamily() {
        let dispatcher = commandDispatcher!
        dispatcher.register("file.copy") { [weak self] _ in self?.copySelection() }
        dispatcher.register("file.move") { [weak self] _ in self?.moveSelection() }
        dispatcher.register("archive.pack") { [weak self] _ in self?.packSelection() }
        dispatcher.register("archive.unpack") { [weak self] _ in self?.unpackSelection() }
        dispatcher.register("file.rename") { [weak self] _ in self?.renameSelection() }
        dispatcher.register("file.renameInPlace") { [weak self] _ in self?.renameSelection() }
        dispatcher.register("file.batchRename") { [weak self] sender in self?.batchRenameSelection(sender) }
        dispatcher.register("file.undoLastBatchRename") { [weak self] _ in self?.undoLastMultiRename(nil) }
        dispatcher.register("file.openAsText") { [weak self] _ in self?.openSelectedAsText(edit: false) }
        dispatcher.register("file.forceEditAsText") { [weak self] _ in self?.openSelectedAsText(edit: true) }
        dispatcher.register("file.inspect") { [weak self] _ in self?.inspectSelectedFile(nil) }
        dispatcher.register("file.downloadNow") { [weak self] _ in self?.downloadSelectedUbiquitousItems() }
        dispatcher.register("file.removeDownload") { [weak self] _ in self?.removeSelectedUbiquitousDownloads() }
        dispatcher.register("file.createFolder") { [weak self] _ in self?.createFolder() }
        dispatcher.register("file.trash") { [weak self] _ in self?.trashSelection() }
        dispatcher.register("file.deletePermanently") { [weak self] _ in self?.deletePermanentlySelection() }
        dispatcher.register("file.edit") { [weak self] _ in self?.editSelectedFile(nil) }
        dispatcher.register("file.newTextFile") { [weak self] _ in self?.createTextFile(nil) }
        dispatcher.register("file.revealFinder") { [weak self] _ in self?.revealInFinder(nil) }
        dispatcher.register("file.openTerminal") { [weak self] _ in self?.openInTerminal(nil) }
        dispatcher.register("lister.close", handler: { [weak self] _ in self?.fileInspectorWindowController?.closeInspector() },
                            validator: { [weak self] in self?.fileInspectorWindowController != nil })
        dispatcher.register("lister.nextFile", handler: { [weak self] _ in
            self?.invalidateFileOpenRequest()
            self?.fileInspectorWindowController?.moveToNextFile()
        },
                            validator: { [weak self] in self?.fileInspectorWindowController != nil })
        dispatcher.register("lister.previousFile", handler: { [weak self] _ in
            self?.invalidateFileOpenRequest()
            self?.fileInspectorWindowController?.moveToPreviousFile()
        },
                            validator: { [weak self] in self?.fileInspectorWindowController != nil })
        dispatcher.register("lister.toggleWrap", handler: { [weak self] _ in self?.fileInspectorWindowController?.toggleInspectorWordWrap() },
                            validator: { [weak self] in self?.fileInspectorWindowController != nil })
        dispatcher.register("lister.find", handler: { [weak self] _ in self?.fileInspectorWindowController?.showInspectorFind() },
                            validator: { [weak self] in self?.fileInspectorWindowController != nil })
        dispatcher.register("lister.findNext", handler: { [weak self] _ in self?.fileInspectorWindowController?.findNextInInspector() },
                            validator: { [weak self] in self?.fileInspectorWindowController != nil })
        dispatcher.register("lister.findPrevious", handler: { [weak self] _ in self?.fileInspectorWindowController?.findNextInInspector(backwards: true) },
                            validator: { [weak self] in self?.fileInspectorWindowController != nil })
        dispatcher.register("lister.goToOffset", handler: { [weak self] _ in self?.fileInspectorWindowController?.showInspectorGoToOffset() },
                            validator: { [weak self] in self?.fileInspectorWindowController != nil })
        dispatcher.register("lister.pageDown", handler: { [weak self] _ in self?.fileInspectorWindowController?.loadNextInspectorPage() },
                            validator: { [weak self] in self?.fileInspectorWindowController != nil })
        dispatcher.register("lister.pageUp", handler: { [weak self] _ in self?.fileInspectorWindowController?.loadPreviousInspectorPage() },
                            validator: { [weak self] in self?.fileInspectorWindowController != nil })
        dispatcher.register("lister.modeText", handler: { [weak self] _ in self?.fileInspectorWindowController?.setInspectorMode(.text) },
                            validator: { [weak self] in self?.fileInspectorWindowController != nil })
        dispatcher.register("lister.modeHex", handler: { [weak self] _ in self?.fileInspectorWindowController?.setInspectorMode(.hex) },
                            validator: { [weak self] in self?.fileInspectorWindowController != nil })
        dispatcher.register("lister.modeImage", handler: { [weak self] _ in self?.fileInspectorWindowController?.setInspectorMode(.image) },
                            validator: { [weak self] in self?.fileInspectorWindowController != nil })
        dispatcher.register("lister.modePreview", handler: { [weak self] _ in self?.fileInspectorWindowController?.setInspectorMode(.preview) },
                            validator: { [weak self] in self?.fileInspectorWindowController != nil })
        dispatcher.register("lister.modeWeb", handler: { [weak self] _ in self?.fileInspectorWindowController?.setInspectorMode(.web) },
                            validator: { [weak self] in self?.fileInspectorWindowController != nil })
        dispatcher.register("lister.imageActualSize", handler: { [weak self] _ in self?.fileInspectorWindowController?.showImageActualSize() },
                            validator: { [weak self] in self?.fileInspectorWindowController?.isImageMode == true })
        dispatcher.register("lister.imageFit", handler: { [weak self] _ in self?.fileInspectorWindowController?.fitInspectorImage() },
                            validator: { [weak self] in self?.fileInspectorWindowController?.isImageMode == true })
        dispatcher.register("lister.imageZoomIn", handler: { [weak self] _ in self?.fileInspectorWindowController?.zoomInspectorImage(by: 0.1) },
                            validator: { [weak self] in self?.fileInspectorWindowController?.isImageMode == true })
        dispatcher.register("lister.imageZoomOut", handler: { [weak self] _ in self?.fileInspectorWindowController?.zoomInspectorImage(by: -0.1) },
                            validator: { [weak self] in self?.fileInspectorWindowController?.isImageMode == true })
        dispatcher.register("lister.fontIncrease", handler: { [weak self] _ in self?.fileInspectorWindowController?.changeInspectorFontSize(by: 1) },
                            validator: { [weak self] in self?.fileInspectorWindowController?.canAdjustInspectorFont == true })
        dispatcher.register("lister.fontDecrease", handler: { [weak self] _ in self?.fileInspectorWindowController?.changeInspectorFontSize(by: -1) },
                            validator: { [weak self] in self?.fileInspectorWindowController?.canAdjustInspectorFont == true })
        dispatcher.register("lister.fontReset", handler: { [weak self] _ in self?.fileInspectorWindowController?.resetInspectorFontSize() },
                            validator: { [weak self] in self?.fileInspectorWindowController?.canAdjustInspectorFont == true })
        dispatcher.register("lister.reload", handler: { [weak self] _ in
            self?.invalidateFileOpenRequest()
            self?.fileInspectorWindowController?.reloadInspectorFile()
        },
                            validator: { [weak self] in self?.fileInspectorWindowController != nil })
        dispatcher.register("file.share") { [weak self] _ in self?.shareSelection(nil) }
    }
}
