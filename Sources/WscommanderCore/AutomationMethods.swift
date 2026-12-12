import Foundation

/// Every method of automation API v1. The descriptor is the single source for dispatch,
/// parameter validation, permission checks, and the MCP tool list.
public enum AutomationMethod: String, CaseIterable, Sendable {
    case hello = "api.hello"
    case methods = "api.methods"
    case appState = "app.state"
    case paneList = "pane.list"
    case paneSelection = "pane.selection"
    case fileInfo = "file.info"
    case fileReadText = "file.readText"
    case searchStart = "search.start"
    case searchResults = "search.results"
    case searchStop = "search.stop"
    case checksumCompute = "checksum.compute"
    case compareDirectories = "compare.directories"
    case operationList = "operation.list"
    case operationStatus = "operation.status"
    case commandList = "command.list"
    case remoteProfiles = "remote.profiles"
    case paneNavigate = "pane.navigate"
    case paneActivate = "pane.activate"
    case paneSelect = "pane.select"
    case tabOpen = "tab.open"
    case tabClose = "tab.close"
    case tabSelect = "tab.select"
    case operationCopy = "operation.copy"
    case operationMove = "operation.move"
    case operationRename = "operation.rename"
    case operationMkdir = "operation.mkdir"
    case operationPack = "operation.pack"
    case operationExtract = "operation.extract"
    case operationTrash = "operation.trash"
    case operationDelete = "operation.delete"
    case operationControl = "operation.control"
    case commandRun = "command.run"

    public struct Descriptor: Sendable {
        public let tier: AutomationTier
        /// Whether the method can remove or replace existing data: the most it can do with every
        /// permission granted and any answer to a conflict, not what the current settings allow.
        public let destructive: Bool
        /// Whether repeating the call with the same arguments has no further effect.
        public let idempotent: Bool
        /// Whether the method can reach a remote server (a connected FTP/SFTP profile).
        public let openWorld: Bool
        /// The MCP tool name; nil for methods that are not exposed as tools.
        public let tool: String?
        public let title: String
        public let summary: String
        public let schema: JSONValue
    }

    public var descriptor: Descriptor { Self.descriptors[self]! }

    public static func named(_ name: String) -> AutomationMethod? { AutomationMethod(rawValue: name) }

    public static let toolMethods: [AutomationMethod] = allCases.filter { $0.descriptor.tool != nil }

    public static func tool(named name: String) -> AutomationMethod? { toolIndex[name] }

    private static let toolIndex: [String: AutomationMethod] = Dictionary(
        uniqueKeysWithValues: toolMethods.map { ($0.descriptor.tool!, $0) }
    )

    public var catalogEntry: JSONValue {
        let descriptor = descriptor
        return .compact([
            "name": .string(rawValue), "tier": .string(descriptor.tier.rawValue),
            "destructive": .bool(descriptor.destructive), "tool": descriptor.tool.map(JSONValue.string),
            "summary": .string(descriptor.summary), "schema": descriptor.schema
        ])
    }

    // MARK: Schema building

