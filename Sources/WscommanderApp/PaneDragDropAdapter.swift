import AppKit
import WscommanderCore

@MainActor
struct PaneDragDropCallbacks {
    let visibleEntries: () -> [PaneEntry]
    let location: () -> PaneLocation
    let capabilities: () -> PaneCapabilities
    let childLocation: (PaneEntry, PaneLocation) -> PaneLocation?
    let navigate: (PaneLocation) -> Void
    let onDropEntries: ([PaneEntryReference], PaneLocation, Bool, SearchSourcePins) -> Void
    let onCreateFilePromise: (PaneEntryReference, String, Bool) -> NSPasteboardWriting?
    let setStatus: (String) -> Void
}

@MainActor
final class PaneDragDropAdapter {
    private static let pinType = NSPasteboard.PasteboardType("com.wscommander.search-source-identities")
    private var callbacks: PaneDragDropCallbacks?
    private weak var tableView: CommanderTableView?
    private var springLoadWorkItem: DispatchWorkItem?
    private var springLoadRow: Int?

    func setCallbacks(_ callbacks: PaneDragDropCallbacks) {
        self.callbacks = callbacks
    }

    func install(on table: CommanderTableView) {
        tableView = table
        table.registerForDraggedTypes([.fileURL, NSPasteboard.PasteboardType("com.wscommander.pane-entry-references")])
        table.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
    }

    func writeRows(_ rowIndexes: IndexSet, to pasteboard: NSPasteboard) -> Bool {
        guard let callbacks else { return false }
        let visibleEntries = callbacks.visibleEntries()
        let entries = rowIndexes.compactMap { row in
            visibleEntries.indices.contains(row) ? visibleEntries[row] : nil
        }.filter { $0.name != ".." }
        guard !entries.isEmpty else { return false }
        do {
            let customType = NSPasteboard.PasteboardType("com.wscommander.pane-entry-references")
            let encoded = try JSONEncoder().encode(entries.map(\.reference))
            let writers: [NSPasteboardWriting] = entries.compactMap { entry in
                if case .local(let url) = entry.reference { return url as NSURL }
                return callbacks.onCreateFilePromise(entry.reference, entry.name, entry.isDirectory)
            }
            guard !writers.isEmpty else { return false }
            pasteboard.clearContents()
            pasteboard.writeObjects(writers)
            pasteboard.setData(encoded, forType: customType)
            let pins = SearchSourcePins(entries)
            if !pins.isEmpty {
                guard pasteboard.setData(try JSONEncoder().encode(pins), forType: Self.pinType) else { return false }
            }
            pasteboard.setString(entries.map(\.name).joined(separator: "\n"), forType: .string)
            return true
        } catch {
            callbacks.setStatus(String(localized: "Could not prepare drag: \(error.localizedDescription)"))
            return false
        }
    }

    func validateDrop(info: NSDraggingInfo, proposedRow row: Int,
                      operation: NSTableView.DropOperation) -> NSDragOperation {
        guard let callbacks, let table = tableView else { return [] }
        switch callbacks.location() {
        case .archive: break
        default:
            guard callbacks.capabilities().contains(.write) else { return [] }
        }
        table.setDropRow(row, dropOperation: .on)
        let entries = callbacks.visibleEntries()
        if entries.indices.contains(row), entries[row].isDirectory {
            if springLoadRow != row {
                cancelSpringLoad()
                springLoadRow = row
                let item = DispatchWorkItem { [weak self] in
                    guard let self, let callbacks = self.callbacks,
                          self.springLoadRow == row else { return }
                    let entries = callbacks.visibleEntries()
                    guard entries.indices.contains(row),
                          let child = callbacks.childLocation(entries[row], callbacks.location()) else { return }
                    callbacks.navigate(child)
                    self.springLoadRow = nil
                    self.springLoadWorkItem = nil
                }
                springLoadWorkItem = item
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: item)
            }
        } else {
            cancelSpringLoad()
        }
        return info.draggingSourceOperationMask.intersection([.copy, .move])
    }

    func acceptDrop(_ info: NSDraggingInfo, row: Int, operation: NSTableView.DropOperation) -> Bool {
        cancelSpringLoad()
        guard let callbacks else { return false }
        let pasteboard = info.draggingPasteboard
        let customType = NSPasteboard.PasteboardType("com.wscommander.pane-entry-references")
        let references: [PaneEntryReference]
        if let data = pasteboard.data(forType: customType),
           let decoded = try? JSONDecoder().decode([PaneEntryReference].self, from: data) {
            references = decoded
        } else if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            references = urls.map(PaneEntryReference.local)
        } else { return false }
        guard !references.isEmpty else { return false }
        let entries = callbacks.visibleEntries()
        var destination = callbacks.location()
        if entries.indices.contains(row), entries[row].isDirectory {
            destination = callbacks.childLocation(entries[row], destination) ?? destination
        }
        var pins = SearchSourcePins()
        if let data = pasteboard.data(forType: Self.pinType) {
            guard let decoded = try? JSONDecoder().decode(SearchSourcePins.self, from: data) else { return false }
            pins = decoded
        }
        callbacks.onDropEntries(references, destination, NSEvent.modifierFlags.contains(.shift), pins)
        return true
    }

    func cancelSpringLoad() {
        springLoadWorkItem?.cancel()
        springLoadWorkItem = nil
        springLoadRow = nil
    }
}
