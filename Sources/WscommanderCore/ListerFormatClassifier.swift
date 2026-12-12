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

    private static let textNames = FileNamePattern.Matcher(patterns:
        ".env;.env.*;.npmrc;.eslintrc;.zshrc;.bashrc;.bash_profile;.profile;.gitignore;.gitattributes;.gitconfig;.editorconfig;GNUmakefile;Jenkinsfile;Procfile;*.conf.j2;*.tfstate;*.log.?;*.sql.bak")

    private static let projectNames = FileNamePattern.Matcher(patterns: "Dockerfile*;Makefile*")

    public static func mode(for url: URL, prefix: Data? = nil, forceText: Bool = false) -> ListerFormat {
        guard let prefix else { return forceText ? .text : namedFormat(url) ?? .hex }
        return classify(url, prefix: prefix, forceText: forceText).mode
    }

    /// Keep a recognized media renderer unless this is a text request or a binary
    /// masquerading as source. Never pass such a file to a web or Markdown renderer.
    public static func classify(_ url: URL, prefix: Data, forceText: Bool = false,
                                encoding: InspectorTextEncoding? = nil)
        -> (mode: ListerFormat, text: String?, encoding: InspectorTextEncoding?) {
        let named = forceText ? .text : namedFormat(url)
        let decoded = try? validatedText(prefix, encoding: encoding)
        let mode: ListerFormat
        if let named {
            mode = (named == .image || named == .preview || decoded != nil) ? named : .hex
        } else {
            mode = signature(prefix) ?? (decoded == nil ? .hex : .text)
        }
        return (mode, decoded?.text, decoded?.encoding)
    }

    private static func namedFormat(_ url: URL) -> ListerFormat? {
        if textNames.matches(url.lastPathComponent) { return .text }
        if isMarkdown(url) { return .markdown }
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

        return projectNames.matches(url.lastPathComponent) ? .text : nil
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

    private static let binarySignatures: [[UInt8]] = [
        [0xfe, 0xed, 0xfa, 0xce], [0xce, 0xfa, 0xed, 0xfe], // Mach-O
        [0xfe, 0xed, 0xfa, 0xcf], [0xcf, 0xfa, 0xed, 0xfe],
        [0xca, 0xfe, 0xba, 0xbe], [0xbe, 0xba, 0xfe, 0xca], // Universal
        [0xca, 0xfe, 0xba, 0xbf], [0xbf, 0xba, 0xfe, 0xca],
        [0x7f, 0x45, 0x4c, 0x46], // ELF
        [0x50, 0x4b, 3, 4], [0x50, 0x4b, 5, 6], [0x50, 0x4b, 7, 8], // ZIP
        [0x1f, 0x8b], [0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c], [0xfd, 0x37, 0x7a, 0x58, 0x5a, 0],
        Array("Rar!\r\n\u{1a}\u{7}".utf8),
        Array("SQLite format 3\0".utf8), Array("bplist00".utf8)
    ]

    private static func signature(_ data: Data) -> ListerFormat? {
        if data.starts(with: [0x89, 0x50, 0x4e, 0x47, 13, 10, 26, 10])
            || data.starts(with: [0xff, 0xd8, 0xff]) || data.starts(with: "GIF87a".utf8)
            || data.starts(with: "GIF89a".utf8)
            || (data.starts(with: "RIFF".utf8) && data.dropFirst(8).starts(with: "WEBP".utf8)) { return .image }
        if data.starts(with: "%PDF-".utf8) { return .preview }
        // A bzip2 stream starts with its block size and either a block or end marker.
        if data.starts(with: "BZh".utf8), let size = data.dropFirst(3).first, (0x31...0x39).contains(size) {
            let stream = data.dropFirst(4)
            if stream.starts(with: [0x31, 0x41, 0x59, 0x26, 0x53, 0x59])
                || stream.starts(with: [0x17, 0x72, 0x45, 0x38, 0x50, 0x90]) { return .hex }
        }
        if binarySignatures.contains(where: { data.starts(with: $0) }) { return .hex }
        return nil
    }

    /// Shared by the bounded Lister prefix and the editor's complete document.
    /// Check controls after decoding so UTF-16 padding isn't mistaken for NULs.
    static func validatedText(_ data: Data, encoding: InspectorTextEncoding?) throws
        -> (text: String, encoding: InspectorTextEncoding) {
        guard signature(data) == nil else { throw TextDocumentError.binaryContent }
        let decoded = PagedFileReader.decode(data, encoding: encoding)
        let mark = TextDocumentFormat.byteOrderMark(for: decoded.encoding)
        let payload = data.dropFirst(data.starts(with: mark) ? mark.count : 0)
        guard decoded.text.data(using: decoded.encoding.foundationEncoding, allowLossyConversion: false) == payload else {
            if encoding == nil && payload.contains(0) { throw TextDocumentError.binaryContent }
            throw TextDocumentError.undecodable(decoded.encoding)
        }
        // Check every scalar, once. Local density catches binary sections even after
        // a long printable header. Allow isolated escape codes in otherwise normal logs.
        let blockSize = 4096
        var controls = 0, count = 0
        var hasFullBlock = false
        for scalar in decoded.text.unicodeScalars {
            count += 1
            switch scalar.value {
            case 0: throw TextDocumentError.binaryContent
            case 1...8, 11, 12, 14...31, 127...159:
                controls += 1
                if controls > blockSize / 10 { throw TextDocumentError.binaryContent }
            default: break
            }
            if count == blockSize {
                hasFullBlock = true
                count = 0
                controls = 0
            }
        }
        // A single escape at the end of a full block shouldn't make the file binary.
        if controls > max(3, count / 10) || (!hasFullBlock && controls * 3 > count) {
            throw TextDocumentError.binaryContent
        }
        return decoded
    }
}
