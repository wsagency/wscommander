// GENERATED FILE — DO NOT EDIT DIRECTLY. Edit docs/guide/*.md and run node Scripts/sync-docs.mjs
//
// User-guide topics shared by wscommander.com/docs (src/pages/docs.astro) and the Cloudflare
// Worker dataset (worker/data.ts: /api/v1/docs, /api/mcp, /ask). The same source generates the
// in-app Help catalog (Sources/WscommanderCore/HelpCatalog.swift).

export interface GuideSection {
  heading: string;
  /** Element id of this section on https://wscommander.com/docs. */
  anchor: string;
  body: string;
  bullets: string[];
  code: string | null;
  codeLanguage: string | null;
}

export interface GuideTopic {
  /** HelpTopicID raw value in the macOS app. */
  id: string;
  /** Slug for GET /api/v1/docs/{slug}. */
  slug: string;
  /** HelpTopicID Swift case name. */
  helpTopicID: string;
  order: number;
  category: string;
  title: string;
  subtitle: string;
  symbolName: string;
  keywords: string[];
  summary: string;
  /** Element id of this topic on https://wscommander.com/docs. */
  anchor: string;
  url: string;
  markdownUrl: string;
  sections: GuideSection[];
  /** All sections as plain text, for search and excerpts. */
  plainText: string;
  /** The topic as a Markdown fragment (### title, #### sections). */
  markdown: string;
}

export interface GuideDocArticle {
  slug: string;
  title: string;
  url: string;
  markdownUrl: string;
  summary: string;
  tags: string[];
  body: string;
}

