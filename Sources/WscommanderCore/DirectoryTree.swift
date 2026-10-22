import Darwin
import Foundation

/// A node in the lazily populated directory tree.
public struct DirectoryTreeNode: Equatable, Sendable, Identifiable {
    public let url: URL
    public let name: String
    public let isSymlink: Bool
    public private(set) var children: [DirectoryTreeNode]?
    public private(set) var isExpanded: Bool
    public private(set) var isUnreadable: Bool

    public var id: String { url.path }
    public var canExpand: Bool { !isSymlink }

    public init(url: URL, name: String, isSymlink: Bool = false) {
        self.url = url
        self.name = name
        self.isSymlink = isSymlink
        children = nil
        isExpanded = false
        isUnreadable = false
    }

    fileprivate mutating func setChildren(_ children: [DirectoryTreeNode], unreadable: Bool) {
        self.children = children
        isUnreadable = unreadable
        isExpanded = true
    }

    fileprivate mutating func replaceChildren(_ children: [DirectoryTreeNode]) {
        self.children = children
    }

    fileprivate mutating func collapse() {
        isExpanded = false
    }
}
public enum DirectoryTreeError: Error, LocalizedError, Sendable {
    case rootIsNotDirectory(String)

    public var errorDescription: String? {
        switch self {
        case .rootIsNotDirectory(let path): return String(localized: "The tree root is not a directory: \(path)", bundle: .main, comment: "Directory tree error when the selected root is not a directory.")
        }
    }
}

/// Lazily lists directories for a tree panel without traversing symlinked directories.
public struct DirectoryTree: Equatable, Sendable {
    public private(set) var root: DirectoryTreeNode
    public let showsHiddenDirectories: Bool

    /// Creates an unloaded tree rooted at an existing, non-symlink directory.
    public init(root rootURL: URL, showsHiddenDirectories: Bool = false) throws {
        var info = stat()
        guard lstat(rootURL.path, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFDIR else {
            throw DirectoryTreeError.rootIsNotDirectory(rootURL.path)
        }
        let standardizedRoot = rootURL.standardizedFileURL
        root = DirectoryTreeNode(url: standardizedRoot, name: standardizedRoot.lastPathComponent)
        self.showsHiddenDirectories = showsHiddenDirectories
    }

    /// Lazily loads a directory's child directories. Unreadable nodes remain expandable statefully marked.
    @discardableResult
    public mutating func expand(at directory: URL) throws -> Bool {
        let showHidden = showsHiddenDirectories
        try Task.checkCancellation()
        return try updateNode(at: directory.standardizedFileURL.path) { node in
            guard node.canExpand else { return false }
            if node.children != nil {
                node.setChildren(node.children ?? [], unreadable: node.isUnreadable)
                return true
            }
            try Task.checkCancellation()
            do {
                let children = try Self.listDirectories(in: node.url, showHidden: showHidden)
                node.setChildren(children, unreadable: false)
            } catch {
                try Task.checkCancellation()
                node.setChildren([], unreadable: true)
            }
            return true
        }
    }

    /// Collapses a loaded node while retaining its cached children.
    @discardableResult
    public mutating func collapse(at directory: URL) -> Bool {
        updateNode(at: directory.standardizedFileURL.path) { node in
            node.collapse()
            return true
        }
    }

    /// Expands every ancestor needed to reveal `directory`, but leaves that node collapsed.
    public mutating func reveal(_ directory: URL) throws -> Bool {
        let target = directory.standardizedFileURL
        let rootComponents = root.url.pathComponents
        let targetComponents = target.pathComponents
        guard targetComponents.count >= rootComponents.count,
              Array(targetComponents.prefix(rootComponents.count)) == rootComponents else {
            return false
        }

        var parentURL = root.url
        for component in targetComponents.dropFirst(rootComponents.count) {
            guard try expand(at: parentURL) else { return false }
            parentURL.appendPathComponent(component)
            guard let node = node(at: parentURL) else { return false }
            if node.isSymlink { return parentURL.path == target.path }
        }
        return node(at: target) != nil
    }

    /// Returns the currently loaded node at a path, if it is visible in the loaded tree.
    public func node(at directory: URL) -> DirectoryTreeNode? {
        findNode(in: root, path: directory.standardizedFileURL.path)
    }

    private mutating func updateNode(
        at path: String,
        update: (inout DirectoryTreeNode) throws -> Bool
    ) rethrows -> Bool {
        try updateNode(in: &root, path: path, update: update)
    }

    private func updateNode(
        in node: inout DirectoryTreeNode,
        path: String,
        update: (inout DirectoryTreeNode) throws -> Bool
    ) rethrows -> Bool {
        if node.url.path == path { return try update(&node) }
        guard var children = node.children else { return false }
        for index in children.indices {
            if try updateNode(in: &children[index], path: path, update: update) {
                node.replaceChildren(children)
                return true
            }
        }
        return false
    }

    private func findNode(in node: DirectoryTreeNode, path: String) -> DirectoryTreeNode? {
        if node.url.path == path { return node }
        guard let children = node.children else { return nil }
        for child in children {
            if let match = findNode(in: child, path: path) { return match }
        }
        return nil
    }

    private static func listDirectories(in directory: URL, showHidden: Bool) throws -> [DirectoryTreeNode] {
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        var nodes: [DirectoryTreeNode] = []
        nodes.reserveCapacity(names.count)
        for name in names {
            try Task.checkCancellation()
            if !showHidden && name.hasPrefix(".") { continue }
            let child = directory.appendingPathComponent(name)
            var info = stat()
            guard lstat(child.path, &info) == 0 else { continue }
            let type = info.st_mode & S_IFMT
            if type == S_IFDIR {
                nodes.append(DirectoryTreeNode(url: child, name: name))
            } else if type == S_IFLNK {
                var targetInfo = stat()
                if stat(child.path, &targetInfo) == 0,
                   (targetInfo.st_mode & S_IFMT) == S_IFDIR {
                    nodes.append(DirectoryTreeNode(url: child, name: name, isSymlink: true))
                }
            }
        }
        return nodes.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}
