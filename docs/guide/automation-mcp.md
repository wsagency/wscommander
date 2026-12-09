---
id: automation-mcp
slug: automation-mcp
helpTopicID: automationMcp
order: 8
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

## wsc Launcher & Built-In MCP Server

WS Commander ships an embedded POSIX CLI (`wsc`) and a 30-tool Model Context Protocol server (`wsc mcp`) communicating strictly over owner-only Unix domain socket ~/Library/Application Support/Wscommander/ipc/api.sock (0600 inside 0700 dir; zero TCP listeners).

- All three automation permission switches in Settings > Automation default to OFF.
- Even with mutations enabled, protected root paths, remote mutations, shell escapes, and unattended destructive operations stay blocked or require confirmation sheets.

```bash
ln -sf "/Applications/WS Commander.app/Contents/Resources/bin/wsc" /usr/local/bin/wsc
claude mcp add --transport stdio --scope user ws-commander -- \
  "/Applications/WS Commander.app/Contents/Resources/bin/wsc" mcp
```

## Agent Guard Rules (wsc guard)

Install deterministic pre-tool rules so AI coding assistants route deletions, copies, moves, archive operations, and bulk transfers through WS Commander's MCP tools instead of raw shell `rm`, `mv`, or `rsync`.

```bash
wsc guard install claude-code --dry-run
wsc guard install codex --dry-run
```
