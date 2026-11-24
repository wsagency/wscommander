import Foundation
import XCTest
@testable import WscommanderCore

final class SyntaxHighlighterAndMarkdownImagesTests: XCTestCase {
    func testMarkdownImageResolverLocalPathsAndSchemes() {
        let documentURL = URL(fileURLWithPath: "/tmp/docs/readme.md")

        let relative = MarkdownImageResolver.resolve(
            imageURL: URL(string: "images/diagram.png")!,
            documentURL: documentURL,
            policy: .all
        )
        XCTAssertEqual(relative, .local(URL(fileURLWithPath: "/tmp/docs/images/diagram.png").standardizedFileURL))

        let parentRelative = MarkdownImageResolver.resolve(
            imageURL: URL(string: "../assets/photo%201.jpg?v=2#top")!,
            documentURL: documentURL,
            policy: .localOnly
        )
        XCTAssertEqual(parentRelative, .local(URL(fileURLWithPath: "/tmp/assets/photo 1.jpg").standardizedFileURL))

        let absolute = MarkdownImageResolver.resolve(
            imageURL: URL(string: "/var/tmp/pic.webp")!,
            documentURL: documentURL,
            policy: .localOnly
        )
        XCTAssertEqual(absolute, .local(URL(fileURLWithPath: "/var/tmp/pic.webp").standardizedFileURL))

        let fileScheme = MarkdownImageResolver.resolve(
            imageURL: URL(fileURLWithPath: "/tmp/other.png"),
            documentURL: documentURL,
            policy: .localOnly
        )
        XCTAssertEqual(fileScheme, .local(URL(fileURLWithPath: "/tmp/other.png").standardizedFileURL))

        let remoteURL = URL(string: "https://example.com/banner.png")!
        XCTAssertEqual(
            MarkdownImageResolver.resolve(imageURL: remoteURL, documentURL: documentURL, policy: .all),
            .remote(remoteURL)
        )
        XCTAssertNil(MarkdownImageResolver.resolve(imageURL: remoteURL, documentURL: documentURL, policy: .localOnly))
        XCTAssertNil(MarkdownImageResolver.resolve(imageURL: URL(string: "images/diagram.png")!, documentURL: documentURL, policy: .none))

        // Unsafe or unsupported schemes and malformed URLs are rejected under all policies.
        for bad in ["javascript:alert(1)", "data:image/png;base64,AAAA", "ftp://example.com/a.png", "smb://server/share/a.png", "https:///no-host.png"] {
            XCTAssertNil(
                MarkdownImageResolver.resolve(imageURL: URL(string: bad)!, documentURL: documentURL, policy: .all),
                "Expected rejection for \(bad)"
            )
        }
        XCTAssertTrue(MarkdownImageResolver.isAllowedRedirectURL(URL(string: "https://cdn.example.com/img.png")))
        XCTAssertFalse(MarkdownImageResolver.isAllowedRedirectURL(URL(string: "file:///etc/passwd")))
        XCTAssertFalse(MarkdownImageResolver.isAllowedRedirectURL(URL(string: "http:///missing-host.png")))
    }

    func testLanguageDetectionByExtensionFilenameShebangAndMarkdownHint() {
        XCTAssertEqual(SyntaxHighlighter.detect(for: URL(fileURLWithPath: "/a/AppDelegate.swift")), .swift)
        XCTAssertEqual(SyntaxHighlighter.detect(for: URL(fileURLWithPath: "/a/index.tsx")), .javascript)
        XCTAssertEqual(SyntaxHighlighter.detect(for: URL(fileURLWithPath: "/a/Makefile")), .shell)
        XCTAssertEqual(SyntaxHighlighter.detect(for: URL(fileURLWithPath: "/a/Dockerfile.prod")), .shell)
        XCTAssertEqual(SyntaxHighlighter.detect(for: URL(fileURLWithPath: "/a/.env.local")), .ini)
        XCTAssertEqual(SyntaxHighlighter.detect(for: URL(fileURLWithPath: "/a/Pipfile.lock")), nil)
        XCTAssertEqual(
            SyntaxHighlighter.detect(for: URL(fileURLWithPath: "/a/run"), textPrefix: "#!/usr/bin/env python3\nprint(1)\n"),
            .python
        )
        XCTAssertEqual(
            SyntaxHighlighter.detect(for: URL(fileURLWithPath: "/a/deploy"), textPrefix: "#!/bin/zsh\necho hi\n"),
            .shell
        )
        XCTAssertEqual(
            SyntaxHighlighter.detect(for: URL(fileURLWithPath: "/a/page"), textPrefix: "<!DOCTYPE html><html></html>"),
            .markup
        )

        XCTAssertEqual(SyntaxHighlighter.detect(markdownLanguageHint: "swift"), .swift)
        XCTAssertEqual(SyntaxHighlighter.detect(markdownLanguageHint: "typescript title=\"a\""), .javascript)
        XCTAssertEqual(SyntaxHighlighter.detect(markdownLanguageHint: "yml"), .yaml)
        XCTAssertEqual(SyntaxHighlighter.detect(markdownLanguageHint: "postgres"), .sql)
        XCTAssertNil(SyntaxHighlighter.detect(markdownLanguageHint: "plaintext"))
    }

