import Foundation

/// Languages supported by WS Commander's lightweight linear-time syntax highlighter.
public enum SyntaxLanguage: String, CaseIterable, Equatable, Hashable, Sendable {
    case swift
    case cFamily
    case javascript
    case python
    case ruby
    case php
    case shell
    case sql
    case json
    case yaml
    case toml
    case markup
    case css
    case markdown
    case diff
    case ini
}

/// Semantic token classes produced by `SyntaxHighlighter`.
public enum SyntaxTokenKind: Equatable, Hashable, Sendable {
    case keyword
    case type
    case string
    case number
    case comment
    case attribute
    case property
    case tag
    case diffAdded
    case diffRemoved
    case diffHeader
}

/// A UTF-16 character range and its highlighted token class.
public struct SyntaxToken: Equatable, Hashable, Sendable {
    public let range: NSRange
    public let kind: SyntaxTokenKind

    public init(range: NSRange, kind: SyntaxTokenKind) {
        self.range = range
        self.kind = kind
    }
}

/// Single-pass O(n) UTF-16 syntax tokenizer used across the Lister, built-in editor, and Markdown code blocks.
public enum SyntaxHighlighter {
    /// Upper UTF-16 length bound so huge files stay responsive in viewer and editor.
    public static let maximumHighlightUTF16Length = 512 * 1024

    // MARK: - Language Detection

    /// Detects the syntax language for a file URL and an optional text prefix (used for shebangs / declarations).
    public static func detect(for url: URL, textPrefix: String? = nil) -> SyntaxLanguage? {
        let filename = url.lastPathComponent.lowercased()
        if let exact = exactFilenameMap[filename] { return exact }
        if filename.hasPrefix("dockerfile.") { return .shell }
        if filename.hasPrefix(".env.") { return .ini }

        let ext = url.pathExtension.lowercased()
        if !ext.isEmpty, let byExt = extensionMap[ext] {
            return byExt
        }

        if let textPrefix, !textPrefix.isEmpty {
            return detectFromPrefix(textPrefix)
        }
        return nil
    }

    /// Maps a Markdown fenced-code language hint to a `SyntaxLanguage`.
    public static func detect(markdownLanguageHint hint: String?) -> SyntaxLanguage? {
        guard let hint else { return nil }
        let word = hint.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .first?
            .lowercased()
        guard let word, !word.isEmpty else { return nil }
        return markdownHintMap[word]
    }

    private static let exactFilenameMap: [String: SyntaxLanguage] = [
        "makefile": .shell, "gnumakefile": .shell, "dockerfile": .shell,
        "podfile": .ruby, "gemfile": .ruby, "rakefile": .ruby, "fastfile": .ruby,
        ".zshrc": .shell, ".bashrc": .shell, ".bash_profile": .shell,
        ".zprofile": .shell, ".profile": .shell,
        ".env": .ini, ".gitconfig": .ini, ".editorconfig": .ini, ".npmrc": .ini,
        ".eslintrc": .json, ".prettierrc": .json
    ]

    private static let extensionMap: [String: SyntaxLanguage] = [
        "swift": .swift,
        "c": .cFamily, "h": .cFamily, "m": .cFamily, "mm": .cFamily,
        "cpp": .cFamily, "cc": .cFamily, "cxx": .cFamily, "hpp": .cFamily, "hh": .cFamily, "hxx": .cFamily,
        "java": .cFamily, "kt": .cFamily, "kts": .cFamily, "cs": .cFamily,
        "go": .cFamily, "rs": .cFamily, "dart": .cFamily, "scala": .cFamily, "zig": .cFamily, "metal": .cFamily,
        "js": .javascript, "mjs": .javascript, "cjs": .javascript, "jsx": .javascript,
        "ts": .javascript, "mts": .javascript, "cts": .javascript, "tsx": .javascript,
        "py": .python, "pyi": .python, "pyw": .python,
        "rb": .ruby, "rake": .ruby, "gemspec": .ruby,
        "php": .php, "phtml": .php,
        "sh": .shell, "bash": .shell, "zsh": .shell, "fish": .shell, "ksh": .shell, "mk": .shell, "dockerfile": .shell,
        "sql": .sql,
        "json": .json, "jsonc": .json, "geojson": .json, "xcstrings": .json, "arb": .json,
        "yml": .yaml, "yaml": .yaml,
        "toml": .toml,
        "html": .markup, "htm": .markup, "xhtml": .markup, "xml": .markup, "svg": .markup,
        "plist": .markup, "xib": .markup, "storyboard": .markup, "entitlements": .markup, "vue": .markup,
        "css": .css, "scss": .css, "sass": .css, "less": .css,
        "md": .markdown, "markdown": .markdown, "mdown": .markdown, "mkd": .markdown, "mkdn": .markdown, "mdwn": .markdown,
        "diff": .diff, "patch": .diff,
        "ini": .ini, "cfg": .ini, "conf": .ini, "env": .ini, "properties": .ini, "xcconfig": .ini
    ]

    private static let markdownHintMap: [String: SyntaxLanguage] = [
        "swift": .swift,
        "c": .cFamily, "h": .cFamily, "objc": .cFamily, "objective-c": .cFamily, "objectivec": .cFamily,
        "cpp": .cFamily, "c++": .cFamily, "cxx": .cFamily, "cc": .cFamily, "hpp": .cFamily,
        "java": .cFamily, "kotlin": .cFamily, "kt": .cFamily, "csharp": .cFamily, "c#": .cFamily, "cs": .cFamily,
        "go": .cFamily, "golang": .cFamily, "rust": .cFamily, "rs": .cFamily, "dart": .cFamily,
        "scala": .cFamily, "zig": .cFamily, "metal": .cFamily,
        "js": .javascript, "javascript": .javascript, "jsx": .javascript,
        "ts": .javascript, "typescript": .javascript, "tsx": .javascript,
        "py": .python, "python": .python, "python3": .python,
        "rb": .ruby, "ruby": .ruby,
        "php": .php,
        "sh": .shell, "bash": .shell, "zsh": .shell, "fish": .shell, "shell": .shell,
        "shellsession": .shell, "console": .shell, "dockerfile": .shell, "makefile": .shell, "make": .shell,
        "sql": .sql, "postgres": .sql, "postgresql": .sql, "mysql": .sql, "sqlite": .sql,
        "json": .json, "jsonc": .json, "json5": .json,
        "yml": .yaml, "yaml": .yaml,
        "toml": .toml,
        "html": .markup, "xml": .markup, "svg": .markup, "plist": .markup, "xhtml": .markup, "vue": .markup,
        "css": .css, "scss": .css, "sass": .css, "less": .css,
        "md": .markdown, "markdown": .markdown,
        "diff": .diff, "patch": .diff,
        "ini": .ini, "conf": .ini, "cfg": .ini, "env": .ini, "dotenv": .ini, "properties": .ini
    ]

