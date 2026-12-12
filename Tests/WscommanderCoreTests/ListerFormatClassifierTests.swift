import Foundation
import XCTest
import WscommanderCore

final class ListerFormatClassifierTests: XCTestCase {
    func testSourceAndDataExtensionsSelectText() {
        let extensions = ["txt", "json", "xml", "yaml", "plist", "csv", "log", "ini", "conf", "sh", "py", "rb", "js", "ts", "swift", "c", "h", "m", "mm", "cpp", "hpp", "java", "go", "rs", "sql"]
        for ext in extensions {
            XCTAssertEqual(ListerFormatClassifier.mode(for: URL(fileURLWithPath: "fixture.\(ext)")), .text, "Expected Text for .\(ext)")
        }
    }

    func testMarkdownUsesNativeModeForHTMLAndHexForBinaryBytes() {
        for ext in ["md", "MARKDOWN", "mdown", "mkd"] {
            let url = URL(fileURLWithPath: "fixture.\(ext)")
            XCTAssertTrue(ListerFormatClassifier.isMarkdown(url))
            XCTAssertEqual(ListerFormatClassifier.mode(for: url, prefix: Data("<script>ignored</script>".utf8)), .markdown)
            XCTAssertEqual(ListerFormatClassifier.mode(for: url, prefix: Data([0, 1, 2])), .hex)
        }
        XCTAssertEqual(ListerFormatClassifier.inertMode(for: .markdown), .markdown)
        XCTAssertEqual(ListerFormatClassifier.inertMode(for: .web), .text)
        XCTAssertEqual(ListerFormatClassifier.inertMode(for: .preview), .hex)
    }

    func testImageExtensionsSelectImage() {
        let extensions = ["jpg", "jpeg", "png", "gif", "heic", "heif", "tiff", "bmp", "webp", "ico"]
        for ext in extensions {
            XCTAssertEqual(ListerFormatClassifier.mode(for: URL(fileURLWithPath: "fixture.\(ext)")), .image, "Expected Image for .\(ext)")
        }
    }

    func testQuickLookExtensionsSelectPreview() {
        let extensions = ["pdf", "mp4", "mov", "m4v", "mp3", "m4a", "wav", "aiff"]
        for ext in extensions {
            XCTAssertEqual(ListerFormatClassifier.mode(for: URL(fileURLWithPath: "fixture.\(ext)")), .preview, "Expected Preview for .\(ext)")
        }
    }

    func testHTMLExtensionsSelectWeb() {
        for ext in ["html", "htm", "xhtml"] {
            XCTAssertEqual(ListerFormatClassifier.mode(for: URL(fileURLWithPath: "fixture.\(ext)")), .web)
        }
    }