    private static func object(_ properties: [String: JSONValue] = [:], required: [String] = [],
                               description: String? = nil) -> JSONValue {
        .compact(["type": "object", "description": description.map(JSONValue.string), "properties": .object(properties),
                  "required": .array(required.map(JSONValue.string)), "additionalProperties": false])
    }
    private static func string(_ description: String, minLength: Int? = nil, maxLength: Int? = nil) -> JSONValue {
        .compact(["type": "string", "description": .string(description),
                  "minLength": minLength.map { .int(Int64($0)) }, "maxLength": maxLength.map { .int(Int64($0)) }])
    }
    private static func integer(_ description: String, minimum: Int, maximum: Int) -> JSONValue {
        ["type": "integer", "description": .string(description),
         "minimum": .int(Int64(minimum)), "maximum": .int(Int64(maximum))]
    }
    private static func boolean(_ description: String) -> JSONValue {
        ["type": "boolean", "description": .string(description)]
    }
    private static func choice(_ description: String, _ values: [String]) -> JSONValue {
        ["type": "string", "description": .string(description), "enum": .array(values.map(JSONValue.string))]
    }
    private static func array(_ description: String, of items: JSONValue, maxItems: Int) -> JSONValue {
        ["type": "array", "description": .string(description), "items": items,
         "minItems": 1, "maxItems": .int(Int64(maxItems))]
    }
    private static func typedPath(_ description: String) -> JSONValue {
        ["type": "object",
         "description": .string(description + " A typed path: {\"type\":\"local\",\"path\":\"/absolute/path\"}, {\"type\":\"archive\",\"archive\":\"/absolute/file.zip\",\"path\":\"inner/path\"} (\"\" is the archive root), or {\"type\":\"remote\",\"profile\":\"<profile id>\",\"path\":\"/remote/path\"} for a profile already connected in the app."),
         "properties": [
            "type": ["type": "string", "description": "Location kind.", "enum": ["local", "archive", "remote"]],
            "path": ["type": "string", "description": "Absolute path (local, remote) or path inside the archive.",
                     "maxLength": .int(Int64(AutomationPath.maximumPathBytes))],
            "archive": ["type": "string", "description": "Absolute path of the archive file (archive only).",
                        "maxLength": .int(Int64(AutomationPath.maximumPathBytes))],
            "profile": ["type": "string", "description": "Saved remote profile id (remote only).", "maxLength": 256]
         ],
         "required": ["type", "path"], "additionalProperties": false]
    }
    private static let pane = choice("Which pane: left, right, the active pane, or the inactive one.",
                                     AutomationPaneSelector.allCases.map(\.rawValue))
    private static let offset = integer("Index of the first item to return (default 0).", minimum: 0, maximum: 10_000_000)
    private static func limit(default value: Int, maximum: Int) -> JSONValue {
        integer("Maximum number of items to return (default \(value)).", minimum: 1, maximum: maximum)
    }
    private static let timeout = integer("How long to wait for the pane listing, in milliseconds (default 10000).",
                                         minimum: 100, maximum: 60_000)
    private static let onConflict = choice(
        "What to do when a destination already exists. ask (default) shows WS Commander's conflict sheet to the user; skip keeps the existing item; keepBoth writes a \"name (2)\" sibling; overwrite and overwriteOlder replace existing items and are refused unless the user enabled destructive operations without confirmation.",
        PaneConflictPolicy.allCases.map(\.rawValue)
    )
    private static let operationID = string("The operationId returned when the operation was queued.", minLength: 36, maxLength: 36)
    private static let name = string("A single file or folder name, without path separators.", minLength: 1,
                                     maxLength: AutomationPath.maximumNameBytes)

    private static func entry(_ tier: AutomationTier, tool: String?, title: String, _ summary: String,
                              _ schema: JSONValue = object(), destructive: Bool = false,
                              idempotent: Bool = false, openWorld: Bool = false) -> Descriptor {
        Descriptor(tier: tier, destructive: destructive, idempotent: idempotent || tier == .read,
                   openWorld: openWorld, tool: tool, title: title, summary: summary, schema: schema)
    }

