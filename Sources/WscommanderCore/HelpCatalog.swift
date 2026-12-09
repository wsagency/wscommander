// GENERATED FILE — DO NOT EDIT DIRECTLY. Edit docs/guide/*.md and run node Scripts/sync-docs.mjs

import Foundation

public enum HelpTopicID: String, CaseIterable, Codable, Hashable, Sendable {
    case gettingStarted = "getting-started"
    case navigationSelection = "navigation-selection"
    case viewerEditor = "viewer-editor"
    case transfersQueue = "transfers-queue"
    case archivesNetwork = "archives-network"
    case searchUtilities = "search-utilities"
    case maintenance = "maintenance"
    case automationMcp = "automation-mcp"
    case keyboardShortcuts = "keyboard-shortcuts"
    case troubleshooting = "troubleshooting"
}

public struct HelpSection: Equatable, Sendable {
    public let heading: String
    public let body: String
    public let bullets: [String]
    public let codeSnippet: String?

    public init(
        heading: String,
        body: String,
        bullets: [String] = [],
        codeSnippet: String? = nil
    ) {
        self.heading = heading
        self.body = body
        self.bullets = bullets
        self.codeSnippet = codeSnippet
    }
}

public struct HelpTopic: Equatable, Identifiable, Sendable {
    public let id: HelpTopicID
    public let title: String
    public let subtitle: String
    public let symbolName: String
    public let keywords: [String]
    public let sections: [HelpSection]

    public init(
        id: HelpTopicID,
        title: String,
        subtitle: String,
        symbolName: String,
        keywords: [String],
        sections: [HelpSection]
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.symbolName = symbolName
        self.keywords = keywords
        self.sections = sections
    }
}

public struct HelpSearchResult: Equatable, Sendable {
    public let topic: HelpTopic
    public let score: Int
    public let matchedSnippet: String?

    public init(topic: HelpTopic, score: Int, matchedSnippet: String?) {
        self.topic = topic
        self.score = score
        self.matchedSnippet = matchedSnippet
    }
}

public enum HelpLinks {
    public static let documentationURL = URL(string: "https://wscommander.com/docs")!
    public static let mcpGuideURL = URL(string: "https://wscommander.com/mcp")!
    public static let reportIssueURL = URL(string: "https://github.com/wsagency/wscommander/issues/new/choose")!
    public static let releasesURL = URL(string: "https://github.com/wsagency/wscommander/releases")!
}

