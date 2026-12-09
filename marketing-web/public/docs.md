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
curl -LO "https://github.com/wsagency/wscommander/releases/download/v1.0.15/WS-Commander-1.0.15-universal-notarized.zip"
shasum -a 256 "WS-Commander-1.0.15-universal-notarized.zip"
# Expected: de6312e03c55a785798012460af066a44d23ff1d29591cc16b18784cada6e858

unzip -q "WS-Commander-1.0.15-universal-notarized.zip"
mv "WS Commander.app" /Applications/
spctl -a -vv "/Applications/WS Commander.app"
```

Every build (`v1.0.15 Beta`, build `16`) targets macOS `13.0+` (Universal `arm64` + `x86_64`), is signed with Developer ID (`WEB rjesenja d.o.o.`), and notarized by Apple.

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
- `GET /api/v1/docs/{slug}` — Fetch one documentation topic (`overview`, `install-and-verify`, `local-mcp-server`, `agent-file-guard`, `public-api-and-docs-mcp`, `benchmarks`, `pricing-and-license`, `privacy-and-company`)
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

The same 10 topics ship offline in the app's Help window (`F1` or `⌘?`), where the keyboard shortcuts topic also lists your live key bindings. Each topic is available as JSON from `GET /api/v1/docs/{slug}` with these slugs: `getting-started`, `navigation-selection`, `viewer-editor`, `transfers-queue`, `archives-network`, `search-utilities`, `maintenance`, `automation-mcp`, `keyboard-shortcuts`, `troubleshooting`.

### Getting Started & Full Disk Access

Dual-pane workspace, macOS permissions, themes, and software updates

#### Dual-Pane Architecture

WS Commander presents two independent side-by-side panes with per-tab view modes, path bars, history, and persistent layouts. Press Tab to switch focus between left and right panes, and use Cmd+U to swap their locations.

- Press Cmd+T to open a tab in the active pane, Option+Cmd+Left/Right to switch tabs, and Option+Cmd+W to close a tab.
- Use Cmd+K or Shift+Cmd+P to open the Command Palette and run any menu or navigation action by name.
- Press Option+Cmd+1 (Full), Option+Cmd+2 (Brief), or Option+Cmd+3 (Thumbnails) to change the active tab display mode.

#### Full Disk Access & Hardware Function Keys

Standard folders trigger normal macOS permission sheets. Granting Full Disk Access lets Find Files, Space folder sizing, Branch View, Smart App Uninstaller, and Safe Cleaner read protected ~/Library and backup paths without repeated prompts.

- Open WS Commander > Welcome & Setup… anytime to verify Full Disk Access and jump straight to System Settings.
- If a local folder hits a macOS permission error, use the status bar Grant Full Disk Access… button.
- Enable Settings > Keyboard > Use F1–F12 as standard function keys while active to switch hardware F-keys automatically whenever WS Commander is focused.

#### Themes, Dock Icons & Software Updates

Customize Panel and Chrome fonts separately, choose from 8 built-in themes (including Liquid Glass Light/Dark, Commander Classic, Nord, Dracula, and Solarized Light) or build a live-preview custom preset in Settings > Theme.

- Choose among Brushed Metal, Glass Auto, Glass White, Glass Dark, Glass Red, or Glass Blue app icon finishes.
- Use WS Commander > Check for Updates… (or enable daily background checks in Settings > General) to download Developer ID signed & SHA-256 verified updates.

### Navigation, Selection & Folder Sizing

Tabs, volume badges, marquee drag-select, Space sizing, Branch View & Quick View

#### Locations, Server Badges & Tooltips

The pane location bar and popup menu group locations into Current, Volumes, Network (active mounts + remembered recent hosts), and Recent, displaying compact base · host badges and detailed hover tooltips with protocol and server URL.

- Press Option+F1 (left pane) or Option+F2 (right pane) to open the volume switcher and filter by folder name or host.
- Press Ctrl+D for Directory Hotlist, Ctrl+F8 to toggle the sidebar Directory Tree, or Option+F10 to open the tree chooser sheet.
- Type directly in a pane for Quick Search / Filter, or press Ctrl+L to focus the bottom shell command line.

#### Commander Marking & Marquee Drag Selection

Selection stays sticky while moving the cursor with arrow keys. Mark individual rows with Insert or rubber-band drag across empty rows, secondary columns, the '..' row, or the 14 pt left gutter.

- Hold Cmd, Shift, or Space while dragging to toggle or paint row selections without triggering Finder file drag.
- Use Cmd+= / Keypad + and Cmd+- / Keypad - for wildcard Select/Unselect Group, Keypad * to invert, and Shift+Cmd+A to Deselect All.

#### Fast Parallel Folder Sizing, Branch View & Quick View

Press Space on selected local folders (even mixed with files) to compute recursive sizes in parallel via Darwin getattrlistbulk. Live progress spinners and partial byte counts render directly inside the Size column and status bar.

- Press Esc to cancel active recursive folder sizing at any time; ambient FSEvents reloads preserve running calculations.
- Press Space on a single regular file to toggle system Quick Look.
- Press Option+Cmd+B for Branch View (Option+Shift+Cmd+B for selected folders), or Option+Cmd+Q for the split Quick View Pane.

### Lister (F3) & Built-In Text Editor (F4)

6-mode read-only file inspector and atomic metadata-preserving editor

#### Read-Only F3 Lister Modes

Press F3 to inspect large text files, binary dumps, images, Quick Look previews, HTML, or Markdown with bounded random-access paging and multi-GB/s Boyer–Moore–Horspool search.

- Press 1–5 to switch between Text, Hex, Image, Preview, and Web modes; Markdown files also render a formatted Markdown mode.
- Press W to toggle word wrap, N/P for next/previous sibling file, Cmd+F (or F7) to Find, Cmd+G / F3 for Find Next, and Cmd+L to jump to a line or 0x hex byte offset.
- Verify file integrity directly in the Lister using explicit SHA-256 Compute and Validate actions.

#### Atomic Metadata-Preserving F4 Editor

Press F4 to edit the selected local file (or Shift+F4 to create and open a new text file) with automatic encoding and line-ending detection plus an optional live Markdown split preview.

- Saving stages changes into a sibling temporary file, copies POSIX permissions, ACLs, extended attributes, Finder tags, and creation timestamps, and atomically swaps it into place.
- Hard-linked or restricted-metadata files rewrite safely via a temporary backup so failed saves never corrupt originals.
- Configure external viewer/editor apps or per-extension overrides in Settings > Viewer, Editor & Terminal.

### File Transfers, Parallel Queue & Direct SMB Copy

APFS clonefile, F5/F6 destination sheets, F2 Queue, Run Now & Direct Copy

#### Foreground F5/F6, F2 Queue & Parallel Run Now

F5 Copies and F6 Moves open an editable destination sheet between local panes (toggleable in Settings > Operations) and start cleanly in the foreground using APFS clonefile or COPYFILE_METADATA streaming.

- Press Queue (F2) during F5/F6 setup or mid-transfer to hand an operation off to the background queue.
- Open Window > Show/Hide Operations (Shift+Cmd+O) to monitor active throughput, inspect Completed destination links, or click Run Now on non-overlapping queued tasks.
- F8 moves to Trash by default; Shift+F8 deletes permanently after explicit confirmation.

#### Direct Copy (SMB) Offload

Opt-in Direct Copy orchestrates copies directly from a source Mac to a destination NAS share over SSH without bouncing file bytes through the controlling workstation.

- Validates source/destination mount alignment before transferring bytes and detects concurrent source/destination replacements.
- Supports optional SHA-256 readback verification of transferred files.

### Archives & Network Servers (SMB, SFTP, FTP)

Inline ZIP/TAR browsing and mutation, 7z/RAR/TAR extraction, Bonjour & Keychain

#### Working Inside Archives

Press Return on supported archives to browse their contents right inside a pane just like normal folders. Native writers support safe in-place ZIP and TAR-family updates.

- Press Option+F5 to Pack selected local items into the target pane and Option+F9 to Unpack selected archives.
- Find Files (Cmd+F) can also scan inside ZIP, TAR, TAR.GZ, and 7z archives (up to 16 MiB per entry for text content).

#### Remote Connections & Network Volumes

Connect to SMB, AFP, NFS, and WebDAV shares with File > Connect to Server… (Ctrl+K) or manage active mounts and Bonjour discovery via Network Volumes… in any pane location menu.

- Use Ctrl+F for ad-hoc SFTP/FTP connections and Ctrl+N for saved profiles; credentials are stored in macOS Keychain, never workspace JSON.
- Transfers respect SFTP posix-rename@openssh.com and server checksum extensions, warning whenever an FTP server lacks MLST/MLSD safety proof.

### Find Files, Batch Rename, Sync & Utilities

Parallel search, multi-rename masks, directory sync, duplicates & checksums

#### Find Files (Cmd+F)

Search active panes, selected directories, or entire local volumes by wildcard/regex filenames, content (UTF-8, UTF-16, Latin-1, Windows-1252, case/whole-word/NOT), size, date, age, file attributes, and archive contents.

- Enable Search in archives to inspect nested ZIP, TAR, and 7z entries.
- Save reusable JSON templates or switch to Indexed Spotlight search when desired.

#### Batch Rename (Shift+Cmd+M) & Utilities

Batch Rename offers live old/new previews, search/replace pairs, regex, placeholders for name/range/counter/parent/date, case modes, per-folder counters, saved presets, and mtime-checked Undo.

- Commands > Synchronize Directories… compares folders recursively with reviewable Copy/Delete plans and Shift+F2 Compare Directories highlights differences directly in the panes.
- Files menu includes Split/Combine, Binary/Text Content Compare (Option+Cmd+D), Checksums (CRC-32, MD5, SHA-1/256/384/512, SHA3-256/512, BLAKE3), Change Attributes (Option+Cmd+A), and Symlink/Hardlink/Base64/UUE/XXE tools.

### Smart App Uninstaller & Safe Cleaner

Reviewable macOS app leftover cleanup and cache/build artifact Trash purge

#### Smart App Uninstaller

Open Commands > Uninstall Application… (or right-click an .app bundle) to inspect bundle identifiers, Application Support, Preferences, Caches, Containers, LaunchAgents/Daemons, and .pkg receipts before cleanup.

- Checks for running app processes and enforces system/SIP protection automatically.
- Removes only the items you keep checked and routes deletions safely through WS Commander's Trash queue.

#### Safe Cleaner & Project Purge

Open Commands > Safe Cleaner & Project Purge… to reclaim space across safe developer/system caches, old installers, and marker-verified project build directories (node_modules, .build, DerivedData, target, dist, .venv, Pods).

- Every purgeable build folder requires verified project markers (such as package.json or Package.swift) before selection.
- Protect paths permanently with the persistent JSON whitelist; all deletions go through Trash with live operation tracking.

### CLI (wsc), Local MCP Server & Agent Guard

30-tool owner-only 0600 Unix socket automation for Claude Code, Codex & scripts

#### wsc Launcher & Built-In MCP Server

WS Commander ships an embedded POSIX CLI (`wsc`) and a 30-tool Model Context Protocol server (`wsc mcp`) communicating strictly over owner-only Unix domain socket ~/Library/Application Support/Wscommander/ipc/api.sock (0600 inside 0700 dir; zero TCP listeners).

- All three automation permission switches in Settings > Automation default to OFF.
- Even with mutations enabled, protected root paths, remote mutations, shell escapes, and unattended destructive operations stay blocked or require confirmation sheets.

```bash
ln -sf "/Applications/WS Commander.app/Contents/Resources/bin/wsc" /usr/local/bin/wsc
claude mcp add --transport stdio --scope user ws-commander -- \
  "/Applications/WS Commander.app/Contents/Resources/bin/wsc" mcp