    private static let descriptors: [AutomationMethod: Descriptor] = [
        .hello: entry(.read, tool: nil, title: "Hello",
                      "Identify the client and read the API version and current permissions.",
                      object(["client": object(["name": string("Client name shown to the user.", minLength: 1, maxLength: 80),
                                                "version": string("Client version.", maxLength: 40)], required: ["name"],
                                               description: "Who is calling; the name is shown to the user and written to the audit log."),
                              "apiVersion": integer("The API version the client expects.", minimum: 1, maximum: 1000)])),
        .methods: entry(.read, tool: nil, title: "Methods", "List every API method with its tier and parameter schema."),
        .appState: entry(.read, tool: "get_state", title: "Get WS Commander State",
                         "Return both panes of WS Commander: location, tabs, cursor entry, selection count, view mode, sort, and loading state, plus which pane is active and what this client is permitted to do. Call this first."),
        .paneList: entry(.read, tool: "list_directory", title: "List Directory",
                         "List the entries of a pane as displayed (pass pane), or of any folder, archive folder, or connected remote folder without changing a pane (pass location). Results are paged; follow nextOffset.",
                         object(["pane": pane,
                                 "location": typedPath("Folder to list instead of a pane."),
                                 "offset": offset, "limit": limit(default: 500, maximum: 5000),
                                 "includeHidden": boolean("With location: include hidden entries (default false). A pane listing follows the app's hidden-files setting.")]),
                         openWorld: true),
        .paneSelection: entry(.read, tool: "get_selection", title: "Get Selection",
                              "Return the marked entries and the cursor entry of a pane.",
                              object(["pane": pane, "offset": offset, "limit": limit(default: 500, maximum: 5000)],
                                     required: ["pane"])),
        .fileInfo: entry(.read, tool: "get_file_info", title: "Get File Info",
                         "Return metadata for one file or folder: kind, size, dates, and for local paths permissions, owner, group, hidden flag, and symlink target.",
                         object(["path": typedPath("The entry to describe.")], required: ["path"]), openWorld: true),
        .fileReadText: entry(.read, tool: "read_text_file", title: "Read Text File",
                             "Read part of a local text file through WS Commander's viewer. At most maxBytes are returned per call; continue with nextOffset. Binary files are refused.",
                             object(["path": typedPath("A local regular file."),
                                     "offset": integer("Byte offset to start at (default 0).", minimum: 0, maximum: Int(Int32.max) * 1024),
                                     "maxBytes": integer("Maximum bytes to read (default 65536).", minimum: 1, maximum: 1_048_576),
                                     "encoding": choice("Text encoding; detected when omitted.", InspectorTextEncoding.allCases.map(\.rawValue))],
                                    required: ["path"])),
        .searchStart: entry(.read, tool: "search_start", title: "Start Search",
                            "Start a file search below local folders (roots) or below a pane's folder and return a searchId immediately. Poll search_results; stop with search_stop.",
                            object(["roots": array("Local folders to search.", of: typedPath("A local folder."), maxItems: 16),
                                    "pane": pane,
                                    "name": string("Name patterns separated by ';' or spaces, with * and ? wildcards; a plain word matches anywhere in the name (default *).", maxLength: 1024),
                                    "nameRegex": string("Regular expression the name must match.", maxLength: 1024),
                                    "content": string("Text the file must contain.", minLength: 1, maxLength: 1024),
                                    "contentRegex": boolean("Treat content as a regular expression (default false)."),
                                    "caseSensitive": boolean("Match name regex and content case-sensitively (default false)."),
                                    "maxDepth": integer("Folder levels below each root to search; 0 searches only the root (default: unlimited).", minimum: 0, maximum: 1000),
                                    "maxResults": integer("Stop after this many matches (default 1000).", minimum: 1, maximum: 10_000)])),
        .searchResults: entry(.read, tool: "search_results", title: "Get Search Results",
                              "Return the state of a search (running, finished, cancelled, failed) and a page of its matches found so far.",
                              object(["searchId": string("The searchId returned by search_start.", minLength: 36, maxLength: 36),
                                      "offset": offset, "limit": limit(default: 500, maximum: 5000)], required: ["searchId"])),
        .searchStop: entry(.read, tool: "search_stop", title: "Stop Search", "Stop a running search. Matches found so far stay readable.",
                           object(["searchId": string("The searchId returned by search_start.", minLength: 36, maxLength: 36)],
                                  required: ["searchId"])),
        .checksumCompute: entry(.read, tool: "checksum", title: "Compute Checksum",
                                "Compute a lowercase hexadecimal checksum of a local file. Large files take time; the call returns when the digest is ready.",
                                object(["path": typedPath("A local regular file."),
                                        "algorithm": choice("Checksum algorithm (default sha256).", AutomationChecksum.names)],
                                       required: ["path"])),
        .compareDirectories: entry(.read, tool: "compare_directories", title: "Compare Directories",
                                   "Compare two local folders and list entries that differ (left only, right only, newer, different, type mismatch). With direction, also return the copy actions a synchronization would perform. Nothing is changed.",
                                   object(["left": typedPath("The left local folder."), "right": typedPath("The right local folder."),
                                           "recursive": boolean("Compare subfolders (default true)."),
                                           "compareContents": boolean("Compare file bytes, not only size and date (default false)."),
                                           "dateToleranceSeconds": integer("Treat modification times within this many seconds as equal (default 0).", minimum: 0, maximum: 86_400),
                                           "include": string("Wildcard pattern of names to include.", maxLength: 1024),
                                           "includeIdentical": boolean("Also list identical entries (default false)."),
                                           "direction": choice("Also preview a synchronization in this direction.", ["leftToRight", "rightToLeft", "both"]),
                                           "limit": limit(default: 1000, maximum: 5000)], required: ["left", "right"])),
        .operationList: entry(.read, tool: "list_operations", title: "List Operations",
                              "List the operations in WS Commander's queue (queued, running, paused, and recently finished), including ones the user started."),
        .operationStatus: entry(.read, tool: "get_operation", title: "Get Operation",
                                "Return the state, progress, and per-item results of one operation. awaitingConfirmation means the user has not yet answered the confirmation sheet.",
                                object(["operationId": operationID], required: ["operationId"])),
        .commandList: entry(.read, tool: "list_commands", title: "List Commands",
                            "List WS Commander's built-in commands with their ids, whether each is available now, and whether it may be run through run_command."),
        .remoteProfiles: entry(.read, tool: "list_remote_profiles", title: "List Remote Profiles",
                               "List saved FTP/SFTP profiles (id, protocol, host, port, user name) and whether each is connected. Passwords and keys are never returned."),
        .paneNavigate: entry(.view, tool: "navigate_pane", title: "Navigate Pane",
                             "Change the folder a pane shows: pass location, or action (up, home, back, forward, refresh). Waits until the listing is shown and returns the pane state. A folder that cannot be listed leaves the pane where it was and returns an error.",
                             object(["pane": pane, "location": typedPath("The folder to open."),
                                     "action": choice("A relative navigation instead of a location.", AutomationNavigationAction.allCases.map(\.rawValue)),
                                     "select": name, "timeoutMs": timeout], required: ["pane"]),
                             idempotent: true, openWorld: true),
        .paneActivate: entry(.view, tool: "activate_pane", title: "Activate Pane", "Make a pane the active pane.",
                             object(["pane": pane], required: ["pane"]), idempotent: true),
        .paneSelect: entry(.view, tool: "select_entries", title: "Select Entries",
                           "Change which entries are marked in a pane. replace, add, and remove take names (exact) or, for add and remove, a wildcard pattern; all, none, and invert take neither. The cursor moves to the last selected row.",
                           object(["pane": pane,
                                   "mode": choice("How to change the selection.", AutomationSelectionMode.allCases.map(\.rawValue)),
                                   "names": array("Exact entry names in the pane.", of: name, maxItems: 5000),
                                   "pattern": string("Wildcard patterns separated by ';' (with add or remove).", minLength: 1, maxLength: 1024)],
                                  required: ["pane", "mode"])),
        .tabOpen: entry(.view, tool: "open_tab", title: "Open Tab",
                        "Open a new tab in a pane, at location or at the pane's current folder, and switch to it.",
                        object(["pane": pane, "location": typedPath("Folder for the new tab."), "timeoutMs": timeout],
                               required: ["pane"]), openWorld: true),
        .tabClose: entry(.view, tool: "close_tab", title: "Close Tab",
                         "Close a tab of a pane (the active tab when index is omitted). The last tab cannot be closed.",
                         object(["pane": pane, "index": integer("Zero-based tab index.", minimum: 0, maximum: 1000)],
                                required: ["pane"])),
        .tabSelect: entry(.view, tool: "select_tab", title: "Select Tab", "Switch a pane to one of its tabs.",
                          object(["pane": pane, "index": integer("Zero-based tab index.", minimum: 0, maximum: 1000),
                                  "timeoutMs": timeout], required: ["pane", "index"]), idempotent: true),
        .operationCopy: entry(.mutating, tool: "copy", title: "Copy",
                              "Queue a copy of files or folders into a destination folder and return an operationId immediately. Folders merge with existing folders. Sources inside an archive are extracted; a writable archive or connected remote folder can be the destination.",
                              object(["sources": array("Entries to copy.", of: typedPath("A source entry."), maxItems: 5000),
                                      "destination": typedPath("The destination folder."),
                                      "name": name, "onConflict": onConflict], required: ["sources", "destination"]),
                              destructive: true, openWorld: true),
        .operationMove: entry(.mutating, tool: "move", title: "Move",
                              "Queue a move of files or folders into a destination folder and return an operationId immediately. A source is removed only after it was transferred completely.",
                              object(["sources": array("Entries to move.", of: typedPath("A source entry."), maxItems: 5000),
                                      "destination": typedPath("The destination folder."),
                                      "name": name, "onConflict": onConflict], required: ["sources", "destination"]),
                              destructive: true, openWorld: true),
        .operationRename: entry(.mutating, tool: "rename", title: "Rename",
                                "Queue a rename of one entry within its folder and return an operationId. An entry that already has the new name is a conflict (see onConflict) and is never replaced without a decision. A rename never merges or replaces a folder; overwrite applies only to a file renamed onto a file, and never on FTP. Where it does not apply the user is asked; keepBoth and skip always work.",
                                object(["path": typedPath("The entry to rename."), "newName": name, "onConflict": onConflict],
                                       required: ["path", "newName"]),
                                destructive: true, openWorld: true),
        .operationMkdir: entry(.mutating, tool: "create_directory", title: "Create Directory",
                               "Queue the creation of a folder and return an operationId. A name that is already taken fails the operation; an existing file or folder is never replaced.",
                               object(["parent": typedPath("The folder to create it in."), "name": name], required: ["parent", "name"]),
                               openWorld: true),
        .operationPack: entry(.mutating, tool: "pack", title: "Pack Archive",
                              "Queue packing local files or folders into a new archive in a local folder and return an operationId. Sources are kept.",
                              object(["sources": array("Local entries to pack.", of: typedPath("A local entry."), maxItems: 5000),
                                      "destination": typedPath("The local folder for the archive."),
                                      "name": name,
                                      "format": choice("Archive format (default zip). Formats other than zip and tar depend on the system archiver.", AutomationArchive.packFormats.map(\.rawValue)),
                                      "compression": choice("ZIP compression (default deflate).", ["deflate", "store"]),
                                      "onConflict": onConflict], required: ["sources", "destination", "name"]),
                              destructive: true),
        .operationExtract: entry(.mutating, tool: "extract", title: "Extract Archives",
                                 "Queue extracting whole local archive files into a folder and return an operationId.",
                                 object(["archives": array("Local archive files.", of: typedPath("A local archive file."), maxItems: 1000),
                                         "destination": typedPath("The destination folder."),
                                         "separateSubdirectories": boolean("Extract each archive into a subfolder named after it (default false)."),
                                         "fileMask": string("Wildcard patterns of entries to extract, separated by ';' (default *).", minLength: 1, maxLength: 1024),
                                         "onConflict": onConflict], required: ["archives", "destination"]),
                                 destructive: true),
        .operationTrash: entry(.mutating, tool: "trash", title: "Move to Trash",
                               "Ask to move local files or folders to the macOS Trash. Unless the user enabled destructive operations without confirmation, WS Commander shows a confirmation sheet and this returns state awaitingConfirmation; poll get_operation.",
                               object(["paths": array("Local entries to trash.", of: typedPath("A local entry."), maxItems: 5000)],
                                      required: ["paths"]), destructive: true),
        .operationDelete: entry(.mutating, tool: "delete", title: "Delete Permanently",
                                "Ask to delete entries permanently (local, inside a writable archive, or on a connected remote). This cannot be undone. Unless the user enabled destructive operations without confirmation, WS Commander shows a confirmation sheet and this returns state awaitingConfirmation; poll get_operation.",
                                object(["paths": array("Entries to delete.", of: typedPath("An entry."), maxItems: 5000)],
                                       required: ["paths"]), destructive: true, openWorld: true),
        .operationControl: entry(.mutating, tool: "control_operation", title: "Control Operation",
                                 "Pause, resume, or cancel an operation, or remove one that is still queued.",
                                 object(["operationId": operationID,
                                         "action": choice("What to do.", AutomationOperationAction.allCases.map(\.rawValue))],
                                        required: ["operationId", "action"])),
        .commandRun: entry(.view, tool: "run_command", title: "Run Command",
                           "Run a built-in WS Commander command by id, as if the user chose it (see list_commands). Only commands that cannot change files are available: navigation, view, selection, tab, sorting, and window commands. Commands that create, change, move, rename, link, trash, or delete anything are refused whatever the settings say; use copy, move, rename, create_directory, pack, extract, trash, and delete instead.",
                           object(["id": string("A command id such as navigation.refresh.", minLength: 1, maxLength: 128)], required: ["id"]))
    ]
}