    private static func detectFromPrefix(_ prefix: String) -> SyntaxLanguage? {
        let firstLine = prefix.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? prefix
        let trimmedLine = firstLine.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmedLine.hasPrefix("#!") {
            if trimmedLine.contains("python") { return .python }
            if trimmedLine.contains("node") || trimmedLine.contains("deno") || trimmedLine.contains("bun") { return .javascript }
            if trimmedLine.contains("ruby") { return .ruby }
            if trimmedLine.contains("swift") { return .swift }
            if trimmedLine.contains("php") { return .php }
            if trimmedLine.contains("sh") || trimmedLine.contains("zsh") || trimmedLine.contains("bash") || trimmedLine.contains("fish") { return .shell }
        }
        let trimmedPrefix = prefix.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmedPrefix.hasPrefix("<?xml") || trimmedPrefix.hasPrefix("<!doctype html") || trimmedPrefix.hasPrefix("<html") || trimmedPrefix.hasPrefix("<svg") {
            return .markup
        }
        return nil
    }

    // MARK: - Tokenization Entry Point

    /// Returns non-overlapping tokens with valid UTF-16 `NSRange`s for `text`.
    public static func tokenize(_ text: String, language: SyntaxLanguage) -> [SyntaxToken] {
        let units = Array(text.utf16)
        guard !units.isEmpty, units.count <= maximumHighlightUTF16Length else { return [] }
        switch language {
        case .swift, .cFamily, .javascript, .python, .ruby, .php, .shell, .sql:
            return tokenizeCode(units, language: language)
        case .json:
            return tokenizeJSON(units)
        case .yaml:
            return tokenizeYAML(units)
        case .toml, .ini:
            return tokenizeConfig(units, isTOML: language == .toml)
        case .markup:
            return tokenizeMarkup(units)
        case .css:
            return tokenizeCSS(units)
        case .markdown:
            return tokenizeMarkdown(units)
        case .diff:
            return tokenizeDiff(units)
        }
    }

    // MARK: - Code Families (Swift, C-family, JS/TS, Python, Ruby, PHP, Shell, SQL)

    private struct CodeProfile {
        let slashComments: Bool
        let blockComments: Bool
        let nestedBlockComments: Bool
        let hashComments: Bool
        let dashComments: Bool
        let tripleDoubleStrings: Bool
        let tripleSingleStrings: Bool
        let backtickStrings: Bool
        let atAttributes: Bool
        let hashDirectives: Bool
        let dollarVariables: Bool
        let highlightTypes: Bool
        let caseInsensitiveKeywords: Bool
        let keywords: Set<String>
    }