    func testSwiftTokenizationHandlesCommentsRawStringsAttributesTypesAndEmoji() {
        let source = """
        // Line comment 🐱
        /* Outer /* Nested */ comment */
        @MainActor
        struct SampleModel {
            #if DEBUG
            let count: Int = 42_000
            let greeting = #"čćžšđ "quoted" 🐱"#
            let multi = \"\"\"
                hello \\(count)
                \"\"\"
            #endif
        }
        """
        let tokens = SyntaxHighlighter.tokenize(source, language: .swift)
        assertValidAndDisjoint(tokens, in: source)
        XCTAssertEqual(tokenKinds(in: source, tokens: tokens, matching: "// Line comment 🐱"), [.comment])
        XCTAssertEqual(tokenKinds(in: source, tokens: tokens, matching: "/* Outer /* Nested */ comment */"), [.comment])
        XCTAssertEqual(tokenKinds(in: source, tokens: tokens, matching: "@MainActor"), [.attribute])
        XCTAssertEqual(tokenKinds(in: source, tokens: tokens, matching: "struct"), [.keyword])
        XCTAssertEqual(tokenKinds(in: source, tokens: tokens, matching: "SampleModel"), [.type])
        XCTAssertEqual(tokenKinds(in: source, tokens: tokens, matching: "#if"), [.attribute])
        XCTAssertEqual(tokenKinds(in: source, tokens: tokens, matching: "42_000"), [.number])
        XCTAssertEqual(tokenKinds(in: source, tokens: tokens, matching: ##"#"čćžšđ "quoted" 🐱"#"##), [.string])
    }

    func testJSONYAMLHTMLSQLDiffAndMarkdownTokenization() {
        let json = #"{"name": "wscommander", "count": -12.5, "active": true}"#
        let jsonTokens = SyntaxHighlighter.tokenize(json, language: .json)
        assertValidAndDisjoint(jsonTokens, in: json)
        XCTAssertEqual(tokenKinds(in: json, tokens: jsonTokens, matching: "\"name\""), [.property])
        XCTAssertEqual(tokenKinds(in: json, tokens: jsonTokens, matching: "\"wscommander\""), [.string])
        XCTAssertEqual(tokenKinds(in: json, tokens: jsonTokens, matching: "-12.5"), [.number])
        XCTAssertEqual(tokenKinds(in: json, tokens: jsonTokens, matching: "true"), [.keyword])

        let yaml = """
        server: "localhost" # host
        port: 8080
        enabled: true
        """
        let yamlTokens = SyntaxHighlighter.tokenize(yaml, language: .yaml)
        assertValidAndDisjoint(yamlTokens, in: yaml)
        XCTAssertEqual(tokenKinds(in: yaml, tokens: yamlTokens, matching: "server"), [.property])
        XCTAssertEqual(tokenKinds(in: yaml, tokens: yamlTokens, matching: "\"localhost\""), [.string])
        XCTAssertEqual(tokenKinds(in: yaml, tokens: yamlTokens, matching: "# host"), [.comment])
        XCTAssertEqual(tokenKinds(in: yaml, tokens: yamlTokens, matching: "8080"), [.number])
        XCTAssertEqual(tokenKinds(in: yaml, tokens: yamlTokens, matching: "true"), [.keyword])

        let html = "<!-- hi --><div class=\"card\">text</div>"
        let htmlTokens = SyntaxHighlighter.tokenize(html, language: .markup)
        assertValidAndDisjoint(htmlTokens, in: html)
        XCTAssertEqual(tokenKinds(in: html, tokens: htmlTokens, matching: "<!-- hi -->"), [.comment])
        XCTAssertEqual(tokenKinds(in: html, tokens: htmlTokens, matching: "<div"), [.tag])
        XCTAssertEqual(tokenKinds(in: html, tokens: htmlTokens, matching: "class"), [.property])
        XCTAssertEqual(tokenKinds(in: html, tokens: htmlTokens, matching: "\"card\""), [.string])

        let sql = "SELECT id FROM users -- fetch\nWHERE count > 5;"
        let sqlTokens = SyntaxHighlighter.tokenize(sql, language: .sql)
        assertValidAndDisjoint(sqlTokens, in: sql)
        XCTAssertEqual(tokenKinds(in: sql, tokens: sqlTokens, matching: "SELECT"), [.keyword])
        XCTAssertEqual(tokenKinds(in: sql, tokens: sqlTokens, matching: "-- fetch"), [.comment])
        XCTAssertEqual(tokenKinds(in: sql, tokens: sqlTokens, matching: "5"), [.number])

        let diff = """
        diff --git a/a.swift b/a.swift
        --- a/a.swift
        +++ b/a.swift
        @@ -1,2 +1,2 @@
        -let old = 1
        +let new = 2
        """
        let diffTokens = SyntaxHighlighter.tokenize(diff, language: .diff)
        assertValidAndDisjoint(diffTokens, in: diff)
        XCTAssertEqual(tokenKinds(in: diff, tokens: diffTokens, matching: "@@ -1,2 +1,2 @@"), [.diffHeader])
        XCTAssertEqual(tokenKinds(in: diff, tokens: diffTokens, matching: "-let old = 1"), [.diffRemoved])
        XCTAssertEqual(tokenKinds(in: diff, tokens: diffTokens, matching: "+let new = 2"), [.diffAdded])

        let markdown = """
        # Title

        > Quote

        ```swift
        let answer = 42
        ```
        """
        let mdTokens = SyntaxHighlighter.tokenize(markdown, language: .markdown)
        assertValidAndDisjoint(mdTokens, in: markdown)
        XCTAssertEqual(tokenKinds(in: markdown, tokens: mdTokens, matching: "# Title"), [.tag])
        XCTAssertEqual(tokenKinds(in: markdown, tokens: mdTokens, matching: "> Quote"), [.comment])
        XCTAssertEqual(tokenKinds(in: markdown, tokens: mdTokens, matching: "let"), [.keyword])
        XCTAssertEqual(tokenKinds(in: markdown, tokens: mdTokens, matching: "42"), [.number])
    }

    func testOversizedInputSkipsSyntaxHighlightingSafely() {
        let oversized = String(repeating: "a", count: SyntaxHighlighter.maximumHighlightUTF16Length + 1)
        XCTAssertTrue(SyntaxHighlighter.tokenize(oversized, language: .swift).isEmpty)
    }

    func testViewerEditorSettingsDecodeDefaultsAndRoundTripMarkdownSyntaxOptions() throws {
        let legacyData = Data(#"{"inspectorWordWrap":false}"#.utf8)
        let legacy = try JSONDecoder().decode(ViewerEditorTerminalSettings.self, from: legacyData)
        XCTAssertTrue(legacy.markdownLoadLocalImages)
        XCTAssertTrue(legacy.markdownLoadRemoteImages)
        XCTAssertTrue(legacy.syntaxHighlightingEnabled)
        XCTAssertEqual(legacy.markdownImagePolicy, .all)

        let custom = ViewerEditorTerminalSettings(
            markdownLoadLocalImages: true,
            markdownLoadRemoteImages: false,
            syntaxHighlightingEnabled: false
        )
        let encoded = try JSONEncoder().encode(custom)
        let decoded = try JSONDecoder().decode(ViewerEditorTerminalSettings.self, from: encoded)
        XCTAssertTrue(decoded.markdownLoadLocalImages)
        XCTAssertFalse(decoded.markdownLoadRemoteImages)
        XCTAssertFalse(decoded.syntaxHighlightingEnabled)
        XCTAssertEqual(decoded.markdownImagePolicy, .localOnly)
    }

    private func assertValidAndDisjoint(_ tokens: [SyntaxToken], in source: String,
                                        file: StaticString = #filePath, line: UInt = #line) {
        let length = (source as NSString).length
        var previousEnd = 0
        for token in tokens {
            XCTAssertGreaterThanOrEqual(token.range.location, previousEnd, "Overlapping or unsorted token", file: file, line: line)
            XCTAssertGreaterThan(token.range.length, 0, "Zero-length token", file: file, line: line)
            XCTAssertLessThanOrEqual(NSMaxRange(token.range), length, "Out-of-bounds token", file: file, line: line)
            previousEnd = NSMaxRange(token.range)
        }
    }

    private func tokenKinds(in source: String, tokens: [SyntaxToken], matching substring: String) -> [SyntaxTokenKind] {
        let range = (source as NSString).range(of: substring)
        XCTAssertNotEqual(range.location, NSNotFound, "Missing substring: \(substring)")
        return tokens.filter { $0.range == range }.map(\.kind)
    }
}
