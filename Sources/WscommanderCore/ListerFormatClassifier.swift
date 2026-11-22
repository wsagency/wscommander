import Foundation
import UniformTypeIdentifiers

public enum ListerFormat: Equatable, Sendable {
    case text
    case image
    case preview
    case web
    case hex
    case markdown
}

public enum ListerFormatClassifier {
    private static let textExtensions: Set<String> = [
        "txt", "text", "rst", "adoc", "json", "jsonl", "ndjson", "xml", "yaml", "yml", "plist", "csv", "tsv", "log", "ini", "conf", "cfg", "sh", "bash", "zsh", "bat", "cmd", "ps1", "py", "rb", "php", "pl", "lua", "js", "jsx", "ts", "tsx", "swift", "c", "h", "m", "mm", "cc", "cpp", "cxx", "hpp", "hh", "java", "kt", "kts", "scala", "go", "rs", "cs", "fs", "sql", "r", "dart", "ex", "exs", "hs", "clj", "cljs", "cljc", "edn", "toml", "properties", "gradle", "makefile", "mk", "diff", "patch", "env", "gitignore", "dockerfile", "tex"
    ]
    private static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "heic", "heif", "tif", "tiff", "bmp", "webp", "ico", "icns", "avif", "svg"
    ]
    private static let previewExtensions: Set<String> = [
        "pdf", "mp4", "mov", "m4v", "mp3", "m4a", "wav", "aiff", "aif", "caf", "flac", "aac", "ogg", "avi", "mkv", "3gp", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "rtf", "odt", "ods", "odp", "pages", "numbers", "key"
    ]
    private static let webExtensions: Set<String> = ["html", "htm", "xhtml"]
    private static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn", "mdwn"]

    public static func isMarkdown(_ url: URL) -> Bool {
        markdownExtensions.contains(url.pathExtension.lowercased())
    }

    public static func mode(for url: URL, prefix: Data? = nil) -> ListerFormat {
        if isMarkdown(url) { return .markdown }
        if let prefix {
            if prefix.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return .image }
            if prefix.starts(with: [0xFF, 0xD8, 0xFF]) || prefix.starts(with: Data("GIF87a".utf8))
                || prefix.starts(with: Data("GIF89a".utf8)) { return .image }
            if prefix.starts(with: Data("RIFF".utf8)), prefix.dropFirst(8).starts(with: Data("WEBP".utf8)) { return .image }
            if prefix.starts(with: [0x25, 0x50, 0x44, 0x46, 0x2D]) { return .preview }
        }

        let ext = url.pathExtension.lowercased()
        if webExtensions.contains(ext) { return .web }
        if imageExtensions.contains(ext) { return .image }
        if previewExtensions.contains(ext) { return .preview }
        if textExtensions.contains(ext) { return .text }

        if let type = UTType(filenameExtension: ext) {
            if type.conforms(to: .html) { return .web }
            if type.conforms(to: .image) { return .image }
            if type.conforms(to: .pdf) || type.conforms(to: .audiovisualContent) || type.conforms(to: .movie) || type.conforms(to: .audio) || type.conforms(to: .presentation) || type.conforms(to: .spreadsheet) { return .preview }
            if type.conforms(to: .text) { return .text }
        }

        if let prefix, isText(prefix) { return .text }
        return .hex
    }

    /// The mode the Lister uses instead of `mode` when an automation client chose the file or
    /// the mode that is shown (`run_command` with a Lister command). Text, Hex, Image, and
    /// Markdown are drawn by this process from the file's bytes. Web hands the file to WebKit, which runs
    /// its scripts, and Preview to the system's Quick Look; both request what an HTML file
    /// refers to, also from the network. Neither is entered for a client: the file is shown
    /// as text, and as hex where it is not text.
    public static func inertMode(for mode: ListerFormat) -> ListerFormat {
        switch mode {
        case .web: .text
        case .preview: .hex
        case .text, .image, .hex, .markdown: mode
        }
    }

    private static func isText(_ data: Data) -> Bool {
        guard !data.isEmpty else { return false }
        if data.contains(0) { return false }
        guard let text = String(data: data, encoding: .utf8) else { return false }
        return text.unicodeScalars.allSatisfy { scalar in
            !CharacterSet.controlCharacters.contains(scalar) || [0x09, 0x0A, 0x0D].contains(scalar.value)
        }
    }
}
