import Foundation
import WscommanderCore

struct RemoteProfileStore: Sendable {
    private let fileURL: URL
    init(fileURL: URL) { self.fileURL = fileURL }
    func load() -> [RemoteConnectionProfile] {
        guard let data = try? Data(contentsOf: fileURL),
              let profiles = try? JSONDecoder().decode([RemoteConnectionProfile].self, from: data) else { return [] }
        return profiles
    }
    func save(_ profiles: [RemoteConnectionProfile]) throws {
        let data = try JSONEncoder().encode(profiles)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }
    func upsert(_ profile: RemoteConnectionProfile) throws {
        var profiles = load()
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[index] = profile }
        else { profiles.append(profile) }
        try save(profiles)
    }
}
