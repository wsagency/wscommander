// GENERATED FILE — DO NOT EDIT DIRECTLY. Edit docs/guide/*.md and run node Scripts/sync-docs.mjs
//
// User-guide topics shared by wscommander.com/docs (src/layouts/DocsLayout.astro and
// src/pages/docs/[slug].astro) and the Cloudflare Worker (worker/data.ts: /api/v1/docs, /api/mcp,
// /ask; worker/index.ts: Markdown content negotiation). The same source generates the in-app Help
// catalog (Sources/WscommanderCore/HelpCatalog.swift).

export type DiataxisKind = 'tutorials' | 'how-to' | 'reference' | 'explanation';

export interface DiataxisMeta {
  id: DiataxisKind;
  /** Sidebar group title. */
  label: string;
  description: string;
}

export interface GuideCallout {
  kind: 'note' | 'tip' | 'warning';
  text: string;
  html: string;
}

/** Text fields are plain text; the `*Html` twins are escaped HTML with <code> and <strong> marks. */
export interface GuideSection {
  heading: string;
  /** Element id of this section on its topic page: /docs/{slug}#{anchor}. */
  anchor: string;
  body: string;
  bodyHtml: string;
  bullets: string[];
  bulletsHtml: string[];
  callouts: GuideCallout[];
  code: string | null;
  codeLanguage: string | null;
}

