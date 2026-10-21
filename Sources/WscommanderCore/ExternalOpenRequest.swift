import Foundation

public struct ExternalOpenRequest: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case open(path: String, pane: Pane)
        case reveal(path: String)
    }

    public enum Pane: String, Equatable, Sendable {
        case active, left, right
    }

    public let action: Action

    public init?(url: URL) {
        guard url.scheme == "wscommander", url.user == nil, url.password == nil,
              url.port == nil, url.fragment == nil,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host, components.path.isEmpty,
              let queryItems = components.queryItems else { return nil }
        let allowed: Set<String>
        switch host {
        case "open": allowed = ["path", "pane"]
        case "reveal": allowed = ["path"]
        default: return nil
        }
        guard queryItems.allSatisfy({ allowed.contains($0.name) }),
              queryItems.filter({ $0.name == "path" }).count == 1,
              let encodedPath = queryItems.first(where: { $0.name == "path" })?.value,
              !queryItems.contains(where: { $0.value == nil }),
              encodedPath.hasPrefix("/"), !encodedPath.contains("\0") else { return nil }
        let path = URL(fileURLWithPath: encodedPath).standardizedFileURL.path
        if host == "open" {
            let panes = queryItems.filter { $0.name == "pane" }
            guard panes.count <= 1 else { return nil }
            let pane: Pane
            if let value = panes.first?.value {
                guard let parsed = Pane(rawValue: value) else { return nil }
                pane = parsed
            } else {
                pane = .active
            }
            action = .open(path: path, pane: pane)
        } else {
            action = .reveal(path: path)
        }
    }
}