public enum HelpCatalog {
    public static let topics: [HelpTopic] = [
        HelpTopic(
            id: .gettingStarted,
            title: "Getting Started & Full Disk Access",
            subtitle: "Dual-pane workspace, macOS permissions, themes, and software updates",
            symbolName: "sparkles",
            keywords: [
                "welcome", "onboarding", "full disk access", "fda", "permissions", "settings",
                "themes", "liquid glass", "icons", "updates", "check for updates", "f1", "f12",
                "function keys", "beta"
            ],
            sections: [
                HelpSection(
                    heading: "Dual-Pane Architecture",
                    body: "WS Commander presents two independent side-by-side panes with per-tab view modes, path bars, history, and persistent layouts. Press Tab to switch focus between left and right panes, and use Cmd+U to swap their locations.",
                    bullets: [
                        "Press Cmd+T to open a tab in the active pane, Option+Cmd+Left/Right to switch tabs, and Option+Cmd+W to close a tab.",
                        "Use Cmd+K or Shift+Cmd+P to open the Command Palette and run any menu or navigation action by name.",
                        "Press Option+Cmd+1 (Full), Option+Cmd+2 (Brief), or Option+Cmd+3 (Thumbnails) to change the active tab display mode."
                    ]
                ),
                HelpSection(
                    heading: "Full Disk Access & Hardware Function Keys",
                    body: "Standard folders trigger normal macOS permission sheets. Granting Full Disk Access lets Find Files, Space folder sizing, Branch View, Smart App Uninstaller, and Safe Cleaner read protected ~/Library and backup paths without repeated prompts.",
                    bullets: [
                        "Open WS Commander > Welcome & Setup… anytime to verify Full Disk Access and jump straight to System Settings.",
                        "If a local folder hits a macOS permission error, use the status bar Grant Full Disk Access… button.",
                        "Enable Settings > Keyboard > Use F1–F12 as standard function keys while active to switch hardware F-keys automatically whenever WS Commander is focused."
                    ]
                ),
                HelpSection(
                    heading: "Themes, Dock Icons & Software Updates",
                    body: "Customize Panel and Chrome fonts separately, choose from 8 built-in themes (including Liquid Glass Light/Dark, Commander Classic, Nord, Dracula, and Solarized Light) or build a live-preview custom preset in Settings > Theme.",
                    bullets: [
                        "Choose among Brushed Metal, Glass Auto, Glass White, Glass Dark, Glass Red, or Glass Blue app icon finishes.",
                        "Use WS Commander > Check for Updates… (or enable daily background checks in Settings > General) to download Developer ID signed & SHA-256 verified updates."
                    ]
                )
            ]
        ),
        HelpTopic(
            id: .navigationSelection,
            title: "Navigation, Selection & Folder Sizing",
            subtitle: "Tabs, volume badges, marquee drag-select, Space sizing, Branch View & Quick View",
            symbolName: "folder.badge.gearshape",
            keywords: [
                "navigation", "tabs", "volumes", "server", "badge", "tooltip", "selection",
                "marquee", "drag", "insert", "space", "folder size", "calculate", "esc", "cancel",
                "branch view", "quick view", "tree", "hotlist", "command line", "quick search",
                "filter", "columns"
            ],
            sections: [
                HelpSection(
                    heading: "Locations, Server Badges & Tooltips",
                    body: "The pane location bar and popup menu group locations into Current, Volumes, Network (active mounts + remembered recent hosts), and Recent, displaying compact base · host badges and detailed hover tooltips with protocol and server URL.",
                    bullets: [
                        "Press Option+F1 (left pane) or Option+F2 (right pane) to open the volume switcher and filter by folder name or host.",
                        "Press Ctrl+D for Directory Hotlist, Ctrl+F8 to toggle the sidebar Directory Tree, or Option+F10 to open the tree chooser sheet.",
                        "Type directly in a pane for Quick Search / Filter, or press Ctrl+L to focus the bottom shell command line."
                    ]
                ),
                HelpSection(
                    heading: "Commander Marking & Marquee Drag Selection",
                    body: "Selection stays sticky while moving the cursor with arrow keys. Mark individual rows with Insert or rubber-band drag across empty rows, secondary columns, the '..' row, or the 14 pt left gutter.",
                    bullets: [
                        "Hold Cmd, Shift, or Space while dragging to toggle or paint row selections without triggering Finder file drag.",
                        "Use Cmd+= / Keypad + and Cmd+- / Keypad - for wildcard Select/Unselect Group, Keypad * to invert, and Shift+Cmd+A to Deselect All."
                    ]
                ),
                HelpSection(
                    heading: "Fast Parallel Folder Sizing, Branch View & Quick View",
                    body: "Press Space on selected local folders (even mixed with files) to compute recursive sizes in parallel via Darwin getattrlistbulk. Live progress spinners and partial byte counts render directly inside the Size column and status bar.",
                    bullets: [
                        "Press Esc to cancel active recursive folder sizing at any time; ambient FSEvents reloads preserve running calculations.",
                        "Press Space on a single regular file to toggle system Quick Look.",
                        "Press Option+Cmd+B for Branch View (Option+Shift+Cmd+B for selected folders), or Option+Cmd+Q for the split Quick View Pane."
                    ]
                )
            ]
        ),
        HelpTopic(
            id: .viewerEditor,
            title: "Lister (F3) & Built-In Text Editor (F4)",
            subtitle: "6-mode read-only file inspector and atomic metadata-preserving editor",
            symbolName: "doc.text.magnifyingglass",
            keywords: [
                "f3", "lister", "inspector", "hex", "text", "image", "preview", "web", "markdown",
                "f4", "shift+f4", "editor", "atomic", "encoding", "utf-8", "syntax", "sha-256",
                "boyer moore"
            ],
            sections: [
                HelpSection(
                    heading: "Read-Only F3 Lister Modes",
                    body: "Press F3 to inspect large text files, binary dumps, images, Quick Look previews, HTML, or Markdown with bounded random-access paging and multi-GB/s Boyer–Moore–Horspool search.",
                    bullets: [
                        "Press 1–5 to switch between Text, Hex, Image, Preview, and Web modes; Markdown files also render a formatted Markdown mode.",
                        "Press W to toggle word wrap, N/P for next/previous sibling file, Cmd+F (or F7) to Find, Cmd+G / F3 for Find Next, and Cmd+L to jump to a line or 0x hex byte offset.",
                        "Verify file integrity directly in the Lister using explicit SHA-256 Compute and Validate actions."
                    ]
                ),
                HelpSection(
                    heading: "Atomic Metadata-Preserving F4 Editor",
                    body: "Press F4 to edit the selected local file (or Shift+F4 to create and open a new text file) with automatic encoding and line-ending detection plus an optional live Markdown split preview.",
                    bullets: [
                        "Saving stages changes into a sibling temporary file, copies POSIX permissions, ACLs, extended attributes, Finder tags, and creation timestamps, and atomically swaps it into place.",
                        "Hard-linked or restricted-metadata files rewrite safely via a temporary backup so failed saves never corrupt originals.",
                        "Configure external viewer/editor apps or per-extension overrides in Settings > Viewer, Editor & Terminal."
                    ]
                )
            ]
        ),
        HelpTopic(
            id: .transfersQueue,
            title: "File Transfers, Parallel Queue & Direct SMB Copy",
            subtitle: "APFS clonefile, F5/F6 destination sheets, F2 Queue, Run Now & Direct Copy",
            symbolName: "arrow.left.arrow.right.circle",
            keywords: [
                "f5", "f6", "copy", "move", "queue", "f2", "run now", "operations", "apfs",
                "clonefile", "checksum", "sha-256", "conflict", "direct copy", "smb", "ssh", "nas",
                "trash", "f8", "shift+f8"
            ],
            sections: [
                HelpSection(
                    heading: "Foreground F5/F6, F2 Queue & Parallel Run Now",
                    body: "F5 Copies and F6 Moves open an editable destination sheet between local panes (toggleable in Settings > Operations) and start cleanly in the foreground using APFS clonefile or COPYFILE_METADATA streaming.",
                    bullets: [
                        "Press Queue (F2) during F5/F6 setup or mid-transfer to hand an operation off to the background queue.",
                        "Open Window > Show/Hide Operations (Shift+Cmd+O) to monitor active throughput, inspect Completed destination links, or click Run Now on non-overlapping queued tasks.",
                        "F8 moves to Trash by default; Shift+F8 deletes permanently after explicit confirmation."
                    ]
                ),
                HelpSection(
                    heading: "Direct Copy (SMB) Offload",
                    body: "Opt-in Direct Copy orchestrates copies directly from a source Mac to a destination NAS share over SSH without bouncing file bytes through the controlling workstation.",
                    bullets: [
                        "Validates source/destination mount alignment before transferring bytes and detects concurrent source/destination replacements.",
                        "Supports optional SHA-256 readback verification of transferred files."
                    ]
                )
            ]
        ),
        HelpTopic(
            id: .archivesNetwork,
            title: "Archives & Network Servers (SMB, SFTP, FTP)",
            subtitle: "Inline ZIP/TAR browsing and mutation, 7z/RAR/TAR extraction, Bonjour & Keychain",
            symbolName: "externaldrive.connected.to.line.below",
            keywords: [
                "zip", "tar", "tar.gz", "7z", "rar", "pack", "unpack", "alt+f5", "alt+f9", "sftp",
                "ftp", "ftps", "smb", "afp", "nfs", "webdav", "bonjour", "connect to server",
                "network volumes", "keychain", "posix-rename"
            ],
            sections: [
                HelpSection(
                    heading: "Working Inside Archives",
                    body: "Press Return on supported archives to browse their contents right inside a pane just like normal folders. Native writers support safe in-place ZIP and TAR-family updates.",
                    bullets: [
                        "Press Option+F5 to Pack selected local items into the target pane and Option+F9 to Unpack selected archives.",
                        "Find Files (Cmd+F) can also scan inside ZIP, TAR, TAR.GZ, and 7z archives (up to 16 MiB per entry for text content)."
                    ]
                ),
                HelpSection(
                    heading: "Remote Connections & Network Volumes",
                    body: "Connect to SMB, AFP, NFS, and WebDAV shares with File > Connect to Server… (Ctrl+K) or manage active mounts and Bonjour discovery via Network Volumes… in any pane location menu.",
                    bullets: [
                        "Use Ctrl+F for ad-hoc SFTP/FTP connections and Ctrl+N for saved profiles; credentials are stored in macOS Keychain, never workspace JSON.",
                        "Transfers respect SFTP posix-rename@openssh.com and server checksum extensions, warning whenever an FTP server lacks MLST/MLSD safety proof."
                    ]
                )
            ]
        ),
        HelpTopic(
            id: .searchUtilities,
            title: "Find Files, Batch Rename, Sync & Utilities",
            subtitle: "Parallel search, multi-rename masks, directory sync, duplicates & checksums",
            symbolName: "wrench.and.screwdriver",
            keywords: [
                "find", "search", "cmd+f", "regex", "batch rename", "cmd+shift+m", "synchronize",
                "compare", "duplicates", "checksum", "blake3", "sha3", "crc-32", "split", "combine",
                "symlink", "hardlink", "attributes"
            ],
            sections: [
                HelpSection(
                    heading: "Find Files (Cmd+F)",
                    body: "Search active panes, selected directories, or entire local volumes by wildcard/regex filenames, content (UTF-8, UTF-16, Latin-1, Windows-1252, case/whole-word/NOT), size, date, age, file attributes, and archive contents.",
                    bullets: [
                        "Enable Search in archives to inspect nested ZIP, TAR, and 7z entries.",
                        "Save reusable JSON templates or switch to Indexed Spotlight search when desired."
                    ]
                ),
                HelpSection(
                    heading: "Batch Rename (Shift+Cmd+M) & Utilities",
                    body: "Batch Rename offers live old/new previews, search/replace pairs, regex, placeholders for name/range/counter/parent/date, case modes, per-folder counters, saved presets, and mtime-checked Undo.",
                    bullets: [
                        "Commands > Synchronize Directories… compares folders recursively with reviewable Copy/Delete plans and Shift+F2 Compare Directories highlights differences directly in the panes.",
                        "Files menu includes Split/Combine, Binary/Text Content Compare (Option+Cmd+D), Checksums (CRC-32, MD5, SHA-1/256/384/512, SHA3-256/512, BLAKE3), Change Attributes (Option+Cmd+A), and Symlink/Hardlink/Base64/UUE/XXE tools."
                    ]
                )
            ]
        ),
        HelpTopic(
            id: .maintenance,
            title: "Smart App Uninstaller & Safe Cleaner",
            subtitle: "Reviewable macOS app leftover cleanup and cache/build artifact Trash purge",
            symbolName: "trash.slash",
            keywords: [
                "uninstall", "app uninstaller", "leftovers", "containers", "launchagents",
                "safe cleaner", "project purge", "node_modules", "deriveddata", "caches",
                "whitelist"
            ],
            sections: [
                HelpSection(
                    heading: "Smart App Uninstaller",
                    body: "Open Commands > Uninstall Application… (or right-click an .app bundle) to inspect bundle identifiers, Application Support, Preferences, Caches, Containers, LaunchAgents/Daemons, and .pkg receipts before cleanup.",
                    bullets: [
                        "Checks for running app processes and enforces system/SIP protection automatically.",
                        "Removes only the items you keep checked and routes deletions safely through WS Commander's Trash queue."
                    ]
                ),
                HelpSection(
                    heading: "Safe Cleaner & Project Purge",
                    body: "Open Commands > Safe Cleaner & Project Purge… to reclaim space across safe developer/system caches, old installers, and marker-verified project build directories (node_modules, .build, DerivedData, target, dist, .venv, Pods).",
                    bullets: [
                        "Every purgeable build folder requires verified project markers (such as package.json or Package.swift) before selection.",
                        "Protect paths permanently with the persistent JSON whitelist; all deletions go through Trash with live operation tracking."
                    ]
                )
            ]
        ),
        HelpTopic(
            id: .automationMcp,
            title: "CLI (wsc), Local MCP Server & Agent Guard",
            subtitle: "30-tool owner-only 0600 Unix socket automation for Claude Code, Codex & scripts",
            symbolName: "terminal",
            keywords: [
                "wsc", "cli", "mcp", "wsc mcp", "wsc guard", "api.sock", "automation",
                "claude code", "claude desktop", "codex", "unix socket", "security", "audit log"
            ],
            sections: [
                HelpSection(
                    heading: "wsc Launcher & Built-In MCP Server",
                    body: "WS Commander ships an embedded POSIX CLI (`wsc`) and a 30-tool Model Context Protocol server (`wsc mcp`) communicating strictly over owner-only Unix domain socket ~/Library/Application Support/Wscommander/ipc/api.sock (0600 inside 0700 dir; zero TCP listeners).",
                    bullets: [
                        "All three automation permission switches in Settings > Automation default to OFF.",
                        "Even with mutations enabled, protected root paths, remote mutations, shell escapes, and unattended destructive operations stay blocked or require confirmation sheets."
                    ],
                    codeSnippet: """
                    ln -sf "/Applications/WS Commander.app/Contents/Resources/bin/wsc" /usr/local/bin/wsc
                    claude mcp add --transport stdio --scope user ws-commander -- \\
                      "/Applications/WS Commander.app/Contents/Resources/bin/wsc" mcp
                    """
                ),
                HelpSection(
                    heading: "Agent Guard Rules (wsc guard)",
                    body: "Install deterministic pre-tool rules so AI coding assistants route deletions, copies, moves, archive operations, and bulk transfers through WS Commander's MCP tools instead of raw shell `rm`, `mv`, or `rsync`.",
                    codeSnippet: """
                    wsc guard install claude-code --dry-run
                    wsc guard install codex --dry-run
                    """
                )
            ]
        ),
        HelpTopic(
            id: .keyboardShortcuts,
            title: "Keyboard Shortcuts Reference",
            subtitle: "Live active bindings reflecting your chosen preset and custom overrides",
            symbolName: "keyboard",
            keywords: [
                "shortcuts", "keyboard", "hotkeys", "keybindings", "total commander",
                "macos standard", "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "f10",
                "preset", "custom"
            ],
            sections: [
                HelpSection(
                    heading: "Presets & Customization",
                    body: "WS Commander supports both Total Commander and macOS Standard presets under Settings > Keyboard, with per-command shortcut recording and automatic conflict detection. The table below shows your currently active shortcuts.",
                    bullets: [
                        "Hardware F1–F12 switching can be automated per-app under Settings > Keyboard.",
                        "Type in the Search field above to filter commands and shortcuts live."
                    ]
                )
            ]
        ),
        HelpTopic(
            id: .troubleshooting,
            title: "Troubleshooting & Reporting Issues",
            subtitle: "Diagnostic logs, settings reset, update verification & GitHub feedback",
            symbolName: "lifepreserver",
            keywords: [
                "troubleshooting", "bug", "issue", "github", "logs", "reset", "permission",
                "update failed", "codesign", "support", "diagnostics", "license", "mit",
                "trademark", "logo", "brand"
            ],
            sections: [
                HelpSection(
                    heading: "Common Checks",
                    body: "Most permission, update, or network discovery hiccups resolve quickly by verifying macOS Full Disk Access, checking the active Update channel, or inspecting application logs.",
                    bullets: [
                        "Permission errors on ~/Library or external volumes: grant Full Disk Access in System Settings and click Re-check Status in Welcome & Setup….",
                        "Logging & resets: adjust log verbosity or reset settings cleanly in Settings > Advanced.",
                        "Note on older betas (<= 1.0.14): auto-updater signature verification was fixed in v1.0.15; update older builds once manually from GitHub Releases so subsequent updates work via Check for Updates…."
                    ]
                ),
                HelpSection(
                    heading: "Reporting Bugs on GitHub",
                    body: "Found a regression or want to suggest an improvement? Open a bug report or feature request on GitHub with your WS Commander version, macOS version, and reproduction steps (redacting any private paths or credentials)."
                ),
                HelpSection(
                    heading: "License & Trademarks",
                    body: "The WS Commander source code is open source under the MIT License. The WS Commander name, the WS monogram and WS Agency logos, and all app icons are reserved by WEB solutions Ltd (WS Agency) and are not covered by that license. Forks and redistributions of modified versions must use a different product name and replace the logos and app icons unless written permission is granted. See TRADEMARK.md in the GitHub repository for the full policy."
                )
            ]
        )
    ]