public enum AutomationNavigationAction: String, CaseIterable, Sendable {
    case up, home, back, forward, refresh
}

public enum AutomationSelectionMode: String, CaseIterable, Sendable {
    case replace, add, remove, all, none, invert
}

public enum AutomationOperationAction: String, CaseIterable, Sendable {
    case pause, resume, cancel, remove
}

public enum AutomationChecksum {
    public static let names = ["sha256", "crc32", "md5", "sha1", "sha384", "sha512", "sha3-256", "sha3-512", "blake3"]

    public static func algorithm(named name: String) -> ChecksumAlgorithm? {
        name == "crc32" ? .crc32 : ChecksumAlgorithm(rawValue: name)
    }
}

public enum AutomationArchive {
    public static let packFormats: [ArchiveFormat] = [.zip, .tar, .tarGzip, .tarXZ, .tarBzip2, .sevenZip]
}

/// Which registry commands `command.run` may invoke: an allow-list. A command is on it only
/// when it cannot change a file: it navigates, changes what a pane or the Lister shows,
/// changes the selection, a tab, or the sorting, or shows a window. Everything else is
/// denied, and a command that is not classified here is denied too.
///
/// A command that creates, changes, moves, renames, links, trashes, or deletes anything is
/// never invoked for a client, whatever the switches say. Invoked through the registry it
/// would run as the user's own work: outside the request's permission, which can be withdrawn
/// while the work waits or runs, and without the API's protected locations. The file changes
/// a client may ask for are the `operation.*` methods, which carry both.
public enum AutomationCommandPolicy: String, Sendable {
    case view, denied

