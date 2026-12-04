---
title: WS Commander Agent Integration Guide
description: How AI agents discover WS Commander capabilities, verify releases, call public read-only APIs, and safely connect to the local 30-tool wsc mcp server on macOS.
canonical: https://wscommander.com/agents.md
last-updated: 2026-12-04
---

# WS Commander Agent Integration Guide

This guide documents every machine-readable surface exposed by `https://wscommander.com` as well as how to configure a coding agent to drive the native macOS desktop app via `wsc mcp`.

## 1. Discovery & Content Negotiation

- `GET https://wscommander.com/` (or any content page `/docs`, `/developers`, `/mcp`, `/pricing`, `/about`, `/contact`, `/privacy`) with `Accept: text/markdown` returns clean Markdown with `Content-Type: text/markdown; charset=utf-8` and `Vary: Accept`.
- Appending `.md` directly (e.g. `https://wscommander.com/index.md` or `https://wscommander.com/docs.md`) always serves the same canonical Markdown document.
- Missing paths requested with `Accept: text/markdown` return HTTP `404` with a structured Markdown body directing you back to `/llms.txt`, `/openapi.json`, and `/sitemap.xml`.
- Machine-readable manifests live at `/.well-known/ard.json`, `/.well-known/ai-catalog.json`, `/.well-known/api-catalog`, `/.well-known/agent-skills/index.json`, `/.well-known/agent-card.json`, and `/.well-known/mcp/server-card.json`.

## 2. Calling the Public Read-Only REST API & NLWeb `/ask`

No API key or account is required for public documentation queries:

```bash
# Release & SHA-256 manifest
curl -sS https://wscommander.com/api/v1/release

# Apple Silicon benchmarks (paginated)
curl -sS "https://wscommander.com/api/v1/benchmarks?category=search&limit=5"

# List all 30 local desktop MCP tools
curl -sS "https://wscommander.com/api/v1/tools?group=all"

# NLWeb v0.55 search (add "prefer":{"streaming":true} for SSE)
curl -sS -X POST https://wscommander.com/ask \
  -H "Content-Type: application/json" \
  -d '{"query":{"text":"How does Direct SMB Copy work?"}}'
```

## 3. Connecting to the Remote Docs MCP Server (`https://wscommander.com/api/mcp`)

Use Streamable HTTP (`POST https://wscommander.com/api/mcp`) for zero-auth documentation lookup:

1. Send JSON-RPC `initialize` (protocol `2025-11-25` or `2025-06-18`).
2. Call `tools/list` (`search_wscommander_docs`, `get_release_manifest`, `get_mcp_setup_guide`).
3. Call `resources/list` / `resources/read` (`wsc://docs/overview`, `wsc://docs/benchmarks`, and MCP App interactive card `ui://wscommander/release-card`).

## 4. Installing & Wiring Local Desktop `wsc mcp` on macOS

1. Download `https://github.com/wsagency/wscommander/releases/download/v1.0.9/WS-Commander-1.0.9-universal-notarized.zip`.
2. Verify SHA-256 equals `0b011194eb75273ab02ac149a6273a9c0605afcbc27c29c5b758e2b8e3ff75a5`.
3. Install `WS Commander.app` into `/Applications` and ask the user to enable **Settings -> Automation -> Enable local automation API**.
4. Register the stdio bridge:

```bash
claude mcp add --transport stdio --scope user ws-commander -- \
  "/Applications/WS Commander.app/Contents/Resources/bin/wsc" mcp
```
