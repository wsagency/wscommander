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

    func testEveryTopicHasADiataxisKindAndUniqueSectionAnchors() {
        XCTAssertEqual(HelpDiataxis.allCases.map(\.rawValue), ["tutorials", "how-to", "reference", "explanation"])
        XCTAssertEqual(HelpDiataxis.allCases.map(\.title), ["Tutorials", "How-To Guides", "Reference", "Explanation"])
        XCTAssertEqual(HelpCatalog.topic(for: .gettingStarted).diataxis, .tutorials)
        XCTAssertEqual(HelpCatalog.topic(for: .transfersQueue).diataxis, .howTo)
        XCTAssertEqual(HelpCatalog.topic(for: .keyboardShortcuts).diataxis, .reference)
        XCTAssertEqual(HelpCatalog.topic(for: .troubleshooting).diataxis, .explanation)
        // Every kind is in use, so no group of the docs sidebar is empty.
        XCTAssertEqual(Set(HelpCatalog.topics.map(\.diataxis)), Set(HelpDiataxis.allCases))

        for topic in HelpCatalog.topics {
            let anchors = topic.sections.map(\.anchor)
            XCTAssertEqual(Set(anchors).count, anchors.count, topic.id.rawValue)
            for anchor in anchors {
                XCTAssertNotNil(anchor.range(of: "^[a-z0-9]+(-[a-z0-9]+)*$", options: .regularExpression), anchor)
            }
            // Inline marks of the guide source are for the website; Help text is plain.
            for text in topic.sections.flatMap({ [$0.body] + $0.bullets + $0.callouts.map(\.text) }) {
                XCTAssertFalse(text.contains("**") || text.contains("`"), text)
            }
        }
    }

    func testContextualSectionLinksPointAtExistingSections() {
        for link in [HelpSectionLink.findFiles, HelpSectionLink.batchRename] {
            let topic = HelpCatalog.topic(for: link.topic)
            XCTAssertEqual(topic.id, .searchUtilities)
            XCTAssertTrue(topic.sections.contains { $0.anchor == link.sectionAnchor }, link.sectionAnchor)
        }
        XCTAssertNotEqual(HelpSectionLink.findFiles, HelpSectionLink.batchRename)
    }

    func testSearchReportsTheBestMatchingSection() throws {
        let transfers = try XCTUnwrap(HelpCatalog.search(query: "direct copy").first { $0.topic.id == .transfersQueue })
        let section = try XCTUnwrap(transfers.topic.sections.first { $0.anchor == transfers.matchedSectionAnchor })
        XCTAssertEqual(transfers.matchedSnippet, section.heading)
        XCTAssertTrue(section.heading.localizedCaseInsensitiveContains("Direct Copy"))

        // A callout is part of its section: the permanent-delete warning lives under copy and move.
        let warning = try XCTUnwrap(HelpCatalog.search(query: "permanently confirm").first { $0.topic.id == .transfersQueue })
        let warned = try XCTUnwrap(warning.topic.sections.first { $0.anchor == warning.matchedSectionAnchor })
        XCTAssertTrue(warned.callouts.contains { $0.kind == .warning && $0.text.contains("permanently") })

        // A query that matches only the title or keywords names no section.
        let keywordOnly = try XCTUnwrap(HelpCatalog.search(query: "hotkeys").first)
        XCTAssertEqual(keywordOnly.topic.id, .keyboardShortcuts)
        XCTAssertNil(keywordOnly.matchedSnippet)
        XCTAssertNil(keywordOnly.matchedSectionAnchor)

        for result in HelpCatalog.search(query: "") {
            XCTAssertNil(result.matchedSectionAnchor)
        }
    }

    func testMatchRangesFindEveryTokenIgnoringCaseAndDiacritics() {
        func matches(_ text: String, _ query: String) -> [String] {
            HelpCatalog.matchRanges(in: text, query: query).map { (text as NSString).substring(with: $0) }
        }

        XCTAssertEqual(matches("Copy files, then copy again. COPY.", "copy"), ["Copy", "copy", "COPY"])
        XCTAssertEqual(matches("Résumé of the resume", "resume"), ["Résumé", "resume"])
        XCTAssertEqual(matches("Direct Copy (SMB) copies directly", "  copy   DIRECT "), ["Direct", "Copy", "direct"])
        // Overlapping occurrences of different tokens merge into one range; touching ones stay apart.
        XCTAssertEqual(matches("clonefile", "clone nefi"), ["clonefi"])
        XCTAssertEqual(matches("clonefile", "clone file"), ["clone", "file"])
        XCTAssertEqual(matches("aaaa", "aa"), ["aa", "aa"])

        XCTAssertTrue(HelpCatalog.matchRanges(in: "Copy files", query: "   ").isEmpty)
        XCTAssertTrue(HelpCatalog.matchRanges(in: "", query: "copy").isEmpty)
        XCTAssertTrue(HelpCatalog.matchRanges(in: "Copy files", query: "move").isEmpty)
        XCTAssertEqual(HelpCatalog.queryTokens("  Wsc  MCP\tÉtat "), ["wsc", "mcp", "etat"])

        // Ranges are UTF-16 offsets, as NSTextStorage expects, and stay sorted.
        let text = "📁 Folder sizes — press Space, then space again"
        let ranges = HelpCatalog.matchRanges(in: text, query: "space")
        XCTAssertEqual(ranges.map { (text as NSString).substring(with: $0) }, ["Space", "space"])
        XCTAssertEqual(ranges, ranges.sorted { $0.location < $1.location })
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