    public static func policy(for id: CommandID) -> AutomationCommandPolicy {
        allowedCommands.contains(id.rawValue) ? .view : .denied
    }

    /// What a client is told about a denied command.
    public static func denialHint(for id: CommandID) -> String {
        if let tool = dedicatedTools[id.rawValue] {
            return "It is not available through automation; use the dedicated tool: \(tool)."
        }
        if id.rawValue == "pane.open" {
            return "It is not available through automation: opening an entry can run it. Use pane.navigate for folders."
        }
        if renderingCommands.contains(id.rawValue) {
            return "It is not available through automation: it shows a file with WebKit or the system's Quick Look, which load what the file refers to from the network."
        }
        if fileChangingCommands.contains(id.rawValue) {
            return "It is not available through automation; use the dedicated tool where there is one (operation.copy, operation.move, operation.rename, operation.mkdir, operation.pack, operation.extract, operation.trash, operation.delete). This command has none: use it in WS Commander."
        }
        return "It is not available through automation."
    }

    /// The allow-list. Each changes only what WS Commander shows, and shows it with code of
    /// this process that reads the file and nothing else (see `renderingCommands`).
    static let allowedCommands: Set<String> = [
        "application.about", "navigation.openLocation", "search.find",
        "pane.newTab", "pane.closeTab", "pane.selectAll", "pane.deselectAll", "pane.selectGroup", "pane.unselectGroup",
        "navigation.back", "navigation.forward", "navigation.goParent", "navigation.goHome", "navigation.refresh",
        "pane.swap", "pane.targetEqualsSource", "pane.nextTab", "pane.previousTab",
        "pane.openDirectoryInNewTab", "pane.openDirectoryInOtherPaneTab",
        "view.toggleHiddenFiles", "view.toggleDirectoryTree", "view.toggleCommandOutput",
        "view.chooseDirectoryFromTree", "view.toggleUserCommandBar", "view.toggleFunctionBar", "view.toggleCommandLine", "view.modeFull", "view.modeBrief",
        "view.modeThumbnails", "view.branch", "view.branchSelectedDirectories", "view.cancelBranchListing",
        "pane.cursorLeft", "pane.cursorRight", "pane.cursorUp", "pane.cursorDown",
        "view.sortAscending", "view.sortDescending",
        "mark.loadSelection", "mark.restoreClipboardSelection", "mark.compareDirectories",
        "mark.showOnlySelected", "mark.restoreView",
        "pane.switch", "pane.focusTabs", "pane.markCurrent", "pane.invertSelection", "pane.quickSearch",
        "window.showOperations", "commandLine.focus",
        "lister.close", "lister.nextFile", "lister.previousFile", "lister.toggleWrap", "lister.find",
        "lister.findNext", "lister.findPrevious", "lister.goToOffset", "lister.pageDown", "lister.pageUp",
        "lister.modeText", "lister.modeHex", "lister.modeImage",
        "lister.imageActualSize", "lister.imageFit", "lister.imageZoomIn", "lister.imageZoomOut",
        "lister.fontIncrease", "lister.fontDecrease", "lister.fontReset", "lister.reload"
    ]

