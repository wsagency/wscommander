---
title: WS Commander API & Documentation — CLI, REST, OpenAPI & MCP
description: Complete technical documentation for WS Commander installation, SHA-256 verification, wsc CLI, local 30-tool MCP server, public read-only REST API, and OpenAPI 3.1.
canonical: https://wscommander.com/docs
last-updated: 2026-12-09
---

# WS Commander API & Documentation

Documentation index: [`/docs/llms.txt`](/docs/llms.txt) · OpenAPI 3.1: [`/openapi.json`](/openapi.json) · MCP Setup & Parameters: [`/docs/mcp-server`](/docs/mcp-server.md) · Compare Alternatives: [`/compare/total-commander-alternatives-mac`](/compare/total-commander-alternatives-mac.md) · Developer Portal: [`/developers`](/developers.md) · MCP Server: [`/mcp`](/mcp.md)

## 1. Installation, Apple Notarization & Checksum Verification

```bash
curl -LO "https://github.com/wsagency/wscommander/releases/download/v1.0.17/WS-Commander-1.0.17-universal-notarized.zip"
shasum -a 256 "WS-Commander-1.0.17-universal-notarized.zip"
# Expected: c9b323d02e7022e04b956cd29d557664357441a82152efef5d38de9cdf60054b

unzip -q "WS-Commander-1.0.17-universal-notarized.zip"
mv "WS Commander.app" /Applications/
spctl -a -vv "/Applications/WS Commander.app"
```

Every build (`v1.0.17 Beta`, build `18`) targets macOS `13.0+` (Universal `arm64` + `x86_64`), is signed with Developer ID (`WEB rjesenja d.o.o.`), and notarized by Apple.

## 2. Command Line Tool (`wsc`), `wsc guard` & Local MCP Bridge

```bash
sudo mkdir -p /usr/local/bin
ln -sf "/Applications/WS Commander.app/Contents/Resources/bin/wsc" /usr/local/bin/wsc

wsc .                             # Open current working directory in active pane
wsc ~/left ~/right                # Set left and right pane directories
wsc -t ~/Downloads                # Open path in a new tab
wsc --version                     # Show app and CLI version
wsc mcp                           # Launch 30-tool stdio MCP bridge for AI agents
wsc guard install claude-code     # Install Claude Code PreToolUse hook & deny list
wsc guard install codex           # Install Codex execpolicy rules
wsc guard print <target>          # Print claude-hook, claude-settings, codex, or prompt
```

## 3. Public Read-Only REST API (`/api/v1/*`)