```

#### Agent Guard Rules (wsc guard)

Install deterministic pre-tool rules so AI coding assistants route deletions, copies, moves, archive operations, and bulk transfers through WS Commander's MCP tools instead of raw shell `rm`, `mv`, or `rsync`.

```bash
wsc guard install claude-code --dry-run
wsc guard install codex --dry-run
```

### Keyboard Shortcuts Reference

Live active bindings reflecting your chosen preset and custom overrides

#### Presets & Customization

WS Commander supports both Total Commander and macOS Standard presets under Settings > Keyboard, with per-command shortcut recording and automatic conflict detection. The table below shows your currently active shortcuts.

- Hardware F1–F12 switching can be automated per-app under Settings > Keyboard.
- Type in the Search field above to filter commands and shortcuts live.

### Troubleshooting & Reporting Issues

Diagnostic logs, settings reset, update verification & GitHub feedback

#### Common Checks

Most permission, update, or network discovery hiccups resolve quickly by verifying macOS Full Disk Access, checking the active Update channel, or inspecting application logs.

- Permission errors on ~/Library or external volumes: grant Full Disk Access in System Settings and click Re-check Status in Welcome & Setup….
- Logging & resets: adjust log verbosity or reset settings cleanly in Settings > Advanced.
- Note on older betas (<= 1.0.14): auto-updater signature verification was fixed in v1.0.15; update older builds once manually from GitHub Releases so subsequent updates work via Check for Updates….

#### Reporting Bugs on GitHub

Found a regression or want to suggest an improvement? Open a bug report or feature request on GitHub with your WS Commander version, macOS version, and reproduction steps (redacting any private paths or credentials).

#### License & Trademarks

The WS Commander source code is open source under the MIT License. The WS Commander name, the WS monogram and WS Agency logos, and all app icons are reserved by WEB solutions Ltd (WS Agency) and are not covered by that license. Forks and redistributions of modified versions must use a different product name and replace the logos and app icons unless written permission is granted. See TRADEMARK.md in the GitHub repository for the full policy.
<!-- END GENERATED USER GUIDE -->
