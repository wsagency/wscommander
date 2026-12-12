---
title: CLI (wsc), Local MCP Server & Agent Guard — WS Commander Docs
description: Use the embedded wsc command-line launcher, connect AI agents to the 30-tool local MCP server over an owner-only Unix socket, and install wsc guard rules for Claude Code and Codex.
canonical: https://wscommander.com/docs/automation-mcp
diataxis: how-to
---

<!-- GENERATED FILE — DO NOT EDIT DIRECTLY. Edit docs/guide/*.md and run node Scripts/sync-docs.mjs -->

# CLI (wsc), Local MCP Server & Agent Guard

30-tool owner-only 0600 Unix socket automation for Claude Code, Codex & scripts

How-To Guides · [Full Docs](/docs.md) · [Web page](/docs/automation-mcp) · [Edit on GitHub](https://github.com/wsagency/wscommander/edit/main/docs/guide/automation-mcp.md)

## Connect an AI agent to the local MCP server

WS Commander includes a command-line launcher, `wsc`, and a 30-tool Model Context Protocol server that you start with `wsc mcp`. Before an agent can connect, turn on **Enable local automation API (read and navigate)** in **Settings > Automation**; all three permission switches there are off by default.

- The server communicates only over the Unix domain socket `~/Library/Application Support/Wscommander/ipc/api.sock`, which has mode `0600` inside a `0700` folder. It opens no TCP listeners.
- Even when you allow file changes, protected root paths, remote changes, shell escapes, and unattended destructive operations stay blocked or wait for you to confirm them in a sheet.

```bash
ln -sf "/Applications/WS Commander.app/Contents/Resources/bin/wsc" /usr/local/bin/wsc
claude mcp add --transport stdio --scope user ws-commander -- \
  "/Applications/WS Commander.app/Contents/Resources/bin/wsc" mcp
```

## Monitor and stop automation

Click **Automation activity** at the bottom of the main window to see running requests and the last 100 calls from this app session. The bar stays visible for 15 seconds after the last client disconnects. Check **Operations** for the outcome of queued file changes.

- Click **Pause writes** to block file changes from all clients. Reading and navigation remain available. **Resume writes** applies only to new requests.
- Click **Stop automation** to disconnect all clients and close the socket. **Restart automation** reopens it using your current permissions. These controls last until you quit or turn off the API in **Settings > Automation**.
- Both actions withdraw queued automation work. A running operation stops before its next change and may finish the file it is writing. Files already changed stay changed.
- To require confirmation for Trash and deletion and refuse unattended overwrites, leave **Allow destructive operations without confirmation** off in **Settings > Automation**.

## Install Agent Guard rules

Run `wsc guard` to install rules that make AI coding assistants send deletions, copies, moves, archive operations, and bulk transfers through the WS Commander MCP tools instead of shell commands such as `rm`, `mv`, or `rsync`.

> **Tip:** Add `--dry-run` to preview the changes before anything is written.

```bash
wsc guard install claude-code --dry-run
wsc guard install codex --dry-run
```

---

Previous: [Smart App Uninstaller & Safe Cleaner](/docs/maintenance.md) · Next: [Keyboard Shortcuts Reference](/docs/keyboard-shortcuts.md) · [All topics](/docs/llms.txt)