- `GET /api/v1/release` — Latest version metadata, notarized download URL, and SHA-256 checksum
- `GET /api/v1/benchmarks?category=all&limit=20&cursor=0` — Paginated Apple Silicon benchmarks
- `GET /api/v1/tools?group=all&q=...&limit=30&cursor=0` — Paginated 30 local `wsc mcp` tools
- `GET /api/v1/docs?q=...&limit=10&cursor=0` — Search documentation articles
- `GET /api/v1/docs/{slug}` — Fetch one documentation topic (`overview`, `install-and-verify`, `local-mcp-server`, `agent-file-guard`, `public-api-and-docs-mcp`, `benchmarks`, `pricing-and-license`, `privacy-and-company`, and the user-guide slugs such as `getting-started` and `keyboard-shortcuts` listed under [User Guide](#user-guide))
- `GET /api/v1/setup/{client}` — Client setup config (`claude-code`, `claude-desktop`, `codex`, `cli`, `guard-claude`, `guard-codex`, `socket`)
- `POST /ask` & `GET /ask?query=...` — NLWeb v0.55 semantic documentation retrieval (supports `prefer.streaming: true` SSE)
- `POST /api/mcp` — Streamable HTTP Docs MCP server ([server-card](/api/mcp/server-card))

## 4. Versioning, Rate Limits & Error Model

- **Authentication:** Public endpoints require no API key. Local `wsc mcp` enforces OS file ownership on `~/Library/Application Support/Wscommander/ipc/api.sock` (`0600`) inside a `0700` folder.
- **Versioning & Deprecation:** Breaking REST changes increment the URL major version (`/api/v2/`). All API responses include `API-Version: 2026-12-04`. Deprecated routes advertise RFC `Deprecation` and `Sunset` headers at least 90 days before removal.
- **Rate Limits:** Standard `RateLimit-Limit`, `RateLimit-Remaining`, `RateLimit-Reset`, and `RateLimit-Policy` headers (plus `Retry-After` on HTTP `429`).
- **Error Schema (RFC 9457):** Non-2xx responses return `Content-Type: application/problem+json` containing `type`, `title`, `status`, `code`, `detail`, `hint`, and `instance`.

## 5. Repository Agent Guides & Manifests

- Repository Agent Guide: `https://github.com/wsagency/wscommander/blob/main/AGENTS.md`
- Claude Repository Rules: `https://github.com/wsagency/wscommander/blob/main/CLAUDE.md`
- Agent Plugin Manifest: `https://github.com/wsagency/wscommander/blob/main/plugin.json`

<!-- BEGIN GENERATED USER GUIDE: edit docs/guide/*.md and run node Scripts/sync-docs.mjs -->
## User Guide

The same 10 topics ship offline in the app's Help window (`F1` or `⌘?`), where the keyboard shortcuts topic also lists your live key bindings. Each topic has its own page at `/docs/{slug}`, a Markdown twin at `/docs/{slug}.md`, and a JSON form at `GET /api/v1/docs/{slug}`, with these slugs: `getting-started`, `navigation-selection`, `viewer-editor`, `transfers-queue`, `archives-network`, `search-utilities`, `maintenance`, `automation-mcp`, `keyboard-shortcuts`, `troubleshooting`.

### Getting Started & Full Disk Access

Dual-pane workspace, macOS permissions, themes, and software updates

Tutorials · [Markdown](/docs/getting-started.md) · [Web page](/docs/getting-started) · [Edit on GitHub](https://github.com/wsagency/wscommander/edit/main/docs/guide/getting-started.md)

#### Work in two panes

WS Commander shows two independent panes side by side. Each pane has its own tabs, path bar, history, and view mode, and the layout is restored the next time you open the app. Press Tab to switch between the panes and Cmd+U to swap their locations.

- Press Cmd+T to open a tab in the active pane, Option+Cmd+Left or Option+Cmd+Right to switch tabs, and Option+Cmd+W to close a tab.
- Press Cmd+K or Shift+Cmd+P to open the **Command Palette** and run any menu or navigation command by name.
- Press Option+Cmd+1 (**Full**), Option+Cmd+2 (**Brief**), or Option+Cmd+3 (**Thumbnails**) to change the view mode of the active tab.

#### Grant Full Disk Access and set up function keys

macOS asks for permission the first time you open a standard folder such as Documents or Downloads. Grant Full Disk Access so that Find Files, folder sizing with Space, Branch View, Smart App Uninstaller, and Safe Cleaner can read protected `~/Library` and backup paths without repeated prompts.

- Choose **WS Commander > Welcome & Setup…** at any time to check Full Disk Access and open System Settings at the right page.
- If a local folder shows a macOS permission error, click **Grant Full Disk Access…** in the status bar.
- Turn on **Settings > Keyboard > Use F1–F12 as standard function keys while active** to switch the hardware function keys automatically whenever WS Commander is in front.

> **Tip:** If you leave that setting off, hold Fn while you press a function key such as F5.

#### Choose a theme, a Dock icon, and an update schedule

Open **Settings > Theme** to set the panel font and the chrome font separately and to choose one of 8 built-in themes, including Liquid Glass Light, Liquid Glass Dark, Commander Classic, Nord, Dracula, and Solarized Light. You can also build a custom preset with a live preview.

- Choose a Dock icon finish: Brushed Metal, Glass Auto, Glass White, Glass Dark, Glass Red, or Glass Blue.
- Choose **WS Commander > Check for Updates…**, or turn on the daily check in **Settings > General**. Updates are Developer ID signed and checked against their SHA-256 checksum before they are installed.

### Navigation, Selection & Folder Sizing

Tabs, volume badges, marquee drag-select, Space sizing, Branch View & Quick View

How-To Guides · [Markdown](/docs/navigation-selection.md) · [Web page](/docs/navigation-selection) · [Edit on GitHub](https://github.com/wsagency/wscommander/edit/main/docs/guide/navigation-selection.md)

#### Switch locations and volumes

The location bar and its pop-up menu group locations into **Current**, **Volumes**, **Network** (active mounts and recently used hosts), and **Recent**. Network locations show a compact `base · host` badge, and a tooltip with the protocol and server URL appears when you hover over one.

- Press Option+F1 (left pane) or Option+F2 (right pane) to open the volume switcher, then type to filter by folder name or host.
- Press Ctrl+D to open the **Directory Hotlist**, Ctrl+F8 to show or hide the **Directory Tree** sidebar, or Option+F10 to open the tree chooser.
- Type in a pane to start Quick Search or a filter, or press Ctrl+L to move to the command line at the bottom of the window.

#### Mark files and select by dragging

Marked files stay marked while you move the cursor with the arrow keys. Press Insert to mark one row, or drag a selection rectangle starting from an empty row, a secondary column, the `..` row, or the 14 pt gutter at the left edge.

- Hold Cmd, Shift, or Space while you drag to toggle or paint the selection without starting a file drag.
- Press Cmd+= or Keypad + to select a group by wildcard, and Cmd+- or Keypad - to unselect a group.
- Press Keypad * to invert the selection, and Shift+Cmd+A to deselect all.

#### Size folders and open Branch View or Quick View

Select local folders, with or without files, and press Space to calculate their total sizes in parallel. A progress spinner and the bytes counted so far appear in the **Size** column and in the status bar.

- Press Esc to cancel a size calculation. A folder reload caused by file-system changes does not interrupt a running calculation.
- Press Space on a single file to open or close Quick Look.
- Press Option+Cmd+B to open Branch View, a flat list of every file under the current folder, or Option+Shift+Cmd+B to open it for the selected folders only.
- Press Option+Cmd+Q to open the Quick View pane, which previews the file under the cursor in place of the inactive pane.

### Lister (F3) & Built-In Text Editor (F4)

6-mode read-only file inspector and atomic metadata-preserving editor

How-To Guides · [Markdown](/docs/viewer-editor.md) · [Web page](/docs/viewer-editor) · [Edit on GitHub](https://github.com/wsagency/wscommander/edit/main/docs/guide/viewer-editor.md)

#### Inspect a file in Lister

Select a file and press F3 to open it in Lister, the read-only viewer. Lister pages through large text files, binary data, images, Quick Look previews, HTML, and Markdown without loading the whole file, and it searches with Boyer–Moore–Horspool at several gigabytes per second.

- Press 1 through 5 to switch between **Text**, **Hex**, **Image**, **Preview**, and **Web** modes. Markdown files also offer a formatted **Markdown** mode.
- Press W to turn word wrap on or off, and N or P to open the next or previous file in the folder.
- Press Cmd+F or F7 to find text, Cmd+G or F3 to find the next match, and Cmd+L to go to a line number or a `0x` hexadecimal byte offset.
- Use the SHA-256 compute and validate actions to check the integrity of the file you are viewing.

#### Open a local file as text

Select one file and choose **File > Open as Text** to read its source or **File > Force Edit as Text** to use the built-in editor. These commands bypass your usual apps for this file. You can also right-click the file to choose either command.

- To make F3 and F4 use the built-in tools for matching files, enter extensions or filename patterns in **Settings > Viewer, Editor & Terminal > View as Text patterns**. These rules take priority over file extension overrides.
- Separate entries with semicolons, as in `tfstate; *.log.?; .env.*`. Matching ignores case. Use `*` for any number of characters and `?` for one.
- If Lister detects binary data, it shows **Hex**. Press 1 to inspect a read-only text approximation. The built-in editor refuses to edit binary data.

#### Edit a file

Select a local file and press F4 to edit it, or press Shift+F4 to create a text file and open it. The editor detects the text encoding and the line endings, and it can show a live Markdown preview next to the text.

- When you save, the editor writes to a temporary file next to the original, copies the POSIX permissions, ACLs, extended attributes, Finder tags, and creation date, and then replaces the original in one atomic step.
- For hard-linked files and files with restricted metadata, the editor rewrites the file through a temporary backup, so a failed save leaves the original intact.
- To use another app, or a different app for each file extension, open **Settings > Viewer, Editor & Terminal**.

#### Edit a remote text file

In a connected SFTP or FTP pane, select a text file up to 32 MiB and press F4. The built-in editor opens a private working copy. Press F4 again on the same file to return to that window.

- On SFTP, press Cmd+S to queue your changes. Follow the transfer in **Window > Show/Hide Operations**. Wait for the result in the editor title bar before disconnecting. **Uploaded** means the server confirmed the saved contents with a checksum.
- If the remote file changed, choose **Overwrite Remote** to replace the version you reviewed. WS Commander checks it again when the upload starts.
- Choose **Save Copy…** to continue editing a local file, or **Cancel** to keep your changes in the editor without replacing the server file.
- On FTP and FTPS, press Cmd+S and choose a local destination. The available FTP commands cannot guarantee private staging, preserve permissions, and prevent overwriting another writer’s changes.

> **Note:** During an SFTP save, the file name can briefly disappear while WS Commander sets the original aside. The editor checks the displaced file, the uploaded contents and the permissions. SFTP v3 cannot prevent another writer from changing either file after a check.

#### Recover a remote edit

If you remove a save from the queue, keep the editor open and press Cmd+S to retry on the same connection. If you disconnected or the result is uncertain, use **Save Copy…** to keep your changes locally.

- **Upload unconfirmed** means the editor read back your changes but could not verify the file now under that name. Without a server checksum, a read can finish on a file that someone else has already replaced. Each replacement keeps a hidden backup on the server. On close, the editor lists the paths and keeps a local copy of your latest save.
- After a failed save, the original name may be missing. WS Commander tries to restore the original only when the name is free and the server checksum and metadata still match the approved version. If the reply is lost, the app checks both names when it can.
- Refresh the remote folder and show hidden files. Check the paths in the alert. Compare the current file, the hidden backup and your local copy. Another writer may have changed the backup or replaced it with a different file.
- Restore a verified backup only if the original name is free. If another file has taken that name, keep both files and resolve the differences before removing either one.
- If you close the editor with changes still waiting for upload, note the local copy’s path in the alert. Open that file to recover your text.
- To stop pending uploads when quitting, choose **Keep Copies and Quit**. The app shows the paths of the verified copies.
- If the app cannot verify a local copy, it keeps your edits in memory and blocks quitting. Free disk space and choose **Retry** or save a copy from the open editor.

#### Review a local Git repository

Open a folder in a local Git working tree. When the branch appears in the pane header, choose **View > Git Review**. The review opens in a separate split window. Choose the command again to close it. You need Apple Git from Command Line Tools or Xcode.

- Choose **Changed Files** to compare **Staged** changes against HEAD or **Unstaged** changes against the index. A file can appear twice. Moves appear as a deletion and an addition.
- Choose **Repository Files** for all tracked paths. Select **Codebase Tree** on the right to locate a file in the index.
- Choose **Unified Diff** or **Side by Side**. A plus marks an addition and a minus marks a deletion. A ␍ marks CRLF and a ␄ marks a missing final newline.
- Select a conflict to compare **Base**, **Ours** and **Theirs** in the diff pane. Review leaves the conflict unresolved.
- Choose **Blame** to see the commit and author for each line at HEAD or at the selected revision.
- Choose **Commits** or **Stashes** and select one of the most recent 100 entries. Compare its contents with its first parent. A stash can also contain untracked files.
- Press F3 to read the working file in Lister or F4 to open it in the built-in editor. These actions always use the local working copy. Historical rows have neither action.
- Choose **Refresh** after staging files or changing branches. The diff also refreshes when the selected working file changes.

> **Note:** Review reads local Git data only. Text comparison accepts UTF-8 files up to 2 MiB per side, 50,000 lines and 16 KiB per line, with an edit distance up to 4,096. Use F3 to inspect a binary or larger working file.

### File Transfers, Parallel Queue & Direct SMB Copy

APFS clonefile, F5/F6 destination sheets, F2 Queue, Run Now & Direct Copy

How-To Guides · [Markdown](/docs/transfers-queue.md) · [Web page](/docs/transfers-queue) · [Edit on GitHub](https://github.com/wsagency/wscommander/edit/main/docs/guide/transfers-queue.md)

#### Copy and move files

Select files and press F5 to copy them or F6 to move them to the other pane. A destination sheet opens so that you can edit the target path first; for transfers between local panes you can turn the sheet off in **Settings > Operations**. Transfers start in the foreground and use APFS `clonefile` or `COPYFILE_METADATA` streaming.

- Press F2 (**Queue**) in the destination sheet or during a transfer to hand the operation to the background queue.
- Choose **Window > Show/Hide Operations** (Shift+Cmd+O) to watch throughput, open the destination of a completed transfer, or click **Run Now** to start a queued task that does not overlap a running one.
- Press F8 to move the selection to the Trash.

> **Warning:** Shift+F8 deletes the selection permanently after you confirm. Files deleted this way are not moved to the Trash.

#### Copy from a Mac to a NAS with Direct Copy (SMB)

Direct Copy is an opt-in mode that copies from a source Mac straight to a NAS share over SSH, so the file data does not pass through the Mac you are working on.

- Before any data moves, Direct Copy checks that the source and destination mounts line up. During the transfer, it detects when a source or destination file is replaced.
- You can turn on SHA-256 read-back verification of the transferred files.

### Archives & Network Servers (SMB, SFTP, FTP)

Inline ZIP/TAR browsing and mutation, 7z/RAR/TAR extraction, Bonjour & Keychain

How-To Guides · [Markdown](/docs/archives-network.md) · [Web page](/docs/archives-network) · [Edit on GitHub](https://github.com/wsagency/wscommander/edit/main/docs/guide/archives-network.md)

#### Browse and change archives

Press Return on a supported archive to open it in the pane like a folder. WS Commander writes changes to ZIP and TAR-family archives in place, so you do not unpack them first.

- Press Option+F5 to pack the selected local items into the other pane, and Option+F9 to unpack the selected archives.
- Find Files (Cmd+F) can search inside ZIP, TAR, TAR.GZ, and 7z archives, and reads up to 16 MiB of text per entry.

#### Connect to servers and network volumes

Choose **File > Connect to Server…** (Ctrl+K) to mount SMB, AFP, NFS, and WebDAV shares. To see active mounts and the servers found with Bonjour, choose **Network Volumes…** from the location menu of either pane.

- Press Ctrl+F to open a one-time SFTP or FTP connection, or Ctrl+N to connect with a saved profile.
- Passwords are stored in the macOS Keychain, never in the workspace JSON file.
- SFTP transfers use the `posix-rename@openssh.com` extension and the server checksum extensions when the server offers them.

> **Note:** WS Commander warns you when an FTP server does not support `MLST` or `MLSD`, which it relies on to transfer files safely.

### Find Files, Batch Rename, Sync & Utilities

Parallel search, multi-rename masks, directory sync, duplicates & checksums

How-To Guides · [Markdown](/docs/search-utilities.md) · [Web page](/docs/search-utilities) · [Edit on GitHub](https://github.com/wsagency/wscommander/edit/main/docs/guide/search-utilities.md)

#### Find files

Press Cmd+F to search the active pane, the selected folders, or whole local volumes. You can match file names by wildcard or regular expression, and filter by content, size, date, age, file attributes, and archive contents.

- Content search reads UTF-8, UTF-16, Latin-1, and Windows-1252 text, with case-sensitive, whole-word, and NOT options.
- Turn on **Search in archives** to look inside nested ZIP, TAR, and 7z entries.
- Save a search as a reusable JSON template, or switch to indexed Spotlight search.

#### Rename many files at once

Select files and press Shift+Cmd+M to open Batch Rename. It shows the old and new names side by side while you type.

- Combine search-and-replace pairs, regular expressions, case changes, and placeholders for name, range, counter, parent folder, and date.
- Use per-folder counters, and save the rules you reuse as presets.
- Undo restores the previous names after it checks that the files have not been modified since the rename.

#### Compare, synchronize, and verify files

Choose **Commands > Synchronize Directories…** to compare two folders recursively and review the copy and delete plan before anything changes. Press Shift+F2 to compare the folders in the two panes and highlight the differences in place.

- The **Files** menu contains **Split File…**, **Combine Files…**, **Compare by Content…** (Option+Cmd+D) for binary and text files, and **Change Attributes…** (Option+Cmd+A).
- Checksums cover CRC-32, MD5, SHA-1, SHA-256, SHA-384, SHA-512, SHA3-256, SHA3-512, and BLAKE3.
- The same menu creates symbolic links and hard links, and encodes or decodes Base64, UUE, and XXE.

### Smart App Uninstaller & Safe Cleaner

Reviewable macOS app leftover cleanup and cache/build artifact Trash purge

How-To Guides · [Markdown](/docs/maintenance.md) · [Web page](/docs/maintenance) · [Edit on GitHub](https://github.com/wsagency/wscommander/edit/main/docs/guide/maintenance.md)

#### Uninstall an app with its leftovers

Choose **Commands > Uninstall Application…**, or right-click an `.app` bundle, to see everything that belongs to the app before you remove it: bundle identifiers, Application Support, Preferences, Caches, Containers, LaunchAgents and LaunchDaemons, and `.pkg` receipts.

- WS Commander checks whether the app is still running, and it refuses to remove system paths and paths protected by SIP.
- Only the items you leave selected are removed, and they go to the Trash through the operations queue.

#### Reclaim disk space with Safe Cleaner

Choose **Commands > Safe Cleaner & Project Purge…** to find developer and system caches, old installers, and project build folders such as `node_modules`, `.build`, `DerivedData`, `target`, `dist`, `.venv`, and `Pods`.

- A build folder is offered only when a project marker, such as `package.json` or `Package.swift`, confirms what it is.
- Add a path to the whitelist to protect it permanently. The whitelist is saved as a JSON file.
- Everything you remove goes to the Trash, and you can follow the progress in the Operations window.

### CLI (wsc), Local MCP Server & Agent Guard

30-tool owner-only 0600 Unix socket automation for Claude Code, Codex & scripts

How-To Guides · [Markdown](/docs/automation-mcp.md) · [Web page](/docs/automation-mcp) · [Edit on GitHub](https://github.com/wsagency/wscommander/edit/main/docs/guide/automation-mcp.md)

#### Connect an AI agent to the local MCP server

WS Commander includes a command-line launcher, `wsc`, and a 30-tool Model Context Protocol server that you start with `wsc mcp`. Before an agent can connect, turn on **Enable local automation API (read and navigate)** in **Settings > Automation**; all three permission switches there are off by default.

- The server communicates only over the Unix domain socket `~/Library/Application Support/Wscommander/ipc/api.sock`, which has mode `0600` inside a `0700` folder. It opens no TCP listeners.
- Even when you allow file changes, protected root paths, remote changes, shell escapes, and unattended destructive operations stay blocked or wait for you to confirm them in a sheet.

```bash
ln -sf "/Applications/WS Commander.app/Contents/Resources/bin/wsc" /usr/local/bin/wsc
claude mcp add --transport stdio --scope user ws-commander -- \
  "/Applications/WS Commander.app/Contents/Resources/bin/wsc" mcp
```

#### Install Agent Guard rules

Run `wsc guard` to install rules that make AI coding assistants send deletions, copies, moves, archive operations, and bulk transfers through the WS Commander MCP tools instead of shell commands such as `rm`, `mv`, or `rsync`.

> **Tip:** Add `--dry-run` to preview the changes before anything is written.

```bash
wsc guard install claude-code --dry-run
wsc guard install codex --dry-run
```

### Keyboard Shortcuts Reference

Presets, default shortcuts, and where to see the bindings active on your Mac

Reference · [Markdown](/docs/keyboard-shortcuts.md) · [Web page](/docs/keyboard-shortcuts) · [Edit on GitHub](https://github.com/wsagency/wscommander/edit/main/docs/guide/keyboard-shortcuts.md)

#### Presets and custom shortcuts

Open **Settings > Keyboard** to choose the **Total Commander** or **macOS Standard** preset and to record your own shortcut for any command. WS Commander reports a conflict when a new shortcut is already assigned to another command.

- Turn on **Use F1–F12 as standard function keys while active** in the same settings pane to switch the hardware function keys automatically while WS Commander is in front.

#### Default shortcuts

These shortcuts are the defaults of the Total Commander preset. Your own bindings can differ if you chose another preset or recorded custom shortcuts.

- F3 inspects the selected file in Lister, and F4 edits it.
- F5 copies the selection to the other pane, and F6 moves it.
- F7 creates a folder, and F8 moves the selection to the Trash.
- F2 renames the selected entry, and Shift+Cmd+M opens Batch Rename.
- Tab switches panes, Cmd+U swaps them, and Cmd+T opens a tab.
- Cmd+F opens Find Files, and Cmd+K opens the Command Palette.
- F1 or Cmd+? opens Help.

#### Your active shortcuts

In the app, this topic ends with a list of every command and the shortcut that is active on your Mac, including your custom shortcuts. Choose **Help > Keyboard Shortcuts Reference** to open it, and type in the Help search field to filter the list.

### Troubleshooting & Reporting Issues

Diagnostic logs, settings reset, update verification & GitHub feedback

Explanation · [Markdown](/docs/troubleshooting.md) · [Web page](/docs/troubleshooting) · [Edit on GitHub](https://github.com/wsagency/wscommander/edit/main/docs/guide/troubleshooting.md)

#### Fix common problems

Most problems with permissions, updates, and network discovery are resolved by checking Full Disk Access, the update channel, or the application log. Find the entry that matches what you see.

- A folder in `~/Library` or on an external volume shows a permission error: macOS has not granted access. Grant Full Disk Access in System Settings, then click **Re-check Status** in **Welcome & Setup…**.
- **Check for Updates…** fails on version 1.0.14 or earlier: signature verification in the updater was fixed in version 1.0.15. Install the current build once from GitHub Releases; later updates install from the app.
- You need more detail, or you want a clean start: change the log level or reset all settings in **Settings > Advanced**.

#### Report a bug

Open a bug report or a feature request on GitHub, and include your WS Commander version, your macOS version, and the steps that reproduce the problem.

> **Warning:** Remove private paths, host names, and credentials from logs and screenshots before you post them.

#### License and trademarks

The WS Commander source code is open source under the MIT License. The WS Commander name, the WS monogram, the WS Agency logos, and all app icons are reserved by WEB solutions Ltd (WS Agency) and are not covered by that license. A fork or a redistributed modified version must use a different product name and replace the logos and app icons unless you have written permission. See `TRADEMARK.md` in the GitHub repository for the full policy.
<!-- END GENERATED USER GUIDE -->
