---
title: WS Commander Developer Portal — REST API, OpenAPI 3.1, MCP & NLWeb
description: Zero-auth public developer sandbox, OpenAPI 3.1 specification, Streamable HTTP Docs MCP server, NLWeb v0.55 endpoint, and WebMCP integration guide.
canonical: https://wscommander.com/developers
last-updated: 2026-12-09
---

# WS Commander Developer Portal

Public zero-auth read-only developer sandbox for querying WS Commander metadata, verified Apple Silicon benchmarks, local MCP setup configs, and machine-readable specifications.

## Zero-Auth REST API Sandbox

```bash
# Release & SHA-256 manifest
curl -sS https://wscommander.com/api/v1/release

# Filtered benchmarks with cursor pagination
curl -sS "https://wscommander.com/api/v1/benchmarks?category=search&limit=3"

# List 30 local desktop MCP tools
curl -sS "https://wscommander.com/api/v1/tools?group=read&limit=15"

# NLWeb v0.55 query
curl -sS -X POST https://wscommander.com/ask \
  -H "Content-Type: application/json" \
  -d '{"query":{"text":"How do I verify SHA-256 and setup wsc mcp?"}}'
```

## Streamable HTTP Docs MCP Server

- **Endpoint:** `https://wscommander.com/api/mcp`
- **Server Card:** [`https://wscommander.com/api/mcp/server-card`](/api/mcp/server-card)
- **Tools:** `search_wscommander_docs`, `get_release_manifest` (with MCP App resource `ui://wscommander/release-card`), `get_mcp_setup_guide`
- **Resources:** `wsc://docs/overview`, `wsc://docs/benchmarks`, `ui://wscommander/release-card`

```bash
curl -sS -X POST https://wscommander.com/api/mcp \
  -H "Content-Type: application/json" \
  -H "Accept: application/json, text/event-stream" \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}'
```

## In-Browser WebMCP (`document.modelContext.registerTool`)

Every HTML page on `https://wscommander.com` registers five read-only WebMCP tools when a supporting browser agent exposes `document.modelContext` (falling back to `navigator.modelContext` only when `document.modelContext` is unavailable):
- `get_latest_release`
- `search_wscommander_docs`
- `get_benchmarks`
- `get_mcp_setup_config`
- `list_local_mcp_tools`

## Discovery Manifests

- OpenAPI 3.1 Specification: [`/openapi.json`](/openapi.json)
- RFC 9727 API Catalog: [`/.well-known/api-catalog`](/.well-known/api-catalog)
- ARD v0.91 Catalog: [`/.well-known/ard.json`](/.well-known/ard.json)
- AI Catalog Standard v1.0: [`/.well-known/ai-catalog.json`](/.well-known/ai-catalog.json)
- Agent Skills Index v0.2.0: [`/.well-known/agent-skills/index.json`](/.well-known/agent-skills/index.json)
- A2A Agent Card: [`/.well-known/agent-card.json`](/.well-known/agent-card.json)
- NLWeb Schema Map: [`/schemamap.xml`](/schemamap.xml) · [`/feeds/schema.jsonl`](/feeds/schema.jsonl)

## Contribute to WS Commander

WS Commander is developed in the open on GitHub. The [Developer Contributor Guide](https://github.com/wsagency/wscommander/blob/main/dev-docs/contributing-guide.md) covers building without a signing identity, a tour of the codebase, recipes for adding commands and local MCP tools, running the Core tests and the isolated AppKit smoke, and debugging the automation socket. [CONTRIBUTING.md](https://github.com/wsagency/wscommander/blob/main/CONTRIBUTING.md) has the workflow, ground rules, and pull request checklist.