    public static func topic(for id: HelpTopicID) -> HelpTopic {
        topics.first { $0.id == id } ?? topics[0]
    }

    public static func topicForSettingsTab(_ tabID: String?) -> HelpTopicID {
        switch tabID {
        case "general", "advanced": .gettingStarted
        case "panels", "theme": .navigationSelection
        case "operations": .transfersQueue
        case "viewer-editor-terminal": .viewerEditor
        case "keyboard": .keyboardShortcuts
        case "remote": .archivesNetwork
        case "automation": .automationMcp
        default: .gettingStarted
        }
    }

    public static func search(query: String) -> [HelpSearchResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return topics.map { HelpSearchResult(topic: $0, score: 0, matchedSnippet: nil) }
        }
        let tokens = trimmed
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        guard !tokens.isEmpty else {
            return topics.map { HelpSearchResult(topic: $0, score: 0, matchedSnippet: nil) }
        }

        var results: [HelpSearchResult] = []
        for topic in topics {
            let titleNorm = normalize(topic.title)
            let subtitleNorm = normalize(topic.subtitle)
            let keywordNorm = topic.keywords.map(normalize).joined(separator: " ")

            var corpusParts = [titleNorm, subtitleNorm, keywordNorm]
            for section in topic.sections {
                corpusParts.append(normalize(section.heading))
                corpusParts.append(normalize(section.body))
                corpusParts.append(section.bullets.map(normalize).joined(separator: " "))
                if let code = section.codeSnippet {
                    corpusParts.append(normalize(code))
                }
            }
            let fullCorpus = corpusParts.joined(separator: "\n")
            guard tokens.allSatisfy({ fullCorpus.contains($0) }) else { continue }

            var score = 0
            var snippet: String?
            for token in tokens {
                if titleNorm.contains(token) { score += 40 }
                if subtitleNorm.contains(token) { score += 20 }
                if keywordNorm.contains(token) { score += 15 }
                for section in topic.sections {
                    if normalize(section.heading).contains(token) {
                        score += 12
                        snippet = snippet ?? section.heading
                    } else if normalize(section.body).contains(token) {
                        score += 6
                        snippet = snippet ?? section.heading
                    } else if section.bullets.contains(where: { normalize($0).contains(token) }) {
                        score += 5
                        snippet = snippet ?? section.heading
                    } else if let code = section.codeSnippet, normalize(code).contains(token) {
                        score += 4
                        snippet = snippet ?? section.heading
                    }
                }
            }
            results.append(HelpSearchResult(topic: topic, score: score, matchedSnippet: snippet))
        }

        return results.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            let leftIndex = topics.firstIndex(where: { $0.id == lhs.topic.id }) ?? Int.max
            let rightIndex = topics.firstIndex(where: { $0.id == rhs.topic.id }) ?? Int.max
            return leftIndex < rightIndex
        }
    }

    private static func normalize(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }
}
