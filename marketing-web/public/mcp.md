---
title: WS Commander MCP Filesystem Server — Security & 30-Tool Reference
description: Connect Claude Code, Claude Desktop, and OpenAI Codex to WS Commander on macOS over an owner-only 0600 Unix socket with off-by-default switches, 30 scoped MCP tools (wsc mcp), and wsc guard.
canonical: https://wscommander.com/mcp
last-updated: 2026-12-08
---

# WS Commander MCP Filesystem Server

WS Commander gives macOS AI coding agents safe local file operations through a built-in 30-tool stdio MCP bridge (`wsc mcp`) communicating over an owner-only `0600` Unix domain socket with zero TCP ports, zero API keys, three off-by-default permission switches, and full `automation-audit.jsonl` logging.

For step-by-step setup and full parameter schemas, see [`/docs/mcp-server`](/docs/mcp-server.md).

## 1. Security Architecture vs. Cloud & Shell Alternatives

- **Owner-only Unix socket (`0600` in `0700` dir):** `~/Library/Application Support/Wscommander/ipc/api.sock` closes connections from any other OS user, opens zero TCP listeners, and requires zero API keys.
- **Three off-by-default switches:**
  1. **Enable local automation API** — required for all 14 read-only + 7 view-only tools.
  2. **Allow file changes** — additionally enables 9 queued file-changing tools (`copy`, `move`, `rename`, `create_directory`, `pack`, `extract`, `trash`, `delete`, `control_operation`).
  3. **Allow destructive operations without confirmation** — off by default, so `trash`, `delete`, and conflicting `overwrite` wait for human confirmation inside WS Commander (`awaitingConfirmation`).
- **Protected roots (`ProtectedLocations`):** `/`, top-level system directories, volume roots, and `$HOME` (even through symlinks) are refused for move, rename, Trash, and delete regardless of switches.
- **Audit trail & Keychain isolation:** Every tool call appends to `~/Library/Application Support/Wscommander/automation-audit.jsonl`; passwords and Keychain secrets are never exposed.

| Security Control | WS Commander (`wsc mcp`) | Raw Shell (`Bash rm/mv/cp`) | Cloud / TCP-Exposed MCP |
| --- | --- | --- | --- |
| **Transport boundary** | Owner-only `0600` Unix socket + local stdio (`0` TCP ports) | Unrestricted child shell processes | Often HTTP/SSE localhost or cloud endpoints |
| **Default state** | All 3 permission switches off by default | Immediate full POSIX write & delete rights | Often ships enabled on allowed paths |
| **Destructive confirmation** | `trash`/`delete` show UI confirmation unless Switch 3 on | `rm -rf` deletes permanently without recovery | Direct `unlink`/`rmdir` with zero prompt |
| **Protected roots & symlinks** | Blocks `/`, system dirs, volume roots, `$HOME` (symlinks resolved) | Only macOS SIP stops `~` or volume wipes | Varies by implementation |
| **Bypass guardrails** | `wsc guard` blocks raw `rm`/`mv`/`cp`/`scp`/`sftp`/`rsync` | None | None |
| **Audit & credentials** | JSONL log; zero API keys; Keychain secrets hidden | Shell history; shell env & SSH keys accessible | Token/API-key lifecycle outside app |

## 2. Copy-Paste Client Setup

Enable **WS Commander -> Settings -> Automation** first:

```bash
# Claude Code
claude mcp add --transport stdio --scope user ws-commander -- \
  "/Applications/WS Commander.app/Contents/Resources/bin/wsc" mcp

# OpenAI Codex CLI
codex mcp add ws-commander -- \
  "/Applications/WS Commander.app/Contents/Resources/bin/wsc" mcp
```

Claude Desktop JSON (`~/Library/Application Support/Claude/claude_desktop_config.json`):

```json
{
  "mcpServers": {
    "ws-commander": {
      "command": "/Applications/WS Commander.app/Contents/Resources/bin/wsc",
      "args": ["mcp"]
    }
  }
}
```

OpenAI Codex TOML (`~/.codex/config.toml`):

```toml
[mcp_servers.ws-commander]
command = "/Applications/WS Commander.app/Contents/Resources/bin/wsc"
args = ["mcp"]
```

## 3. Enforce `wsc mcp` with `wsc guard`

Prevent Claude Code or OpenAI Codex from falling back to raw `rm`, `mv`, `cp`, `scp`, `sftp`, `rsync`, or inline Python/Node deletion scripts:

```bash
"/Applications/WS Commander.app/Contents/Resources/bin/wsc" guard install claude-code --dry-run
"/Applications/WS Commander.app/Contents/Resources/bin/wsc" guard install claude-code
"/Applications/WS Commander.app/Contents/Resources/bin/wsc" guard install codex
```

