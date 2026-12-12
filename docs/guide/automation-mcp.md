---
id: automation-mcp
slug: automation-mcp
helpTopicID: automationMcp
order: 8
diataxis: how-to
category: Automation
title: CLI (wsc), Local MCP Server & Agent Guard
subtitle: 30-tool owner-only 0600 Unix socket automation for Claude Code, Codex & scripts
symbolName: terminal
keywords:
  - wsc
  - cli
  - mcp
  - wsc mcp
  - wsc guard
  - api.sock
  - automation
  - claude code
  - claude desktop
  - codex
  - unix socket
  - security
  - audit log
summary: Use the embedded wsc command-line launcher, connect AI agents to the 30-tool local MCP server over an owner-only Unix socket, and install wsc guard rules for Claude Code and Codex.
---

## Connect an AI agent to the local MCP server

WS Commander includes a command-line launcher, `wsc`, and a 30-tool Model Context Protocol server that you start with `wsc mcp`. Before an agent can connect, turn on **Enable local automation API (read and navigate)** in **Settings > Automation**; all three permission switches there are off by default.

- The server communicates only over the Unix domain socket `~/Library/Application Support/Wscommander/ipc/api.sock`, which has mode `0600` inside a `0700` folder. It opens no TCP listeners.
- Even when you allow file changes, protected root paths, remote changes, shell escapes, and unattended destructive operations stay blocked or wait for you to confirm them in a sheet.

```bash
ln -sf "/Applications/WS Commander.app/Contents/Resources/bin/wsc" /usr/local/bin/wsc
claude mcp add --transport stdio --scope user ws-commander -- \
  "/Applications/WS Commander.app/Contents/Resources/bin/wsc" mcp
```

## Install Agent Guard rules

Run `wsc guard` to install rules that make AI coding assistants send deletions, copies, moves, archive operations, and bulk transfers through the WS Commander MCP tools instead of shell commands such as `rm`, `mv`, or `rsync`.

> **Tip:** Add `--dry-run` to preview the changes before anything is written.

```bash
wsc guard install claude-code --dry-run
wsc guard install codex --dry-run
```

## Run a saved sync from Terminal

Save a uniquely named local or mounted profile in **Commands > Synchronize Directories…** while both folders are available. Use the exact name with `wsc sync --profile`. The command runs without opening a window. It needs no MCP connection or schedule.

- The command adds new items. A replacement, removal, rename, type mismatch or conflict stops the plan for manual review.
- Exit status `0` means success, `1` means the run stopped and `2` means invalid arguments. Check `~/Library/Application Support/Wscommander/Sync/runs.log` for the time, profile ID, trigger and result.
- To open a folder named `sync`, use `wsc ./sync`.

```bash
wsc sync --profile "Photo archive"
```
