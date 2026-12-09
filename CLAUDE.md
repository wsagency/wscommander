# CLAUDE.md — Claude Code Guide for WS Commander

Read [`AGENTS.md`](AGENTS.md) for the complete architecture, release, notarization, Cloudflare Workers, and Agentic Web rules, [`CONTEXT.md`](CONTEXT.md) for the domain glossary, [`README.md`](README.md) for product capabilities and verified benchmarks, and [`dev-docs/automation-api.md`](dev-docs/automation-api.md) for the local JSON-RPC / MCP specification.

## Key Verification Commands

```bash
# macOS App + Core suite
xcodebuild -project Wscommander.xcodeproj -scheme Wscommander -destination 'platform=macOS' test

# CLI, MCP launcher, Agent Guard, and Direct SMB Copy tests
sh Tests/wsc/test-wsc.sh && sh Tests/wsc/test-wsc-mcp.sh && sh Tests/wsc/test-wsc-guard.sh && /usr/bin/perl Tests/wsc/test-direct-copy.pl

# Generated docs (in-app Help + web guide) match docs/guide/*.md
node Scripts/sync-docs.mjs --check

# Static sites (must pass Astro type-check & build; zero new npm deps)
(cd marketing-web && npm ci && npx astro check && npm run build)
(cd design-web && npm ci && npx astro check && npm run build)
```

## Non-Negotiable Rules

1. **Core isolation:** `Sources/WscommanderCore/` must stay strictly `AppKit`-free and free of `String(localized:)`.
2. **Remotes & secrets:** Push public commits and release tags **ONLY to `github`** (`wsagency/wscommander`); NEVER push to internal `origin`. Never commit keys, credentials, `.wrangler/`, or `build/`.
3. **Cloudflare Workers:** Keep `"compatibility_date": "2026-09-25"` (pinned `wrangler@4.135.0`), `"html_handling": "drop-trailing-slash"`, and `"run_worker_first": true` in both `wrangler.jsonc` files. When updating `SKILL.md` or version numbers, synchronize all manifests and recompute the exact `sha256:` in `marketing-web/public/.well-known/agent-skills/index.json` (plus publish `server.json` via `mcp-publisher`).
4. **Single-source user guide:** Never hand-edit `Sources/WscommanderCore/HelpCatalog.swift`, `marketing-web/src/data/generatedDocs.ts`, the per-topic `marketing-web/public/docs/<slug>.md` files, `marketing-web/public/docs-search.json`, or the `GENERATED USER GUIDE` block in `marketing-web/public/docs.md`. Edit `docs/guide/*.md` following [`docs/STYLE_GUIDE.md`](docs/STYLE_GUIDE.md), run `node Scripts/sync-docs.mjs`, and confirm `node Scripts/sync-docs.mjs --check` passes.
5. **AI Agent File Guard (`wsc guard`):** Keep `Sources/wsc/wsc` byte-identical to `Scripts/agent-guard/*`. When automating file operations on a macOS workstation with `ws-commander` MCP enabled, follow [`Scripts/agent-guard/agent-policy-snippet.md`](Scripts/agent-guard/agent-policy-snippet.md) (`mcp__ws-commander__*` over raw `rm`/`mv`/`cp`/`scp`/`sftp`/`rsync`).

## Where Your Changes Appear

- `Sources/`, `Tests/`, `Wscommander.xcodeproj/`, `Scripts/` → Native macOS Universal application (`WS Commander.app`) shipped via GitHub Releases on `https://github.com/wsagency/wscommander/releases`.
- `marketing-web/` → `https://wscommander.com` (Cloudflare Worker `wscommander-marketing`; `www.` 301-redirects to apex; auto-deployed on `main` push via [`.github/workflows/deploy.yml`](.github/workflows/deploy.yml)).
- `design-web/` → `https://design.wscommander.com` (Cloudflare Worker `wscommander-design`; auto-deployed on `main` push).
- `docs/guide/*.md` → Both the in-app Help window and the user guide on `https://wscommander.com/docs/<slug>` (plus `/docs/<slug>.md`, the docs search, `/api/v1/docs`, `/api/mcp`, `/ask`), after `node Scripts/sync-docs.mjs`.
- `CHANGELOG.md` → Versioned release history for the macOS app and platform milestones.
