import Foundation
import WscommanderCore

@MainActor
final class PaneVolumeStatusAdapter {
    private(set) var availableCapacity: Int64?
    private(set) var totalCapacity: Int64?
    private var hasSnapshot = false
    private var cachedURL: URL?
    private var updatedAt: Date?
    private var requestID = UUID()
    private var refreshWork: DispatchWorkItem?
    private var activeLocation: PaneLocation?
    var onChange: (() -> Void)?

    func capacityText(sizeFormat: FileSizeFormat) -> String {
        guard hasSnapshot else { return "" }
        let available = availableCapacity.map { PaneStatusModel.formatSize($0, format: sizeFormat) } ?? "?"
        let total = totalCapacity.map { PaneStatusModel.formatSize($0, format: sizeFormat) } ?? "?"
        return String.localizedStringWithFormat(String(localized: "%1$@ free of %2$@"), available, total)
    }

    func refresh(for location: PaneLocation, activeLocation: PaneLocation, force: Bool = false) {
        self.activeLocation = activeLocation
        guard case .local(let url) = location else {
            guard location == activeLocation else { return }
            requestID = UUID()
            refreshWork?.cancel()
            refreshWork = nil
            cachedURL = nil
            updatedAt = nil
            availableCapacity = nil
            totalCapacity = nil
            hasSnapshot = false
            onChange?()
            return
        }
        let standardizedURL = url.standardizedFileURL
        if !force, cachedURL == standardizedURL, let updatedAt,
           Date().timeIntervalSince(updatedAt) < 60 {
            return
        }

        let currentRequestID = UUID()
        requestID = currentRequestID
        let lookup = Task.detached(priority: .utility) {
            let values = try? standardizedURL.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey])
            return (values?.volumeAvailableCapacity.map(Int64.init), values?.volumeTotalCapacity.map(Int64.init))
        }
        Task { @MainActor [weak self] in
            let (available, total) = await lookup.value
            guard let self, self.requestID == currentRequestID,
                  self.activeLocation == location else { return }
            self.cachedURL = standardizedURL
            self.updatedAt = Date()
            self.availableCapacity = available
            self.totalCapacity = total
            self.hasSnapshot = true
            self.onChange?()
            let work = DispatchWorkItem { [weak self] in
                self?.refresh(for: location, activeLocation: location, force: true)
            }
            self.refreshWork?.cancel()
            self.refreshWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: work)
        }
    }
}
