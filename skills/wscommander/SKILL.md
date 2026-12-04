---
name: wscommander
description: Install, verify, and drive WS Commander on macOS using its notarized Universal Binary release, wsc CLI, public Docs MCP, and local 30-tool wsc mcp server.
---

# WS Commander Skill

Use this skill when assisting a macOS user with installing **WS Commander**, verifying release integrity, linking `wsc`, querying documentation/benchmarks, or configuring local AI automation via `wsc mcp`.

## 1. Download & Verify Latest Release

- Product: WS Commander `v1.0.9 Beta` (build `10`), MIT License (`$0 USD`)
- Archive: `https://github.com/wsagency/wscommander/releases/download/v1.0.9/WS-Commander-1.0.9-universal-notarized.zip`
- SHA-256: `0b011194eb75273ab02ac149a6273a9c0605afcbc27c29c5b758e2b8e3ff75a5`
- Machine-readable check: `curl -sS https://wscommander.com/api/v1/release`

```bash
shasum -a 256 ~/Downloads/WS-Commander-1.0.9-universal-notarized.zip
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

## 3. Remote Read-Only Docs MCP & REST Sandbox

- Streamable HTTP Docs MCP: `https://wscommander.com/api/mcp`
- OpenAPI 3.1 Spec: `https://wscommander.com/openapi.json`
- NLWeb v0.55 Query: `https://wscommander.com/ask`
