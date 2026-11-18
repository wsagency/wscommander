import Foundation

/// Names for the temporary entries an operation creates on a server, next to the file it works on.
///
/// A staged name takes the place of a file's own name in the same folder, so it has two limits
/// to keep: the folder's limit for one name, and the server's limit for the whole path, which
/// the client cannot ask for. A staged name that is no longer than the name it stands in for
/// keeps both wherever the file's own path is valid. The names are therefore short and random
/// and carry nothing of the file's name: `.ws-` and random characters, ten bytes or more, which
/// is longer than the file's name only when that has fewer than ten bytes. For those names see
/// `exclusiveCandidates`. Lengths are UTF-8 bytes, which is what the protocols count.
enum StagingName {
    static let prefix = ".ws-"
    /// RFC 4648 base32 in lower case, which stays one name on a server that folds case.
    private static let alphabet = Array("abcdefghijklmnopqrstuvwxyz234567".utf8)

    private static func random(_ count: Int) -> String {
        var generator = SystemRandomNumberGenerator()
        return String(decoding: (0..<count).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &generator)] }, as: UTF8.self)
    }

    /// Names to try, in this order, for an entry that is put there by a step that replaces
    /// nothing (a rename that refuses a taken name, an exclusive create). Such a step notices
    /// a name that is in use, so six random characters are enough: `.ws-xxxxxx`, ten bytes,
    /// never longer than a name of ten bytes or more. For a shorter name those ten bytes make
    /// the path longer than one the server is known to accept; if it refuses them, the names
    /// that follow are a dot and random characters, as long as the name itself (two bytes for
    /// a name of one). They are tried last because nothing tells them from a user's own files.
    static func exclusiveCandidates(replacing name: String) -> [String] {
        let length = name.utf8.count
        let compact = (0..<(length < 10 ? 2 : 4)).map { _ in prefix + random(6) }
        var shorter: [String] = []
        // Random names that differ from each other and, in any letter case, from the name itself.
        for _ in 0..<64 where length < 10 && shorter.count < 2 {
            let candidate = "." + random(max(1, length - 1))
            if candidate != name.lowercased(), !shorter.contains(candidate) { shorter.append(candidate) }
        }
        return compact.filter { $0 != name.lowercased() } + shorter
    }

    /// A name for an entry that is put there by a step that replaces what has the name (FTP's
    /// `STOR` and `RNTO`), where only the name's randomness keeps it apart from every other
    /// entry: `.ws-` and as many random characters as keep it no longer than `name`, six at
    /// least and sixteen at most.
    static func unique(replacing name: String) -> String {
        prefix + random(min(16, max(6, name.utf8.count - prefix.utf8.count)))
    }

    /// `unique` next to the remote entry at `path`.
    static func uniqueSibling(ofRemotePath path: String) -> String {
        sibling(ofRemotePath: path, named: unique(replacing: (path as NSString).lastPathComponent))
    }

    /// `path` with its last component replaced by `name`.
    static func sibling(ofRemotePath path: String, named name: String) -> String {
        let last = (path as NSString).lastPathComponent
        return String(decoding: path.utf8.dropLast(last.utf8.count), as: UTF8.self) + name
    }
}
