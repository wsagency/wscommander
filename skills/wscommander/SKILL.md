---
name: wscommander
description: Install, verify, enforce wsc guard rules, and drive WS Commander on macOS using its notarized Universal Binary release, wsc CLI, public Docs MCP, and local 30-tool wsc mcp server.
---

# WS Commander Skill

Use this skill when assisting a macOS user with installing **WS Commander**, verifying release integrity, linking `wsc`, enforcing MCP file safety via `wsc guard`, querying documentation/benchmarks, or configuring local AI automation via `wsc mcp`.

## 1. Download & Verify Latest Release

- Product: WS Commander `v1.0.12 Beta` (build `13`), MIT License (`$0 USD`)
- Archive: `https://github.com/wsagency/wscommander/releases/download/v1.0.12/WS-Commander-1.0.12-universal-notarized.zip`
- SHA-256: `fec8f3e3c1400a987ed9d77c06ce6b250053349d03a14f9efb5edc56be9e3ad1`
- Machine-readable check: `curl -sS https://wscommander.com/api/v1/release`

```bash
shasum -a 256 ~/Downloads/WS-Commander-1.0.12-universal-notarized.zip
spctl -a -vv "/Applications/WS Commander.app"
```

## 2. Configure Local `wsc mcp` (30 Tools)

Ask the user to enable **Settings -> Automation -> Enable local automation API** inside WS Commander, then configure their MCP client:

```bash
# Claude Code
claude mcp add --transport stdio --scope user ws-commander -- \
  "/Applications/WS Commander.app/Contents/Resources/bin/wsc" mcp

# Codex CLI
codex mcp add ws-commander -- \
  "/Applications/WS Commander.app/Contents/Resources/bin/wsc" mcp
```

- Socket path: `~/Library/Application Support/Wscommander/ipc/api.sock` (`0600` in `0700` dir; zero TCP listeners)
- Audit log: `~/Library/Application Support/Wscommander/automation-audit.jsonl`
- Read-only tools (14): `get_state`, `list_directory`, `get_selection`, `get_file_info`, `read_text_file`, `search_start`, `search_results`, `search_stop`, `checksum`, `compare_directories`, `list_operations`, `get_operation`, `list_commands`, `list_remote_profiles`
- View-only tools (7): `navigate_pane`, `activate_pane`, `select_entries`, `open_tab`, `close_tab`, `select_tab`, `run_command`
- File-changing tools (9, require **Allow file changes**): `copy`, `move`, `rename`, `create_directory`, `pack`, `extract`, `trash`, `delete`, `control_operation`

## 3. Enforce `ws-commander` MCP with `wsc guard`

Prevent Claude Code or Codex from bypassing `wsc mcp` via raw shell `rm`, `mv`, `cp`, `scp`, `sftp`, `rsync`, or inline Python/Node deletion scripts:

```bash
# Claude Code (~/.claude/hooks/force-wscommander.js + ~/.claude/settings.json merge with .bak)
"/Applications/WS Commander.app/Contents/Resources/bin/wsc" guard install claude-code --dry-run
"/Applications/WS Commander.app/Contents/Resources/bin/wsc" guard install claude-code

# OpenAI Codex (~/.codex/rules/wscommander.rules)
"/Applications/WS Commander.app/Contents/Resources/bin/wsc" guard install codex --dry-run
"/Applications/WS Commander.app/Contents/Resources/bin/wsc" guard install codex

# Print templates directly
wsc guard print <claude-hook|claude-settings|codex|prompt>
```

## 4. Remote Read-Only Docs MCP & REST Sandbox

- Streamable HTTP Docs MCP: `https://wscommander.com/api/mcp`
- OpenAPI 3.1 Spec: `https://wscommander.com/openapi.json`
- NLWeb v0.55 Query: `https://wscommander.com/ask`
