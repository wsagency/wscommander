import Foundation
import XCTest
@testable import WscommanderCore

final class HelpCatalogTests: XCTestCase {
    func testCatalogCoversEveryHelpTopicIDWithValidContent() {
        let catalogIDs = HelpCatalog.topics.map(\.id)
        XCTAssertEqual(Set(catalogIDs), Set(HelpTopicID.allCases))
        XCTAssertEqual(catalogIDs.count, HelpTopicID.allCases.count)

        for topic in HelpCatalog.topics {
            XCTAssertFalse(topic.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, topic.id.rawValue)
            XCTAssertFalse(topic.subtitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, topic.id.rawValue)
            XCTAssertFalse(topic.symbolName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, topic.id.rawValue)
            XCTAssertFalse(topic.keywords.isEmpty, topic.id.rawValue)
            XCTAssertFalse(topic.sections.isEmpty, topic.id.rawValue)
            for section in topic.sections {
                XCTAssertFalse(section.heading.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                XCTAssertFalse(section.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            XCTAssertEqual(HelpCatalog.topic(for: topic.id), topic)
        }
    }

    func testSearchFiltersCaseInsensitivelyAndSupportsMultiTokenQueries() {
        let all = HelpCatalog.search(query: "   ")
        XCTAssertEqual(all.map(\.topic.id), HelpCatalog.topics.map(\.id))

        let directCopy = HelpCatalog.search(query: "direct copy")
        XCTAssertTrue(directCopy.contains { $0.topic.id == .transfersQueue })

        let mcp = HelpCatalog.search(query: "wsc mcp")
        XCTAssertEqual(mcp.first?.topic.id, .automationMcp)

        let multi = HelpCatalog.search(query: "sftp bonjour")
        XCTAssertTrue(multi.contains { $0.topic.id == .archivesNetwork })

        let fda = HelpCatalog.search(query: "Full Disk Access")
        XCTAssertTrue(fda.contains { $0.topic.id == .gettingStarted })

        let missing = HelpCatalog.search(query: "zzzznonexistent12345")
        XCTAssertTrue(missing.isEmpty)
    }

    func testSettingsTabMappingCoversEverySettingsTab() {
        XCTAssertEqual(HelpCatalog.topicForSettingsTab("general"), .gettingStarted)
        XCTAssertEqual(HelpCatalog.topicForSettingsTab("advanced"), .gettingStarted)
        XCTAssertEqual(HelpCatalog.topicForSettingsTab("panels"), .navigationSelection)
        XCTAssertEqual(HelpCatalog.topicForSettingsTab("theme"), .navigationSelection)
        XCTAssertEqual(HelpCatalog.topicForSettingsTab("operations"), .transfersQueue)
        XCTAssertEqual(HelpCatalog.topicForSettingsTab("viewer-editor-terminal"), .viewerEditor)
        XCTAssertEqual(HelpCatalog.topicForSettingsTab("keyboard"), .keyboardShortcuts)
        XCTAssertEqual(HelpCatalog.topicForSettingsTab("remote"), .archivesNetwork)
        XCTAssertEqual(HelpCatalog.topicForSettingsTab("automation"), .automationMcp)
        XCTAssertEqual(HelpCatalog.topicForSettingsTab(nil), .gettingStarted)
        XCTAssertEqual(HelpCatalog.topicForSettingsTab("unknown-tab"), .gettingStarted)
    }

    func testHelpLinksUseExpectedHTTPSDestinations() {
        let urls = [
            HelpLinks.documentationURL,
            HelpLinks.mcpGuideURL,
            HelpLinks.reportIssueURL,
            HelpLinks.releasesURL,
        ]
        for url in urls {
            XCTAssertEqual(url.scheme, "https")
        }
        XCTAssertEqual(HelpLinks.documentationURL.host, "wscommander.com")
        XCTAssertEqual(HelpLinks.mcpGuideURL.host, "wscommander.com")
        XCTAssertEqual(HelpLinks.reportIssueURL.host, "github.com")
        XCTAssertEqual(HelpLinks.releasesURL.host, "github.com")
    }

    func testHelpMenuCommandsRegisteredDeniedToAutomationAndConflictFree() throws {
        XCTAssertEqual(BuiltInCommands.menuOrder.last, "Help")
        let registry = try CommandRegistry(definitions: BuiltInCommands.definitions)
        let helpIDs = [
            "help.open",
            "help.keyboardShortcuts",
            "help.onlineDocs",
            "help.mcpGuide",
            "help.reportIssue",
            "help.releaseNotes",
        ]
        for rawID in helpIDs {
            let def = try XCTUnwrap(registry.command(id: rawID), rawID)
            XCTAssertEqual(def.menuPath, ["Help"])
            XCTAssertTrue(AutomationCommandPolicy.deniedCommands.contains(rawID), rawID)
            XCTAssertFalse(AutomationCommandPolicy.allowedCommands.contains(rawID), rawID)
        }

        let openDef = try XCTUnwrap(registry.command(id: "help.open"))
        for preset in KeyBindingPreset.allCases {
            let bindings = openDef.bindings(for: preset)
            XCTAssertTrue(bindings.contains(KeyBinding(key: .character("?"), modifiers: [.command], scope: .pane)))
            XCTAssertTrue(bindings.contains(KeyBinding(key: .function(1), modifiers: [], scope: .pane)))
            let allBindings = Dictionary(uniqueKeysWithValues: registry.commands.map { ($0.id, $0.bindings(for: preset)) })
            XCTAssertFalse(
                KeyBindingAnalyzer.conflicts(in: allBindings).contains {
                    $0.firstCommand == "help.open" || $0.secondCommand == "help.open"
                },
                "help.open binding conflict in \(preset)"
            )
        }
    }
}
