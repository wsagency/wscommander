import Darwin
import Foundation
import WscommanderCore

struct RemoteProfileStore: Sendable {
    private let fileURL: URL
    init(fileURL: URL) { self.fileURL = fileURL }
    func load() throws -> [RemoteConnectionProfile] {
        var info = stat()
        guard lstat(fileURL.path, &info) == 0 else {
            let code = errno
            if code == ENOENT { return [] }
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(code),
                userInfo: [
                    NSLocalizedDescriptionKey: "\(fileURL.path): \(String(cString: strerror(code)))",
                    NSFilePathErrorKey: fileURL.path
                ]
            )
        }
        let data = try Data(contentsOf: fileURL)
        let profiles = try JSONDecoder().decode([RemoteConnectionProfile].self, from: data)
        try validate(profiles)
        return profiles
    }
    private func validate(_ profiles: [RemoteConnectionProfile]) throws {
        var ids = Set<String>()
        for profile in profiles {
            guard ids.insert(profile.id).inserted else { throw CocoaError(.fileReadCorruptFile) }
            if profile.protocolKind.usesHTTPS {
                try profile.validateHTTPS()
            } else if profile.id.hasPrefix("https-") && profile.id.count == 70 {
                // A legacy profile must not address an HTTPS credential by its derived key.
                throw CocoaError(.fileReadCorruptFile)
            }
        }
    }
    func save(_ profiles: [RemoteConnectionProfile]) throws {
        try validate(profiles)
        let data = try JSONEncoder().encode(profiles)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }
    func upsert(_ profile: RemoteConnectionProfile) throws {
        var profiles = try load()
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[index] = profile }
        else { profiles.append(profile) }
        try save(profiles)
    }
}