    func testMagicBytesIdentifyPNGAndPDFAndExtensionlessText() {
        XCTAssertEqual(ListerFormatClassifier.mode(for: URL(fileURLWithPath: "image.unknown"), prefix: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])), .image)
        XCTAssertEqual(ListerFormatClassifier.mode(for: URL(fileURLWithPath: "document.unknown"), prefix: Data("%PDF-1.7".utf8)), .preview)
        XCTAssertEqual(ListerFormatClassifier.mode(for: URL(fileURLWithPath: "extensionless"), prefix: Data("hello, world\n".utf8)), .text)
        XCTAssertEqual(ListerFormatClassifier.mode(for: URL(fileURLWithPath: "unknown"), prefix: Data([0, 1, 2])), .hex)
    }

    func testExtensionlessJPEGGIFAndWebP() {
        let url = URL(fileURLWithPath: "image")
        XCTAssertEqual(ListerFormatClassifier.mode(for: url, prefix: Data([0xFF, 0xD8, 0xFF])), .image)
        XCTAssertEqual(ListerFormatClassifier.mode(for: url, prefix: Data("GIF89a".utf8)), .image)
        XCTAssertEqual(ListerFormatClassifier.mode(for: url, prefix: Data("RIFF\0\0\0\0WEBP".utf8)), .image)
        XCTAssertEqual(ListerFormatClassifier.mode(for: url, prefix: Data("RIFF\0\0\0\0WAVE".utf8)), .hex)
    }

    func testDotfilesAndProjectNamesWorkWithoutARegisteredType() {
        for name in [".env", ".ENV.local", ".env.production", ".ENV.KEY", ".npmrc", ".eslintrc", ".bashrc",
                     ".zshrc", ".profile", ".gitignore", ".gitattributes", "Dockerfile", "dockerfile.dev",
                     "Makefile", "MAKEFILE.release", "Jenkinsfile", "Procfile", "server.conf.j2",
                     "state.tfstate", "app.log.1", "query.sql.bak"] {
            let url = URL(fileURLWithPath: "/project/" + name)
            XCTAssertEqual(ListerFormatClassifier.mode(for: url), .text, name)
            XCTAssertEqual(ListerFormatClassifier.mode(for: url, prefix: Data()), .text, name)
        }
    }

    func testViewerAndEditorAgreeOnTextEncodings() throws {
        let url = URL(fileURLWithPath: "/project/fixture.unusual")
        let text = "Café déjà vu\r\n"
        for (encoding, foundation) in [(InspectorTextEncoding.utf8, String.Encoding.utf8),
                                      (.utf16LittleEndian, .utf16LittleEndian), (.utf16BigEndian, .utf16BigEndian),
                                      (.windowsCP1252, .windowsCP1252), (.windowsCP1252, .isoLatin1)] {
            let body = try XCTUnwrap(text.data(using: foundation))
            for mark in [Data(), Data(TextDocumentFormat.byteOrderMark(for: encoding))] {
                let bytes = mark + body
                let result = ListerFormatClassifier.classify(url, prefix: bytes)
                XCTAssertEqual(result.mode, .text)
                XCTAssertEqual(result.encoding, encoding)
                XCTAssertEqual(result.text, text)
                let document = try TextDocumentCodec.decode(bytes)
                XCTAssertEqual(document.format.encoding, encoding)
                XCTAssertEqual(try TextDocumentCodec.encode(document.text, format: document.format), bytes)
            }
        }
        for encoding in [String.Encoding.utf16LittleEndian, .utf16BigEndian] {
            let unicode = "Hello 🙂"
            let bytes = try XCTUnwrap(unicode.data(using: encoding))
            XCTAssertEqual(ListerFormatClassifier.classify(url, prefix: bytes).text, unicode)
            XCTAssertEqual(try TextDocumentCodec.decode(bytes).text, unicode)
        }
        let currency = try XCTUnwrap("€50".data(using: .windowsCP1252))
        XCTAssertEqual(ListerFormatClassifier.classify(url, prefix: currency).text, "€50")
    }

    func testBinarySignaturesAndControlsOverrideNamesAndForceText() {
        var binaries: [Data] = [
            Data([0xfe, 0xed, 0xfa, 0xce]), Data([0xcf, 0xfa, 0xed, 0xfe]), Data([0xca, 0xfe, 0xba, 0xbe]),
            Data([0x7f, 0x45, 0x4c, 0x46]), Data([0x50, 0x4b, 3, 4]), Data([0x50, 0x4b, 5, 6]),
        ]
        binaries += [
            Data([0x1f, 0x8b]), Data("SQLite format 3\0".utf8), Data("bplist00".utf8),
            Data("%PDF-1.7".utf8), Data("GIF89a".utf8), Data([0xff, 0xd8, 0xff]),
            Data([0x89, 0x50, 0x4e, 0x47, 13, 10, 26, 10]), Data("RIFF1234WEBP".utf8),
        ]
        binaries += [
            Data("ab\0c".utf8), Data("foo\0bar\0".utf8), Data(repeating: 0x1b, count: 32),
            Data([0, 1, 0, 2, 0, 3, 0, 4]), Data([0xff, 0xfe, 0x41, 0, 0, 0]), Data([0xfe, 0xff, 0x42]),
            Data(repeating: 65, count: 8192) + Data([0])
        ]
        for bytes in binaries {
            for name in [".env", ".env.local", "Makefile", "data.txt", "data.md", "data.html", "custom.xyzzy"] {
                let url = URL(fileURLWithPath: "/project/" + name)
                XCTAssertEqual(ListerFormatClassifier.mode(for: url, prefix: bytes, forceText: true), .hex, name)
                if name != "custom.xyzzy" {
                    XCTAssertEqual(ListerFormatClassifier.mode(for: url, prefix: bytes), .hex, name)
                }
            }
            XCTAssertThrowsError(try TextDocumentCodec.decode(bytes), "\(bytes.prefix(8) as NSData)")
        }
    }

    func testBinaryControlsAfterPrintableBlocksOverrideText() throws {
        let url = URL(fileURLWithPath: "/project/.env")
        for (padding, controls) in [(4096, 8192), (60_000, 2048), (524_288, 1024)] {
            let bytes = Data(repeating: 65, count: padding) + Data(repeating: 1, count: controls)
            XCTAssertEqual(ListerFormatClassifier.mode(for: url, prefix: bytes), .hex)
            XCTAssertThrowsError(try TextDocumentCodec.decode(bytes)) { error in
                XCTAssertEqual(error as? TextDocumentError, .binaryContent)
            }
        }
        let text = String(repeating: "č🐱\t\n", count: 2048) + "\u{1b}"
        XCTAssertEqual(try TextDocumentCodec.decode(Data(text.utf8)).text, text)
    }

    func testShortBOMLessUTF16WithZeroLowBytesAndCorruption() throws {
        let url = URL(fileURLWithPath: "/project/.env")
        for encoding in [String.Encoding.utf16LittleEndian, .utf16BigEndian] {
            for source in ["A=😀\n", "A=Ā\n", "A=😀", "KEY=😀😀\n", "A=🙂", "A=😀🙂😀"] {
                let bytes = try XCTUnwrap(source.data(using: encoding))
                let result = ListerFormatClassifier.classify(url, prefix: bytes)
                XCTAssertEqual(result.mode, .text)
                XCTAssertEqual(result.text, source)
                let document = try TextDocumentCodec.decode(bytes)
                XCTAssertEqual(document.text, source)
                XCTAssertFalse(document.format.includesByteOrderMark)
                XCTAssertEqual(try TextDocumentCodec.encode(document.text, format: document.format), bytes)
                for corrupt in [bytes.dropLast(), bytes + Data([0, 0])] {
                    XCTAssertEqual(ListerFormatClassifier.mode(for: url, prefix: corrupt), .hex)
                    XCTAssertThrowsError(try TextDocumentCodec.decode(corrupt))
                }
            }
        }
    }

    func testBzipRequiresBlockSizeAndStreamMarker() throws {
        let url = URL(fileURLWithPath: "/project/.env")
        for value in ["BZh=1", "BZh9=2", "BZh0314159", "BZh9file"] {
            let bytes = Data(value.utf8)
            XCTAssertEqual(ListerFormatClassifier.mode(for: url, prefix: bytes), .text)
            XCTAssertEqual(try TextDocumentCodec.decode(bytes).text, value)
        }
        for marker in [Data([0x31, 0x41, 0x59, 0x26, 0x53, 0x59]), Data([0x17, 0x72, 0x45, 0x38, 0x50, 0x90])] {
            let bytes = Data("BZh9".utf8) + marker
            XCTAssertEqual(ListerFormatClassifier.mode(for: url, prefix: bytes), .hex)
            XCTAssertThrowsError(try TextDocumentCodec.decode(bytes))
        }
    }

    func testOrdinaryMediaKeepsItsRendererUnlessTextIsRequested() {
        for (name, bytes, mode) in [("photo.gif", Data("GIF87a".utf8), ListerFormat.image),
                                    ("Dockerfile.png", Data([0x89, 0x50, 0x4e, 0x47, 13, 10, 26, 10]), .image),
                                    ("Makefile.pdf", Data("%PDF-1.6".utf8), .preview),
                                    ("file.pdf", Data("%PDF-1.6".utf8), .preview),
                                    ("slides.pptx", Data([0x50, 0x4b, 3, 4]), .preview),
                                    ("track.wav", Data("RIFF\0\0\0\0WAVE".utf8), .preview)] {
            let url = URL(fileURLWithPath: "/tmp/" + name)
            XCTAssertEqual(ListerFormatClassifier.mode(for: url, prefix: bytes), mode)
            XCTAssertEqual(ListerFormatClassifier.mode(for: url, prefix: bytes, forceText: true), .hex)
        }
        let html = URL(fileURLWithPath: "/tmp/template.html")
        XCTAssertEqual(ListerFormatClassifier.mode(for: html, prefix: Data("<p>Hello</p>".utf8), forceText: true), .text)
    }
}
