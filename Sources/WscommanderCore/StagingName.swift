import Foundation

/// Names for the temporary entries an operation creates next to a file it works on.
///
/// A staged name is never longer than the name it is made from, or than 143 bytes when that
/// name is shorter, and never longer than 255 bytes: a folder that holds the name holds its
/// staged name too, whatever its limit is (255 bytes on APFS, ext4, XFS and NTFS, 143 on
/// eCryptfs). Lengths are UTF-8 bytes, which is what the remote protocols and the stricter file
/// systems count, and a name is cut between characters.
enum StagingName {
    static let longestComponent = 255
    private static let alwaysAllowedLength = 143

    private static func limit(for name: String) -> Int {
        min(longestComponent, max(name.utf8.count, alwaysAllowedLength))
    }

    /// The beginning of `name`, as many whole characters as fit into `bytes`.
    private static func beginning(of name: String, bytes: Int) -> String {
        var kept = ""
        for character in name {
            guard kept.utf8.count + character.utf8.count <= bytes else { break }
            kept.append(character)
        }
        return kept
    }

    /// `<prefix><16 hexadecimal digits>-<name>`, with as much of `name` as fits.
    static func prefixed(_ prefix: String, name: String) -> String {
        let head = prefix + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased() + "-"
        return head + beginning(of: name, bytes: limit(for: name) - head.utf8.count)
    }

    /// `<name><suffix>`, with as much of `name` as fits; `suffix` carries what makes it unique.
    static func suffixed(_ name: String, _ suffix: String) -> String {
        beginning(of: name, bytes: limit(for: name) - suffix.utf8.count) + suffix
    }

    /// `suffixed` for the last component of a remote path.
    static func suffixed(remotePath path: String, _ suffix: String) -> String {
        let name = (path as NSString).lastPathComponent
        return String(decoding: path.utf8.dropLast(name.utf8.count), as: UTF8.self) + suffixed(name, suffix)
    }
}
