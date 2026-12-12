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

/// The Diátaxis kind of a topic (docs/STYLE_GUIDE.md); it groups topics on wscommander.com/docs.
public enum HelpDiataxis: String, CaseIterable, Codable, Hashable, Sendable {
    case tutorials
    case howTo = "how-to"
    case reference
    case explanation

    public var title: String {
        switch self {
        case .tutorials: "Tutorials"
        case .howTo: "How-To Guides"
        case .reference: "Reference"
        case .explanation: "Explanation"
        }
    }
}

public struct HelpCallout: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Hashable, Sendable {
        case note
        case tip
        case warning

        /// English, like the rest of the guide text.
        public var label: String {
            switch self {
            case .note: "Note"
            case .tip: "Tip"
            case .warning: "Warning"
            }
        }
    }

    public let kind: Kind
    public let text: String

    public init(kind: Kind, text: String) {
        self.kind = kind
        self.text = text
    }
}

public struct HelpSection: Equatable, Sendable {
    public let heading: String
    /// Unique within its topic; also the fragment of the section on https://wscommander.com/docs/<slug>.
    public let anchor: String
    public let body: String
    public let bullets: [String]
    public let callouts: [HelpCallout]
    public let codeSnippet: String?

    public init(
        heading: String,
        anchor: String,
        body: String,
        bullets: [String] = [],
        callouts: [HelpCallout] = [],
        codeSnippet: String? = nil
    ) {
        self.heading = heading
        self.anchor = anchor
        self.body = body
        self.bullets = bullets
        self.callouts = callouts
        self.codeSnippet = codeSnippet
    }
}

public struct HelpTopic: Equatable, Identifiable, Sendable {
    public let id: HelpTopicID
    public let diataxis: HelpDiataxis
    public let title: String
    public let subtitle: String
    public let symbolName: String
    public let keywords: [String]
    public let sections: [HelpSection]

    public init(
        id: HelpTopicID,
        diataxis: HelpDiataxis,
        title: String,
        subtitle: String,
        symbolName: String,
        keywords: [String],
        sections: [HelpSection]
    ) {
        self.id = id
        self.diataxis = diataxis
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
    /// Heading of the section that matches the query best, if any section matches.
    public let matchedSnippet: String?
    /// Anchor of that section (HelpSection.anchor).
    public let matchedSectionAnchor: String?

    public init(topic: HelpTopic, score: Int, matchedSnippet: String?, matchedSectionAnchor: String? = nil) {
        self.topic = topic
        self.score = score
        self.matchedSnippet = matchedSnippet
        self.matchedSectionAnchor = matchedSectionAnchor
    }
}

/// One section of a topic, for contextual help that opens Help at a specific heading.
public struct HelpSectionLink: Equatable, Sendable {
    public let topic: HelpTopicID
    public let sectionAnchor: String

    public init(topic: HelpTopicID, sectionAnchor: String) {
        self.topic = topic
        self.sectionAnchor = sectionAnchor
    }