export interface GuideTopic {
  /** HelpTopicID raw value in the macOS app. */
  id: string;
  /** Slug for /docs/{slug}, /docs/{slug}.md, and GET /api/v1/docs/{slug}. */
  slug: string;
  /** HelpTopicID Swift case name. */
  helpTopicID: string;
  order: number;
  diataxis: DiataxisKind;
  category: string;
  title: string;
  subtitle: string;
  symbolName: string;
  keywords: string[];
  summary: string;
  /** Element id of this topic's card on https://wscommander.com/docs. */
  anchor: string;
  /** Site-relative path of the topic page. */
  path: string;
  url: string;
  markdownUrl: string;
  /** GitHub edit page of the topic's source file. */
  editUrl: string;
  sections: GuideSection[];
  /** All sections as plain text, for search and excerpts. */
  plainText: string;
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

export const DIATAXIS_META: DiataxisMeta[] = [
  {
    "id": "tutorials",
    "label": "Tutorials",
    "description": "Learn WS Commander step by step, starting from the first launch."
  },
  {
    "id": "how-to",
    "label": "How-To Guides",
    "description": "Finish a specific task: navigate, transfer, search, connect, and clean up."
  },
  {
    "id": "reference",
    "label": "Reference",
    "description": "Look up shortcuts, CLI commands, REST endpoints, and MCP tools."
  },
  {
    "id": "explanation",
    "label": "Explanation",
    "description": "Understand how WS Commander behaves and how to resolve problems."
  }
];

export const GUIDE_TOPICS: GuideTopic[] = [
  {
    "id": "getting-started",
    "slug": "getting-started",
    "helpTopicID": "gettingStarted",
    "order": 1,
    "diataxis": "tutorials",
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
    "path": "/docs/getting-started",
    "url": "https://wscommander.com/docs/getting-started",
    "markdownUrl": "https://wscommander.com/docs/getting-started.md",
    "editUrl": "https://github.com/wsagency/wscommander/edit/main/docs/guide/getting-started.md",
    "sections": [
      {
        "heading": "Work in two panes",
        "anchor": "work-in-two-panes",
        "body": "WS Commander shows two independent panes side by side. Each pane has its own tabs, path bar, history, and view mode, and the layout is restored the next time you open the app. Press Tab to switch between the panes and Cmd+U to swap their locations.",
        "bodyHtml": "WS Commander shows two independent panes side by side. Each pane has its own tabs, path bar, history, and view mode, and the layout is restored the next time you open the app. Press Tab to switch between the panes and Cmd+U to swap their locations.",
        "bullets": [
          "Press Cmd+T to open a tab in the active pane, Option+Cmd+Left or Option+Cmd+Right to switch tabs, and Option+Cmd+W to close a tab.",
          "Press Cmd+K or Shift+Cmd+P to open the Command Palette and run any menu or navigation command by name.",
          "Press Option+Cmd+1 (Full), Option+Cmd+2 (Brief), or Option+Cmd+3 (Thumbnails) to change the view mode of the active tab."
        ],
        "bulletsHtml": [
          "Press Cmd+T to open a tab in the active pane, Option+Cmd+Left or Option+Cmd+Right to switch tabs, and Option+Cmd+W to close a tab.",
          "Press Cmd+K or Shift+Cmd+P to open the <strong>Command Palette</strong> and run any menu or navigation command by name.",
          "Press Option+Cmd+1 (<strong>Full</strong>), Option+Cmd+2 (<strong>Brief</strong>), or Option+Cmd+3 (<strong>Thumbnails</strong>) to change the view mode of the active tab."
        ],
        "callouts": [],
        "code": null,
        "codeLanguage": null
      },
      {
        "heading": "Grant Full Disk Access and set up function keys",
        "anchor": "grant-full-disk-access-and-set-up-function-keys",
        "body": "macOS asks for permission the first time you open a standard folder such as Documents or Downloads. Grant Full Disk Access so that Find Files, folder sizing with Space, Branch View, Smart App Uninstaller, and Safe Cleaner can read protected ~/Library and backup paths without repeated prompts.",
        "bodyHtml": "macOS asks for permission the first time you open a standard folder such as Documents or Downloads. Grant Full Disk Access so that Find Files, folder sizing with Space, Branch View, Smart App Uninstaller, and Safe Cleaner can read protected <code>~/Library</code> and backup paths without repeated prompts.",
        "bullets": [
          "Choose WS Commander > Welcome & Setup… at any time to check Full Disk Access and open System Settings at the right page.",
          "If a local folder shows a macOS permission error, click Grant Full Disk Access… in the status bar.",
          "Turn on Settings > Keyboard > Use F1–F12 as standard function keys while active to switch the hardware function keys automatically whenever WS Commander is in front."
        ],
        "bulletsHtml": [
          "Choose <strong>WS Commander &gt; Welcome &amp; Setup…</strong> at any time to check Full Disk Access and open System Settings at the right page.",
          "If a local folder shows a macOS permission error, click <strong>Grant Full Disk Access…</strong> in the status bar.",
          "Turn on <strong>Settings &gt; Keyboard &gt; Use F1–F12 as standard function keys while active</strong> to switch the hardware function keys automatically whenever WS Commander is in front."
        ],
        "callouts": [
          {
            "kind": "tip",
            "text": "If you leave that setting off, hold Fn while you press a function key such as F5.",
            "html": "If you leave that setting off, hold Fn while you press a function key such as F5."
          }
        ],
        "code": null,
        "codeLanguage": null
      },
      {
        "heading": "Choose a theme, a Dock icon, and an update schedule",
        "anchor": "choose-a-theme-a-dock-icon-and-an-update-schedule",
        "body": "Open Settings > Theme to set the panel font and the chrome font separately and to choose one of 8 built-in themes, including Liquid Glass Light, Liquid Glass Dark, Commander Classic, Nord, Dracula, and Solarized Light. You can also build a custom preset with a live preview.",
        "bodyHtml": "Open <strong>Settings &gt; Theme</strong> to set the panel font and the chrome font separately and to choose one of 8 built-in themes, including Liquid Glass Light, Liquid Glass Dark, Commander Classic, Nord, Dracula, and Solarized Light. You can also build a custom preset with a live preview.",
        "bullets": [
          "Choose a Dock icon finish: Brushed Metal, Glass Auto, Glass White, Glass Dark, Glass Red, or Glass Blue.",
          "Choose WS Commander > Check for Updates…, or turn on the daily check in Settings > General. Updates are Developer ID signed and checked against their SHA-256 checksum before they are installed."
        ],
        "bulletsHtml": [
          "Choose a Dock icon finish: Brushed Metal, Glass Auto, Glass White, Glass Dark, Glass Red, or Glass Blue.",
          "Choose <strong>WS Commander &gt; Check for Updates…</strong>, or turn on the daily check in <strong>Settings &gt; General</strong>. Updates are Developer ID signed and checked against their SHA-256 checksum before they are installed."
        ],
        "callouts": [],
        "code": null,
        "codeLanguage": null
      }
    ],
    "plainText": "Work in two panes\nWS Commander shows two independent panes side by side. Each pane has its own tabs, path bar, history, and view mode, and the layout is restored the next time you open the app. Press Tab to switch between the panes and Cmd+U to swap their locations.\n- Press Cmd+T to open a tab in the active pane, Option+Cmd+Left or Option+Cmd+Right to switch tabs, and Option+Cmd+W to close a tab.\n- Press Cmd+K or Shift+Cmd+P to open the Command Palette and run any menu or navigation command by name.\n- Press Option+Cmd+1 (Full), Option+Cmd+2 (Brief), or Option+Cmd+3 (Thumbnails) to change the view mode of the active tab.\n\nGrant Full Disk Access and set up function keys\nmacOS asks for permission the first time you open a standard folder such as Documents or Downloads. Grant Full Disk Access so that Find Files, folder sizing with Space, Branch View, Smart App Uninstaller, and Safe Cleaner can read protected ~/Library and backup paths without repeated prompts.\n- Choose WS Commander > Welcome & Setup… at any time to check Full Disk Access and open System Settings at the right page.\n- If a local folder shows a macOS permission error, click Grant Full Disk Access… in the status bar.\n- Turn on Settings > Keyboard > Use F1–F12 as standard function keys while active to switch the hardware function keys automatically whenever WS Commander is in front.\nTip: If you leave that setting off, hold Fn while you press a function key such as F5.\n\nChoose a theme, a Dock icon, and an update schedule\nOpen Settings > Theme to set the panel font and the chrome font separately and to choose one of 8 built-in themes, including Liquid Glass Light, Liquid Glass Dark, Commander Classic, Nord, Dracula, and Solarized Light. You can also build a custom preset with a live preview.\n- Choose a Dock icon finish: Brushed Metal, Glass Auto, Glass White, Glass Dark, Glass Red, or Glass Blue.\n- Choose WS Commander > Check for Updates…, or turn on the daily check in Settings > General. Updates are Developer ID signed and checked against their SHA-256 checksum before they are installed."
  },
  {
    "id": "navigation-selection",
    "slug": "navigation-selection",
    "helpTopicID": "navigationSelection",
    "order": 2,
    "diataxis": "how-to",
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
    "path": "/docs/navigation-selection",
    "url": "https://wscommander.com/docs/navigation-selection",
    "markdownUrl": "https://wscommander.com/docs/navigation-selection.md",
    "editUrl": "https://github.com/wsagency/wscommander/edit/main/docs/guide/navigation-selection.md",
    "sections": [
      {
        "heading": "Switch locations and volumes",
        "anchor": "switch-locations-and-volumes",
        "body": "The location bar and its pop-up menu group locations into Current, Volumes, Network (active mounts and recently used hosts), and Recent. Network locations show a compact base · host badge, and a tooltip with the protocol and server URL appears when you hover over one.",
        "bodyHtml": "The location bar and its pop-up menu group locations into <strong>Current</strong>, <strong>Volumes</strong>, <strong>Network</strong> (active mounts and recently used hosts), and <strong>Recent</strong>. Network locations show a compact <code>base · host</code> badge, and a tooltip with the protocol and server URL appears when you hover over one.",
        "bullets": [
          "Press Option+F1 (left pane) or Option+F2 (right pane) to open the volume switcher, then type to filter by folder name or host.",
          "Press Ctrl+D to open the Directory Hotlist, Ctrl+F8 to show or hide the Directory Tree sidebar, or Option+F10 to open the tree chooser.",
          "Type in a pane to start Quick Search or a filter, or press Ctrl+L to move to the command line at the bottom of the window."
        ],
        "bulletsHtml": [
          "Press Option+F1 (left pane) or Option+F2 (right pane) to open the volume switcher, then type to filter by folder name or host.",
          "Press Ctrl+D to open the <strong>Directory Hotlist</strong>, Ctrl+F8 to show or hide the <strong>Directory Tree</strong> sidebar, or Option+F10 to open the tree chooser.",
          "Type in a pane to start Quick Search or a filter, or press Ctrl+L to move to the command line at the bottom of the window."
        ],
        "callouts": [],
        "code": null,
        "codeLanguage": null
      },
      {
        "heading": "Mark files and select by dragging",
        "anchor": "mark-files-and-select-by-dragging",
        "body": "Marked files stay marked while you move the cursor with the arrow keys. Press Insert to mark one row, or drag a selection rectangle starting from an empty row, a secondary column, the .. row, or the 14 pt gutter at the left edge.",
        "bodyHtml": "Marked files stay marked while you move the cursor with the arrow keys. Press Insert to mark one row, or drag a selection rectangle starting from an empty row, a secondary column, the <code>..</code> row, or the 14 pt gutter at the left edge.",
        "bullets": [
          "Hold Cmd, Shift, or Space while you drag to toggle or paint the selection without starting a file drag.",
          "Press Cmd+= or Keypad + to select a group by wildcard, and Cmd+- or Keypad - to unselect a group.",
          "Press Keypad * to invert the selection, and Shift+Cmd+A to deselect all."
        ],
        "bulletsHtml": [
          "Hold Cmd, Shift, or Space while you drag to toggle or paint the selection without starting a file drag.",
          "Press Cmd+= or Keypad + to select a group by wildcard, and Cmd+- or Keypad - to unselect a group.",
          "Press Keypad * to invert the selection, and Shift+Cmd+A to deselect all."
        ],
        "callouts": [],
        "code": null,
        "codeLanguage": null
      },
      {
        "heading": "Size folders and open Branch View or Quick View",
        "anchor": "size-folders-and-open-branch-view-or-quick-view",
        "body": "Select local folders, with or without files, and press Space to calculate their total sizes in parallel. A progress spinner and the bytes counted so far appear in the Size column and in the status bar.",
        "bodyHtml": "Select local folders, with or without files, and press Space to calculate their total sizes in parallel. A progress spinner and the bytes counted so far appear in the <strong>Size</strong> column and in the status bar.",
        "bullets": [
          "Press Esc to cancel a size calculation. A folder reload caused by file-system changes does not interrupt a running calculation.",
          "Press Space on a single file to open or close Quick Look.",
          "Press Option+Cmd+B to open Branch View, a flat list of every file under the current folder, or Option+Shift+Cmd+B to open it for the selected folders only.",
          "Press Option+Cmd+Q to open the Quick View pane, which previews the file under the cursor in place of the inactive pane."
        ],
        "bulletsHtml": [
          "Press Esc to cancel a size calculation. A folder reload caused by file-system changes does not interrupt a running calculation.",
          "Press Space on a single file to open or close Quick Look.",
          "Press Option+Cmd+B to open Branch View, a flat list of every file under the current folder, or Option+Shift+Cmd+B to open it for the selected folders only.",
          "Press Option+Cmd+Q to open the Quick View pane, which previews the file under the cursor in place of the inactive pane."
        ],
        "callouts": [],
        "code": null,
        "codeLanguage": null
      }
    ],
    "plainText": "Switch locations and volumes\nThe location bar and its pop-up menu group locations into Current, Volumes, Network (active mounts and recently used hosts), and Recent. Network locations show a compact base · host badge, and a tooltip with the protocol and server URL appears when you hover over one.\n- Press Option+F1 (left pane) or Option+F2 (right pane) to open the volume switcher, then type to filter by folder name or host.\n- Press Ctrl+D to open the Directory Hotlist, Ctrl+F8 to show or hide the Directory Tree sidebar, or Option+F10 to open the tree chooser.\n- Type in a pane to start Quick Search or a filter, or press Ctrl+L to move to the command line at the bottom of the window.\n\nMark files and select by dragging\nMarked files stay marked while you move the cursor with the arrow keys. Press Insert to mark one row, or drag a selection rectangle starting from an empty row, a secondary column, the .. row, or the 14 pt gutter at the left edge.\n- Hold Cmd, Shift, or Space while you drag to toggle or paint the selection without starting a file drag.\n- Press Cmd+= or Keypad + to select a group by wildcard, and Cmd+- or Keypad - to unselect a group.\n- Press Keypad * to invert the selection, and Shift+Cmd+A to deselect all.\n\nSize folders and open Branch View or Quick View\nSelect local folders, with or without files, and press Space to calculate their total sizes in parallel. A progress spinner and the bytes counted so far appear in the Size column and in the status bar.\n- Press Esc to cancel a size calculation. A folder reload caused by file-system changes does not interrupt a running calculation.\n- Press Space on a single file to open or close Quick Look.\n- Press Option+Cmd+B to open Branch View, a flat list of every file under the current folder, or Option+Shift+Cmd+B to open it for the selected folders only.\n- Press Option+Cmd+Q to open the Quick View pane, which previews the file under the cursor in place of the inactive pane."
  },
  {
    "id": "viewer-editor",
    "slug": "viewer-editor",
    "helpTopicID": "viewerEditor",
    "order": 3,
    "diataxis": "how-to",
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
    "path": "/docs/viewer-editor",
    "url": "https://wscommander.com/docs/viewer-editor",
    "markdownUrl": "https://wscommander.com/docs/viewer-editor.md",
    "editUrl": "https://github.com/wsagency/wscommander/edit/main/docs/guide/viewer-editor.md",
    "sections": [
      {
        "heading": "Inspect a file in Lister",
        "anchor": "inspect-a-file-in-lister",
        "body": "Select a file and press F3 to open it in Lister, the read-only viewer. Lister pages through large text files, binary data, images, Quick Look previews, HTML, and Markdown without loading the whole file, and it searches with Boyer–Moore–Horspool at several gigabytes per second.",
        "bodyHtml": "Select a file and press F3 to open it in Lister, the read-only viewer. Lister pages through large text files, binary data, images, Quick Look previews, HTML, and Markdown without loading the whole file, and it searches with Boyer–Moore–Horspool at several gigabytes per second.",
        "bullets": [
          "Press 1 through 5 to switch between Text, Hex, Image, Preview, and Web modes. Markdown files also offer a formatted Markdown mode.",
          "Press W to turn word wrap on or off, and N or P to open the next or previous file in the folder.",
          "Press Cmd+F or F7 to find text, Cmd+G or F3 to find the next match, and Cmd+L to go to a line number or a 0x hexadecimal byte offset.",
          "Use the SHA-256 compute and validate actions to check the integrity of the file you are viewing."
        ],
        "bulletsHtml": [
          "Press 1 through 5 to switch between <strong>Text</strong>, <strong>Hex</strong>, <strong>Image</strong>, <strong>Preview</strong>, and <strong>Web</strong> modes. Markdown files also offer a formatted <strong>Markdown</strong> mode.",
          "Press W to turn word wrap on or off, and N or P to open the next or previous file in the folder.",
          "Press Cmd+F or F7 to find text, Cmd+G or F3 to find the next match, and Cmd+L to go to a line number or a <code>0x</code> hexadecimal byte offset.",
          "Use the SHA-256 compute and validate actions to check the integrity of the file you are viewing."
        ],
        "callouts": [],
        "code": null,
        "codeLanguage": null
      },
      {
        "heading": "Edit a file",
        "anchor": "edit-a-file",
        "body": "Select a local file and press F4 to edit it, or press Shift+F4 to create a text file and open it. The editor detects the text encoding and the line endings, and it can show a live Markdown preview next to the text.",
        "bodyHtml": "Select a local file and press F4 to edit it, or press Shift+F4 to create a text file and open it. The editor detects the text encoding and the line endings, and it can show a live Markdown preview next to the text.",
        "bullets": [
          "When you save, the editor writes to a temporary file next to the original, copies the POSIX permissions, ACLs, extended attributes, Finder tags, and creation date, and then replaces the original in one atomic step.",
          "For hard-linked files and files with restricted metadata, the editor rewrites the file through a temporary backup, so a failed save leaves the original intact.",
          "To use another app, or a different app for each file extension, open Settings > Viewer, Editor & Terminal."
        ],
        "bulletsHtml": [
          "When you save, the editor writes to a temporary file next to the original, copies the POSIX permissions, ACLs, extended attributes, Finder tags, and creation date, and then replaces the original in one atomic step.",
          "For hard-linked files and files with restricted metadata, the editor rewrites the file through a temporary backup, so a failed save leaves the original intact.",
          "To use another app, or a different app for each file extension, open <strong>Settings &gt; Viewer, Editor &amp; Terminal</strong>."
        ],
        "callouts": [],
        "code": null,
        "codeLanguage": null
      }
    ],
    "plainText": "Inspect a file in Lister\nSelect a file and press F3 to open it in Lister, the read-only viewer. Lister pages through large text files, binary data, images, Quick Look previews, HTML, and Markdown without loading the whole file, and it searches with Boyer–Moore–Horspool at several gigabytes per second.\n- Press 1 through 5 to switch between Text, Hex, Image, Preview, and Web modes. Markdown files also offer a formatted Markdown mode.\n- Press W to turn word wrap on or off, and N or P to open the next or previous file in the folder.\n- Press Cmd+F or F7 to find text, Cmd+G or F3 to find the next match, and Cmd+L to go to a line number or a 0x hexadecimal byte offset.\n- Use the SHA-256 compute and validate actions to check the integrity of the file you are viewing.\n\nEdit a file\nSelect a local file and press F4 to edit it, or press Shift+F4 to create a text file and open it. The editor detects the text encoding and the line endings, and it can show a live Markdown preview next to the text.\n- When you save, the editor writes to a temporary file next to the original, copies the POSIX permissions, ACLs, extended attributes, Finder tags, and creation date, and then replaces the original in one atomic step.\n- For hard-linked files and files with restricted metadata, the editor rewrites the file through a temporary backup, so a failed save leaves the original intact.\n- To use another app, or a different app for each file extension, open Settings > Viewer, Editor & Terminal."
  },
  {
    "id": "transfers-queue",
    "slug": "transfers-queue",
    "helpTopicID": "transfersQueue",
    "order": 4,
    "diataxis": "how-to",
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
    "path": "/docs/transfers-queue",
    "url": "https://wscommander.com/docs/transfers-queue",
    "markdownUrl": "https://wscommander.com/docs/transfers-queue.md",
    "editUrl": "https://github.com/wsagency/wscommander/edit/main/docs/guide/transfers-queue.md",
    "sections": [
      {
        "heading": "Copy and move files",
        "anchor": "copy-and-move-files",
        "body": "Select files and press F5 to copy them or F6 to move them to the other pane. A destination sheet opens so that you can edit the target path first; for transfers between local panes you can turn the sheet off in Settings > Operations. Transfers start in the foreground and use APFS clonefile or COPYFILE_METADATA streaming.",
        "bodyHtml": "Select files and press F5 to copy them or F6 to move them to the other pane. A destination sheet opens so that you can edit the target path first; for transfers between local panes you can turn the sheet off in <strong>Settings &gt; Operations</strong>. Transfers start in the foreground and use APFS <code>clonefile</code> or <code>COPYFILE_METADATA</code> streaming.",
        "bullets": [
          "Press F2 (Queue) in the destination sheet or during a transfer to hand the operation to the background queue.",
          "Choose Window > Show/Hide Operations (Shift+Cmd+O) to watch throughput, open the destination of a completed transfer, or click Run Now to start a queued task that does not overlap a running one.",
          "Press F8 to move the selection to the Trash."
        ],
        "bulletsHtml": [
          "Press F2 (<strong>Queue</strong>) in the destination sheet or during a transfer to hand the operation to the background queue.",
          "Choose <strong>Window &gt; Show/Hide Operations</strong> (Shift+Cmd+O) to watch throughput, open the destination of a completed transfer, or click <strong>Run Now</strong> to start a queued task that does not overlap a running one.",
          "Press F8 to move the selection to the Trash."
        ],
        "callouts": [
          {
            "kind": "warning",
            "text": "Shift+F8 deletes the selection permanently after you confirm. Files deleted this way are not moved to the Trash.",
            "html": "Shift+F8 deletes the selection permanently after you confirm. Files deleted this way are not moved to the Trash."
          }
        ],
        "code": null,
        "codeLanguage": null
      },
      {
        "heading": "Copy from a Mac to a NAS with Direct Copy (SMB)",
        "anchor": "copy-from-a-mac-to-a-nas-with-direct-copy-smb",
        "body": "Direct Copy is an opt-in mode that copies from a source Mac straight to a NAS share over SSH, so the file data does not pass through the Mac you are working on.",
        "bodyHtml": "Direct Copy is an opt-in mode that copies from a source Mac straight to a NAS share over SSH, so the file data does not pass through the Mac you are working on.",
        "bullets": [
          "Before any data moves, Direct Copy checks that the source and destination mounts line up. During the transfer, it detects when a source or destination file is replaced.",
          "You can turn on SHA-256 read-back verification of the transferred files."
        ],
        "bulletsHtml": [
          "Before any data moves, Direct Copy checks that the source and destination mounts line up. During the transfer, it detects when a source or destination file is replaced.",
          "You can turn on SHA-256 read-back verification of the transferred files."
        ],
        "callouts": [],
        "code": null,
        "codeLanguage": null
      }
    ],
    "plainText": "Copy and move files\nSelect files and press F5 to copy them or F6 to move them to the other pane. A destination sheet opens so that you can edit the target path first; for transfers between local panes you can turn the sheet off in Settings > Operations. Transfers start in the foreground and use APFS clonefile or COPYFILE_METADATA streaming.\n- Press F2 (Queue) in the destination sheet or during a transfer to hand the operation to the background queue.\n- Choose Window > Show/Hide Operations (Shift+Cmd+O) to watch throughput, open the destination of a completed transfer, or click Run Now to start a queued task that does not overlap a running one.\n- Press F8 to move the selection to the Trash.\nWarning: Shift+F8 deletes the selection permanently after you confirm. Files deleted this way are not moved to the Trash.\n\nCopy from a Mac to a NAS with Direct Copy (SMB)\nDirect Copy is an opt-in mode that copies from a source Mac straight to a NAS share over SSH, so the file data does not pass through the Mac you are working on.\n- Before any data moves, Direct Copy checks that the source and destination mounts line up. During the transfer, it detects when a source or destination file is replaced.\n- You can turn on SHA-256 read-back verification of the transferred files."
  },
  {
    "id": "archives-network",
    "slug": "archives-network",
    "helpTopicID": "archivesNetwork",
    "order": 5,
    "diataxis": "how-to",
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
      "posix-rename",
      "remote sync",
      "saved sync profiles"
    ],
    "summary": "Browse and change ZIP and TAR archives like folders, pack and unpack with Option+F5 and Option+F9, and connect to SMB, AFP, NFS, WebDAV, SFTP, and FTP servers with Keychain-stored credentials.",
    "anchor": "guide-archives-network",
    "path": "/docs/archives-network",
    "url": "https://wscommander.com/docs/archives-network",
    "markdownUrl": "https://wscommander.com/docs/archives-network.md",
    "editUrl": "https://github.com/wsagency/wscommander/edit/main/docs/guide/archives-network.md",
    "sections": [
      {
        "heading": "Browse and change archives",
        "anchor": "browse-and-change-archives",
        "body": "Press Return on a supported archive to open it in the pane like a folder. WS Commander writes changes to ZIP and TAR-family archives in place, so you do not unpack them first.",
        "bodyHtml": "Press Return on a supported archive to open it in the pane like a folder. WS Commander writes changes to ZIP and TAR-family archives in place, so you do not unpack them first.",
        "bullets": [
          "Press Option+F5 to pack the selected local items into the other pane, and Option+F9 to unpack the selected archives.",
          "Find Files (Cmd+F) can search inside ZIP, TAR, TAR.GZ, and 7z archives, and reads up to 16 MiB of text per entry."
        ],
        "bulletsHtml": [
          "Press Option+F5 to pack the selected local items into the other pane, and Option+F9 to unpack the selected archives.",
          "Find Files (Cmd+F) can search inside ZIP, TAR, TAR.GZ, and 7z archives, and reads up to 16 MiB of text per entry."
        ],
        "callouts": [],
        "code": null,
        "codeLanguage": null
      },
      {
        "heading": "Connect to servers and network volumes",
        "anchor": "connect-to-servers-and-network-volumes",
        "body": "Choose File > Connect to Server… (Ctrl+K) to mount SMB, AFP, NFS, and WebDAV shares. To see active mounts and the servers found with Bonjour, choose Network Volumes… from the location menu of either pane.",
        "bodyHtml": "Choose <strong>File &gt; Connect to Server…</strong> (Ctrl+K) to mount SMB, AFP, NFS, and WebDAV shares. To see active mounts and the servers found with Bonjour, choose <strong>Network Volumes…</strong> from the location menu of either pane.",
        "bullets": [
          "Press Ctrl+F to open a one-time SFTP or FTP connection, or Ctrl+N to connect with a saved profile.",
          "Passwords are stored in the macOS Keychain, never in the workspace JSON file.",
          "SFTP transfers use the posix-rename@openssh.com extension and the server checksum extensions when the server offers them."
        ],
        "bulletsHtml": [
          "Press Ctrl+F to open a one-time SFTP or FTP connection, or Ctrl+N to connect with a saved profile.",
          "Passwords are stored in the macOS Keychain, never in the workspace JSON file.",
          "SFTP transfers use the <code>posix-rename@openssh.com</code> extension and the server checksum extensions when the server offers them."
        ],
        "callouts": [
          {
            "kind": "note",
            "text": "WS Commander warns you when an FTP server does not support MLST or MLSD, which it relies on to transfer files safely.",
            "html": "WS Commander warns you when an FTP server does not support <code>MLST</code> or <code>MLSD</code>, which it relies on to transfer files safely."
          }
        ],
        "code": null,
        "codeLanguage": null
      },
      {
        "heading": "Review a sync with a connected server",
        "anchor": "review-a-sync-with-a-connected-server",
        "body": "Open a local folder in one pane and a connected SFTP, FTP, or FTPS folder in the other. Choose Commands > Synchronize Directories…. Check the paths and choose Download to Mac or Upload to server. The arrow points to the destination.",
        "bodyHtml": "Open a local folder in one pane and a connected SFTP, FTP, or FTPS folder in the other. Choose <strong>Commands &gt; Synchronize Directories…</strong>. Check the paths and choose <strong>Download to Mac</strong> or <strong>Upload to server</strong>. The arrow points to the destination.",
        "bullets": [
          "Enter a Profile name and click Save profile to reuse the pair. Open it from Commands > Saved sync profiles. Connect the same server profile before each review. The sync profile references the connection by ID. It stores no credentials and supports manual review only.",
          "Set Include, Exclude, Max bytes, and Include subfolders. Separate patterns with ;. Use *.txt for names, photos/*.jpg for paths, and .git/ for folders.",
          "Click Preview. For downloads, if the server provides no checksum, WS Commander reads each included source file into temporary storage to calculate one. It verifies the copy against the preview before putting it in place. FTP and FTPS require complete MLSD listings. Uploads also require the server to confirm unused names with MLST and MLSD.",
          "Check the files to copy and any new parent folders. Click Copy selected and confirm. Uploads use a temporary copy of one file at a time and verify the staged bytes on the server. Use Operations to pause or cancel. If the run stops, check the completed items and any recovery path shown in the review, then preview again.",
          "Keep extra files on the destination. WS Commander skips links, incompatible types and unsupported replacements. Only SFTP servers that can verify both files by checksum support replacing a file on the server."
        ],
        "bulletsHtml": [
          "Enter a <strong>Profile name</strong> and click <strong>Save profile</strong> to reuse the pair. Open it from <strong>Commands &gt; Saved sync profiles</strong>. Connect the same server profile before each review. The sync profile references the connection by ID. It stores no credentials and supports manual review only.",
          "Set <strong>Include</strong>, <strong>Exclude</strong>, <strong>Max bytes</strong>, and <strong>Include subfolders</strong>. Separate patterns with <code>;</code>. Use <code>*.txt</code> for names, <code>photos/*.jpg</code> for paths, and <code>.git/</code> for folders.",
          "Click <strong>Preview</strong>. For downloads, if the server provides no checksum, WS Commander reads each included source file into temporary storage to calculate one. It verifies the copy against the preview before putting it in place. FTP and FTPS require complete <code>MLSD</code> listings. Uploads also require the server to confirm unused names with <code>MLST</code> and <code>MLSD</code>.",
          "Check the files to copy and any new parent folders. Click <strong>Copy selected</strong> and confirm. Uploads use a temporary copy of one file at a time and verify the staged bytes on the server. Use <strong>Operations</strong> to pause or cancel. If the run stops, check the completed items and any recovery path shown in the review, then preview again.",
          "Keep extra files on the destination. WS Commander skips links, incompatible types and unsupported replacements. Only SFTP servers that can verify both files by checksum support replacing a file on the server."
        ],
        "callouts": [
          {
            "kind": "warning",
            "text": "Avoid concurrent changes during a transfer. FTP cannot reserve a name between checking it and publishing a file. A replacement keeps the original in the same folder under the hidden name shown in Previous file. Press Shift+Cmd+. in Finder to see local backups.",
            "html": "Avoid concurrent changes during a transfer. FTP cannot reserve a name between checking it and publishing a file. A replacement keeps the original in the same folder under the hidden name shown in <strong>Previous file</strong>. Press Shift+Cmd+. in Finder to see local backups."
          }
        ],
        "code": null,
        "codeLanguage": null
      }
    ],
    "plainText": "Browse and change archives\nPress Return on a supported archive to open it in the pane like a folder. WS Commander writes changes to ZIP and TAR-family archives in place, so you do not unpack them first.\n- Press Option+F5 to pack the selected local items into the other pane, and Option+F9 to unpack the selected archives.\n- Find Files (Cmd+F) can search inside ZIP, TAR, TAR.GZ, and 7z archives, and reads up to 16 MiB of text per entry.\n\nConnect to servers and network volumes\nChoose File > Connect to Server… (Ctrl+K) to mount SMB, AFP, NFS, and WebDAV shares. To see active mounts and the servers found with Bonjour, choose Network Volumes… from the location menu of either pane.\n- Press Ctrl+F to open a one-time SFTP or FTP connection, or Ctrl+N to connect with a saved profile.\n- Passwords are stored in the macOS Keychain, never in the workspace JSON file.\n- SFTP transfers use the posix-rename@openssh.com extension and the server checksum extensions when the server offers them.\nNote: WS Commander warns you when an FTP server does not support MLST or MLSD, which it relies on to transfer files safely.\n\nReview a sync with a connected server\nOpen a local folder in one pane and a connected SFTP, FTP, or FTPS folder in the other. Choose Commands > Synchronize Directories…. Check the paths and choose Download to Mac or Upload to server. The arrow points to the destination.\n- Enter a Profile name and click Save profile to reuse the pair. Open it from Commands > Saved sync profiles. Connect the same server profile before each review. The sync profile references the connection by ID. It stores no credentials and supports manual review only.\n- Set Include, Exclude, Max bytes, and Include subfolders. Separate patterns with ;. Use *.txt for names, photos/*.jpg for paths, and .git/ for folders.\n- Click Preview. For downloads, if the server provides no checksum, WS Commander reads each included source file into temporary storage to calculate one. It verifies the copy against the preview before putting it in place. FTP and FTPS require complete MLSD listings. Uploads also require the server to confirm unused names with MLST and MLSD.\n- Check the files to copy and any new parent folders. Click Copy selected and confirm. Uploads use a temporary copy of one file at a time and verify the staged bytes on the server. Use Operations to pause or cancel. If the run stops, check the completed items and any recovery path shown in the review, then preview again.\n- Keep extra files on the destination. WS Commander skips links, incompatible types and unsupported replacements. Only SFTP servers that can verify both files by checksum support replacing a file on the server.\nWarning: Avoid concurrent changes during a transfer. FTP cannot reserve a name between checking it and publishing a file. A replacement keeps the original in the same folder under the hidden name shown in Previous file. Press Shift+Cmd+. in Finder to see local backups."
  },
  {
    "id": "search-utilities",
    "slug": "search-utilities",
    "helpTopicID": "searchUtilities",
    "order": 6,
    "diataxis": "how-to",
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
    "path": "/docs/search-utilities",
    "url": "https://wscommander.com/docs/search-utilities",
    "markdownUrl": "https://wscommander.com/docs/search-utilities.md",
    "editUrl": "https://github.com/wsagency/wscommander/edit/main/docs/guide/search-utilities.md",
    "sections": [
      {
        "heading": "Find files",
        "anchor": "find-files",
        "body": "Press Cmd+F to search the active pane, the selected folders, or whole local volumes. You can match file names by wildcard or regular expression, and filter by content, size, date, age, file attributes, and archive contents.",
        "bodyHtml": "Press Cmd+F to search the active pane, the selected folders, or whole local volumes. You can match file names by wildcard or regular expression, and filter by content, size, date, age, file attributes, and archive contents.",
        "bullets": [
          "Content search reads UTF-8, UTF-16, Latin-1, and Windows-1252 text, with case-sensitive, whole-word, and NOT options.",
          "Turn on Search in archives to look inside nested ZIP, TAR, and 7z entries.",
          "Save a search as a reusable JSON template, or switch to indexed Spotlight search."
        ],
        "bulletsHtml": [
          "Content search reads UTF-8, UTF-16, Latin-1, and Windows-1252 text, with case-sensitive, whole-word, and NOT options.",
          "Turn on <strong>Search in archives</strong> to look inside nested ZIP, TAR, and 7z entries.",
          "Save a search as a reusable JSON template, or switch to indexed Spotlight search."
        ],
        "callouts": [],
        "code": null,
        "codeLanguage": null
      },
      {
        "heading": "Rename many files at once",
        "anchor": "rename-many-files-at-once",
        "body": "Select files and press Shift+Cmd+M to open Batch Rename. It shows the old and new names side by side while you type.",
        "bodyHtml": "Select files and press Shift+Cmd+M to open Batch Rename. It shows the old and new names side by side while you type.",
        "bullets": [
          "Combine search-and-replace pairs, regular expressions, case changes, and placeholders for name, range, counter, parent folder, and date.",
          "Use per-folder counters, and save the rules you reuse as presets.",
          "Undo restores the previous names after it checks that the files have not been modified since the rename."
        ],
        "bulletsHtml": [
          "Combine search-and-replace pairs, regular expressions, case changes, and placeholders for name, range, counter, parent folder, and date.",
          "Use per-folder counters, and save the rules you reuse as presets.",
          "Undo restores the previous names after it checks that the files have not been modified since the rename."
        ],
        "callouts": [],
        "code": null,
        "codeLanguage": null
      },
      {
        "heading": "Compare, synchronize, and verify files",
        "anchor": "compare-synchronize-and-verify-files",
        "body": "Choose Commands > Synchronize Directories… to compare two folders recursively and review the copy and delete plan before anything changes. Press Shift+F2 to compare the folders in the two panes and highlight the differences in place.",
        "bodyHtml": "Choose <strong>Commands &gt; Synchronize Directories…</strong> to compare two folders recursively and review the copy and delete plan before anything changes. Press Shift+F2 to compare the folders in the two panes and highlight the differences in place.",
        "bullets": [
          "The Files menu contains Split File…, Combine Files…, Compare by Content… (Option+Cmd+D) for binary and text files, and Change Attributes… (Option+Cmd+A).",
          "Checksums cover CRC-32, MD5, SHA-1, SHA-256, SHA-384, SHA-512, SHA3-256, SHA3-512, and BLAKE3.",
          "The same menu creates symbolic links and hard links, and encodes or decodes Base64, UUE, and XXE."
        ],
        "bulletsHtml": [
          "The <strong>Files</strong> menu contains <strong>Split File…</strong>, <strong>Combine Files…</strong>, <strong>Compare by Content…</strong> (Option+Cmd+D) for binary and text files, and <strong>Change Attributes…</strong> (Option+Cmd+A).",
          "Checksums cover CRC-32, MD5, SHA-1, SHA-256, SHA-384, SHA-512, SHA3-256, SHA3-512, and BLAKE3.",
          "The same menu creates symbolic links and hard links, and encodes or decodes Base64, UUE, and XXE."
        ],
        "callouts": [],
        "code": null,
        "codeLanguage": null
      },
      {
        "heading": "Preview and run a folder sync",
        "anchor": "preview-and-run-a-folder-sync",
        "body": "Open a different local folder or mounted share in each pane. Choose Commands > Synchronize Directories… or find the command with Shift+Cmd+P. Check both paths before you choose a mode. The arrows point to the destination.",
        "bodyHtml": "Open a different local folder or mounted share in each pane. Choose <strong>Commands &gt; Synchronize Directories…</strong> or find the command with Shift+Cmd+P. Check both paths before you choose a mode. The arrows point to the destination.",
        "bullets": [
          "Choose Update to copy new and newer files and keep extra files. Choose Mirror to also replace differences and remove extras. Choose Custom to set a rule for each difference.",
          "Choose Two-way to track changes since the last successful run. Enter a Profile name and click Save profile before the first preview. Select the same Sync profile on later runs to reuse the folders and history.",
          "Compare by Time and size, Content (BLAKE3) or Size only. Two-way sync also checks file contents to detect edits on both sides.",
          "Separate Include and Exclude patterns with ;. Use *.txt for names, photos/*.jpg for paths and .git/ for folders. Max bytes skips a pair if either file exceeds the limit.",
          "Click Preview. Check the actions you want to run, including parent folders for new files. Hidden rows stay out of the run. Review both names of a rename. For a two-way file conflict, choose a direction under Action or leave Skip selected.",
          "Click Synchronize to apply the selected changes and record matching paths for two-way sync. If the run stops, check completed files and preview again."
        ],
        "bulletsHtml": [
          "Choose <strong>Update</strong> to copy new and newer files and keep extra files. Choose <strong>Mirror</strong> to also replace differences and remove extras. Choose <strong>Custom</strong> to set a rule for each difference.",
          "Choose <strong>Two-way</strong> to track changes since the last successful run. Enter a <strong>Profile name</strong> and click <strong>Save profile</strong> before the first preview. Select the same <strong>Sync profile</strong> on later runs to reuse the folders and history.",
          "Compare by <strong>Time and size</strong>, <strong>Content (BLAKE3)</strong> or <strong>Size only</strong>. Two-way sync also checks file contents to detect edits on both sides.",
          "Separate <strong>Include</strong> and <strong>Exclude</strong> patterns with <code>;</code>. Use <code>*.txt</code> for names, <code>photos/*.jpg</code> for paths and <code>.git/</code> for folders. <strong>Max bytes</strong> skips a pair if either file exceeds the limit.",
          "Click <strong>Preview</strong>. Check the actions you want to run, including parent folders for new files. Hidden rows stay out of the run. Review both names of a rename. For a two-way file conflict, choose a direction under <strong>Action</strong> or leave <strong>Skip</strong> selected.",
          "Click <strong>Synchronize</strong> to apply the selected changes and record matching paths for two-way sync. If the run stops, check completed files and preview again."
        ],
        "callouts": [
          {
            "kind": "warning",
            "text": "Replacements and removals start unchecked. Previous files move to .wscommander-versions under the affected root. Press Shift+Cmd+. in Finder to see them. To limit retention, save Max versions or Max days in a profile. Review the expired count on a later preview and select Trash expired versions to move them to the Trash.",
            "html": "Replacements and removals start unchecked. Previous files move to <code>.wscommander-versions</code> under the affected root. Press Shift+Cmd+. in Finder to see them. To limit retention, save <strong>Max versions</strong> or <strong>Max days</strong> in a profile. Review the expired count on a later preview and select <strong>Trash expired versions</strong> to move them to the Trash."
          }
        ],
        "code": null,
        "codeLanguage": null
      },
      {
        "heading": "Schedule a saved sync or watch for changes",
        "anchor": "schedule-a-saved-sync-or-watch-for-changes",
        "body": "Save a profile with a unique name while both folders are available. Open it from Commands > Saved sync profiles. Automatic sync starts off. It copies new files and folders only.",
        "bodyHtml": "Save a profile with a unique name while both folders are available. Open it from <strong>Commands &gt; Saved sync profiles</strong>. Automatic sync starts off. It copies new files and folders only.",
        "bullets": [
          "Choose Every (minutes) and enter 1–1440 minutes, or choose Daily at and enter a local time such as 09:15. Your LaunchAgent runs while you are logged in, even after you quit WS Commander.",
          "Select Watch folders and set Delay in seconds to 1–3600. Keep WS Commander open. Changes under either folder and reconnecting a matching volume trigger a fresh comparison after the delay. Some network shares do not send file events. Use a schedule for those shares.",
          "Choose Apply schedule and watch, check the paths and select Allow automatic sync. Allow notifications in macOS to receive failure alerts. The private log is ~/Library/Application Support/Wscommander/Sync/runs.log.",
          "To disable both triggers, choose Off, clear Watch folders and choose Apply schedule and watch. Do this before editing the profile or moving the app. You can turn them off even when a drive is disconnected.",
          "If a run stops for review, choose Preview. Resolve conflicts, replacements, renames and removals manually. Automatic runs never prune versions. If a folder or volume has a different identity, check the mount and create a new profile."
        ],
        "bulletsHtml": [
          "Choose <strong>Every (minutes)</strong> and enter 1–1440 minutes, or choose <strong>Daily at</strong> and enter a local time such as <code>09:15</code>. Your LaunchAgent runs while you are logged in, even after you quit WS Commander.",
          "Select <strong>Watch folders</strong> and set <strong>Delay in seconds</strong> to 1–3600. Keep WS Commander open. Changes under either folder and reconnecting a matching volume trigger a fresh comparison after the delay. Some network shares do not send file events. Use a schedule for those shares.",
          "Choose <strong>Apply schedule and watch</strong>, check the paths and select <strong>Allow automatic sync</strong>. Allow notifications in macOS to receive failure alerts. The private log is <code>~/Library/Application Support/Wscommander/Sync/runs.log</code>.",
          "To disable both triggers, choose <strong>Off</strong>, clear <strong>Watch folders</strong> and choose <strong>Apply schedule and watch</strong>. Do this before editing the profile or moving the app. You can turn them off even when a drive is disconnected.",
          "If a run stops for review, choose <strong>Preview</strong>. Resolve conflicts, replacements, renames and removals manually. Automatic runs never prune versions. If a folder or volume has a different identity, check the mount and create a new profile."
        ],
        "callouts": [],
        "code": null,
        "codeLanguage": null
      }
    ],
    "plainText": "Find files\nPress Cmd+F to search the active pane, the selected folders, or whole local volumes. You can match file names by wildcard or regular expression, and filter by content, size, date, age, file attributes, and archive contents.\n- Content search reads UTF-8, UTF-16, Latin-1, and Windows-1252 text, with case-sensitive, whole-word, and NOT options.\n- Turn on Search in archives to look inside nested ZIP, TAR, and 7z entries.\n- Save a search as a reusable JSON template, or switch to indexed Spotlight search.\n\nRename many files at once\nSelect files and press Shift+Cmd+M to open Batch Rename. It shows the old and new names side by side while you type.\n- Combine search-and-replace pairs, regular expressions, case changes, and placeholders for name, range, counter, parent folder, and date.\n- Use per-folder counters, and save the rules you reuse as presets.\n- Undo restores the previous names after it checks that the files have not been modified since the rename.\n\nCompare, synchronize, and verify files\nChoose Commands > Synchronize Directories… to compare two folders recursively and review the copy and delete plan before anything changes. Press Shift+F2 to compare the folders in the two panes and highlight the differences in place.\n- The Files menu contains Split File…, Combine Files…, Compare by Content… (Option+Cmd+D) for binary and text files, and Change Attributes… (Option+Cmd+A).\n- Checksums cover CRC-32, MD5, SHA-1, SHA-256, SHA-384, SHA-512, SHA3-256, SHA3-512, and BLAKE3.\n- The same menu creates symbolic links and hard links, and encodes or decodes Base64, UUE, and XXE.\n\nPreview and run a folder sync\nOpen a different local folder or mounted share in each pane. Choose Commands > Synchronize Directories… or find the command with Shift+Cmd+P. Check both paths before you choose a mode. The arrows point to the destination.\n- Choose Update to copy new and newer files and keep extra files. Choose Mirror to also replace differences and remove extras. Choose Custom to set a rule for each difference.\n- Choose Two-way to track changes since the last successful run. Enter a Profile name and click Save profile before the first preview. Select the same Sync profile on later runs to reuse the folders and history.\n- Compare by Time and size, Content (BLAKE3) or Size only. Two-way sync also checks file contents to detect edits on both sides.\n- Separate Include and Exclude patterns with ;. Use *.txt for names, photos/*.jpg for paths and .git/ for folders. Max bytes skips a pair if either file exceeds the limit.\n- Click Preview. Check the actions you want to run, including parent folders for new files. Hidden rows stay out of the run. Review both names of a rename. For a two-way file conflict, choose a direction under Action or leave Skip selected.\n- Click Synchronize to apply the selected changes and record matching paths for two-way sync. If the run stops, check completed files and preview again.\nWarning: Replacements and removals start unchecked. Previous files move to .wscommander-versions under the affected root. Press Shift+Cmd+. in Finder to see them. To limit retention, save Max versions or Max days in a profile. Review the expired count on a later preview and select Trash expired versions to move them to the Trash.\n\nSchedule a saved sync or watch for changes\nSave a profile with a unique name while both folders are available. Open it from Commands > Saved sync profiles. Automatic sync starts off. It copies new files and folders only.\n- Choose Every (minutes) and enter 1–1440 minutes, or choose Daily at and enter a local time such as 09:15. Your LaunchAgent runs while you are logged in, even after you quit WS Commander.\n- Select Watch folders and set Delay in seconds to 1–3600. Keep WS Commander open. Changes under either folder and reconnecting a matching volume trigger a fresh comparison after the delay. Some network shares do not send file events. Use a schedule for those shares.\n- Choose Apply schedule and watch, check the paths and select Allow automatic sync. Allow notifications in macOS to receive failure alerts. The private log is ~/Library/Application Support/Wscommander/Sync/runs.log.\n- To disable both triggers, choose Off, clear Watch folders and choose Apply schedule and watch. Do this before editing the profile or moving the app. You can turn them off even when a drive is disconnected.\n- If a run stops for review, choose Preview. Resolve conflicts, replacements, renames and removals manually. Automatic runs never prune versions. If a folder or volume has a different identity, check the mount and create a new profile."
  },
  {
    "id": "maintenance",
    "slug": "maintenance",
    "helpTopicID": "maintenance",
    "order": 7,
    "diataxis": "how-to",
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
    "path": "/docs/maintenance",
    "url": "https://wscommander.com/docs/maintenance",
    "markdownUrl": "https://wscommander.com/docs/maintenance.md",
    "editUrl": "https://github.com/wsagency/wscommander/edit/main/docs/guide/maintenance.md",
    "sections": [
      {
        "heading": "Uninstall an app with its leftovers",
        "anchor": "uninstall-an-app-with-its-leftovers",
        "body": "Choose Commands > Uninstall Application…, or right-click an .app bundle, to see everything that belongs to the app before you remove it: bundle identifiers, Application Support, Preferences, Caches, Containers, LaunchAgents and LaunchDaemons, and .pkg receipts.",
        "bodyHtml": "Choose <strong>Commands &gt; Uninstall Application…</strong>, or right-click an <code>.app</code> bundle, to see everything that belongs to the app before you remove it: bundle identifiers, Application Support, Preferences, Caches, Containers, LaunchAgents and LaunchDaemons, and <code>.pkg</code> receipts.",
        "bullets": [
          "WS Commander checks whether the app is still running, and it refuses to remove system paths and paths protected by SIP.",
          "Only the items you leave selected are removed, and they go to the Trash through the operations queue."
        ],
        "bulletsHtml": [
          "WS Commander checks whether the app is still running, and it refuses to remove system paths and paths protected by SIP.",
          "Only the items you leave selected are removed, and they go to the Trash through the operations queue."
        ],
        "callouts": [],
        "code": null,
        "codeLanguage": null
      },
      {
        "heading": "Reclaim disk space with Safe Cleaner",
        "anchor": "reclaim-disk-space-with-safe-cleaner",
        "body": "Choose Commands > Safe Cleaner & Project Purge… to find developer and system caches, old installers, and project build folders such as node_modules, .build, DerivedData, target, dist, .venv, and Pods.",
        "bodyHtml": "Choose <strong>Commands &gt; Safe Cleaner &amp; Project Purge…</strong> to find developer and system caches, old installers, and project build folders such as <code>node_modules</code>, <code>.build</code>, <code>DerivedData</code>, <code>target</code>, <code>dist</code>, <code>.venv</code>, and <code>Pods</code>.",
        "bullets": [
          "A build folder is offered only when a project marker, such as package.json or Package.swift, confirms what it is.",
          "Add a path to the whitelist to protect it permanently. The whitelist is saved as a JSON file.",
          "Everything you remove goes to the Trash, and you can follow the progress in the Operations window."
        ],
        "bulletsHtml": [
          "A build folder is offered only when a project marker, such as <code>package.json</code> or <code>Package.swift</code>, confirms what it is.",
          "Add a path to the whitelist to protect it permanently. The whitelist is saved as a JSON file.",
          "Everything you remove goes to the Trash, and you can follow the progress in the Operations window."
        ],
        "callouts": [],
        "code": null,
        "codeLanguage": null
      }
    ],
    "plainText": "Uninstall an app with its leftovers\nChoose Commands > Uninstall Application…, or right-click an .app bundle, to see everything that belongs to the app before you remove it: bundle identifiers, Application Support, Preferences, Caches, Containers, LaunchAgents and LaunchDaemons, and .pkg receipts.\n- WS Commander checks whether the app is still running, and it refuses to remove system paths and paths protected by SIP.\n- Only the items you leave selected are removed, and they go to the Trash through the operations queue.\n\nReclaim disk space with Safe Cleaner\nChoose Commands > Safe Cleaner & Project Purge… to find developer and system caches, old installers, and project build folders such as node_modules, .build, DerivedData, target, dist, .venv, and Pods.\n- A build folder is offered only when a project marker, such as package.json or Package.swift, confirms what it is.\n- Add a path to the whitelist to protect it permanently. The whitelist is saved as a JSON file.\n- Everything you remove goes to the Trash, and you can follow the progress in the Operations window."
  },
  {
    "id": "automation-mcp",
    "slug": "automation-mcp",
    "helpTopicID": "automationMcp",
    "order": 8,
    "diataxis": "how-to",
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
    "path": "/docs/automation-mcp",
    "url": "https://wscommander.com/docs/automation-mcp",
    "markdownUrl": "https://wscommander.com/docs/automation-mcp.md",
    "editUrl": "https://github.com/wsagency/wscommander/edit/main/docs/guide/automation-mcp.md",
    "sections": [
      {
        "heading": "Connect an AI agent to the local MCP server",
        "anchor": "connect-an-ai-agent-to-the-local-mcp-server",
        "body": "WS Commander includes a command-line launcher, wsc, and a 30-tool Model Context Protocol server that you start with wsc mcp. Before an agent can connect, turn on Enable local automation API (read and navigate) in Settings > Automation; all three permission switches there are off by default.",
        "bodyHtml": "WS Commander includes a command-line launcher, <code>wsc</code>, and a 30-tool Model Context Protocol server that you start with <code>wsc mcp</code>. Before an agent can connect, turn on <strong>Enable local automation API (read and navigate)</strong> in <strong>Settings &gt; Automation</strong>; all three permission switches there are off by default.",
        "bullets": [
          "The server communicates only over the Unix domain socket ~/Library/Application Support/Wscommander/ipc/api.sock, which has mode 0600 inside a 0700 folder. It opens no TCP listeners.",
          "Even when you allow file changes, protected root paths, remote changes, shell escapes, and unattended destructive operations stay blocked or wait for you to confirm them in a sheet."
        ],
        "bulletsHtml": [
          "The server communicates only over the Unix domain socket <code>~/Library/Application Support/Wscommander/ipc/api.sock</code>, which has mode <code>0600</code> inside a <code>0700</code> folder. It opens no TCP listeners.",
          "Even when you allow file changes, protected root paths, remote changes, shell escapes, and unattended destructive operations stay blocked or wait for you to confirm them in a sheet."
        ],
        "callouts": [],
        "code": "ln -sf \"/Applications/WS Commander.app/Contents/Resources/bin/wsc\" /usr/local/bin/wsc\nclaude mcp add --transport stdio --scope user ws-commander -- \\\n  \"/Applications/WS Commander.app/Contents/Resources/bin/wsc\" mcp",
        "codeLanguage": "bash"
      },
      {
        "heading": "Install Agent Guard rules",
        "anchor": "install-agent-guard-rules",
        "body": "Run wsc guard to install rules that make AI coding assistants send deletions, copies, moves, archive operations, and bulk transfers through the WS Commander MCP tools instead of shell commands such as rm, mv, or rsync.",
        "bodyHtml": "Run <code>wsc guard</code> to install rules that make AI coding assistants send deletions, copies, moves, archive operations, and bulk transfers through the WS Commander MCP tools instead of shell commands such as <code>rm</code>, <code>mv</code>, or <code>rsync</code>.",
        "bullets": [],
        "bulletsHtml": [],
        "callouts": [
          {
            "kind": "tip",
            "text": "Add --dry-run to preview the changes before anything is written.",
            "html": "Add <code>--dry-run</code> to preview the changes before anything is written."
          }
        ],
        "code": "wsc guard install claude-code --dry-run\nwsc guard install codex --dry-run",
        "codeLanguage": "bash"
      },
      {
        "heading": "Run a saved sync from Terminal",
        "anchor": "run-a-saved-sync-from-terminal",
        "body": "Save a uniquely named local or mounted profile in Commands > Synchronize Directories… while both folders are available. Use the exact name with wsc sync --profile. The command runs without opening a window. It needs no MCP connection or schedule.",
        "bodyHtml": "Save a uniquely named local or mounted profile in <strong>Commands &gt; Synchronize Directories…</strong> while both folders are available. Use the exact name with <code>wsc sync --profile</code>. The command runs without opening a window. It needs no MCP connection or schedule.",
        "bullets": [
          "The command adds new items. A replacement, removal, rename, type mismatch or conflict stops the plan for manual review.",
          "Exit status 0 means success, 1 means the run stopped and 2 means invalid arguments. Check ~/Library/Application Support/Wscommander/Sync/runs.log for the time, profile ID, trigger and result.",
          "To open a folder named sync, use wsc ./sync."
        ],
        "bulletsHtml": [
          "The command adds new items. A replacement, removal, rename, type mismatch or conflict stops the plan for manual review.",
          "Exit status <code>0</code> means success, <code>1</code> means the run stopped and <code>2</code> means invalid arguments. Check <code>~/Library/Application Support/Wscommander/Sync/runs.log</code> for the time, profile ID, trigger and result.",
          "To open a folder named <code>sync</code>, use <code>wsc ./sync</code>."
        ],
        "callouts": [],
        "code": "wsc sync --profile \"Photo archive\"",
        "codeLanguage": "bash"
      }
    ],
    "plainText": "Connect an AI agent to the local MCP server\nWS Commander includes a command-line launcher, wsc, and a 30-tool Model Context Protocol server that you start with wsc mcp. Before an agent can connect, turn on Enable local automation API (read and navigate) in Settings > Automation; all three permission switches there are off by default.\n- The server communicates only over the Unix domain socket ~/Library/Application Support/Wscommander/ipc/api.sock, which has mode 0600 inside a 0700 folder. It opens no TCP listeners.\n- Even when you allow file changes, protected root paths, remote changes, shell escapes, and unattended destructive operations stay blocked or wait for you to confirm them in a sheet.\nln -sf \"/Applications/WS Commander.app/Contents/Resources/bin/wsc\" /usr/local/bin/wsc\nclaude mcp add --transport stdio --scope user ws-commander -- \\\n  \"/Applications/WS Commander.app/Contents/Resources/bin/wsc\" mcp\n\nInstall Agent Guard rules\nRun wsc guard to install rules that make AI coding assistants send deletions, copies, moves, archive operations, and bulk transfers through the WS Commander MCP tools instead of shell commands such as rm, mv, or rsync.\nTip: Add --dry-run to preview the changes before anything is written.\nwsc guard install claude-code --dry-run\nwsc guard install codex --dry-run\n\nRun a saved sync from Terminal\nSave a uniquely named local or mounted profile in Commands > Synchronize Directories… while both folders are available. Use the exact name with wsc sync --profile. The command runs without opening a window. It needs no MCP connection or schedule.\n- The command adds new items. A replacement, removal, rename, type mismatch or conflict stops the plan for manual review.\n- Exit status 0 means success, 1 means the run stopped and 2 means invalid arguments. Check ~/Library/Application Support/Wscommander/Sync/runs.log for the time, profile ID, trigger and result.\n- To open a folder named sync, use wsc ./sync.\nwsc sync --profile \"Photo archive\""
  },
  {
    "id": "keyboard-shortcuts",
    "slug": "keyboard-shortcuts",
    "helpTopicID": "keyboardShortcuts",
    "order": 9,
    "diataxis": "reference",
    "category": "Reference",
    "title": "Keyboard Shortcuts Reference",
    "subtitle": "Presets, default shortcuts, and where to see the bindings active on your Mac",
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
    "summary": "Choose the Total Commander or macOS Standard shortcut preset, record custom shortcuts with conflict detection, look up the default shortcuts, and see your active bindings in the in-app Help window.",
    "anchor": "guide-keyboard-shortcuts",
    "path": "/docs/keyboard-shortcuts",
    "url": "https://wscommander.com/docs/keyboard-shortcuts",
    "markdownUrl": "https://wscommander.com/docs/keyboard-shortcuts.md",
    "editUrl": "https://github.com/wsagency/wscommander/edit/main/docs/guide/keyboard-shortcuts.md",
    "sections": [
      {
        "heading": "Presets and custom shortcuts",
        "anchor": "presets-and-custom-shortcuts",
        "body": "Open Settings > Keyboard to choose the Total Commander or macOS Standard preset and to record your own shortcut for any command. WS Commander reports a conflict when a new shortcut is already assigned to another command.",
        "bodyHtml": "Open <strong>Settings &gt; Keyboard</strong> to choose the <strong>Total Commander</strong> or <strong>macOS Standard</strong> preset and to record your own shortcut for any command. WS Commander reports a conflict when a new shortcut is already assigned to another command.",
        "bullets": [
          "Turn on Use F1–F12 as standard function keys while active in the same settings pane to switch the hardware function keys automatically while WS Commander is in front."
        ],
        "bulletsHtml": [
          "Turn on <strong>Use F1–F12 as standard function keys while active</strong> in the same settings pane to switch the hardware function keys automatically while WS Commander is in front."
        ],
        "callouts": [],
        "code": null,
        "codeLanguage": null
      },
      {
        "heading": "Default shortcuts",
        "anchor": "default-shortcuts",
        "body": "These shortcuts are the defaults of the Total Commander preset. Your own bindings can differ if you chose another preset or recorded custom shortcuts.",
        "bodyHtml": "These shortcuts are the defaults of the Total Commander preset. Your own bindings can differ if you chose another preset or recorded custom shortcuts.",
        "bullets": [
          "F3 inspects the selected file in Lister, and F4 edits it.",
          "F5 copies the selection to the other pane, and F6 moves it.",
          "F7 creates a folder, and F8 moves the selection to the Trash.",
          "F2 renames the selected entry, and Shift+Cmd+M opens Batch Rename.",
          "Tab switches panes, Cmd+U swaps them, and Cmd+T opens a tab.",
          "Cmd+F opens Find Files, and Cmd+K opens the Command Palette.",
          "F1 or Cmd+? opens Help."
        ],
        "bulletsHtml": [
          "F3 inspects the selected file in Lister, and F4 edits it.",
          "F5 copies the selection to the other pane, and F6 moves it.",
          "F7 creates a folder, and F8 moves the selection to the Trash.",
          "F2 renames the selected entry, and Shift+Cmd+M opens Batch Rename.",
          "Tab switches panes, Cmd+U swaps them, and Cmd+T opens a tab.",
          "Cmd+F opens Find Files, and Cmd+K opens the Command Palette.",
          "F1 or Cmd+? opens Help."
        ],
        "callouts": [],
        "code": null,
        "codeLanguage": null
      },
      {
        "heading": "Your active shortcuts",
        "anchor": "your-active-shortcuts",
        "body": "In the app, this topic ends with a list of every command and the shortcut that is active on your Mac, including your custom shortcuts. Choose Help > Keyboard Shortcuts Reference to open it, and type in the Help search field to filter the list.",
        "bodyHtml": "In the app, this topic ends with a list of every command and the shortcut that is active on your Mac, including your custom shortcuts. Choose <strong>Help &gt; Keyboard Shortcuts Reference</strong> to open it, and type in the Help search field to filter the list.",
        "bullets": [],
        "bulletsHtml": [],
        "callouts": [],
        "code": null,
        "codeLanguage": null
      }
    ],
    "plainText": "Presets and custom shortcuts\nOpen Settings > Keyboard to choose the Total Commander or macOS Standard preset and to record your own shortcut for any command. WS Commander reports a conflict when a new shortcut is already assigned to another command.\n- Turn on Use F1–F12 as standard function keys while active in the same settings pane to switch the hardware function keys automatically while WS Commander is in front.\n\nDefault shortcuts\nThese shortcuts are the defaults of the Total Commander preset. Your own bindings can differ if you chose another preset or recorded custom shortcuts.\n- F3 inspects the selected file in Lister, and F4 edits it.\n- F5 copies the selection to the other pane, and F6 moves it.\n- F7 creates a folder, and F8 moves the selection to the Trash.\n- F2 renames the selected entry, and Shift+Cmd+M opens Batch Rename.\n- Tab switches panes, Cmd+U swaps them, and Cmd+T opens a tab.\n- Cmd+F opens Find Files, and Cmd+K opens the Command Palette.\n- F1 or Cmd+? opens Help.\n\nYour active shortcuts\nIn the app, this topic ends with a list of every command and the shortcut that is active on your Mac, including your custom shortcuts. Choose Help > Keyboard Shortcuts Reference to open it, and type in the Help search field to filter the list."
  },
  {
    "id": "troubleshooting",
    "slug": "troubleshooting",
    "helpTopicID": "troubleshooting",
    "order": 10,
    "diataxis": "explanation",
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
    "path": "/docs/troubleshooting",
    "url": "https://wscommander.com/docs/troubleshooting",
    "markdownUrl": "https://wscommander.com/docs/troubleshooting.md",
    "editUrl": "https://github.com/wsagency/wscommander/edit/main/docs/guide/troubleshooting.md",
    "sections": [
      {
        "heading": "Fix common problems",
        "anchor": "fix-common-problems",
        "body": "Most problems with permissions, updates, and network discovery are resolved by checking Full Disk Access, the update channel, or the application log. Find the entry that matches what you see.",
        "bodyHtml": "Most problems with permissions, updates, and network discovery are resolved by checking Full Disk Access, the update channel, or the application log. Find the entry that matches what you see.",
        "bullets": [
          "A folder in ~/Library or on an external volume shows a permission error: macOS has not granted access. Grant Full Disk Access in System Settings, then click Re-check Status in Welcome & Setup….",
          "Check for Updates… fails on version 1.0.14 or earlier: signature verification in the updater was fixed in version 1.0.15. Install the current build once from GitHub Releases; later updates install from the app.",
          "You need more detail, or you want a clean start: change the log level or reset all settings in Settings > Advanced."
        ],
        "bulletsHtml": [
          "A folder in <code>~/Library</code> or on an external volume shows a permission error: macOS has not granted access. Grant Full Disk Access in System Settings, then click <strong>Re-check Status</strong> in <strong>Welcome &amp; Setup…</strong>.",
          "<strong>Check for Updates…</strong> fails on version 1.0.14 or earlier: signature verification in the updater was fixed in version 1.0.15. Install the current build once from GitHub Releases; later updates install from the app.",
          "You need more detail, or you want a clean start: change the log level or reset all settings in <strong>Settings &gt; Advanced</strong>."
        ],
        "callouts": [],
        "code": null,
        "codeLanguage": null
      },
      {
        "heading": "Report a bug",
        "anchor": "report-a-bug",
        "body": "Open a bug report or a feature request on GitHub, and include your WS Commander version, your macOS version, and the steps that reproduce the problem.",
        "bodyHtml": "Open a bug report or a feature request on GitHub, and include your WS Commander version, your macOS version, and the steps that reproduce the problem.",
        "bullets": [],
        "bulletsHtml": [],
        "callouts": [
          {
            "kind": "warning",
            "text": "Remove private paths, host names, and credentials from logs and screenshots before you post them.",
            "html": "Remove private paths, host names, and credentials from logs and screenshots before you post them."
          }
        ],
        "code": null,
        "codeLanguage": null
      },
      {
        "heading": "License and trademarks",
        "anchor": "license-and-trademarks",
        "body": "The WS Commander source code is open source under the MIT License. The WS Commander name, the WS monogram, the WS Agency logos, and all app icons are reserved by WEB solutions Ltd (WS Agency) and are not covered by that license. A fork or a redistributed modified version must use a different product name and replace the logos and app icons unless you have written permission. See TRADEMARK.md in the GitHub repository for the full policy.",
        "bodyHtml": "The WS Commander source code is open source under the MIT License. The WS Commander name, the WS monogram, the WS Agency logos, and all app icons are reserved by WEB solutions Ltd (WS Agency) and are not covered by that license. A fork or a redistributed modified version must use a different product name and replace the logos and app icons unless you have written permission. See <code>TRADEMARK.md</code> in the GitHub repository for the full policy.",
        "bullets": [],
        "bulletsHtml": [],
        "callouts": [],
        "code": null,
        "codeLanguage": null
      }
    ],
    "plainText": "Fix common problems\nMost problems with permissions, updates, and network discovery are resolved by checking Full Disk Access, the update channel, or the application log. Find the entry that matches what you see.\n- A folder in ~/Library or on an external volume shows a permission error: macOS has not granted access. Grant Full Disk Access in System Settings, then click Re-check Status in Welcome & Setup….\n- Check for Updates… fails on version 1.0.14 or earlier: signature verification in the updater was fixed in version 1.0.15. Install the current build once from GitHub Releases; later updates install from the app.\n- You need more detail, or you want a clean start: change the log level or reset all settings in Settings > Advanced.\n\nReport a bug\nOpen a bug report or a feature request on GitHub, and include your WS Commander version, your macOS version, and the steps that reproduce the problem.\nWarning: Remove private paths, host names, and credentials from logs and screenshots before you post them.\n\nLicense and trademarks\nThe WS Commander source code is open source under the MIT License. The WS Commander name, the WS monogram, the WS Agency logos, and all app icons are reserved by WEB solutions Ltd (WS Agency) and are not covered by that license. A fork or a redistributed modified version must use a different product name and replace the logos and app icons unless you have written permission. See TRADEMARK.md in the GitHub repository for the full policy."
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