    /// The commands that have an `operation.*` method, and that method.
    static let dedicatedTools: [String: String] = [
        "file.copy": "operation.copy (tool: copy)",
        "file.move": "operation.move (tool: move)",
        "file.rename": "operation.rename (tool: rename)",
        "file.renameInPlace": "operation.rename (tool: rename)",
        "file.createFolder": "operation.mkdir (tool: create_directory)",
        "archive.pack": "operation.pack (tool: pack)",
        "archive.unpack": "operation.extract (tool: extract)",
        "file.trash": "operation.trash (tool: trash)",
        "file.deletePermanently": "operation.delete (tool: delete)"
    ]

    /// Can create, change, move, rename, link, trash, or delete a file, or start that through
    /// a dialog or the clipboard: the transfer and archive commands, the clipboard commands (a
    /// cut or copy is carried out by a paste, as the user's own work), every utility, the
    /// download commands, and the commands that write a selection to a file.
    static let fileChangingCommands: Set<String> = Set(dedicatedTools.keys).union([
        "file.downloadNow", "file.removeDownload", "file.newTextFile",
        "file.cutClipboard", "file.copyClipboard", "file.pasteClipboard", "file.pasteMove",
        "file.batchRename", "file.undoLastBatchRename",
        "utility.splitFile", "utility.combineFiles", "utility.encodeFile", "utility.decodeFile",
        "utility.createChecksums", "utility.verifyChecksums", "utility.compareContent",
        "utility.changeAttributes", "utility.createSymbolicLink", "utility.createHardLink",
        "utility.synchronizeDirectories", "utility.findDuplicates",
        "utility.uninstallApplication", "utility.safeCleaner",
        "mark.copyNames", "mark.copyPaths", "mark.copyDetails", "mark.saveSelection",
        "edit.undo", "edit.redo"
    ])