    private static func profile(for language: SyntaxLanguage) -> CodeProfile {
        switch language {
        case .swift:
            return CodeProfile(
                slashComments: true, blockComments: true, nestedBlockComments: true,
                hashComments: false, dashComments: false,
                tripleDoubleStrings: true, tripleSingleStrings: false, backtickStrings: false,
                atAttributes: true, hashDirectives: true, dollarVariables: false,
                highlightTypes: true, caseInsensitiveKeywords: false,
                keywords: [
                    "actor", "any", "as", "associatedtype", "async", "await", "borrowing", "break", "case",
                    "catch", "class", "consuming", "continue", "convenience", "default", "defer", "deinit",
                    "do", "dynamic", "else", "enum", "extension", "fallthrough", "false", "fileprivate",
                    "final", "for", "func", "get", "guard", "if", "import", "in", "indirect", "infix",
                    "init", "inout", "internal", "is", "isolated", "lazy", "let", "mutating", "nil",
                    "nonisolated", "nonmutating", "open", "operator", "optional", "override", "package",
                    "postfix", "prefix", "private", "protocol", "public", "repeat", "required", "rethrows",
                    "return", "Self", "self", "sending", "set", "some", "static", "struct", "subscript",
                    "super", "switch", "throw", "throws", "true", "try", "typealias", "unowned", "var",
                    "weak", "where", "while", "willSet", "didSet"
                ]
            )
        case .cFamily:
            return CodeProfile(
                slashComments: true, blockComments: true, nestedBlockComments: false,
                hashComments: false, dashComments: false,
                tripleDoubleStrings: false, tripleSingleStrings: false, backtickStrings: true,
                atAttributes: true, hashDirectives: true, dollarVariables: false,
                highlightTypes: true, caseInsensitiveKeywords: false,
                keywords: [
                    "abstract", "as", "async", "auto", "await", "bool", "break", "case", "catch", "chan",
                    "char", "class", "const", "constexpr", "continue", "crate", "default", "defer", "defined",
                    "delete", "do", "double", "dyn", "else", "enum", "explicit", "export", "extends",
                    "extern", "fallthrough", "false", "final", "finally", "float", "fn", "for", "friend",
                    "func", "go", "goto", "if", "impl", "implements", "import", "in", "inline", "int",
                    "interface", "internal", "is", "let", "long", "loop", "map", "match", "mod", "mut",
                    "namespace", "new", "nil", "noexcept", "null", "nullptr", "operator", "override",
                    "package", "private", "protected", "pub", "public", "range", "readonly", "ref",
                    "register", "return", "sealed", "select", "self", "Self", "short", "signed", "sizeof",
                    "static", "struct", "super", "switch", "template", "this", "throw", "throws", "trait",
                    "true", "try", "type", "typedef", "typename", "typeof", "union", "unsafe", "unsigned",
                    "use", "using", "val", "var", "virtual", "void", "volatile", "where", "while", "with",
                    "yield", "BOOL", "YES", "NO", "NULL", "id"
                ]
            )
        case .javascript:
            return CodeProfile(
                slashComments: true, blockComments: true, nestedBlockComments: false,
                hashComments: false, dashComments: false,
                tripleDoubleStrings: false, tripleSingleStrings: false, backtickStrings: true,
                atAttributes: true, hashDirectives: false, dollarVariables: false,
                highlightTypes: true, caseInsensitiveKeywords: false,
                keywords: [
                    "abstract", "any", "as", "async", "await", "bigint", "boolean", "break", "case", "catch",
                    "class", "const", "continue", "debugger", "declare", "default", "delete", "do", "else",
                    "enum", "export", "extends", "false", "finally", "for", "from", "function", "get", "if",
                    "implements", "import", "in", "infer", "instanceof", "interface", "is", "keyof", "let",
                    "module", "namespace", "never", "new", "null", "number", "object", "of", "override",
                    "package", "private", "protected", "public", "readonly", "return", "satisfies", "set",
                    "static", "string", "super", "switch", "symbol", "this", "throw", "true", "try", "type",
                    "typeof", "undefined", "unknown", "var", "void", "while", "with", "yield"
                ]
            )
        case .python:
            return CodeProfile(
                slashComments: false, blockComments: false, nestedBlockComments: false,
                hashComments: true, dashComments: false,
                tripleDoubleStrings: true, tripleSingleStrings: true, backtickStrings: false,
                atAttributes: true, hashDirectives: false, dollarVariables: false,
                highlightTypes: true, caseInsensitiveKeywords: false,
                keywords: [
                    "False", "None", "True", "and", "as", "assert", "async", "await", "break", "case",
                    "class", "continue", "def", "del", "elif", "else", "except", "finally", "for", "from",
                    "global", "if", "import", "in", "is", "lambda", "match", "nonlocal", "not", "or",
                    "pass", "raise", "return", "self", "try", "type", "while", "with", "yield"
                ]
            )
        case .ruby:
            return CodeProfile(
                slashComments: false, blockComments: false, nestedBlockComments: false,
                hashComments: true, dashComments: false,
                tripleDoubleStrings: false, tripleSingleStrings: false, backtickStrings: true,
                atAttributes: false, hashDirectives: false, dollarVariables: false,
                highlightTypes: true, caseInsensitiveKeywords: false,
                keywords: [
                    "BEGIN", "END", "alias", "and", "begin", "break", "case", "class", "def", "defined?",
                    "do", "else", "elsif", "end", "ensure", "false", "for", "if", "in", "module", "next",
                    "nil", "not", "or", "private", "protected", "public", "redo", "require",
                    "require_relative", "rescue", "retry", "return", "self", "super", "then", "true",
                    "undef", "unless", "until", "when", "while", "yield"
                ]
            )
        case .php:
            return CodeProfile(
                slashComments: true, blockComments: true, nestedBlockComments: false,
                hashComments: true, dashComments: false,
                tripleDoubleStrings: false, tripleSingleStrings: false, backtickStrings: true,
                atAttributes: false, hashDirectives: false, dollarVariables: true,
                highlightTypes: true, caseInsensitiveKeywords: false,
                keywords: [
                    "abstract", "and", "array", "as", "bool", "break", "callable", "case", "catch", "class",
                    "clone", "const", "continue", "declare", "default", "do", "echo", "else", "elseif",
                    "empty", "enum", "extends", "false", "final", "finally", "float", "fn", "for", "foreach",
                    "function", "global", "if", "implements", "include", "include_once", "instanceof", "int",
                    "interface", "isset", "match", "mixed", "namespace", "never", "new", "null", "object",
                    "or", "parent", "private", "protected", "public", "readonly", "require", "require_once",
                    "return", "self", "static", "string", "switch", "throw", "trait", "true", "try",
                    "unset", "use", "var", "void", "while", "yield"
                ]
            )
        case .shell:
            return CodeProfile(
                slashComments: false, blockComments: false, nestedBlockComments: false,
                hashComments: true, dashComments: false,
                tripleDoubleStrings: false, tripleSingleStrings: false, backtickStrings: true,
                atAttributes: false, hashDirectives: false, dollarVariables: true,
                highlightTypes: false, caseInsensitiveKeywords: false,
                keywords: [
                    "alias", "break", "case", "cd", "command", "continue", "declare", "do", "done", "echo",
                    "elif", "else", "esac", "eval", "exec", "exit", "export", "false", "fi", "for",
                    "function", "if", "in", "local", "printf", "read", "readonly", "return", "select",
                    "set", "shift", "source", "test", "then", "time", "trap", "true", "typeset", "unset",
                    "until", "while", "FROM", "RUN", "CMD", "COPY", "ADD", "ENV", "WORKDIR", "EXPOSE",
                    "ENTRYPOINT", "ARG", "LABEL"
                ]
            )
        case .sql:
            return CodeProfile(
                slashComments: false, blockComments: true, nestedBlockComments: false,
                hashComments: false, dashComments: true,
                tripleDoubleStrings: false, tripleSingleStrings: false, backtickStrings: true,
                atAttributes: false, hashDirectives: false, dollarVariables: false,
                highlightTypes: false, caseInsensitiveKeywords: true,
                keywords: [
                    "add", "all", "alter", "and", "as", "asc", "begin", "between", "by", "case", "cast",
                    "check", "column", "commit", "constraint", "create", "cross", "default", "delete",
                    "desc", "distinct", "drop", "else", "end", "exists", "false", "foreign", "from", "full",
                    "group", "having", "if", "in", "index", "inner", "insert", "into", "is", "join", "key",
                    "left", "like", "limit", "not", "null", "offset", "on", "or", "order", "outer",
                    "primary", "references", "returning", "right", "rollback", "select", "set", "table",
                    "then", "transaction", "trigger", "true", "union", "unique", "update", "using", "values",
                    "view", "when", "where", "with"
                ]
            )
        default:
            return CodeProfile(
                slashComments: true, blockComments: true, nestedBlockComments: false,
                hashComments: false, dashComments: false,
                tripleDoubleStrings: false, tripleSingleStrings: false, backtickStrings: false,
                atAttributes: false, hashDirectives: false, dollarVariables: false,
                highlightTypes: false, caseInsensitiveKeywords: false, keywords: []
            )
        }
    }

    private static func tokenizeCode(_ units: [UInt16], language: SyntaxLanguage) -> [SyntaxToken] {
        let profile = profile(for: language)
        var tokens: [SyntaxToken] = []
        let count = units.count
        var i = 0

        while i < count {
            let u = units[i]

            // Shebang on line 0 (even in Swift)
            if i == 0, u == 35 /* # */, i + 1 < count, units[i + 1] == 33 /* ! */ {
                let end = scanToEndOfLine(units, from: i)
                tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .comment))
                i = end
                continue
            }

