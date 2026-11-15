import AppKit
import WscommanderCore

@MainActor
extension AppDelegate {
    func registerPaneCommandFamily() {
        let dispatcher = commandDispatcher!
        leftPane.contextMenuController.dispatcher = dispatcher
        rightPane.contextMenuController.dispatcher = dispatcher
        dispatcher.register("pane.newTab") { [weak self] _ in self?.createPaneTab(nil) }
        dispatcher.register("pane.focusTabs") { [weak self] _ in self?.activePane.focusTabStrip() }
        dispatcher.register("pane.closeTab") { [weak self] _ in self?.closeActiveTab(nil) }
        dispatcher.register("window.close") { [weak self] _ in self?.window.performClose(nil) }
        dispatcher.register("commandLine.historyPrevious") { [weak self] _ in self?.commandLineBar.goToPreviousCommand() }
        dispatcher.register("commandLine.historyNext") { [weak self] _ in self?.commandLineBar.goToNextCommand() }
        dispatcher.register("commandLine.execute") { [weak self] _ in self?.commandLineBar.executeCommandLine() }
        dispatcher.register("commandLine.focus") { [weak self] _ in self?.commandLineBar.focusCommandLine() }
        dispatcher.register("commandLine.cancel") { [weak self] _ in self?.commandLineBar.cancelCommandLine() }
        dispatcher.register("commandLine.insertCurrentName") { [weak self] _ in self?.commandLineBar.insertCurrentFileName() }
        dispatcher.register("commandLine.insertCurrentPath") { [weak self] _ in self?.commandLineBar.insertCurrentFilePath() }
        dispatcher.register("directoryChooser.choose") { sender in
            (sender as? DirectoryChooserCommandTarget)?.chooseDirectory()
        }
        dispatcher.register("directoryChooser.cancel") { sender in
            (sender as? DirectoryChooserCommandTarget)?.cancelDirectoryChoice()
        }
        dispatcher.register("userCommandEditor.save") { sender in
            (sender as? UserCommandDialogCommandTarget)?.saveUserCommand()
        }
        dispatcher.register("userCommandEditor.cancel") { sender in
            (sender as? UserCommandDialogCommandTarget)?.cancelUserCommand()
        }
        dispatcher.register("edit.undo") { sender in _ = NSApplication.shared.sendAction(NSSelectorFromString("undo:"), to: nil, from: sender) }
        dispatcher.register("edit.redo") { sender in _ = NSApplication.shared.sendAction(NSSelectorFromString("redo:"), to: nil, from: sender) }
        dispatcher.register("file.cutClipboard") { [weak self] _ in
            if let self, !self.textEditors.performInKeyEditor(.cut) { self.writeClipboard(from: self.activePane, cutting: true) }
        }
        dispatcher.register("file.copyClipboard") { [weak self] _ in
            if let self, !self.textEditors.performInKeyEditor(.copy) { self.writeClipboard(from: self.activePane, cutting: false) }
        }
        dispatcher.register("file.pasteClipboard") { [weak self] _ in
            if let self, !self.textEditors.performInKeyEditor(.paste) { self.pasteClipboard(into: self.activePane, forceMove: false) }
        }
        dispatcher.register("file.pasteMove") { [weak self] _ in if let self { self.pasteClipboard(into: self.activePane, forceMove: true) } }
        dispatcher.register("pane.selectAll") { [weak self] _ in
            if let self, !self.textEditors.performInKeyEditor(.selectAll) { self.activePane.selectAllVisibleEntries() }
        }
        dispatcher.register("pane.selectGroup") { [weak self] _ in self?.promptForGroupSelection(selecting: true) }
        dispatcher.register("pane.unselectGroup") { [weak self] _ in self?.promptForGroupSelection(selecting: false) }
        dispatcher.register("navigation.back") { [weak self] _ in self?.goBack(nil) }
        dispatcher.register("navigation.forward") { [weak self] _ in self?.goForward(nil) }
        dispatcher.register("navigation.goParent") { [weak self] _ in self?.goUp(nil) }
        dispatcher.register("navigation.goHome") { [weak self] _ in self?.goHome(nil) }
        dispatcher.register("pane.leftVolumeMenu") { [weak self] _ in self?.leftPane.openVolumeMenu() }
        dispatcher.register("pane.rightVolumeMenu") { [weak self] _ in self?.rightPane.openVolumeMenu() }
        dispatcher.register("navigation.refresh") { [weak self] _ in self?.activePane.refresh() }
        dispatcher.register("pane.swap") { [weak self] _ in
            guard let self else { return }
            self.leftPane.exchangeContents(with: self.rightPane)
            self.persistWorkspace()
            self.refreshAdvancedBars()
            self.refreshCommandSurfaces()
            self.scheduleQuickViewUpdate()
        }
        dispatcher.register("pane.targetEqualsSource") { [weak self] _ in self?.targetSource(nil) }
        dispatcher.register("pane.nextTab") { [weak self] _ in self?.goToNextTab(nil) }
        dispatcher.register("pane.previousTab") { [weak self] _ in self?.goToPreviousTab(nil) }
        dispatcher.register("pane.openDirectoryInNewTab") { [weak self] _ in self?.activePane.openUnderCursorInNewTab(inOtherPane: false) }
        dispatcher.register("pane.openDirectoryInOtherPaneTab") { [weak self] _ in self?.activePane.openUnderCursorInNewTab(inOtherPane: true) }
        dispatcher.register("pane.switch") { [weak self] _ in self?.switchPane() }
        dispatcher.register("pane.open") { [weak self] _ in self?.activePane.openSelectedEntry() }
        dispatcher.register("pane.cursorLeft", handler: { [weak self] sender in self?.moveBriefCursor(.left, sender: sender) },
                            validator: { [weak self] in self?.activePane.canUseBriefNavigation == true })
        dispatcher.register("pane.cursorRight", handler: { [weak self] sender in self?.moveBriefCursor(.right, sender: sender) },
                            validator: { [weak self] in self?.activePane.canUseBriefNavigation == true })
        dispatcher.register("pane.cursorUp", handler: { [weak self] sender in self?.moveBriefCursor(.up, sender: sender) },
                            validator: { [weak self] in self?.activePane.canUseBriefNavigation == true })
        dispatcher.register("pane.cursorDown", handler: { [weak self] sender in self?.moveBriefCursor(.down, sender: sender) },
                            validator: { [weak self] in self?.activePane.canUseBriefNavigation == true })
        dispatcher.register("pane.markCurrent") { [weak self] _ in self?.activePane.toggleCurrentMarkAndAdvance() }
        dispatcher.register("pane.invertSelection") { [weak self] _ in self?.activePane.invertSelection() }
    }
}
