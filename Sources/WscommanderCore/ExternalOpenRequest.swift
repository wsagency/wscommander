import Foundation

public struct ExternalOpenRequest: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case open(path: String, pane: Pane, newTab: Bool)
        case reveal(path: String)
    }

    public enum Pane: String, Equatable, Sendable {
        case active, left, right
    }

    public let action: Action

    public init(action: Action) {
        self.action = action
    }

    /// Removes empty, `.` and `..` components of an absolute path byte by byte. Unlike
    /// `URL(fileURLWithPath:)`, this keeps precomposed (NFC) names precomposed.
    private static func lexicallyStandardized(_ path: String) -> String {
        var components: [String.UTF8View.SubSequence] = []
        for component in path.utf8.split(separator: UInt8(ascii: "/")) {
            if component.elementsEqual(".".utf8) { continue }
            if component.elementsEqual("..".utf8) { _ = components.popLast(); continue }
            components.append(component)
        }
        return "/" + components.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "/")
    }

    /// Path bytes the `wsc` launcher and `url` leave unencoded: RFC 3986 unreserved characters and `/`.
    private static let unencodedPathCharacters = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/"
    )

    /// The canonical `wscommander://` form of this request, byte-for-byte what the `wsc` launcher (`Sources/wsc/wsc`) emits:
    /// every other path byte is percent-encoded as UTF-8 without Unicode normalization, `pane` is
    /// omitted for the active pane, and `tab=new` follows `pane`.
    public var url: URL {
        let host: String
        let path: String
        var parameters: [String] = []
        switch action {
        case let .open(openPath, pane, newTab):
            host = "open"
            path = openPath
            if pane != .active { parameters.append("pane=\(pane.rawValue)") }
            if newTab { parameters.append("tab=new") }
        case let .reveal(revealPath):
            host = "reveal"
            path = revealPath
        }
        let encodedPath = path.addingPercentEncoding(withAllowedCharacters: Self.unencodedPathCharacters) ?? ""
        let query = (["path=\(encodedPath)"] + parameters).joined(separator: "&")
        return URL(string: "wscommander://\(host)?\(query)")!
    }

    public init?(url: URL) {
        guard url.scheme == "wscommander", url.user == nil, url.password == nil,
              url.port == nil, url.fragment == nil,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host, components.path.isEmpty,
              let queryItems = components.queryItems else { return nil }
        let allowed: Set<String>
        switch host {
        case "open": allowed = ["path", "pane", "tab"]
        case "reveal": allowed = ["path", "tab"]
        default: return nil
        }
        guard queryItems.allSatisfy({ allowed.contains($0.name) }),
              queryItems.filter({ $0.name == "path" }).count == 1,
              let encodedPath = queryItems.first(where: { $0.name == "path" })?.value,
              !queryItems.contains(where: { $0.value == nil }),
              encodedPath.hasPrefix("/"), !encodedPath.contains("\0") else { return nil }
        let path = Self.lexicallyStandardized(encodedPath)
        let tabs = queryItems.filter { $0.name == "tab" }
        guard tabs.count <= 1, tabs.first?.value == nil || tabs.first?.value == "new" else { return nil }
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
            let newTab: Bool
            if let value = tabs.first?.value {
                guard value == "new" else { return nil }
                newTab = true
            } else {
                newTab = false
            }
            action = .open(path: path, pane: pane, newTab: newTab)
        } else {
            action = .reveal(path: path)
        }
    }
}
