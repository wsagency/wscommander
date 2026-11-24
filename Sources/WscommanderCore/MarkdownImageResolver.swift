import Foundation

/// Controls which image references Markdown previews are allowed to resolve and load.
public struct MarkdownImagePolicy: Equatable, Hashable, Sendable {
    public var loadLocalImages: Bool
    public var loadRemoteImages: Bool

    public init(loadLocalImages: Bool, loadRemoteImages: Bool) {
        self.loadLocalImages = loadLocalImages
        self.loadRemoteImages = loadRemoteImages
    }

    public static let none = MarkdownImagePolicy(loadLocalImages: false, loadRemoteImages: false)
    public static let localOnly = MarkdownImagePolicy(loadLocalImages: true, loadRemoteImages: false)
    public static let all = MarkdownImagePolicy(loadLocalImages: true, loadRemoteImages: true)

    public var allowsAnyImages: Bool { loadLocalImages || loadRemoteImages }
}

/// Normalized target for an image referenced in Markdown syntax.
public enum MarkdownImageSource: Equatable, Hashable, Sendable {
    case local(URL)
    case remote(URL)
}

/// Resolves Markdown `imageURL` references against a document location and active policy.
public enum MarkdownImageResolver {
    /// Resolves a Markdown image URL under `policy`, rejecting unsafe or unsupported schemes.
    public static func resolve(imageURL: URL, documentURL: URL?, policy: MarkdownImagePolicy) -> MarkdownImageSource? {
        if let scheme = imageURL.scheme?.lowercased() {
            switch scheme {
            case "http", "https":
                guard policy.loadRemoteImages, let host = imageURL.host, !host.isEmpty else { return nil }
                return .remote(imageURL)
            case "file":
                guard policy.loadLocalImages else { return nil }
                return .local(imageURL.standardizedFileURL)
            default:
                return nil
            }
        }

        guard policy.loadLocalImages else { return nil }
        let rawPath = imageURL.path
        guard !rawPath.isEmpty else { return nil }

        if rawPath.hasPrefix("~/") || rawPath == "~" {
            let expanded = (rawPath as NSString).expandingTildeInPath
            return .local(URL(fileURLWithPath: expanded).standardizedFileURL)
        }
        if rawPath.hasPrefix("/") {
            return .local(URL(fileURLWithPath: rawPath).standardizedFileURL)
        }
        guard let baseDirectory = documentURL?.deletingLastPathComponent() else { return nil }
        return .local(URL(fileURLWithPath: rawPath, relativeTo: baseDirectory).standardizedFileURL)
    }

    /// Ensures HTTP redirects stay on `http:` or `https:` URLs with a non-empty host.
    public static func isAllowedRedirectURL(_ url: URL?) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            return false
        }
        return true
    }
}
