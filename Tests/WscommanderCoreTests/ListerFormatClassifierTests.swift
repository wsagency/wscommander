import Foundation
import XCTest
import WscommanderCore

final class ListerFormatClassifierTests: XCTestCase {
    func testSourceAndDataExtensionsSelectText() {
        let extensions = ["txt", "md", "json", "xml", "yaml", "plist", "csv", "log", "ini", "conf", "sh", "py", "rb", "js", "ts", "swift", "c", "h", "m", "mm", "cpp", "hpp", "java", "go", "rs", "sql"]
        for ext in extensions {
            XCTAssertEqual(ListerFormatClassifier.mode(for: URL(fileURLWithPath: "fixture.\(ext)")), .text, "Expected Text for .\(ext)")
        }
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
}