## 4. Public Remote Docs MCP (`https://wscommander.com/api/mcp`)

- **Transport:** Streamable HTTP (`POST /api/mcp`), zero authentication required
- **Server Card:** [`/.well-known/mcp/server-card.json`](/.well-known/mcp/server-card.json) and [`/api/mcp/server-card`](/api/mcp/server-card)
- **Tools (`3`):** `search_wscommander_docs`, `get_release_manifest`, `get_mcp_setup_guide`
- **Resources (`3`):** `wsc://docs/overview`, `wsc://docs/benchmarks`, `ui://wscommander/release-card`

## 5. All 30 Local MCP Tools (Scopes & Defaults)

| Tool | Scope | Permission Switch | Default | Purpose |
| --- | --- | --- | --- | --- |
| `get_state` | Read-only | Enable local automation API | Off (Switch 1) | Active/inactive pane locations, tabs, cursor, and active permissions. |
| `list_directory` | Read-only | Enable local automation API | Off (Switch 1) | List pane or local/archive/remote folder entries with paging. |
| `get_selection` | Read-only | Enable local automation API | Off (Switch 1) | Marked entries and cursor item of a pane. |
| `get_file_info` | Read-only | Enable local automation API | Off (Switch 1) | File/folder stat, dates, POSIX mode, owner/group, and symlink target. |
| `read_text_file` | Read-only | Enable local automation API | Off (Switch 1) | Bounded text slice via Lister decoder; binary files refused. |
| `search_start` | Read-only | Enable local automation API | Off (Switch 1) | Start async filename/regex/content search and return `searchId`. |
| `search_results` | Read-only | Enable local automation API | Off (Switch 1) | Poll search state and paginated matches. |
| `search_stop` | Read-only | Enable local automation API | Off (Switch 1) | Cancel active background search job. |
| `checksum` | Read-only | Enable local automation API | Off (Switch 1) | Compute CRC-32, MD5, SHA-1, SHA-256, SHA-512, SHA3, or BLAKE3 digest. |
| `compare_directories` | Read-only | Enable local automation API | Off (Switch 1) | Compare two local folders and preview sync actions read-only. |
| `list_operations` | Read-only | Enable local automation API | Off (Switch 1) | List queued, running, paused, and completed queue operations. |
| `get_operation` | Read-only | Enable local automation API | Off (Switch 1) | Inspect operation progress, conflicts, and per-item outcomes. |
| `list_commands` | Read-only | Enable local automation API | Off (Switch 1) | List built-in command IDs and `run_command` availability. |
| `list_remote_profiles` | Read-only | Enable local automation API | Off (Switch 1) | List FTP/SFTP profile metadata without secrets. |
| `navigate_pane` | View-only | Enable local automation API | Off (Switch 1) | Change pane folder or run `up`/`home`/`back`/`forward`/`refresh`. |
| `activate_pane` | View-only | Enable local automation API | Off (Switch 1) | Focus left, right, active, or inactive pane. |
| `select_entries` | View-only | Enable local automation API | Off (Switch 1) | Mark or unmark pane entries by name or wildcard mask. |
| `open_tab` | View-only | Enable local automation API | Off (Switch 1) | Open and focus a new folder tab in a pane. |
| `close_tab` | View-only | Enable local automation API | Off (Switch 1) | Close a tab by index or active tab. |
| `select_tab` | View-only | Enable local automation API | Off (Switch 1) | Switch to a pane tab by index. |
| `run_command` | View-only | Enable local automation API | Off (Switch 1) | Run allow-listed non-mutating UI/view commands. |
| `copy` | File change | Allow file changes | Off (Switch 2) | Queue copy/extract/upload/download via Darwin `clonefile`/`fcopyfile`. |
| `move` | File change | Allow file changes | Off (Switch 2) | Queue move; removes source only after verified completion. |
| `rename` | File change | Allow file changes | Off (Switch 2) | Queue rename within parent folder with conflict sheet protection. |
| `create_directory` | File change | Allow file changes | Off (Switch 2) | Create directory without replacing existing entries. |
| `pack` | File change | Allow file changes | Off (Switch 2) | Create ZIP, TAR, compressed TAR, or 7z archive via parallel workers. |
| `extract` | File change | Allow file changes | Off (Switch 2) | Extract archives into local folder with zip-slip protection. |
| `trash` | File change | Allow file changes (+ confirm) | Off (Switch 2 + sheet) | Move entries to macOS Trash with protected-root & sheet confirmation. |
| `delete` | File change | Allow file changes (+ confirm) | Off (Switch 2 + sheet) | Permanently delete outside protected roots with confirmation sheet. |
| `control_operation` | File change | Allow file changes | Off (Switch 2) | Pause, resume, cancel, or remove an automation operation. |