    /// Hand a file to a renderer that follows what the file refers to: the Lister's Web mode
    /// (WebKit, which also runs the page's scripts) and the system's Quick Look, in the Lister's
    /// Preview mode, the Quick Look panel, and the Quick View pane. Quick Look runs no scripts,
    /// but it requests the stylesheets and images an HTML file names, also from the network. A
    /// client that can write or choose such a file would send a request of its choosing.
    static let renderingCommands: Set<String> = [
        "lister.modeWeb", "lister.modePreview", "view.quickLook", "view.quickViewPane"
    ]

    /// Denied for another reason: quit and window close, commands that can launch an
    /// application or a shell (the viewer and editor may be external applications), commands
    /// that hand a file to a renderer with network access, menus that track the mouse, remote
    /// connections, the hotlist (which is stored), and commands that only work inside another window.
    static let otherDeniedCommands: Set<String> = renderingCommands.union([
        "application.quit", "application.onboarding", "application.checkForUpdates", "window.close", "settings.open", "navigation.openHotlist",
        "view.gitReview", "file.inspect", "file.openAsText", "file.edit", "file.forceEditAsText", "file.revealFinder",
        "search.openResult", "directoryChooser.choose", "directoryChooser.cancel",
        "net.connectServer", "net.disconnect", "remote.connect", "remote.connectSaved", "remote.disconnect",
        "file.openTerminal", "file.share",
        "pane.leftVolumeMenu", "pane.rightVolumeMenu", "pane.open", "view.themeMenu",
        "navigation.hotlistMenu", "navigation.hotlistEntry", "navigation.hotlistAddCurrent", "navigation.hotlistConfigure",
        "commandPalette.show", "commandPalette.execute", "commandPalette.cancel",
        "commandLine.historyPrevious", "commandLine.historyNext", "commandLine.execute", "commandLine.cancel",
        "commandLine.insertCurrentName", "commandLine.insertCurrentPath",
        "userCommandEditor.save", "userCommandEditor.cancel",
        "help.open", "help.keyboardShortcuts", "help.onlineDocs", "help.mcpGuide", "help.reportIssue", "help.releaseNotes"
    ])

    /// Every command that is not on the allow-list, by its reason.
    static let deniedCommands: Set<String> = fileChangingCommands.union(otherDeniedCommands)
}