            // Line comments: //, --, #
            if profile.slashComments, u == 47 /* / */, i + 1 < count, units[i + 1] == 47 {
                let end = scanToEndOfLine(units, from: i)
                tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .comment))
                i = end
                continue
            }
            if profile.dashComments, u == 45 /* - */, i + 1 < count, units[i + 1] == 45 {
                let end = scanToEndOfLine(units, from: i)
                tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .comment))
                i = end
                continue
            }
            if profile.hashComments, u == 35 /* # */ {
                let end = scanToEndOfLine(units, from: i)
                tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .comment))
                i = end
                continue
            }

            // Block comments: /* ... */
            if profile.blockComments, u == 47 /* / */, i + 1 < count, units[i + 1] == 42 /* * */ {
                let end = scanBlockComment(units, from: i, nested: profile.nestedBlockComments)
                tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .comment))
                i = end
                continue
            }

            // Triple-quoted strings
            if profile.tripleDoubleStrings, u == 34 /* " */, i + 2 < count, units[i + 1] == 34, units[i + 2] == 34 {
                let end = scanTripleString(units, from: i, quote: 34)
                tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .string))
                i = end
                continue
            }
            if profile.tripleSingleStrings, u == 39 /* ' */, i + 2 < count, units[i + 1] == 39, units[i + 2] == 39 {
                let end = scanTripleString(units, from: i, quote: 39)
                tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .string))
                i = end
                continue
            }

            // Swift raw string literals: #"..."# / ##"..."##
            if language == .swift, u == 35 /* # */ {
                var hashes = 0
                var k = i
                while k < count, units[k] == 35 { hashes += 1; k += 1 }
                if k < count, units[k] == 34 /* " */ {
                    let end = scanSwiftRawString(units, from: i, hashCount: hashes)
                    tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .string))
                    i = end
                    continue
                }
            }

            // Single-line strings: "..." and '...'
            if u == 34 /* " */ {
                let end = scanQuotedString(units, from: i, quote: 34, multiline: false, doubledQuoteEscape: false)
                tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .string))
                i = end
                continue
            }
            if u == 39 /* ' */ {
                let sqlSingle = (language == .sql)
                let end = scanQuotedString(units, from: i, quote: 39, multiline: sqlSingle, doubledQuoteEscape: sqlSingle)
                tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .string))
                i = end
                continue
            }
            if profile.backtickStrings, u == 96 /* ` */ {
                let end = scanQuotedString(units, from: i, quote: 96, multiline: true, doubledQuoteEscape: false)
                tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .string))
                i = end
                continue
            }

            // @attribute
            if profile.atAttributes, u == 64 /* @ */, i + 1 < count, isIdentStart(units[i + 1]) {
                var end = i + 2
                while end < count, isIdentContinue(units[end]) || units[end] == 46 /* . */ {
                    if units[end] == 46, !(end + 1 < count && isIdentContinue(units[end + 1])) { break }
                    end += 1
                }
                tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .attribute))
                i = end
                continue
            }

            // #directive
            if profile.hashDirectives, u == 35 /* # */, i + 1 < count, isIdentStart(units[i + 1]) {
                var end = i + 2
                while end < count, isIdentContinue(units[end]) { end += 1 }
                tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .attribute))
                i = end
                continue
            }

            // $var / ${var}
            if profile.dollarVariables, u == 36 /* $ */, i + 1 < count {
                if units[i + 1] == 123 /* { */ {
                    var end = i + 2
                    while end < count, units[end] != 125 /* } */, units[end] != 10, units[end] != 13 { end += 1 }
                    if end < count, units[end] == 125 { end += 1 }
                    tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .property))
                    i = end
                    continue
                } else if isIdentStart(units[i + 1]) || isASCIIAlphaNum(units[i + 1]) {
                    var end = i + 2
                    while end < count, isIdentContinue(units[end]) { end += 1 }
                    tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .property))
                    i = end
                    continue
                }
            }

            // Numbers
            if isDigit(u), (i == 0 || !isIdentContinue(units[i - 1])) {
                let end = scanNumber(units, from: i)
                tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .number))
                i = end
                continue
            }

            // Identifiers & Keywords & PascalCase Types
            if isIdentStart(u) {
                var end = i + 1
                while end < count, isIdentContinue(units[end]) { end += 1 }
                if language == .ruby, end < count, units[end] == 63 /* ? */ || units[end] == 33 /* ! */ {
                    end += 1
                }
                let word = String(decoding: units[i..<end], as: UTF16.self)
                let lookup = profile.caseInsensitiveKeywords ? word.lowercased() : word
                if profile.keywords.contains(lookup) {
                    tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .keyword))
                } else if profile.highlightTypes, isPascalCaseType(units[i..<end]) {
                    tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .type))
                }
                i = end
                continue
            }

            i += 1
        }
        return tokens
    }

    // MARK: - JSON

    private static func tokenizeJSON(_ units: [UInt16]) -> [SyntaxToken] {
        var tokens: [SyntaxToken] = []
        let count = units.count
        var i = 0
        while i < count {
            let u = units[i]
            if u == 47 /* / */, i + 1 < count, units[i + 1] == 47 {
                let end = scanToEndOfLine(units, from: i)
                tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .comment))
                i = end
                continue
            }
            if u == 47 /* / */, i + 1 < count, units[i + 1] == 42 {
                let end = scanBlockComment(units, from: i, nested: false)
                tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .comment))
                i = end
                continue
            }
            if u == 34 /* " */ {
                let end = scanQuotedString(units, from: i, quote: 34, multiline: false, doubledQuoteEscape: false)
                var peek = end
                while peek < count, isWhitespaceOrNewline(units[peek]) { peek += 1 }
                let isKey = peek < count && units[peek] == 58 /* : */
                tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: isKey ? .property : .string))
                i = end
                continue
            }
            if (isDigit(u) || (u == 45 /* - */ && i + 1 < count && isDigit(units[i + 1]))),
               (i == 0 || !isIdentContinue(units[i - 1])) {
                let start = i
                let numStart = u == 45 ? i + 1 : i
                let end = scanNumber(units, from: numStart)
                tokens.append(SyntaxToken(range: NSRange(location: start, length: end - start), kind: .number))
                i = end
                continue
            }
            if isIdentStart(u) {
                var end = i + 1
                while end < count, isIdentContinue(units[end]) { end += 1 }
                let word = String(decoding: units[i..<end], as: UTF16.self)
                if word == "true" || word == "false" || word == "null" {
                    tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .keyword))
                }
                i = end
                continue
            }
            i += 1
        }
        return tokens
    }

    // MARK: - YAML

    private static func tokenizeYAML(_ units: [UInt16]) -> [SyntaxToken] {
        var tokens: [SyntaxToken] = []
        let count = units.count
        var lineStart = 0

        while lineStart < count {
            let (lineEnd, nextLineStart) = scanLineBounds(units, from: lineStart)
            var i = lineStart
            while i < lineEnd, units[i] == 32 || units[i] == 9 { i += 1 }
            if i < lineEnd {
                // Document markers --- or ...
                if (i + 2 < lineEnd) &&
                    ((units[i] == 45 && units[i + 1] == 45 && units[i + 2] == 45) ||
                     (units[i] == 46 && units[i + 1] == 46 && units[i + 2] == 46)),
                   (i + 3 == lineEnd || units[i + 3] == 32 || units[i + 3] == 9) {
                    tokens.append(SyntaxToken(range: NSRange(location: i, length: 3), kind: .tag))
                    i += 3
                } else if units[i] == 45 /* - */, i + 1 < lineEnd, units[i + 1] == 32 {
                    i += 2
                    while i < lineEnd, units[i] == 32 || units[i] == 9 { i += 1 }
                }
            }

            // Leading mapping key before `: ` or `:` at end of line
            if i < lineEnd, units[i] != 35 /* # */ {
                if units[i] == 34 || units[i] == 39 {
                    let quote = units[i]
                    let qEnd = scanQuotedString(units, from: i, quote: quote, multiline: false, doubledQuoteEscape: quote == 39)
                    if qEnd <= lineEnd, qEnd < lineEnd, units[qEnd] == 58 /* : */,
                       (qEnd + 1 == lineEnd || units[qEnd + 1] == 32 || units[qEnd + 1] == 9) {
                        tokens.append(SyntaxToken(range: NSRange(location: i, length: qEnd - i), kind: .property))
                        i = qEnd + 1
                    }
                } else {
                    var colon = i
                    while colon < lineEnd {
                        if units[colon] == 35, colon > i, units[colon - 1] == 32 { break }
                        if units[colon] == 58 /* : */, (colon + 1 == lineEnd || units[colon + 1] == 32 || units[colon + 1] == 9) {
                            break
                        }
                        colon += 1
                    }
                    if colon < lineEnd, units[colon] == 58 /* : */, colon > i {
                        var trimmedEnd = colon
                        while trimmedEnd > i, units[trimmedEnd - 1] == 32 || units[trimmedEnd - 1] == 9 { trimmedEnd -= 1 }
                        if trimmedEnd > i {
                            tokens.append(SyntaxToken(range: NSRange(location: i, length: trimmedEnd - i), kind: .property))
                        }
                        i = colon + 1
                    }
                }
            }

            // Remainder of line: comments, quoted strings, anchors/aliases, booleans, numbers
            while i < lineEnd {
                let u = units[i]
                if u == 35 /* # */, (i == lineStart || units[i - 1] == 32 || units[i - 1] == 9) {
                    tokens.append(SyntaxToken(range: NSRange(location: i, length: lineEnd - i), kind: .comment))
                    break
                }
                if u == 34 || u == 39 {
                    let end = min(lineEnd, scanQuotedString(units, from: i, quote: u, multiline: false, doubledQuoteEscape: u == 39))
                    tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .string))
                    i = end
                    continue
                }
                if (u == 38 /* & */ || u == 42 /* * */ || u == 33 /* ! */), i + 1 < lineEnd, isIdentContinue(units[i + 1]) {
                    var end = i + 2
                    while end < lineEnd, units[end] != 32, units[end] != 9 { end += 1 }
                    tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .attribute))
                    i = end
                    continue
                }
                if (isDigit(u) || (u == 45 && i + 1 < lineEnd && isDigit(units[i + 1]))),
                   (i == lineStart || !isIdentContinue(units[i - 1])) {
                    let start = i
                    let end = min(lineEnd, scanNumber(units, from: u == 45 ? i + 1 : i))
                    if end == lineEnd || !isIdentContinue(units[end]) {
                        tokens.append(SyntaxToken(range: NSRange(location: start, length: end - start), kind: .number))
                    }
                    i = end
                    continue
                }
                if isIdentStart(u) {
                    var end = i + 1
                    while end < lineEnd, isIdentContinue(units[end]) { end += 1 }
                    if i == lineStart || !isIdentContinue(units[i - 1]),
                       end == lineEnd || !isIdentContinue(units[end]) {
                        let word = String(decoding: units[i..<end], as: UTF16.self).lowercased()
                        if ["true", "false", "null", "yes", "no", "on", "off"].contains(word) {
                            tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .keyword))
                        }
                    }
                    i = end
                    continue
                }
                i += 1
            }

            lineStart = nextLineStart
        }
        return tokens
    }

    // MARK: - TOML / INI

    private static func tokenizeConfig(_ units: [UInt16], isTOML: Bool) -> [SyntaxToken] {
        var tokens: [SyntaxToken] = []
        let count = units.count
        var lineStart = 0

        while lineStart < count {
            let (lineEnd, nextLineStart) = scanLineBounds(units, from: lineStart)
            var i = lineStart
            while i < lineEnd, units[i] == 32 || units[i] == 9 { i += 1 }
            if i < lineEnd {
                if units[i] == 35 /* # */ || (!isTOML && units[i] == 59 /* ; */) {
                    tokens.append(SyntaxToken(range: NSRange(location: i, length: lineEnd - i), kind: .comment))
                    lineStart = nextLineStart
                    continue
                }
                if units[i] == 91 /* [ */ {
                    var end = i + 1
                    while end < lineEnd, units[end] != 93 /* ] */ { end += 1 }
                    while end < lineEnd, units[end] == 93 /* ] */ { end += 1 }
                    tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .tag))
                    i = end
                } else {
                    var eq = i
                    while eq < lineEnd, units[eq] != 61 /* = */, units[eq] != 35 { eq += 1 }
                    if eq < lineEnd, units[eq] == 61 /* = */ {
                        var kEnd = eq
                        while kEnd > i, units[kEnd - 1] == 32 || units[kEnd - 1] == 9 { kEnd -= 1 }
                        if kEnd > i {
                            tokens.append(SyntaxToken(range: NSRange(location: i, length: kEnd - i), kind: .property))
                        }
                        i = eq + 1
                    }
                }
            }

            while i < lineEnd {
                let u = units[i]
                if u == 35 /* # */ || (!isTOML && u == 59 /* ; */ && (i == lineStart || units[i - 1] == 32 || units[i - 1] == 9)) {
                    tokens.append(SyntaxToken(range: NSRange(location: i, length: lineEnd - i), kind: .comment))
                    break
                }
                if u == 34 || u == 39 {
                    let end = min(lineEnd, scanQuotedString(units, from: i, quote: u, multiline: false, doubledQuoteEscape: false))
                    tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .string))
                    i = end
                    continue
                }
                if (isDigit(u) || (u == 45 && i + 1 < lineEnd && isDigit(units[i + 1]))),
                   (i == lineStart || !isIdentContinue(units[i - 1])) {
                    let start = i
                    let end = min(lineEnd, scanNumber(units, from: u == 45 ? i + 1 : i))
                    if end == lineEnd || !isIdentContinue(units[end]) {
                        tokens.append(SyntaxToken(range: NSRange(location: start, length: end - start), kind: .number))
                    }
                    i = end
                    continue
                }
                if isIdentStart(u) {
                    var end = i + 1
                    while end < lineEnd, isIdentContinue(units[end]) { end += 1 }
                    let word = String(decoding: units[i..<end], as: UTF16.self).lowercased()
                    if word == "true" || word == "false" || word == "null" {
                        tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .keyword))
                    }
                    i = end
                    continue
                }
                i += 1
            }

            lineStart = nextLineStart
        }
        return tokens
    }

    // MARK: - Markup (HTML, XML, SVG, Plist)

    private static func tokenizeMarkup(_ units: [UInt16]) -> [SyntaxToken] {
        var tokens: [SyntaxToken] = []
        let count = units.count
        var i = 0

        while i < count {
            if units[i] == 60 /* < */ {
                // <!-- ... -->
                if i + 3 < count, units[i + 1] == 33 /* ! */, units[i + 2] == 45, units[i + 3] == 45 {
                    var end = i + 4
                    while end + 2 < count {
                        if units[end] == 45 && units[end + 1] == 45 && units[end + 2] == 62 {
                            end += 3
                            break
                        }
                        end += 1
                    }
                    if end + 2 >= count { end = count }
                    tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .comment))
                    i = end
                    continue
                }
                // <!DOCTYPE ...> / <![CDATA[...]]> / <?...?>
                if i + 1 < count, units[i + 1] == 33 /* ! */ || units[i + 1] == 63 /* ? */ {
                    let isPI = units[i + 1] == 63
                    var end = i + 2
                    while end < count {
                        if isPI, units[end] == 63, end + 1 < count, units[end + 1] == 62 {
                            end += 2
                            break
                        }
                        if !isPI, units[end] == 62 {
                            end += 1
                            break
                        }
                        end += 1
                    }
                    tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .attribute))
                    i = end
                    continue
                }
                // <tag attr="value"> or </tag>
                var j = i + 1
                if j < count, units[j] == 47 /* / */ { j += 1 }
                if j < count, isMarkupIdentStart(units[j]) {
                    var nameEnd = j + 1
                    while nameEnd < count, isMarkupIdentChar(units[nameEnd]) { nameEnd += 1 }
                    tokens.append(SyntaxToken(range: NSRange(location: i, length: nameEnd - i), kind: .tag))
                    i = nameEnd
                    // Inside tag until `>`
                    while i < count {
                        let u = units[i]
                        if u == 62 /* > */ {
                            tokens.append(SyntaxToken(range: NSRange(location: i, length: 1), kind: .tag))
                            i += 1
                            break
                        }
                        if u == 47 /* / */, i + 1 < count, units[i + 1] == 62 {
                            tokens.append(SyntaxToken(range: NSRange(location: i, length: 2), kind: .tag))
                            i += 2
                            break
                        }
                        if u == 34 || u == 39 {
                            let end = scanQuotedString(units, from: i, quote: u, multiline: true, doubledQuoteEscape: false)
                            tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .string))
                            i = end
                            continue
                        }
                        if isMarkupIdentStart(u) {
                            var attrEnd = i + 1
                            while attrEnd < count, isMarkupIdentChar(units[attrEnd]) { attrEnd += 1 }
                            tokens.append(SyntaxToken(range: NSRange(location: i, length: attrEnd - i), kind: .property))
                            i = attrEnd
                            continue
                        }
                        i += 1
                    }
                    continue
                }
            } else if units[i] == 38 /* & */ {
                var end = i + 1
                if end < count, units[end] == 35 { end += 1 }
                while end < count, end - i <= 12, isASCIIAlphaNum(units[end]) { end += 1 }
                if end < count, units[end] == 59 /* ; */, end > i + 1 {
                    end += 1
                    tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .attribute))
                    i = end
                    continue
                }
            }
            i += 1
        }
        return tokens
    }

    // MARK: - CSS

    private static func tokenizeCSS(_ units: [UInt16]) -> [SyntaxToken] {
        var tokens: [SyntaxToken] = []
        let count = units.count
        var braceDepth = 0
        var i = 0

        while i < count {
            let u = units[i]
            if u == 47 /* / */, i + 1 < count, units[i + 1] == 42 {
                let end = scanBlockComment(units, from: i, nested: false)
                tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .comment))
                i = end
                continue
            }
            if u == 47 /* / */, i + 1 < count, units[i + 1] == 47 {
                let end = scanToEndOfLine(units, from: i)
                tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .comment))
                i = end
                continue
            }
            if u == 34 || u == 39 {
                let end = scanQuotedString(units, from: i, quote: u, multiline: false, doubledQuoteEscape: false)
                tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .string))
                i = end
                continue
            }
            if u == 123 /* { */ { braceDepth += 1; i += 1; continue }
            if u == 125 /* } */ { braceDepth = max(0, braceDepth - 1); i += 1; continue }
            if u == 64 /* @ */, i + 1 < count, isIdentStart(units[i + 1]) {
                var end = i + 2
                while end < count, isMarkupIdentChar(units[end]) { end += 1 }
                tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .attribute))
                i = end
                continue
            }
            if u == 35 /* # */, braceDepth > 0, i + 1 < count, isHexDigit(units[i + 1]) {
                var end = i + 2
                while end < count, isHexDigit(units[end]) { end += 1 }
                tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .number))
                i = end
                continue
            }
            if isDigit(u), (i == 0 || !isIdentContinue(units[i - 1])) {
                var end = scanNumber(units, from: i)
                while end < count, isIdentStart(units[end]) || units[end] == 37 /* % */ { end += 1 }
                tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .number))
                i = end
                continue
            }
            if braceDepth > 0, isIdentStart(u) || u == 45 /* - */ {
                var end = i + 1
                while end < count, isIdentContinue(units[end]) || units[end] == 45 { end += 1 }
                var peek = end
                while peek < count, units[peek] == 32 || units[peek] == 9 { peek += 1 }
                if peek < count, units[peek] == 58 /* : */, !(peek + 1 < count && units[peek + 1] == 58) {
                    tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .property))
                }
                i = end
                continue
            }
            i += 1
        }
        return tokens
    }

    // MARK: - Markdown Source

    private static func tokenizeMarkdown(_ units: [UInt16]) -> [SyntaxToken] {
        var tokens: [SyntaxToken] = []
        let count = units.count
        var lineStart = 0
        var fenceChar: UInt16?
        var fenceLength = 0
        var fenceLanguage: SyntaxLanguage?
        var fenceBodyStart: Int?

        while lineStart < count {
            let (lineEnd, nextLineStart) = scanLineBounds(units, from: lineStart)
            var indent = lineStart
            while indent < lineEnd, units[indent] == 32 && (indent - lineStart) < 3 { indent += 1 }

            // Check fenced code block open/close
            if indent < lineEnd, (units[indent] == 96 /* ` */ || units[indent] == 126 /* ~ */) {
                let marker = units[indent]
                var run = indent
                while run < lineEnd, units[run] == marker { run += 1 }
                let len = run - indent
                if len >= 3 {
                    if let activeChar = fenceChar {
                        var trailing = run
                        while trailing < lineEnd, units[trailing] == 32 || units[trailing] == 9 { trailing += 1 }
                        if activeChar == marker, len >= fenceLength, trailing == lineEnd {
                            if let bodyStart = fenceBodyStart, bodyStart < lineStart, let nestedLang = fenceLanguage {
                                let bodyText = String(decoding: units[bodyStart..<lineStart], as: UTF16.self)
                                for nested in tokenize(bodyText, language: nestedLang) {
                                    tokens.append(SyntaxToken(
                                        range: NSRange(location: bodyStart + nested.range.location, length: nested.range.length),
                                        kind: nested.kind
                                    ))
                                }
                            }
                            tokens.append(SyntaxToken(range: NSRange(location: lineStart, length: lineEnd - lineStart), kind: .attribute))
                            fenceChar = nil
                            fenceLength = 0
                            fenceLanguage = nil
                            fenceBodyStart = nil
                            lineStart = nextLineStart
                            continue
                        }
                    } else {
                        let info = String(decoding: units[run..<lineEnd], as: UTF16.self)
                        if marker == 96, info.contains("`") {
                            // Inline backtick span starting line, not a fence.
                        } else {
                            let detected = detect(markdownLanguageHint: info)
                            fenceLanguage = detected == .markdown ? nil : detected
                            fenceChar = marker
                            fenceLength = len
                            fenceBodyStart = nextLineStart
                            tokens.append(SyntaxToken(range: NSRange(location: lineStart, length: lineEnd - lineStart), kind: .attribute))
                            lineStart = nextLineStart
                            continue
                        }
                    }
                }
            }

            if fenceChar != nil {
                lineStart = nextLineStart
                continue
            }

            // ATX Headings
            if indent < lineEnd, units[indent] == 35 /* # */ {
                var hashes = indent
                while hashes < lineEnd, units[hashes] == 35 && (hashes - indent) < 6 { hashes += 1 }
                if hashes == lineEnd || units[hashes] == 32 || units[hashes] == 9 {
                    tokens.append(SyntaxToken(range: NSRange(location: lineStart, length: lineEnd - lineStart), kind: .tag))
                    lineStart = nextLineStart
                    continue
                }
            }

            // Blockquote
            if indent < lineEnd, units[indent] == 62 /* > */ {
                tokens.append(SyntaxToken(range: NSRange(location: indent, length: lineEnd - indent), kind: .comment))
                lineStart = nextLineStart
                continue
            }

            // Inline Markdown spans
            var i = lineStart
            while i < lineEnd {
                let u = units[i]
                if u == 96 /* ` */ {
                    var end = i + 1
                    while end < lineEnd, units[end] != 96 { end += 1 }
                    if end < lineEnd {
                        end += 1
                        tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .string))
                        i = end
                        continue
                    }
                } else if (u == 42 /* * */ || u == 95 /* _ */), i + 1 < lineEnd, units[i + 1] == u {
                    var end = i + 2
                    while end + 1 < lineEnd, !(units[end] == u && units[end + 1] == u) { end += 1 }
                    if end + 1 < lineEnd {
                        end += 2
                        tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .keyword))
                        i = end
                        continue
                    }
                } else if u == 42 /* * */ {
                    var end = i + 1
                    while end < lineEnd, units[end] != 42 { end += 1 }
                    if end < lineEnd, end > i + 1 {
                        end += 1
                        tokens.append(SyntaxToken(range: NSRange(location: i, length: end - i), kind: .type))
                        i = end
                        continue
                    }
                } else if u == 91 /* [ */ || (u == 33 /* ! */ && i + 1 < lineEnd && units[i + 1] == 91) {
                    let bracketStart = u == 33 ? i + 1 : i
                    var closeBracket = bracketStart + 1
                    while closeBracket < lineEnd, units[closeBracket] != 93 /* ] */ { closeBracket += 1 }
                    if closeBracket + 1 < lineEnd, units[closeBracket] == 93, units[closeBracket + 1] == 40 /* ( */ {
                        var closeParen = closeBracket + 2
                        while closeParen < lineEnd, units[closeParen] != 41 /* ) */ { closeParen += 1 }
                        if closeParen < lineEnd {
                            tokens.append(SyntaxToken(range: NSRange(location: i, length: (closeBracket + 1) - i), kind: .property))
                            tokens.append(SyntaxToken(range: NSRange(location: closeBracket + 1, length: (closeParen + 1) - (closeBracket + 1)), kind: .attribute))
                            i = closeParen + 1
                            continue
                        }
                    }
                }
                i += 1
            }

            lineStart = nextLineStart
        }

        // Unclosed fenced code block still highlights its known-language body until EOF
        if fenceChar != nil, let bodyStart = fenceBodyStart, bodyStart < count, let nestedLang = fenceLanguage {
            let bodyText = String(decoding: units[bodyStart..<count], as: UTF16.self)
            for nested in tokenize(bodyText, language: nestedLang) {
                tokens.append(SyntaxToken(
                    range: NSRange(location: bodyStart + nested.range.location, length: nested.range.length),
                    kind: nested.kind
                ))
            }
        }
        return tokens
    }

    // MARK: - Diff / Patch

    private static func tokenizeDiff(_ units: [UInt16]) -> [SyntaxToken] {
        var tokens: [SyntaxToken] = []
        let count = units.count
        var lineStart = 0

        while lineStart < count {
            let (lineEnd, nextLineStart) = scanLineBounds(units, from: lineStart)
            let len = lineEnd - lineStart
            if len > 0 {
                let first = units[lineStart]
                if startsWithASCII(units, at: lineStart, limit: lineEnd, "diff ") ||
                   startsWithASCII(units, at: lineStart, limit: lineEnd, "index ") ||
                   startsWithASCII(units, at: lineStart, limit: lineEnd, "--- ") ||
                   startsWithASCII(units, at: lineStart, limit: lineEnd, "+++ ") ||
                   startsWithASCII(units, at: lineStart, limit: lineEnd, "@@") {
                    tokens.append(SyntaxToken(range: NSRange(location: lineStart, length: len), kind: .diffHeader))
                } else if first == 43 /* + */ {
                    tokens.append(SyntaxToken(range: NSRange(location: lineStart, length: len), kind: .diffAdded))
                } else if first == 45 /* - */ {
                    tokens.append(SyntaxToken(range: NSRange(location: lineStart, length: len), kind: .diffRemoved))
                }
            }
            lineStart = nextLineStart
        }
        return tokens
    }

    // MARK: - Scanner Primitives

    private static func scanToEndOfLine(_ units: [UInt16], from start: Int) -> Int {
        var i = start
        while i < units.count, units[i] != 10 && units[i] != 13 { i += 1 }
        return i
    }

    private static func scanLineBounds(_ units: [UInt16], from start: Int) -> (lineEnd: Int, nextLineStart: Int) {
        let lineEnd = scanToEndOfLine(units, from: start)
        var next = lineEnd
        if next < units.count, units[next] == 13 /* \r */ { next += 1 }
        if next < units.count, units[next] == 10 /* \n */ { next += 1 }
        return (lineEnd, next)
    }

    private static func scanBlockComment(_ units: [UInt16], from start: Int, nested: Bool) -> Int {
        let count = units.count
        var depth = 1
        var i = start + 2
        while i < count {
            if nested, units[i] == 47 /* / */, i + 1 < count, units[i + 1] == 42 /* * */ {
                depth += 1
                i += 2
                continue
            }
            if units[i] == 42 /* * */, i + 1 < count, units[i + 1] == 47 /* / */ {
                depth -= 1
                i += 2
                if depth == 0 { return i }
                continue
            }
            i += 1
        }
        return count
    }

    private static func scanQuotedString(_ units: [UInt16], from start: Int, quote: UInt16,
                                         multiline: Bool, doubledQuoteEscape: Bool) -> Int {
        let count = units.count
        var i = start + 1
        while i < count {
            let u = units[i]
            if !multiline && (u == 10 || u == 13) {
                return i
            }
            if !doubledQuoteEscape && u == 92 /* \ */ {
                i += 2
                continue
            }
            if u == quote {
                if doubledQuoteEscape, i + 1 < count, units[i + 1] == quote {
                    i += 2
                    continue
                }
                return i + 1
            }
            i += 1
        }
        return count
    }

    private static func scanTripleString(_ units: [UInt16], from start: Int, quote: UInt16) -> Int {
        let count = units.count
        var i = start + 3
        while i < count {
            if units[i] == 92 /* \ */ {
                i += 2
                continue
            }
            if i + 2 < count, units[i] == quote, units[i + 1] == quote, units[i + 2] == quote {
                return i + 3
            }
            i += 1
        }
        return count
    }

    private static func scanSwiftRawString(_ units: [UInt16], from start: Int, hashCount: Int) -> Int {
        let count = units.count
        var i = start + hashCount + 1
        while i < count {
            let u = units[i]
            if u == 10 || u == 13 { return i }
            if u == 34 /* " */ {
                var matches = true
                if i + hashCount < count {
                    for offset in 1...hashCount {
                        if units[i + offset] != 35 { matches = false; break }
                    }
                    if matches { return i + hashCount + 1 }
                }
            }
            i += 1
        }
        return count
    }

    private static func scanNumber(_ units: [UInt16], from start: Int) -> Int {
        let count = units.count
        var i = start
        if i + 1 < count, units[i] == 48 /* 0 */ {
            let next = units[i + 1]
            if next == 120 || next == 88 /* 0x */ {
                i += 2
                while i < count, isHexDigit(units[i]) || units[i] == 95 { i += 1 }
                return i
            }
            if next == 98 || next == 66 /* 0b */ {
                i += 2
                while i < count, units[i] == 48 || units[i] == 49 || units[i] == 95 { i += 1 }
                return i
            }
            if next == 111 || next == 79 /* 0o */ {
                i += 2
                while i < count, (48...55).contains(units[i]) || units[i] == 95 { i += 1 }
                return i
            }
        }
        while i < count, isDigit(units[i]) || units[i] == 95 { i += 1 }
        if i + 1 < count, units[i] == 46 /* . */, isDigit(units[i + 1]) {
            i += 2
            while i < count, isDigit(units[i]) || units[i] == 95 { i += 1 }
        }
        if i < count, units[i] == 101 || units[i] == 69 /* e / E */ {
            var exp = i + 1
            if exp < count, units[exp] == 43 || units[exp] == 45 { exp += 1 }
            if exp < count, isDigit(units[exp]) {
                i = exp + 1
                while i < count, isDigit(units[i]) || units[i] == 95 { i += 1 }
            }
        }
        return i
    }

    private static func startsWithASCII(_ units: [UInt16], at start: Int, limit: Int, _ prefix: String) -> Bool {
        let needle = Array(prefix.utf16)
        guard start + needle.count <= limit else { return false }
        for idx in 0..<needle.count where units[start + idx] != needle[idx] { return false }
        return true
    }

    private static func isDigit(_ u: UInt16) -> Bool { (48...57).contains(u) }
    private static func isHexDigit(_ u: UInt16) -> Bool {
        (48...57).contains(u) || (65...70).contains(u) || (97...102).contains(u)
    }
    private static func isASCIIAlphaNum(_ u: UInt16) -> Bool {
        (48...57).contains(u) || (65...90).contains(u) || (97...122).contains(u)
    }
    private static func isIdentStart(_ u: UInt16) -> Bool {
        (65...90).contains(u) || (97...122).contains(u) || u == 95 /* _ */
    }
    private static func isIdentContinue(_ u: UInt16) -> Bool {
        isASCIIAlphaNum(u) || u == 95 /* _ */
    }
    private static func isMarkupIdentStart(_ u: UInt16) -> Bool {
        isIdentStart(u) || u == 58 /* : */
    }
    private static func isMarkupIdentChar(_ u: UInt16) -> Bool {
        isIdentContinue(u) || u == 45 /* - */ || u == 46 /* . */ || u == 58 /* : */
    }
    private static func isWhitespaceOrNewline(_ u: UInt16) -> Bool {
        u == 32 || u == 9 || u == 10 || u == 13
    }
    private static func isPascalCaseType(_ slice: ArraySlice<UInt16>) -> Bool {
        guard let first = slice.first, (65...90).contains(first), slice.count >= 2 else { return false }
        return slice.contains { (97...122).contains($0) }
    }
}