export const GUIDE_TOPICS: GuideTopic[] = [
  {
    "id": "getting-started",
    "slug": "getting-started",
    "helpTopicID": "gettingStarted",
    "order": 1,
    "category": "Basics",
    "title": "Getting Started & Full Disk Access",
    "subtitle": "Dual-pane workspace, macOS permissions, themes, and software updates",
    "symbolName": "sparkles",
    "keywords": [
      "welcome",
      "onboarding",
      "full disk access",
      "fda",
      "permissions",
      "settings",
      "themes",
      "liquid glass",
      "icons",
      "updates",
      "check for updates",
      "f1",
      "f12",
      "function keys",
      "beta"
    ],
    "summary": "How the dual-pane workspace, tabs, and Command Palette work, when to grant Full Disk Access, how automatic F1–F12 switching works, and where to change themes, Dock icons, and software updates.",
    "anchor": "guide-getting-started",
    "url": "https://wscommander.com/docs#guide-getting-started",
    "markdownUrl": "https://wscommander.com/docs.md",
    "sections": [
      {
        "heading": "Dual-Pane Architecture",
        "anchor": "guide-getting-started-dual-pane-architecture",
        "body": "WS Commander presents two independent side-by-side panes with per-tab view modes, path bars, history, and persistent layouts. Press Tab to switch focus between left and right panes, and use Cmd+U to swap their locations.",
        "bullets": [
          "Press Cmd+T to open a tab in the active pane, Option+Cmd+Left/Right to switch tabs, and Option+Cmd+W to close a tab.",
          "Use Cmd+K or Shift+Cmd+P to open the Command Palette and run any menu or navigation action by name.",
          "Press Option+Cmd+1 (Full), Option+Cmd+2 (Brief), or Option+Cmd+3 (Thumbnails) to change the active tab display mode."
        ],
        "code": null,
        "codeLanguage": null
      },
      {
        "heading": "Full Disk Access & Hardware Function Keys",
        "anchor": "guide-getting-started-full-disk-access-hardware-function-keys",
        "body": "Standard folders trigger normal macOS permission sheets. Granting Full Disk Access lets Find Files, Space folder sizing, Branch View, Smart App Uninstaller, and Safe Cleaner read protected ~/Library and backup paths without repeated prompts.",
        "bullets": [
          "Open WS Commander > Welcome & Setup… anytime to verify Full Disk Access and jump straight to System Settings.",
          "If a local folder hits a macOS permission error, use the status bar Grant Full Disk Access… button.",
          "Enable Settings > Keyboard > Use F1–F12 as standard function keys while active to switch hardware F-keys automatically whenever WS Commander is focused."
        ],
        "code": null,
        "codeLanguage": null
      },
      {
        "heading": "Themes, Dock Icons & Software Updates",
        "anchor": "guide-getting-started-themes-dock-icons-software-updates",
        "body": "Customize Panel and Chrome fonts separately, choose from 8 built-in themes (including Liquid Glass Light/Dark, Commander Classic, Nord, Dracula, and Solarized Light) or build a live-preview custom preset in Settings > Theme.",
        "bullets": [
          "Choose among Brushed Metal, Glass Auto, Glass White, Glass Dark, Glass Red, or Glass Blue app icon finishes.",
          "Use WS Commander > Check for Updates… (or enable daily background checks in Settings > General) to download Developer ID signed & SHA-256 verified updates."
        ],
        "code": null,
        "codeLanguage": null
      }
    ],
    "plainText": "Dual-Pane Architecture\nWS Commander presents two independent side-by-side panes with per-tab view modes, path bars, history, and persistent layouts. Press Tab to switch focus between left and right panes, and use Cmd+U to swap their locations.\n- Press Cmd+T to open a tab in the active pane, Option+Cmd+Left/Right to switch tabs, and Option+Cmd+W to close a tab.\n- Use Cmd+K or Shift+Cmd+P to open the Command Palette and run any menu or navigation action by name.\n- Press Option+Cmd+1 (Full), Option+Cmd+2 (Brief), or Option+Cmd+3 (Thumbnails) to change the active tab display mode.\n\nFull Disk Access & Hardware Function Keys\nStandard folders trigger normal macOS permission sheets. Granting Full Disk Access lets Find Files, Space folder sizing, Branch View, Smart App Uninstaller, and Safe Cleaner read protected ~/Library and backup paths without repeated prompts.\n- Open WS Commander > Welcome & Setup… anytime to verify Full Disk Access and jump straight to System Settings.\n- If a local folder hits a macOS permission error, use the status bar Grant Full Disk Access… button.\n- Enable Settings > Keyboard > Use F1–F12 as standard function keys while active to switch hardware F-keys automatically whenever WS Commander is focused.\n\nThemes, Dock Icons & Software Updates\nCustomize Panel and Chrome fonts separately, choose from 8 built-in themes (including Liquid Glass Light/Dark, Commander Classic, Nord, Dracula, and Solarized Light) or build a live-preview custom preset in Settings > Theme.\n- Choose among Brushed Metal, Glass Auto, Glass White, Glass Dark, Glass Red, or Glass Blue app icon finishes.\n- Use WS Commander > Check for Updates… (or enable daily background checks in Settings > General) to download Developer ID signed & SHA-256 verified updates.",
    "markdown": "### Getting Started & Full Disk Access\n\nDual-pane workspace, macOS permissions, themes, and software updates\n\n#### Dual-Pane Architecture\n\nWS Commander presents two independent side-by-side panes with per-tab view modes, path bars, history, and persistent layouts. Press Tab to switch focus between left and right panes, and use Cmd+U to swap their locations.\n\n- Press Cmd+T to open a tab in the active pane, Option+Cmd+Left/Right to switch tabs, and Option+Cmd+W to close a tab.\n- Use Cmd+K or Shift+Cmd+P to open the Command Palette and run any menu or navigation action by name.\n- Press Option+Cmd+1 (Full), Option+Cmd+2 (Brief), or Option+Cmd+3 (Thumbnails) to change the active tab display mode.\n\n#### Full Disk Access & Hardware Function Keys\n\nStandard folders trigger normal macOS permission sheets. Granting Full Disk Access lets Find Files, Space folder sizing, Branch View, Smart App Uninstaller, and Safe Cleaner read protected ~/Library and backup paths without repeated prompts.\n\n- Open WS Commander > Welcome & Setup… anytime to verify Full Disk Access and jump straight to System Settings.\n- If a local folder hits a macOS permission error, use the status bar Grant Full Disk Access… button.\n- Enable Settings > Keyboard > Use F1–F12 as standard function keys while active to switch hardware F-keys automatically whenever WS Commander is focused.\n\n#### Themes, Dock Icons & Software Updates\n\nCustomize Panel and Chrome fonts separately, choose from 8 built-in themes (including Liquid Glass Light/Dark, Commander Classic, Nord, Dracula, and Solarized Light) or build a live-preview custom preset in Settings > Theme.\n\n- Choose among Brushed Metal, Glass Auto, Glass White, Glass Dark, Glass Red, or Glass Blue app icon finishes.\n- Use WS Commander > Check for Updates… (or enable daily background checks in Settings > General) to download Developer ID signed & SHA-256 verified updates."
  },
  {
    "id": "navigation-selection",
    "slug": "navigation-selection",
    "helpTopicID": "navigationSelection",
    "order": 2,
    "category": "Basics",
    "title": "Navigation, Selection & Folder Sizing",
    "subtitle": "Tabs, volume badges, marquee drag-select, Space sizing, Branch View & Quick View",
    "symbolName": "folder.badge.gearshape",
    "keywords": [
      "navigation",
      "tabs",
      "volumes",
      "server",
      "badge",
      "tooltip",
      "selection",
      "marquee",
      "drag",
      "insert",
      "space",
      "folder size",
      "calculate",
      "esc",
      "cancel",
      "branch view",
      "quick view",
      "tree",
      "hotlist",
      "command line",
      "quick search",
      "filter",
      "columns"
    ],
    "summary": "Switch volumes and network locations, mark files with Insert or marquee drag, size folders in parallel with Space, and open Branch View or the Quick View pane.",
    "anchor": "guide-navigation-selection",
    "url": "https://wscommander.com/docs#guide-navigation-selection",
    "markdownUrl": "https://wscommander.com/docs.md",
    "sections": [
      {
        "heading": "Locations, Server Badges & Tooltips",
        "anchor": "guide-navigation-selection-locations-server-badges-tooltips",
        "body": "The pane location bar and popup menu group locations into Current, Volumes, Network (active mounts + remembered recent hosts), and Recent, displaying compact base · host badges and detailed hover tooltips with protocol and server URL.",
        "bullets": [
          "Press Option+F1 (left pane) or Option+F2 (right pane) to open the volume switcher and filter by folder name or host.",
          "Press Ctrl+D for Directory Hotlist, Ctrl+F8 to toggle the sidebar Directory Tree, or Option+F10 to open the tree chooser sheet.",
          "Type directly in a pane for Quick Search / Filter, or press Ctrl+L to focus the bottom shell command line."
        ],
        "code": null,
        "codeLanguage": null
      },
      {
        "heading": "Commander Marking & Marquee Drag Selection",
        "anchor": "guide-navigation-selection-commander-marking-marquee-drag-selection",
        "body": "Selection stays sticky while moving the cursor with arrow keys. Mark individual rows with Insert or rubber-band drag across empty rows, secondary columns, the '..' row, or the 14 pt left gutter.",
        "bullets": [
          "Hold Cmd, Shift, or Space while dragging to toggle or paint row selections without triggering Finder file drag.",
          "Use Cmd+= / Keypad + and Cmd+- / Keypad - for wildcard Select/Unselect Group, Keypad * to invert, and Shift+Cmd+A to Deselect All."
        ],
        "code": null,
        "codeLanguage": null
      },
      {
        "heading": "Fast Parallel Folder Sizing, Branch View & Quick View",
        "anchor": "guide-navigation-selection-fast-parallel-folder-sizing-branch-view-quick-view",
        "body": "Press Space on selected local folders (even mixed with files) to compute recursive sizes in parallel via Darwin getattrlistbulk. Live progress spinners and partial byte counts render directly inside the Size column and status bar.",
        "bullets": [
          "Press Esc to cancel active recursive folder sizing at any time; ambient FSEvents reloads preserve running calculations.",
          "Press Space on a single regular file to toggle system Quick Look.",
          "Press Option+Cmd+B for Branch View (Option+Shift+Cmd+B for selected folders), or Option+Cmd+Q for the split Quick View Pane."
        ],
        "code": null,
        "codeLanguage": null
      }
    ],
    "plainText": "Locations, Server Badges & Tooltips\nThe pane location bar and popup menu group locations into Current, Volumes, Network (active mounts + remembered recent hosts), and Recent, displaying compact base · host badges and detailed hover tooltips with protocol and server URL.\n- Press Option+F1 (left pane) or Option+F2 (right pane) to open the volume switcher and filter by folder name or host.\n- Press Ctrl+D for Directory Hotlist, Ctrl+F8 to toggle the sidebar Directory Tree, or Option+F10 to open the tree chooser sheet.\n- Type directly in a pane for Quick Search / Filter, or press Ctrl+L to focus the bottom shell command line.\n\nCommander Marking & Marquee Drag Selection\nSelection stays sticky while moving the cursor with arrow keys. Mark individual rows with Insert or rubber-band drag across empty rows, secondary columns, the '..' row, or the 14 pt left gutter.\n- Hold Cmd, Shift, or Space while dragging to toggle or paint row selections without triggering Finder file drag.\n- Use Cmd+= / Keypad + and Cmd+- / Keypad - for wildcard Select/Unselect Group, Keypad * to invert, and Shift+Cmd+A to Deselect All.\n\nFast Parallel Folder Sizing, Branch View & Quick View\nPress Space on selected local folders (even mixed with files) to compute recursive sizes in parallel via Darwin getattrlistbulk. Live progress spinners and partial byte counts render directly inside the Size column and status bar.\n- Press Esc to cancel active recursive folder sizing at any time; ambient FSEvents reloads preserve running calculations.\n- Press Space on a single regular file to toggle system Quick Look.\n- Press Option+Cmd+B for Branch View (Option+Shift+Cmd+B for selected folders), or Option+Cmd+Q for the split Quick View Pane.",
    "markdown": "### Navigation, Selection & Folder Sizing\n\nTabs, volume badges, marquee drag-select, Space sizing, Branch View & Quick View\n\n#### Locations, Server Badges & Tooltips\n\nThe pane location bar and popup menu group locations into Current, Volumes, Network (active mounts + remembered recent hosts), and Recent, displaying compact base · host badges and detailed hover tooltips with protocol and server URL.\n\n- Press Option+F1 (left pane) or Option+F2 (right pane) to open the volume switcher and filter by folder name or host.\n- Press Ctrl+D for Directory Hotlist, Ctrl+F8 to toggle the sidebar Directory Tree, or Option+F10 to open the tree chooser sheet.\n- Type directly in a pane for Quick Search / Filter, or press Ctrl+L to focus the bottom shell command line.\n\n#### Commander Marking & Marquee Drag Selection\n\nSelection stays sticky while moving the cursor with arrow keys. Mark individual rows with Insert or rubber-band drag across empty rows, secondary columns, the '..' row, or the 14 pt left gutter.\n\n- Hold Cmd, Shift, or Space while dragging to toggle or paint row selections without triggering Finder file drag.\n- Use Cmd+= / Keypad + and Cmd+- / Keypad - for wildcard Select/Unselect Group, Keypad * to invert, and Shift+Cmd+A to Deselect All.\n\n#### Fast Parallel Folder Sizing, Branch View & Quick View\n\nPress Space on selected local folders (even mixed with files) to compute recursive sizes in parallel via Darwin getattrlistbulk. Live progress spinners and partial byte counts render directly inside the Size column and status bar.\n\n- Press Esc to cancel active recursive folder sizing at any time; ambient FSEvents reloads preserve running calculations.\n- Press Space on a single regular file to toggle system Quick Look.\n- Press Option+Cmd+B for Branch View (Option+Shift+Cmd+B for selected folders), or Option+Cmd+Q for the split Quick View Pane."
  },
  {
    "id": "viewer-editor",
    "slug": "viewer-editor",
    "helpTopicID": "viewerEditor",
    "order": 3,
    "category": "Files & Transfers",
    "title": "Lister (F3) & Built-In Text Editor (F4)",
    "subtitle": "6-mode read-only file inspector and atomic metadata-preserving editor",
    "symbolName": "doc.text.magnifyingglass",
    "keywords": [
      "f3",
      "lister",
      "inspector",
      "hex",
      "text",
      "image",
      "preview",
      "web",
      "markdown",
      "f4",
      "shift+f4",
      "editor",
      "atomic",
      "encoding",
      "utf-8",
      "syntax",
      "sha-256",
      "boyer moore"
    ],
    "summary": "Inspect files in the read-only F3 Lister (Text, Hex, Image, Preview, Web, and Markdown modes) and edit them in the F4 editor, which saves atomically and preserves metadata.",
    "anchor": "guide-viewer-editor",
    "url": "https://wscommander.com/docs#guide-viewer-editor",
    "markdownUrl": "https://wscommander.com/docs.md",
    "sections": [
      {
        "heading": "Read-Only F3 Lister Modes",
        "anchor": "guide-viewer-editor-read-only-f3-lister-modes",
        "body": "Press F3 to inspect large text files, binary dumps, images, Quick Look previews, HTML, or Markdown with bounded random-access paging and multi-GB/s Boyer–Moore–Horspool search.",
        "bullets": [
          "Press 1–5 to switch between Text, Hex, Image, Preview, and Web modes; Markdown files also render a formatted Markdown mode.",
          "Press W to toggle word wrap, N/P for next/previous sibling file, Cmd+F (or F7) to Find, Cmd+G / F3 for Find Next, and Cmd+L to jump to a line or 0x hex byte offset.",
          "Verify file integrity directly in the Lister using explicit SHA-256 Compute and Validate actions."
        ],
        "code": null,
        "codeLanguage": null
      },
      {
        "heading": "Atomic Metadata-Preserving F4 Editor",
        "anchor": "guide-viewer-editor-atomic-metadata-preserving-f4-editor",
        "body": "Press F4 to edit the selected local file (or Shift+F4 to create and open a new text file) with automatic encoding and line-ending detection plus an optional live Markdown split preview.",
        "bullets": [
          "Saving stages changes into a sibling temporary file, copies POSIX permissions, ACLs, extended attributes, Finder tags, and creation timestamps, and atomically swaps it into place.",
          "Hard-linked or restricted-metadata files rewrite safely via a temporary backup so failed saves never corrupt originals.",
          "Configure external viewer/editor apps or per-extension overrides in Settings > Viewer, Editor & Terminal."
        ],
        "code": null,
        "codeLanguage": null
      }
    ],
    "plainText": "Read-Only F3 Lister Modes\nPress F3 to inspect large text files, binary dumps, images, Quick Look previews, HTML, or Markdown with bounded random-access paging and multi-GB/s Boyer–Moore–Horspool search.\n- Press 1–5 to switch between Text, Hex, Image, Preview, and Web modes; Markdown files also render a formatted Markdown mode.\n- Press W to toggle word wrap, N/P for next/previous sibling file, Cmd+F (or F7) to Find, Cmd+G / F3 for Find Next, and Cmd+L to jump to a line or 0x hex byte offset.\n- Verify file integrity directly in the Lister using explicit SHA-256 Compute and Validate actions.\n\nAtomic Metadata-Preserving F4 Editor\nPress F4 to edit the selected local file (or Shift+F4 to create and open a new text file) with automatic encoding and line-ending detection plus an optional live Markdown split preview.\n- Saving stages changes into a sibling temporary file, copies POSIX permissions, ACLs, extended attributes, Finder tags, and creation timestamps, and atomically swaps it into place.\n- Hard-linked or restricted-metadata files rewrite safely via a temporary backup so failed saves never corrupt originals.\n- Configure external viewer/editor apps or per-extension overrides in Settings > Viewer, Editor & Terminal.",
    "markdown": "### Lister (F3) & Built-In Text Editor (F4)\n\n6-mode read-only file inspector and atomic metadata-preserving editor\n\n#### Read-Only F3 Lister Modes\n\nPress F3 to inspect large text files, binary dumps, images, Quick Look previews, HTML, or Markdown with bounded random-access paging and multi-GB/s Boyer–Moore–Horspool search.\n\n- Press 1–5 to switch between Text, Hex, Image, Preview, and Web modes; Markdown files also render a formatted Markdown mode.\n- Press W to toggle word wrap, N/P for next/previous sibling file, Cmd+F (or F7) to Find, Cmd+G / F3 for Find Next, and Cmd+L to jump to a line or 0x hex byte offset.\n- Verify file integrity directly in the Lister using explicit SHA-256 Compute and Validate actions.\n\n#### Atomic Metadata-Preserving F4 Editor\n\nPress F4 to edit the selected local file (or Shift+F4 to create and open a new text file) with automatic encoding and line-ending detection plus an optional live Markdown split preview.\n\n- Saving stages changes into a sibling temporary file, copies POSIX permissions, ACLs, extended attributes, Finder tags, and creation timestamps, and atomically swaps it into place.\n- Hard-linked or restricted-metadata files rewrite safely via a temporary backup so failed saves never corrupt originals.\n- Configure external viewer/editor apps or per-extension overrides in Settings > Viewer, Editor & Terminal."
  },
  {
    "id": "transfers-queue",
    "slug": "transfers-queue",
    "helpTopicID": "transfersQueue",
    "order": 4,
    "category": "Files & Transfers",
    "title": "File Transfers, Parallel Queue & Direct SMB Copy",
    "subtitle": "APFS clonefile, F5/F6 destination sheets, F2 Queue, Run Now & Direct Copy",
    "symbolName": "arrow.left.arrow.right.circle",
    "keywords": [
      "f5",
      "f6",
      "copy",
      "move",
      "queue",
      "f2",
      "run now",
      "operations",
      "apfs",
      "clonefile",
      "checksum",
      "sha-256",
      "conflict",
      "direct copy",
      "smb",
      "ssh",
      "nas",
      "trash",
      "f8",
      "shift+f8"
    ],
    "summary": "Copy and move with F5/F6, hand transfers to the background queue with F2, run non-overlapping tasks in parallel with Run Now, and offload NAS copies with Direct Copy (SMB).",
    "anchor": "guide-transfers-queue",
    "url": "https://wscommander.com/docs#guide-transfers-queue",
    "markdownUrl": "https://wscommander.com/docs.md",
    "sections": [
      {
        "heading": "Foreground F5/F6, F2 Queue & Parallel Run Now",
        "anchor": "guide-transfers-queue-foreground-f5-f6-f2-queue-parallel-run-now",
        "body": "F5 Copies and F6 Moves open an editable destination sheet between local panes (toggleable in Settings > Operations) and start cleanly in the foreground using APFS clonefile or COPYFILE_METADATA streaming.",
        "bullets": [
          "Press Queue (F2) during F5/F6 setup or mid-transfer to hand an operation off to the background queue.",
          "Open Window > Show/Hide Operations (Shift+Cmd+O) to monitor active throughput, inspect Completed destination links, or click Run Now on non-overlapping queued tasks.",
          "F8 moves to Trash by default; Shift+F8 deletes permanently after explicit confirmation."
        ],
        "code": null,
        "codeLanguage": null
      },
      {
        "heading": "Direct Copy (SMB) Offload",
        "anchor": "guide-transfers-queue-direct-copy-smb-offload",
        "body": "Opt-in Direct Copy orchestrates copies directly from a source Mac to a destination NAS share over SSH without bouncing file bytes through the controlling workstation.",
        "bullets": [
          "Validates source/destination mount alignment before transferring bytes and detects concurrent source/destination replacements.",
          "Supports optional SHA-256 readback verification of transferred files."
        ],
        "code": null,
        "codeLanguage": null
      }
    ],
    "plainText": "Foreground F5/F6, F2 Queue & Parallel Run Now\nF5 Copies and F6 Moves open an editable destination sheet between local panes (toggleable in Settings > Operations) and start cleanly in the foreground using APFS clonefile or COPYFILE_METADATA streaming.\n- Press Queue (F2) during F5/F6 setup or mid-transfer to hand an operation off to the background queue.\n- Open Window > Show/Hide Operations (Shift+Cmd+O) to monitor active throughput, inspect Completed destination links, or click Run Now on non-overlapping queued tasks.\n- F8 moves to Trash by default; Shift+F8 deletes permanently after explicit confirmation.\n\nDirect Copy (SMB) Offload\nOpt-in Direct Copy orchestrates copies directly from a source Mac to a destination NAS share over SSH without bouncing file bytes through the controlling workstation.\n- Validates source/destination mount alignment before transferring bytes and detects concurrent source/destination replacements.\n- Supports optional SHA-256 readback verification of transferred files.",
    "markdown": "### File Transfers, Parallel Queue & Direct SMB Copy\n\nAPFS clonefile, F5/F6 destination sheets, F2 Queue, Run Now & Direct Copy\n\n#### Foreground F5/F6, F2 Queue & Parallel Run Now\n\nF5 Copies and F6 Moves open an editable destination sheet between local panes (toggleable in Settings > Operations) and start cleanly in the foreground using APFS clonefile or COPYFILE_METADATA streaming.\n\n- Press Queue (F2) during F5/F6 setup or mid-transfer to hand an operation off to the background queue.\n- Open Window > Show/Hide Operations (Shift+Cmd+O) to monitor active throughput, inspect Completed destination links, or click Run Now on non-overlapping queued tasks.\n- F8 moves to Trash by default; Shift+F8 deletes permanently after explicit confirmation.\n\n#### Direct Copy (SMB) Offload\n\nOpt-in Direct Copy orchestrates copies directly from a source Mac to a destination NAS share over SSH without bouncing file bytes through the controlling workstation.\n\n- Validates source/destination mount alignment before transferring bytes and detects concurrent source/destination replacements.\n- Supports optional SHA-256 readback verification of transferred files."
  },
  {
    "id": "archives-network",
    "slug": "archives-network",
    "helpTopicID": "archivesNetwork",
    "order": 5,
    "category": "Files & Transfers",
    "title": "Archives & Network Servers (SMB, SFTP, FTP)",
    "subtitle": "Inline ZIP/TAR browsing and mutation, 7z/RAR/TAR extraction, Bonjour & Keychain",
    "symbolName": "externaldrive.connected.to.line.below",
    "keywords": [
      "zip",
      "tar",
      "tar.gz",
      "7z",
      "rar",
      "pack",
      "unpack",
      "alt+f5",
      "alt+f9",
      "sftp",
      "ftp",
      "ftps",
      "smb",
      "afp",
      "nfs",
      "webdav",
      "bonjour",
      "connect to server",
      "network volumes",
      "keychain",
      "posix-rename"
    ],
    "summary": "Browse and change ZIP and TAR archives like folders, pack and unpack with Option+F5 and Option+F9, and connect to SMB, AFP, NFS, WebDAV, SFTP, and FTP servers with Keychain-stored credentials.",
    "anchor": "guide-archives-network",
    "url": "https://wscommander.com/docs#guide-archives-network",
    "markdownUrl": "https://wscommander.com/docs.md",
    "sections": [
      {
        "heading": "Working Inside Archives",
        "anchor": "guide-archives-network-working-inside-archives",
        "body": "Press Return on supported archives to browse their contents right inside a pane just like normal folders. Native writers support safe in-place ZIP and TAR-family updates.",
        "bullets": [
          "Press Option+F5 to Pack selected local items into the target pane and Option+F9 to Unpack selected archives.",
          "Find Files (Cmd+F) can also scan inside ZIP, TAR, TAR.GZ, and 7z archives (up to 16 MiB per entry for text content)."
        ],
        "code": null,
        "codeLanguage": null
      },
      {
        "heading": "Remote Connections & Network Volumes",
        "anchor": "guide-archives-network-remote-connections-network-volumes",
        "body": "Connect to SMB, AFP, NFS, and WebDAV shares with File > Connect to Server… (Ctrl+K) or manage active mounts and Bonjour discovery via Network Volumes… in any pane location menu.",
        "bullets": [
          "Use Ctrl+F for ad-hoc SFTP/FTP connections and Ctrl+N for saved profiles; credentials are stored in macOS Keychain, never workspace JSON.",
          "Transfers respect SFTP posix-rename@openssh.com and server checksum extensions, warning whenever an FTP server lacks MLST/MLSD safety proof."
        ],
        "code": null,
        "codeLanguage": null
      }
    ],
    "plainText": "Working Inside Archives\nPress Return on supported archives to browse their contents right inside a pane just like normal folders. Native writers support safe in-place ZIP and TAR-family updates.\n- Press Option+F5 to Pack selected local items into the target pane and Option+F9 to Unpack selected archives.\n- Find Files (Cmd+F) can also scan inside ZIP, TAR, TAR.GZ, and 7z archives (up to 16 MiB per entry for text content).\n\nRemote Connections & Network Volumes\nConnect to SMB, AFP, NFS, and WebDAV shares with File > Connect to Server… (Ctrl+K) or manage active mounts and Bonjour discovery via Network Volumes… in any pane location menu.\n- Use Ctrl+F for ad-hoc SFTP/FTP connections and Ctrl+N for saved profiles; credentials are stored in macOS Keychain, never workspace JSON.\n- Transfers respect SFTP posix-rename@openssh.com and server checksum extensions, warning whenever an FTP server lacks MLST/MLSD safety proof.",
    "markdown": "### Archives & Network Servers (SMB, SFTP, FTP)\n\nInline ZIP/TAR browsing and mutation, 7z/RAR/TAR extraction, Bonjour & Keychain\n\n#### Working Inside Archives\n\nPress Return on supported archives to browse their contents right inside a pane just like normal folders. Native writers support safe in-place ZIP and TAR-family updates.\n\n- Press Option+F5 to Pack selected local items into the target pane and Option+F9 to Unpack selected archives.\n- Find Files (Cmd+F) can also scan inside ZIP, TAR, TAR.GZ, and 7z archives (up to 16 MiB per entry for text content).\n\n#### Remote Connections & Network Volumes\n\nConnect to SMB, AFP, NFS, and WebDAV shares with File > Connect to Server… (Ctrl+K) or manage active mounts and Bonjour discovery via Network Volumes… in any pane location menu.\n\n- Use Ctrl+F for ad-hoc SFTP/FTP connections and Ctrl+N for saved profiles; credentials are stored in macOS Keychain, never workspace JSON.\n- Transfers respect SFTP posix-rename@openssh.com and server checksum extensions, warning whenever an FTP server lacks MLST/MLSD safety proof."
  },
  {
    "id": "search-utilities",
    "slug": "search-utilities",
    "helpTopicID": "searchUtilities",
    "order": 6,
    "category": "Tools",
    "title": "Find Files, Batch Rename, Sync & Utilities",
    "subtitle": "Parallel search, multi-rename masks, directory sync, duplicates & checksums",
    "symbolName": "wrench.and.screwdriver",
    "keywords": [
      "find",
      "search",
      "cmd+f",
      "regex",
      "batch rename",
      "cmd+shift+m",
      "synchronize",
      "compare",
      "duplicates",
      "checksum",
      "blake3",
      "sha3",
      "crc-32",
      "split",
      "combine",
      "symlink",
      "hardlink",
      "attributes"
    ],
    "summary": "Find files by name, content, size, date, and attributes, batch-rename with live previews and Undo, synchronize and compare directories, and compute checksums.",
    "anchor": "guide-search-utilities",
    "url": "https://wscommander.com/docs#guide-search-utilities",
    "markdownUrl": "https://wscommander.com/docs.md",
    "sections": [
      {
        "heading": "Find Files (Cmd+F)",
        "anchor": "guide-search-utilities-find-files-cmd-f",
        "body": "Search active panes, selected directories, or entire local volumes by wildcard/regex filenames, content (UTF-8, UTF-16, Latin-1, Windows-1252, case/whole-word/NOT), size, date, age, file attributes, and archive contents.",
        "bullets": [
          "Enable Search in archives to inspect nested ZIP, TAR, and 7z entries.",
          "Save reusable JSON templates or switch to Indexed Spotlight search when desired."
        ],
        "code": null,
        "codeLanguage": null
      },
      {
        "heading": "Batch Rename (Shift+Cmd+M) & Utilities",
        "anchor": "guide-search-utilities-batch-rename-shift-cmd-m-utilities",
        "body": "Batch Rename offers live old/new previews, search/replace pairs, regex, placeholders for name/range/counter/parent/date, case modes, per-folder counters, saved presets, and mtime-checked Undo.",
        "bullets": [
          "Commands > Synchronize Directories… compares folders recursively with reviewable Copy/Delete plans and Shift+F2 Compare Directories highlights differences directly in the panes.",
          "Files menu includes Split/Combine, Binary/Text Content Compare (Option+Cmd+D), Checksums (CRC-32, MD5, SHA-1/256/384/512, SHA3-256/512, BLAKE3), Change Attributes (Option+Cmd+A), and Symlink/Hardlink/Base64/UUE/XXE tools."
        ],
        "code": null,
        "codeLanguage": null
      }
    ],
    "plainText": "Find Files (Cmd+F)\nSearch active panes, selected directories, or entire local volumes by wildcard/regex filenames, content (UTF-8, UTF-16, Latin-1, Windows-1252, case/whole-word/NOT), size, date, age, file attributes, and archive contents.\n- Enable Search in archives to inspect nested ZIP, TAR, and 7z entries.\n- Save reusable JSON templates or switch to Indexed Spotlight search when desired.\n\nBatch Rename (Shift+Cmd+M) & Utilities\nBatch Rename offers live old/new previews, search/replace pairs, regex, placeholders for name/range/counter/parent/date, case modes, per-folder counters, saved presets, and mtime-checked Undo.\n- Commands > Synchronize Directories… compares folders recursively with reviewable Copy/Delete plans and Shift+F2 Compare Directories highlights differences directly in the panes.\n- Files menu includes Split/Combine, Binary/Text Content Compare (Option+Cmd+D), Checksums (CRC-32, MD5, SHA-1/256/384/512, SHA3-256/512, BLAKE3), Change Attributes (Option+Cmd+A), and Symlink/Hardlink/Base64/UUE/XXE tools.",
    "markdown": "### Find Files, Batch Rename, Sync & Utilities\n\nParallel search, multi-rename masks, directory sync, duplicates & checksums\n\n#### Find Files (Cmd+F)\n\nSearch active panes, selected directories, or entire local volumes by wildcard/regex filenames, content (UTF-8, UTF-16, Latin-1, Windows-1252, case/whole-word/NOT), size, date, age, file attributes, and archive contents.\n\n- Enable Search in archives to inspect nested ZIP, TAR, and 7z entries.\n- Save reusable JSON templates or switch to Indexed Spotlight search when desired.\n\n#### Batch Rename (Shift+Cmd+M) & Utilities\n\nBatch Rename offers live old/new previews, search/replace pairs, regex, placeholders for name/range/counter/parent/date, case modes, per-folder counters, saved presets, and mtime-checked Undo.\n\n- Commands > Synchronize Directories… compares folders recursively with reviewable Copy/Delete plans and Shift+F2 Compare Directories highlights differences directly in the panes.\n- Files menu includes Split/Combine, Binary/Text Content Compare (Option+Cmd+D), Checksums (CRC-32, MD5, SHA-1/256/384/512, SHA3-256/512, BLAKE3), Change Attributes (Option+Cmd+A), and Symlink/Hardlink/Base64/UUE/XXE tools."
  },
  {
    "id": "maintenance",
    "slug": "maintenance",
    "helpTopicID": "maintenance",
    "order": 7,
    "category": "Tools",
    "title": "Smart App Uninstaller & Safe Cleaner",
    "subtitle": "Reviewable macOS app leftover cleanup and cache/build artifact Trash purge",
    "symbolName": "trash.slash",
    "keywords": [
      "uninstall",
      "app uninstaller",
      "leftovers",
      "containers",
      "launchagents",
      "safe cleaner",
      "project purge",
      "node_modules",
      "deriveddata",
      "caches",
      "whitelist"
    ],
    "summary": "Remove an app together with its reviewable leftovers using Smart App Uninstaller, and reclaim space from caches and marker-verified build folders with Safe Cleaner & Project Purge, always through Trash.",
    "anchor": "guide-maintenance",
    "url": "https://wscommander.com/docs#guide-maintenance",
    "markdownUrl": "https://wscommander.com/docs.md",
    "sections": [
      {
        "heading": "Smart App Uninstaller",
        "anchor": "guide-maintenance-smart-app-uninstaller",
        "body": "Open Commands > Uninstall Application… (or right-click an .app bundle) to inspect bundle identifiers, Application Support, Preferences, Caches, Containers, LaunchAgents/Daemons, and .pkg receipts before cleanup.",
        "bullets": [
          "Checks for running app processes and enforces system/SIP protection automatically.",
          "Removes only the items you keep checked and routes deletions safely through WS Commander's Trash queue."
        ],
        "code": null,
        "codeLanguage": null
      },
      {
        "heading": "Safe Cleaner & Project Purge",
        "anchor": "guide-maintenance-safe-cleaner-project-purge",
        "body": "Open Commands > Safe Cleaner & Project Purge… to reclaim space across safe developer/system caches, old installers, and marker-verified project build directories (node_modules, .build, DerivedData, target, dist, .venv, Pods).",
        "bullets": [
          "Every purgeable build folder requires verified project markers (such as package.json or Package.swift) before selection.",
          "Protect paths permanently with the persistent JSON whitelist; all deletions go through Trash with live operation tracking."
        ],
        "code": null,
        "codeLanguage": null
      }
    ],
    "plainText": "Smart App Uninstaller\nOpen Commands > Uninstall Application… (or right-click an .app bundle) to inspect bundle identifiers, Application Support, Preferences, Caches, Containers, LaunchAgents/Daemons, and .pkg receipts before cleanup.\n- Checks for running app processes and enforces system/SIP protection automatically.\n- Removes only the items you keep checked and routes deletions safely through WS Commander's Trash queue.\n\nSafe Cleaner & Project Purge\nOpen Commands > Safe Cleaner & Project Purge… to reclaim space across safe developer/system caches, old installers, and marker-verified project build directories (node_modules, .build, DerivedData, target, dist, .venv, Pods).\n- Every purgeable build folder requires verified project markers (such as package.json or Package.swift) before selection.\n- Protect paths permanently with the persistent JSON whitelist; all deletions go through Trash with live operation tracking.",
    "markdown": "### Smart App Uninstaller & Safe Cleaner\n\nReviewable macOS app leftover cleanup and cache/build artifact Trash purge\n\n#### Smart App Uninstaller\n\nOpen Commands > Uninstall Application… (or right-click an .app bundle) to inspect bundle identifiers, Application Support, Preferences, Caches, Containers, LaunchAgents/Daemons, and .pkg receipts before cleanup.\n\n- Checks for running app processes and enforces system/SIP protection automatically.\n- Removes only the items you keep checked and routes deletions safely through WS Commander's Trash queue.\n\n#### Safe Cleaner & Project Purge\n\nOpen Commands > Safe Cleaner & Project Purge… to reclaim space across safe developer/system caches, old installers, and marker-verified project build directories (node_modules, .build, DerivedData, target, dist, .venv, Pods).\n\n- Every purgeable build folder requires verified project markers (such as package.json or Package.swift) before selection.\n- Protect paths permanently with the persistent JSON whitelist; all deletions go through Trash with live operation tracking."
  },
  {
    "id": "automation-mcp",
    "slug": "automation-mcp",
    "helpTopicID": "automationMcp",
    "order": 8,
    "category": "Automation",
    "title": "CLI (wsc), Local MCP Server & Agent Guard",
    "subtitle": "30-tool owner-only 0600 Unix socket automation for Claude Code, Codex & scripts",
    "symbolName": "terminal",
    "keywords": [
      "wsc",
      "cli",
      "mcp",
      "wsc mcp",
      "wsc guard",
      "api.sock",
      "automation",
      "claude code",
      "claude desktop",
      "codex",
      "unix socket",
      "security",
      "audit log"
    ],
    "summary": "Use the embedded wsc command-line launcher, connect AI agents to the 30-tool local MCP server over an owner-only Unix socket, and install wsc guard rules for Claude Code and Codex.",
    "anchor": "guide-automation-mcp",
    "url": "https://wscommander.com/docs#guide-automation-mcp",
    "markdownUrl": "https://wscommander.com/docs.md",
    "sections": [
      {
        "heading": "wsc Launcher & Built-In MCP Server",
        "anchor": "guide-automation-mcp-wsc-launcher-built-in-mcp-server",
        "body": "WS Commander ships an embedded POSIX CLI (`wsc`) and a 30-tool Model Context Protocol server (`wsc mcp`) communicating strictly over owner-only Unix domain socket ~/Library/Application Support/Wscommander/ipc/api.sock (0600 inside 0700 dir; zero TCP listeners).",
        "bullets": [
          "All three automation permission switches in Settings > Automation default to OFF.",
          "Even with mutations enabled, protected root paths, remote mutations, shell escapes, and unattended destructive operations stay blocked or require confirmation sheets."
        ],
        "code": "ln -sf \"/Applications/WS Commander.app/Contents/Resources/bin/wsc\" /usr/local/bin/wsc\nclaude mcp add --transport stdio --scope user ws-commander -- \\\n  \"/Applications/WS Commander.app/Contents/Resources/bin/wsc\" mcp",
        "codeLanguage": "bash"
      },
      {
        "heading": "Agent Guard Rules (wsc guard)",
        "anchor": "guide-automation-mcp-agent-guard-rules-wsc-guard",
        "body": "Install deterministic pre-tool rules so AI coding assistants route deletions, copies, moves, archive operations, and bulk transfers through WS Commander's MCP tools instead of raw shell `rm`, `mv`, or `rsync`.",
        "bullets": [],
        "code": "wsc guard install claude-code --dry-run\nwsc guard install codex --dry-run",
        "codeLanguage": "bash"
      }
    ],
    "plainText": "wsc Launcher & Built-In MCP Server\nWS Commander ships an embedded POSIX CLI (`wsc`) and a 30-tool Model Context Protocol server (`wsc mcp`) communicating strictly over owner-only Unix domain socket ~/Library/Application Support/Wscommander/ipc/api.sock (0600 inside 0700 dir; zero TCP listeners).\n- All three automation permission switches in Settings > Automation default to OFF.\n- Even with mutations enabled, protected root paths, remote mutations, shell escapes, and unattended destructive operations stay blocked or require confirmation sheets.\nln -sf \"/Applications/WS Commander.app/Contents/Resources/bin/wsc\" /usr/local/bin/wsc\nclaude mcp add --transport stdio --scope user ws-commander -- \\\n  \"/Applications/WS Commander.app/Contents/Resources/bin/wsc\" mcp\n\nAgent Guard Rules (wsc guard)\nInstall deterministic pre-tool rules so AI coding assistants route deletions, copies, moves, archive operations, and bulk transfers through WS Commander's MCP tools instead of raw shell `rm`, `mv`, or `rsync`.\nwsc guard install claude-code --dry-run\nwsc guard install codex --dry-run",
    "markdown": "### CLI (wsc), Local MCP Server & Agent Guard\n\n30-tool owner-only 0600 Unix socket automation for Claude Code, Codex & scripts\n\n#### wsc Launcher & Built-In MCP Server\n\nWS Commander ships an embedded POSIX CLI (`wsc`) and a 30-tool Model Context Protocol server (`wsc mcp`) communicating strictly over owner-only Unix domain socket ~/Library/Application Support/Wscommander/ipc/api.sock (0600 inside 0700 dir; zero TCP listeners).\n\n- All three automation permission switches in Settings > Automation default to OFF.\n- Even with mutations enabled, protected root paths, remote mutations, shell escapes, and unattended destructive operations stay blocked or require confirmation sheets.\n\n```bash\nln -sf \"/Applications/WS Commander.app/Contents/Resources/bin/wsc\" /usr/local/bin/wsc\nclaude mcp add --transport stdio --scope user ws-commander -- \\\n  \"/Applications/WS Commander.app/Contents/Resources/bin/wsc\" mcp\n```\n\n#### Agent Guard Rules (wsc guard)\n\nInstall deterministic pre-tool rules so AI coding assistants route deletions, copies, moves, archive operations, and bulk transfers through WS Commander's MCP tools instead of raw shell `rm`, `mv`, or `rsync`.\n\n```bash\nwsc guard install claude-code --dry-run\nwsc guard install codex --dry-run\n```"
  },
  {
    "id": "keyboard-shortcuts",
    "slug": "keyboard-shortcuts",
    "helpTopicID": "keyboardShortcuts",
    "order": 9,
    "category": "Reference",
    "title": "Keyboard Shortcuts Reference",
    "subtitle": "Live active bindings reflecting your chosen preset and custom overrides",
    "symbolName": "keyboard",
    "keywords": [
      "shortcuts",
      "keyboard",
      "hotkeys",
      "keybindings",
      "total commander",
      "macos standard",
      "f1",
      "f2",
      "f3",
      "f4",
      "f5",
      "f6",
      "f7",
      "f8",
      "f9",
      "f10",
      "preset",
      "custom"
    ],
    "summary": "Choose the Total Commander or macOS Standard shortcut preset, record custom shortcuts with conflict detection, and see your active bindings in the in-app Help window.",
    "anchor": "guide-keyboard-shortcuts",
    "url": "https://wscommander.com/docs#guide-keyboard-shortcuts",
    "markdownUrl": "https://wscommander.com/docs.md",
    "sections": [
      {
        "heading": "Presets & Customization",
        "anchor": "guide-keyboard-shortcuts-presets-customization",
        "body": "WS Commander supports both Total Commander and macOS Standard presets under Settings > Keyboard, with per-command shortcut recording and automatic conflict detection. The table below shows your currently active shortcuts.",
        "bullets": [
          "Hardware F1–F12 switching can be automated per-app under Settings > Keyboard.",
          "Type in the Search field above to filter commands and shortcuts live."
        ],
        "code": null,
        "codeLanguage": null
      }
    ],
    "plainText": "Presets & Customization\nWS Commander supports both Total Commander and macOS Standard presets under Settings > Keyboard, with per-command shortcut recording and automatic conflict detection. The table below shows your currently active shortcuts.\n- Hardware F1–F12 switching can be automated per-app under Settings > Keyboard.\n- Type in the Search field above to filter commands and shortcuts live.",
    "markdown": "### Keyboard Shortcuts Reference\n\nLive active bindings reflecting your chosen preset and custom overrides\n\n#### Presets & Customization\n\nWS Commander supports both Total Commander and macOS Standard presets under Settings > Keyboard, with per-command shortcut recording and automatic conflict detection. The table below shows your currently active shortcuts.\n\n- Hardware F1–F12 switching can be automated per-app under Settings > Keyboard.\n- Type in the Search field above to filter commands and shortcuts live."
  },
  {
    "id": "troubleshooting",
    "slug": "troubleshooting",
    "helpTopicID": "troubleshooting",
    "order": 10,
    "category": "Reference",
    "title": "Troubleshooting & Reporting Issues",
    "subtitle": "Diagnostic logs, settings reset, update verification & GitHub feedback",
    "symbolName": "lifepreserver",
    "keywords": [
      "troubleshooting",
      "bug",
      "issue",
      "github",
      "logs",
      "reset",
      "permission",
      "update failed",
      "codesign",
      "support",
      "diagnostics",
      "license",
      "mit",
      "trademark",
      "logo",
      "brand"
    ],
    "summary": "Resolve permission, update, and network discovery problems, find the logging and reset options, report bugs on GitHub, and read the license and trademark terms.",
    "anchor": "guide-troubleshooting",
    "url": "https://wscommander.com/docs#guide-troubleshooting",
    "markdownUrl": "https://wscommander.com/docs.md",
    "sections": [
      {
        "heading": "Common Checks",
        "anchor": "guide-troubleshooting-common-checks",
        "body": "Most permission, update, or network discovery hiccups resolve quickly by verifying macOS Full Disk Access, checking the active Update channel, or inspecting application logs.",
        "bullets": [
          "Permission errors on ~/Library or external volumes: grant Full Disk Access in System Settings and click Re-check Status in Welcome & Setup….",
          "Logging & resets: adjust log verbosity or reset settings cleanly in Settings > Advanced.",
          "Note on older betas (<= 1.0.14): auto-updater signature verification was fixed in v1.0.15; update older builds once manually from GitHub Releases so subsequent updates work via Check for Updates…."
        ],
        "code": null,
        "codeLanguage": null
      },
      {
        "heading": "Reporting Bugs on GitHub",
        "anchor": "guide-troubleshooting-reporting-bugs-on-github",
        "body": "Found a regression or want to suggest an improvement? Open a bug report or feature request on GitHub with your WS Commander version, macOS version, and reproduction steps (redacting any private paths or credentials).",
        "bullets": [],
        "code": null,
        "codeLanguage": null
      },
      {
        "heading": "License & Trademarks",
        "anchor": "guide-troubleshooting-license-trademarks",
        "body": "The WS Commander source code is open source under the MIT License. The WS Commander name, the WS monogram and WS Agency logos, and all app icons are reserved by WEB solutions Ltd (WS Agency) and are not covered by that license. Forks and redistributions of modified versions must use a different product name and replace the logos and app icons unless written permission is granted. See TRADEMARK.md in the GitHub repository for the full policy.",
        "bullets": [],
        "code": null,
        "codeLanguage": null
      }
    ],
    "plainText": "Common Checks\nMost permission, update, or network discovery hiccups resolve quickly by verifying macOS Full Disk Access, checking the active Update channel, or inspecting application logs.\n- Permission errors on ~/Library or external volumes: grant Full Disk Access in System Settings and click Re-check Status in Welcome & Setup….\n- Logging & resets: adjust log verbosity or reset settings cleanly in Settings > Advanced.\n- Note on older betas (<= 1.0.14): auto-updater signature verification was fixed in v1.0.15; update older builds once manually from GitHub Releases so subsequent updates work via Check for Updates….\n\nReporting Bugs on GitHub\nFound a regression or want to suggest an improvement? Open a bug report or feature request on GitHub with your WS Commander version, macOS version, and reproduction steps (redacting any private paths or credentials).\n\nLicense & Trademarks\nThe WS Commander source code is open source under the MIT License. The WS Commander name, the WS monogram and WS Agency logos, and all app icons are reserved by WEB solutions Ltd (WS Agency) and are not covered by that license. Forks and redistributions of modified versions must use a different product name and replace the logos and app icons unless written permission is granted. See TRADEMARK.md in the GitHub repository for the full policy.",
    "markdown": "### Troubleshooting & Reporting Issues\n\nDiagnostic logs, settings reset, update verification & GitHub feedback\n\n#### Common Checks\n\nMost permission, update, or network discovery hiccups resolve quickly by verifying macOS Full Disk Access, checking the active Update channel, or inspecting application logs.\n\n- Permission errors on ~/Library or external volumes: grant Full Disk Access in System Settings and click Re-check Status in Welcome & Setup….\n- Logging & resets: adjust log verbosity or reset settings cleanly in Settings > Advanced.\n- Note on older betas (<= 1.0.14): auto-updater signature verification was fixed in v1.0.15; update older builds once manually from GitHub Releases so subsequent updates work via Check for Updates….\n\n#### Reporting Bugs on GitHub\n\nFound a regression or want to suggest an improvement? Open a bug report or feature request on GitHub with your WS Commander version, macOS version, and reproduction steps (redacting any private paths or credentials).\n\n#### License & Trademarks\n\nThe WS Commander source code is open source under the MIT License. The WS Commander name, the WS monogram and WS Agency logos, and all app icons are reserved by WEB solutions Ltd (WS Agency) and are not covered by that license. Forks and redistributions of modified versions must use a different product name and replace the logos and app icons unless written permission is granted. See TRADEMARK.md in the GitHub repository for the full policy."
  }
];

/** GUIDE_TOPICS in the article shape served by the Worker (see DOC_ARTICLES in worker/data.ts). */
export const GUIDE_DOC_ARTICLES: GuideDocArticle[] = GUIDE_TOPICS.map((topic) => ({
  slug: topic.slug,
  title: topic.title,
  url: topic.url,
  markdownUrl: topic.markdownUrl,
  summary: topic.summary,
  tags: topic.keywords,
  body: topic.plainText,
}));