    public static let findFiles = HelpSectionLink(topic: .searchUtilities, sectionAnchor: "find-files")
    public static let batchRename = HelpSectionLink(topic: .searchUtilities, sectionAnchor: "rename-many-files-at-once")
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
            diataxis: .tutorials,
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
                    heading: "Work in two panes",
                    anchor: "work-in-two-panes",
                    body: "WS Commander shows two independent panes side by side. Each pane has its own tabs, path bar, history, and view mode, and the layout is restored the next time you open the app. Press Tab to switch between the panes and Cmd+U to swap their locations.",
                    bullets: [
                        "Press Cmd+T to open a tab in the active pane, Option+Cmd+Left or Option+Cmd+Right to switch tabs, and Option+Cmd+W to close a tab.",
                        "Press Cmd+K or Shift+Cmd+P to open the Command Palette and run any menu or navigation command by name.",
                        "Press Option+Cmd+1 (Full), Option+Cmd+2 (Brief), or Option+Cmd+3 (Thumbnails) to change the view mode of the active tab."
                    ]
                ),
                HelpSection(
                    heading: "Grant Full Disk Access and set up function keys",
                    anchor: "grant-full-disk-access-and-set-up-function-keys",
                    body: "macOS asks for permission the first time you open a standard folder such as Documents or Downloads. Grant Full Disk Access so that Find Files, folder sizing with Space, Branch View, Smart App Uninstaller, and Safe Cleaner can read protected ~/Library and backup paths without repeated prompts.",
                    bullets: [
                        "Choose WS Commander > Welcome & Setup… at any time to check Full Disk Access and open System Settings at the right page.",
                        "If a local folder shows a macOS permission error, click Grant Full Disk Access… in the status bar.",
                        "Turn on Settings > Keyboard > Use F1–F12 as standard function keys while active to switch the hardware function keys automatically whenever WS Commander is in front."
                    ],
                    callouts: [
                        HelpCallout(kind: .tip, text: "If you leave that setting off, hold Fn while you press a function key such as F5.")
                    ]
                ),
                HelpSection(
                    heading: "Choose a theme, a Dock icon, and an update schedule",
                    anchor: "choose-a-theme-a-dock-icon-and-an-update-schedule",
                    body: "Open Settings > Theme to set the panel font and the chrome font separately and to choose one of 8 built-in themes, including Liquid Glass Light, Liquid Glass Dark, Commander Classic, Nord, Dracula, and Solarized Light. You can also build a custom preset with a live preview.",
                    bullets: [
                        "Choose a Dock icon finish: Brushed Metal, Glass Auto, Glass White, Glass Dark, Glass Red, or Glass Blue.",
                        "Choose WS Commander > Check for Updates…, or turn on the daily check in Settings > General. Updates are Developer ID signed and checked against their SHA-256 checksum before they are installed."
                    ]
                )
            ]
        ),
        HelpTopic(
            id: .navigationSelection,
            diataxis: .howTo,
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
                    heading: "Switch locations and volumes",
                    anchor: "switch-locations-and-volumes",
                    body: "The location bar and its pop-up menu group locations into Current, Volumes, Network (active mounts and recently used hosts), and Recent. Network locations show a compact base · host badge, and a tooltip with the protocol and server URL appears when you hover over one.",
                    bullets: [
                        "Press Option+F1 (left pane) or Option+F2 (right pane) to open the volume switcher, then type to filter by folder name or host.",
                        "Press Ctrl+D to open the Directory Hotlist, Ctrl+F8 to show or hide the Directory Tree sidebar, or Option+F10 to open the tree chooser.",
                        "Type in a pane to start Quick Search or a filter, or press Ctrl+L to move to the command line at the bottom of the window."
                    ]
                ),
                HelpSection(
                    heading: "Mark files and select by dragging",
                    anchor: "mark-files-and-select-by-dragging",
                    body: "Marked files stay marked while you move the cursor with the arrow keys. Press Insert to mark one row, or drag a selection rectangle starting from an empty row, a secondary column, the .. row, or the 14 pt gutter at the left edge.",
                    bullets: [
                        "Hold Cmd, Shift, or Space while you drag to toggle or paint the selection without starting a file drag.",
                        "Press Cmd+= or Keypad + to select a group by wildcard, and Cmd+- or Keypad - to unselect a group.",
                        "Press Keypad * to invert the selection, and Shift+Cmd+A to deselect all."
                    ]
                ),
                HelpSection(
                    heading: "Size folders and open Branch View or Quick View",
                    anchor: "size-folders-and-open-branch-view-or-quick-view",
                    body: "Select local folders, with or without files, and press Space to calculate their total sizes in parallel. A progress spinner and the bytes counted so far appear in the Size column and in the status bar.",
                    bullets: [
                        "Press Esc to cancel a size calculation. A folder reload caused by file-system changes does not interrupt a running calculation.",
                        "Press Space on a single file to open or close Quick Look.",
                        "Press Option+Cmd+B to open Branch View, a flat list of every file under the current folder, or Option+Shift+Cmd+B to open it for the selected folders only.",
                        "Press Option+Cmd+Q to open the Quick View pane, which previews the file under the cursor in place of the inactive pane."
                    ]
                )
            ]
        ),
        HelpTopic(
            id: .viewerEditor,
            diataxis: .howTo,
            title: "Lister (F3) & Built-In Text Editor (F4)",
            subtitle: "6-mode read-only file inspector and atomic metadata-preserving editor",
            symbolName: "doc.text.magnifyingglass",
            keywords: [
                "f3", "lister", "inspector", "hex", "text", "image", "preview", "web", "markdown",
                "f4", "shift+f4", "editor", "sftp", "ftp", "remote editing", "recovery", "atomic",
                "encoding", "utf-8", "syntax", "sha-256", "boyer moore"
            ],
            sections: [
                HelpSection(
                    heading: "Inspect a file in Lister",
                    anchor: "inspect-a-file-in-lister",
                    body: "Select a file and press F3 to open it in Lister, the read-only viewer. Lister pages through large text files, binary data, images, Quick Look previews, HTML, and Markdown without loading the whole file, and it searches with Boyer–Moore–Horspool at several gigabytes per second.",
                    bullets: [
                        "Press 1 through 5 to switch between Text, Hex, Image, Preview, and Web modes. Markdown files also offer a formatted Markdown mode.",
                        "Press W to turn word wrap on or off, and N or P to open the next or previous file in the folder.",
                        "Press Cmd+F or F7 to find text, Cmd+G or F3 to find the next match, and Cmd+L to go to a line number or a 0x hexadecimal byte offset.",
                        "Use the SHA-256 compute and validate actions to check the integrity of the file you are viewing."
                    ]
                ),
                HelpSection(
                    heading: "Open a local file as text",
                    anchor: "open-a-local-file-as-text",
                    body: "Select one file and choose File > Open as Text to read its source or File > Force Edit as Text to use the built-in editor. These commands bypass your usual apps for this file. You can also right-click the file to choose either command.",
                    bullets: [
                        "To make F3 and F4 use the built-in tools for matching files, enter extensions or filename patterns in Settings > Viewer, Editor & Terminal > View as Text patterns. These rules take priority over file extension overrides.",
                        "Separate entries with semicolons, as in tfstate; *.log.?; .env.*. Matching ignores case. Use * for any number of characters and ? for one.",
                        "If Lister detects binary data, it shows Hex. Press 1 to inspect a read-only text approximation. The built-in editor refuses to edit binary data."
                    ]
                ),
                HelpSection(
                    heading: "Edit a file",
                    anchor: "edit-a-file",
                    body: "Select a local file and press F4 to edit it, or press Shift+F4 to create a text file and open it. The editor detects the text encoding and the line endings, and it can show a live Markdown preview next to the text.",
                    bullets: [
                        "When you save, the editor writes to a temporary file next to the original, copies the POSIX permissions, ACLs, extended attributes, Finder tags, and creation date, and then replaces the original in one atomic step.",
                        "For hard-linked files and files with restricted metadata, the editor rewrites the file through a temporary backup, so a failed save leaves the original intact.",
                        "To use another app, or a different app for each file extension, open Settings > Viewer, Editor & Terminal."
                    ]
                ),
                HelpSection(
                    heading: "Edit a remote text file",
                    anchor: "edit-a-remote-text-file",
                    body: "In a connected SFTP or FTP pane, select a text file up to 32 MiB and press F4. The built-in editor opens a private working copy. Press F4 again on the same file to return to that window.",
                    bullets: [
                        "On SFTP, press Cmd+S to queue your changes. Follow the transfer in Window > Show/Hide Operations. Wait for the result in the editor title bar before disconnecting. Uploaded means the server confirmed the saved contents with a checksum.",
                        "If the remote file changed, choose Overwrite Remote to replace the version you reviewed. WS Commander checks it again when the upload starts.",
                        "Choose Save Copy… to continue editing a local file, or Cancel to keep your changes in the editor without replacing the server file.",
                        "On FTP and FTPS, press Cmd+S and choose a local destination. The available FTP commands cannot guarantee private staging, preserve permissions, and prevent overwriting another writer’s changes."
                    ],
                    callouts: [
                        HelpCallout(kind: .note, text: "During an SFTP save, the file name can briefly disappear while WS Commander sets the original aside. The editor checks the displaced file, the uploaded contents and the permissions. SFTP v3 cannot prevent another writer from changing either file after a check.")
                    ]
                ),
                HelpSection(
                    heading: "Recover a remote edit",
                    anchor: "recover-a-remote-edit",
                    body: "If you remove a save from the queue, keep the editor open and press Cmd+S to retry on the same connection. If you disconnected or the result is uncertain, use Save Copy… to keep your changes locally.",
                    bullets: [
                        "Upload unconfirmed means the editor read back your changes but could not verify the file now under that name. Without a server checksum, a read can finish on a file that someone else has already replaced. Each replacement keeps a hidden backup on the server. On close, the editor lists the paths and keeps a local copy of your latest save.",
                        "After a failed save, the original name may be missing. WS Commander tries to restore the original only when the name is free and the server checksum and metadata still match the approved version. If the reply is lost, the app checks both names when it can.",
                        "Refresh the remote folder and show hidden files. Check the paths in the alert. Compare the current file, the hidden backup and your local copy. Another writer may have changed the backup or replaced it with a different file.",
                        "Restore a verified backup only if the original name is free. If another file has taken that name, keep both files and resolve the differences before removing either one.",
                        "If you close the editor with changes still waiting for upload, note the local copy’s path in the alert. Open that file to recover your text.",
                        "To stop pending uploads when quitting, choose Keep Copies and Quit. The app shows the paths of the verified copies.",
                        "If the app cannot verify a local copy, it keeps your edits in memory and blocks quitting. Free disk space and choose Retry or save a copy from the open editor."
                    ]
                ),
                HelpSection(
                    heading: "Review a local Git repository",
                    anchor: "review-a-local-git-repository",
                    body: "Open a folder in a local Git working tree. When the branch appears in the pane header, choose View > Git Review. The review opens in a separate split window. Choose the command again to close it. You need Apple Git from Command Line Tools or Xcode.",
                    bullets: [
                        "Choose Changed Files to compare Staged changes against HEAD or Unstaged changes against the index. A file can appear twice. Moves appear as a deletion and an addition.",
                        "Choose Repository Files for all tracked paths. Select Codebase Tree on the right to locate a file in the index.",
                        "Choose Unified Diff or Side by Side. A plus marks an addition and a minus marks a deletion. A ␍ marks CRLF and a ␄ marks a missing final newline.",
                        "Select a conflict to compare Base, Ours and Theirs in the diff pane. Review leaves the conflict unresolved.",
                        "Choose Blame to see the commit and author for each line at HEAD or at the selected revision.",
                        "Choose Commits or Stashes and select one of the most recent 100 entries. Compare its contents with its first parent. A stash can also contain untracked files.",
                        "Press F3 to read the working file in Lister or F4 to open it in the built-in editor. These actions always use the local working copy. Historical rows have neither action.",
                        "Choose Refresh after staging files or changing branches. The diff also refreshes when the selected working file changes."
                    ],
                    callouts: [
                        HelpCallout(kind: .note, text: "Review reads local Git data only. Text comparison accepts UTF-8 files up to 2 MiB per side, 50,000 lines and 16 KiB per line, with an edit distance up to 4,096. Use F3 to inspect a binary or larger working file.")
                    ]
                )
            ]
        ),
        HelpTopic(
            id: .transfersQueue,
            diataxis: .howTo,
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
                    heading: "Copy and move files",
                    anchor: "copy-and-move-files",
                    body: "Select files and press F5 to copy them or F6 to move them to the other pane. A destination sheet opens so that you can edit the target path first; for transfers between local panes you can turn the sheet off in Settings > Operations. Transfers start in the foreground and use APFS clonefile or COPYFILE_METADATA streaming.",
                    bullets: [
                        "Press F2 (Queue) in the destination sheet or during a transfer to hand the operation to the background queue.",
                        "Choose Window > Show/Hide Operations (Shift+Cmd+O) to watch throughput, open the destination of a completed transfer, or click Run Now to start a queued task that does not overlap a running one.",
                        "Press F8 to move the selection to the Trash."
                    ],
                    callouts: [
                        HelpCallout(kind: .warning, text: "Shift+F8 deletes the selection permanently after you confirm. Files deleted this way are not moved to the Trash.")
                    ]
                ),
                HelpSection(
                    heading: "Copy from a Mac to a NAS with Direct Copy (SMB)",
                    anchor: "copy-from-a-mac-to-a-nas-with-direct-copy-smb",
                    body: "Direct Copy is an opt-in mode that copies from a source Mac straight to a NAS share over SSH, so the file data does not pass through the Mac you are working on.",
                    bullets: [
                        "Before any data moves, Direct Copy checks that the source and destination mounts line up. During the transfer, it detects when a source or destination file is replaced.",
                        "You can turn on SHA-256 read-back verification of the transferred files."
                    ]
                )
            ]
        ),
        HelpTopic(
            id: .archivesNetwork,
            diataxis: .howTo,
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
                    heading: "Browse and change archives",
                    anchor: "browse-and-change-archives",
                    body: "Press Return on a supported archive to open it in the pane like a folder. WS Commander writes changes to ZIP and TAR-family archives in place, so you do not unpack them first.",
                    bullets: [
                        "Press Option+F5 to pack the selected local items into the other pane, and Option+F9 to unpack the selected archives.",
                        "Find Files (Cmd+F) can search inside ZIP, TAR, TAR.GZ, and 7z archives, and reads up to 16 MiB of text per entry."
                    ]
                ),
                HelpSection(
                    heading: "Connect to servers and network volumes",
                    anchor: "connect-to-servers-and-network-volumes",
                    body: "Choose File > Connect to Server… (Ctrl+K) to mount SMB, AFP, NFS, and WebDAV shares. To see active mounts and the servers found with Bonjour, choose Network Volumes… from the location menu of either pane.",
                    bullets: [
                        "Press Ctrl+F to open a one-time SFTP or FTP connection, or Ctrl+N to connect with a saved profile.",
                        "Passwords are stored in the macOS Keychain, never in the workspace JSON file.",
                        "SFTP transfers use the posix-rename@openssh.com extension and the server checksum extensions when the server offers them."
                    ],
                    callouts: [
                        HelpCallout(kind: .note, text: "WS Commander warns you when an FTP server does not support MLST or MLSD, which it relies on to transfer files safely.")
                    ]
                )
            ]
        ),
        HelpTopic(
            id: .searchUtilities,
            diataxis: .howTo,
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
                    heading: "Find files",
                    anchor: "find-files",
                    body: "Press Cmd+F to search the active pane, the selected folders, or whole local volumes. You can match file names by wildcard or regular expression, and filter by content, size, date, age, file attributes, and archive contents.",
                    bullets: [
                        "Content search reads UTF-8, UTF-16, Latin-1, and Windows-1252 text, with case-sensitive, whole-word, and NOT options.",
                        "Turn on Search in archives to look inside nested ZIP, TAR, and 7z entries.",
                        "Save a search as a reusable JSON template, or switch to indexed Spotlight search."
                    ]
                ),
                HelpSection(
                    heading: "Rename many files at once",
                    anchor: "rename-many-files-at-once",
                    body: "Select files and press Shift+Cmd+M to open Batch Rename. It shows the old and new names side by side while you type.",
                    bullets: [
                        "Combine search-and-replace pairs, regular expressions, case changes, and placeholders for name, range, counter, parent folder, and date.",
                        "Use per-folder counters, and save the rules you reuse as presets.",
                        "Undo restores the previous names after it checks that the files have not been modified since the rename."
                    ]
                ),
                HelpSection(
                    heading: "Compare, synchronize, and verify files",
                    anchor: "compare-synchronize-and-verify-files",
                    body: "Choose Commands > Synchronize Directories… to compare two folders recursively and review the copy and delete plan before anything changes. Press Shift+F2 to compare the folders in the two panes and highlight the differences in place.",
                    bullets: [
                        "The Files menu contains Split File…, Combine Files…, Compare by Content… (Option+Cmd+D) for binary and text files, and Change Attributes… (Option+Cmd+A).",
                        "Checksums cover CRC-32, MD5, SHA-1, SHA-256, SHA-384, SHA-512, SHA3-256, SHA3-512, and BLAKE3.",
                        "The same menu creates symbolic links and hard links, and encodes or decodes Base64, UUE, and XXE."
                    ]
                )
            ]
        ),
        HelpTopic(
            id: .maintenance,
            diataxis: .howTo,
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
                    heading: "Uninstall an app with its leftovers",
                    anchor: "uninstall-an-app-with-its-leftovers",
                    body: "Choose Commands > Uninstall Application…, or right-click an .app bundle, to see everything that belongs to the app before you remove it: bundle identifiers, Application Support, Preferences, Caches, Containers, LaunchAgents and LaunchDaemons, and .pkg receipts.",
                    bullets: [
                        "WS Commander checks whether the app is still running, and it refuses to remove system paths and paths protected by SIP.",
                        "Only the items you leave selected are removed, and they go to the Trash through the operations queue."
                    ]
                ),
                HelpSection(
                    heading: "Reclaim disk space with Safe Cleaner",
                    anchor: "reclaim-disk-space-with-safe-cleaner",
                    body: "Choose Commands > Safe Cleaner & Project Purge… to find developer and system caches, old installers, and project build folders such as node_modules, .build, DerivedData, target, dist, .venv, and Pods.",
                    bullets: [
                        "A build folder is offered only when a project marker, such as package.json or Package.swift, confirms what it is.",
                        "Add a path to the whitelist to protect it permanently. The whitelist is saved as a JSON file.",
                        "Everything you remove goes to the Trash, and you can follow the progress in the Operations window."
                    ]
                )
            ]
        ),
        HelpTopic(
            id: .automationMcp,
            diataxis: .howTo,
            title: "CLI (wsc), Local MCP Server & Agent Guard",
            subtitle: "30-tool owner-only 0600 Unix socket automation for Claude Code, Codex & scripts",
            symbolName: "terminal",
            keywords: [
                "wsc", "cli", "mcp", "wsc mcp", "wsc guard", "api.sock", "automation",
                "claude code", "claude desktop", "codex", "unix socket", "security", "audit log"
            ],
            sections: [
                HelpSection(
                    heading: "Connect an AI agent to the local MCP server",
                    anchor: "connect-an-ai-agent-to-the-local-mcp-server",
                    body: "WS Commander includes a command-line launcher, wsc, and a 30-tool Model Context Protocol server that you start with wsc mcp. Before an agent can connect, turn on Enable local automation API (read and navigate) in Settings > Automation; all three permission switches there are off by default.",
                    bullets: [
                        "The server communicates only over the Unix domain socket ~/Library/Application Support/Wscommander/ipc/api.sock, which has mode 0600 inside a 0700 folder. It opens no TCP listeners.",
                        "Even when you allow file changes, protected root paths, remote changes, shell escapes, and unattended destructive operations stay blocked or wait for you to confirm them in a sheet."
                    ],
                    codeSnippet: """
                    ln -sf "/Applications/WS Commander.app/Contents/Resources/bin/wsc" /usr/local/bin/wsc
                    claude mcp add --transport stdio --scope user ws-commander -- \\
                      "/Applications/WS Commander.app/Contents/Resources/bin/wsc" mcp
                    """
                ),
                HelpSection(
                    heading: "Install Agent Guard rules",
                    anchor: "install-agent-guard-rules",
                    body: "Run wsc guard to install rules that make AI coding assistants send deletions, copies, moves, archive operations, and bulk transfers through the WS Commander MCP tools instead of shell commands such as rm, mv, or rsync.",
                    callouts: [
                        HelpCallout(kind: .tip, text: "Add --dry-run to preview the changes before anything is written.")
                    ],
                    codeSnippet: """
                    wsc guard install claude-code --dry-run
                    wsc guard install codex --dry-run
                    """
                )
            ]
        ),
        HelpTopic(
            id: .keyboardShortcuts,
            diataxis: .reference,
            title: "Keyboard Shortcuts Reference",
            subtitle: "Presets, default shortcuts, and where to see the bindings active on your Mac",
            symbolName: "keyboard",
            keywords: [
                "shortcuts", "keyboard", "hotkeys", "keybindings", "total commander",
                "macos standard", "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "f10",
                "preset", "custom"
            ],
            sections: [
                HelpSection(
                    heading: "Presets and custom shortcuts",
                    anchor: "presets-and-custom-shortcuts",
                    body: "Open Settings > Keyboard to choose the Total Commander or macOS Standard preset and to record your own shortcut for any command. WS Commander reports a conflict when a new shortcut is already assigned to another command.",
                    bullets: [
                        "Turn on Use F1–F12 as standard function keys while active in the same settings pane to switch the hardware function keys automatically while WS Commander is in front."
                    ]
                ),
                HelpSection(
                    heading: "Default shortcuts",
                    anchor: "default-shortcuts",
                    body: "These shortcuts are the defaults of the Total Commander preset. Your own bindings can differ if you chose another preset or recorded custom shortcuts.",
                    bullets: [
                        "F3 inspects the selected file in Lister, and F4 edits it.",
                        "F5 copies the selection to the other pane, and F6 moves it.",
                        "F7 creates a folder, and F8 moves the selection to the Trash.",
                        "F2 renames the selected entry, and Shift+Cmd+M opens Batch Rename.",
                        "Tab switches panes, Cmd+U swaps them, and Cmd+T opens a tab.",
                        "Cmd+F opens Find Files, and Cmd+K opens the Command Palette.",
                        "F1 or Cmd+? opens Help."
                    ]
                ),
                HelpSection(
                    heading: "Your active shortcuts",
                    anchor: "your-active-shortcuts",
                    body: "In the app, this topic ends with a list of every command and the shortcut that is active on your Mac, including your custom shortcuts. Choose Help > Keyboard Shortcuts Reference to open it, and type in the Help search field to filter the list."
                )
            ]
        ),
        HelpTopic(
            id: .troubleshooting,
            diataxis: .explanation,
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
                    heading: "Fix common problems",
                    anchor: "fix-common-problems",
                    body: "Most problems with permissions, updates, and network discovery are resolved by checking Full Disk Access, the update channel, or the application log. Find the entry that matches what you see.",
                    bullets: [
                        "A folder in ~/Library or on an external volume shows a permission error: macOS has not granted access. Grant Full Disk Access in System Settings, then click Re-check Status in Welcome & Setup….",
                        "Check for Updates… fails on version 1.0.14 or earlier: signature verification in the updater was fixed in version 1.0.15. Install the current build once from GitHub Releases; later updates install from the app.",
                        "You need more detail, or you want a clean start: change the log level or reset all settings in Settings > Advanced."
                    ]
                ),
                HelpSection(
                    heading: "Report a bug",
                    anchor: "report-a-bug",
                    body: "Open a bug report or a feature request on GitHub, and include your WS Commander version, your macOS version, and the steps that reproduce the problem.",
                    callouts: [
                        HelpCallout(kind: .warning, text: "Remove private paths, host names, and credentials from logs and screenshots before you post them.")
                    ]
                ),
                HelpSection(
                    heading: "License and trademarks",
                    anchor: "license-and-trademarks",
                    body: "The WS Commander source code is open source under the MIT License. The WS Commander name, the WS monogram, the WS Agency logos, and all app icons are reserved by WEB solutions Ltd (WS Agency) and are not covered by that license. A fork or a redistributed modified version must use a different product name and replace the logos and app icons unless you have written permission. See TRADEMARK.md in the GitHub repository for the full policy."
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

    /// The case- and diacritic-folded words of a search query. Every word must match.
    public static func queryTokens(_ query: String) -> [String] {
        normalize(query).split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    /// Where the words of the query occur in the text, ignoring case and diacritics: sorted, with
    /// overlapping occurrences merged. Help search and match highlighting share this matcher.
    public static func matchRanges(in text: String, query: String) -> [NSRange] {
        let source = text as NSString
        var found: [NSRange] = []
        for token in Set(queryTokens(query)) {
            var remaining = NSRange(location: 0, length: source.length)
            while remaining.length > 0 {
                let match = source.range(of: token, options: [.caseInsensitive, .diacriticInsensitive], range: remaining)
                guard match.location != NSNotFound, match.length > 0 else { break }
                found.append(match)
                remaining = NSRange(location: NSMaxRange(match), length: source.length - NSMaxRange(match))
            }
        }
        found.sort { ($0.location, $1.length) < ($1.location, $0.length) }

        var merged: [NSRange] = []
        for range in found {
            if let last = merged.last, range.location < NSMaxRange(last) {
                merged[merged.count - 1] = NSUnionRange(last, range)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    public static func search(query: String) -> [HelpSearchResult] {
        let tokens = queryTokens(query)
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
                corpusParts.append(section.callouts.map { normalize($0.text) }.joined(separator: " "))
                if let code = section.codeSnippet {
                    corpusParts.append(normalize(code))
                }
            }
            let fullCorpus = corpusParts.joined(separator: "\n")
            guard tokens.allSatisfy({ fullCorpus.contains($0) }) else { continue }

            var score = 0
            var sectionScores = [Int](repeating: 0, count: topic.sections.count)
            for token in tokens {
                if titleNorm.contains(token) { score += 40 }
                if subtitleNorm.contains(token) { score += 20 }
                if keywordNorm.contains(token) { score += 15 }
                for (index, section) in topic.sections.enumerated() {
                    if normalize(section.heading).contains(token) {
                        sectionScores[index] += 12
                    } else if normalize(section.body).contains(token) {
                        sectionScores[index] += 6
                    } else if section.bullets.contains(where: { normalize($0).contains(token) })
                        || section.callouts.contains(where: { normalize($0.text).contains(token) }) {
                        sectionScores[index] += 5
                    } else if let code = section.codeSnippet, normalize(code).contains(token) {
                        sectionScores[index] += 4
                    }
                }
            }
            score += sectionScores.reduce(0, +)
            // The best-matching section; the earliest one wins a tie.
            var best: Int?
            for (index, sectionScore) in sectionScores.enumerated() where sectionScore > (best.map { sectionScores[$0] } ?? 0) {
                best = index
            }
            let matched = best.map { topic.sections[$0] }
            results.append(HelpSearchResult(
                topic: topic,
                score: score,
                matchedSnippet: matched?.heading,
                matchedSectionAnchor: matched?.anchor
            ))
        }

        return results.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            let leftIndex = topics.firstIndex(where: { $0.id == lhs.topic.id }) ?? Int.max
            let rightIndex = topics.firstIndex(where: { $0.id == rhs.topic.id }) ?? Int.max
            return leftIndex < rightIndex
        }
    }

    private static func normalize(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
