# AGENTS.md — AI Coding Agent & Operations Guide for WS Commander

Welcome to **WS Commander** — the free, MIT-licensed native macOS (`13.0+`, Universal `arm64` + `x86_64`) dual-pane file manager written in pure Swift 5 and AppKit with zero third-party dependencies.

## Quick Links

- Product homepage & agent index: https://wscommander.com · https://wscommander.com/llms.txt · https://wscommander.com/llms-full.txt
- API & CLI documentation: https://wscommander.com/docs · https://wscommander.com/developers · https://wscommander.com/openapi.json
- MCP Guide & Local Bridge: https://wscommander.com/mcp · [Local Automation Spec](dev-docs/automation-api.md)
- Public Docs MCP Server (Streamable HTTP, zero auth): https://wscommander.com/api/mcp
- Official MCP Registry (`com.wscommander/docs`): https://registry.modelcontextprotocol.io/v0.1/servers?search=com.wscommander/docs
- Design System: https://design.wscommander.com · https://design.wscommander.com/llms.txt

## Repository Architecture & Core Rules

1. **`Sources/WscommanderCore/` (`WscommanderCore` framework)**
   - Headless core library — MUST remain strictly **`AppKit`-free** and free of UI localization calls (`String(localized:)`).
   - Direct Darwin syscalls & high-throughput hot paths (zero third-party dependencies):
     - `getattrlistbulk` (256 KiB buffer) directory listing & `SearchCriteria` / `LocalDirectorySearcher` pruning
     - APFS `clonefile` + `fcopyfile(COPYFILE_DATA)` + descriptor-relative `openat`
     - Boyer–Moore–Horspool raw-byte search + `Darwin.memchr` line indexing (`PagedFileReader`), zero-regex `FileNamePattern.Matcher`
     - `zlib.crc32_z` CRC-32, zero-allocation `BLAKE3`, `CryptoKit` SHA-3 dispatch on macOS 26+, bounded parallel ZIP DEFLATE (`ZipArchiveWriter`)
     - `memcmp` binary compare, linear-space `LinearMyers` text diff, parallel `DuplicateFinder`
     - 32-request `SFTPClient` pipeline, `FTPClient` (`MLST`/`MLSD`), `AppUninstaller`, `SafeCleaner`, `ProtectedLocations`
2. **`Sources/WscommanderApp/` (`WS Commander.app`)**
   - Native AppKit dual-pane UI (`macOS 13.0+`), F1–F12 IOKit automatic function-key switcher, 5 embedded Dock icon finishes, Liquid Glass themes, first-launch Onboarding & Full Disk Access prompt, Smart App Uninstaller, Safe Cleaner & Project Purge, and Settings › Automation.
3. **`Sources/wsc/`, `Scripts/agent-guard/` & Automation Server**
   - Embedded CLI script (`/Applications/WS Commander.app/Contents/Resources/bin/wsc`) in pure POSIX `/bin/sh` (`set -u`, zero external runtime deps for folder opening & `wsc mcp`).
   - `mcp` and `guard` are **reserved first arguments** (open literal folders via `wsc ./mcp` and `wsc ./guard`).
   - `wsc mcp` spawns `Contents/Helpers/wsc-mcp` over owner-only Unix domain socket `~/Library/Application Support/Wscommander/ipc/api.sock` (`0600` inside `0700` dir; zero TCP listeners).
   - `wsc guard` (`print` / `install claude-code|codex [--dry-run]`): embedded payloads in `Sources/wsc/wsc` MUST stay byte-identical to `Scripts/agent-guard/` (`force-wscommander.js`, `claude-settings.json`, `codex-wscommander.rules`, `agent-policy-snippet.md`), enforced by `Tests/wsc/test-wsc-guard.sh`. Installs MUST stay non-destructive, validate existing JSON before touching `~/.claude/settings.json` (backing up `.bak`), and remain idempotent.
4. **`docs/guide/*.md` (single-source user guide) & `Scripts/sync-docs.mjs`**
   - One Markdown file per `HelpTopicID` is the only place user-guide text is written; [`docs/STYLE_GUIDE.md`](docs/STYLE_GUIDE.md) says how to write it and which `diataxis` kind (`tutorials`, `how-to`, `reference`, `explanation`) each topic declares. `node Scripts/sync-docs.mjs` (Node stdlib only) generates `Sources/WscommanderCore/HelpCatalog.swift`, `marketing-web/src/data/generatedDocs.ts` (`DIATAXIS_META` and `GUIDE_TOPICS` for the docs portal at `/docs/<slug>`, `GUIDE_DOC_ARTICLES` appended to `DOC_ARTICLES` in `worker/data.ts`), one `marketing-web/public/docs/<slug>.md` per topic, the docs search index `marketing-web/public/docs-search.json`, and the `GENERATED USER GUIDE` block of `marketing-web/public/docs.md`.
   - NEVER edit those generated outputs by hand: edit `docs/guide/*.md`, run the script, and commit source and outputs together. CI fails on drift (`node Scripts/sync-docs.mjs --check`). The search index also covers the numbered sections of `public/docs.md` and `public/docs/mcp-server.md` and every tool in `src/data/mcpTools.ts`, so rerun the script after editing those files too.
5. **`marketing-web/` (`wscommander.com`) & `design-web/` (`design.wscommander.com`)**
   - Astro 5 static SSG + Cloudflare Workers (`ASSETS` binding + Markdown content negotiation + REST `/api/v1/*` + Streamable HTTP `/api/mcp` + NLWeb `/ask` + WebMCP).
   - Deployed automatically on push to `main` on GitHub via [`.github/workflows/deploy.yml`](.github/workflows/deploy.yml).

## AI Agent File Safety Policy

When working on macOS with WS Commander running and enabled in **Settings › Automation**, AI agents should route non-trivial file deletions (`trash` preferred over `delete`), copies, moves, renames, archive pack/extract, large searches, checksums, and SFTP/FTP remote transfers through the `ws-commander` MCP tools (`mcp__ws-commander__*`) rather than raw shell `rm`, `mv`, `cp`, `ditto`, `rsync`, `scp`, `sftp`, or inline Python/Node removal scripts. Install deterministic harness guards via `wsc guard install claude-code` or `wsc guard install codex` (preview with `--dry-run`).

## Build & Verification Commands

```bash
# macOS Core + App unit tests
xcodebuild -project Wscommander.xcodeproj -scheme Wscommander -destination 'platform=macOS' test

# Headless Core tests only (note: on macOS 27.2+, ZipArchiveTests.testBsdtarReadsARArchive has a known host /usr/bin/ar + bsdtar quirk)
xcodebuild build-for-testing -project Wscommander.xcodeproj -scheme Wscommander -destination 'platform=macOS' -derivedDataPath build/DerivedData -only-testing:WscommanderCoreTests CODE_SIGNING_ALLOWED=NO
xcrun xctest build/DerivedData/Build/Products/Debug/WscommanderCoreTests.xctest

# CLI, MCP dispatcher, Agent Guard, and Direct SMB Copy tests
sh Tests/wsc/test-wsc.sh
sh Tests/wsc/test-wsc-mcp.sh
sh Tests/wsc/test-wsc-guard.sh
/usr/bin/perl Tests/wsc/test-direct-copy.pl

# Homebrew cask (packaging/homebrew) and Scripts/update-homebrew-cask.sh
sh Tests/packaging/test-update-homebrew-cask.sh

# Single-source user guide: docs/guide/*.md -> HelpCatalog.swift, generatedDocs.ts, docs/<slug>.md, docs-search.json, docs.md
node Scripts/sync-docs.mjs --check
node Tests/docs/test-sync-docs.mjs

# Marketing website (wscommander.com) & Design system website (design.wscommander.com)
(cd marketing-web && npm ci && npx astro check && npm run build)
(cd design-web && npm ci && npx astro check && npm run build)
```

## Release, Signing & Notarization Runbook

1. Run **once per release** after code changes are finalized (reads/increments atomic counter `.git/wscommander-release-build-number`):
   ```bash
   ./Scripts/build-release.sh --identity "Developer ID Application: WEB rjesenja d.o.o. (5X68L55TNU)"
   ```
2. Verify Universal Binary (`x86_64 arm64`), `wsc --version`, and run `Tests/wsc/test-wsc*.sh` against `build/DerivedData/Build/Products/Release/WS Commander.app/Contents/Resources/bin/wsc`.
3. Stage into `build/notarization/`, submit `ditto -c -k --keepParent` archive via `xcrun notarytool submit --wait` (using operator-local App Store Connect `.p8` credentials stored outside the repo, never committed), staple (`xcrun stapler staple` + `validate`), verify `spctl -a -vv` (`source=Notarized Developer ID`) and `syspolicy_check distribution`.
4. Repackage stapled bundle (`ditto -c -k --keepParent`) as `WS-Commander-<version>-universal-notarized.zip`, generate `SHA256SUMS.txt`, tag `v<version>`, push ONLY to `github`, and upload both ZIP and `SHA256SUMS.txt` to a GitHub Pre-release on `wsagency/wscommander`.

## Remotes & Secret Hygiene Warning

- **Public repository mirror:** `github` (`https://github.com/wsagency/wscommander`). Push public commits and tags **ONLY to `github`** when requested (`git push github main v<version>`).
- **NEVER push to, modify, or expose internal-only `origin`** or internal infrastructure details.
- **NEVER commit** private keys, App Store Connect API `.p8` keys, issuer/key IDs, operator secrets (`~/.config/wscommander/*`), temporary `.wrangler/` directories, or `build/` outputs.

## Websites, Cloudflare Workers & Agentic Web Invariants

- **Zero new npm dependencies:** Keep `marketing-web/package.json` and `design-web/package.json` dependency-free unless explicitly requested.
- **Wrangler compatibility & routing:**
  - `.github/workflows/deploy.yml` pins `wrangler@4.135.0`. Keep `"compatibility_date": "2026-09-25"` (NEVER bump above `workerd`'s max date unless upgrading Wrangler in CI).
  - Keep `"html_handling": "drop-trailing-slash"` and `"run_worker_first": true` in both `marketing-web/wrangler.jsonc` and `design-web/wrangler.jsonc` so routes like `/docs` return `200 OK` without `307` redirects and content negotiation works consistently.
  - CI runs live healthchecks on `/version.json`, `/__healthcheck-missing-404__`, `www.` 301 apex redirect, and key pages. Always watch the GitHub Actions run to green after pushing.
- **Single-source release synchronization checklist (every version bump):**
  Update version, build, download URL, and verified `SHA-256` consistently across:
  - Root: `README.md`, `CHANGELOG.md`, `server.json`, `plugin.json`, `skills/wscommander/SKILL.md`
  - `marketing-web/`: `src/data/site.ts`, `worker/data.ts`, `worker/index.ts`, `public/openapi.json`, `public/llms.txt`, `public/llms-full.txt`, `public/agents.md`, `public/*.md`, `public/feeds/schema.jsonl`, `public/.well-known/*`
  - `design-web/`: `src/components/Topbar.astro`, `Footer.astro`, `Hero.astro`
  - Homebrew: `packaging/homebrew/Casks/ws-commander.rb` — run `Scripts/update-homebrew-cask.sh --version <version> --sha256 <sha256> [--dry-run]` (never edit by hand), confirm with `sh Tests/packaging/test-update-homebrew-cask.sh` (fails when the cask and `marketing-web/src/data/site.ts` disagree), then publish to `wsagency/homebrew-tap` per [`packaging/homebrew/README.md`](packaging/homebrew/README.md)
- **Ora.ai / Agentic Web checklist:**
  - Recompute exact `sha256:` of `marketing-web/public/.well-known/agent-skills/wscommander/SKILL.md` and update `public/.well-known/agent-skills/index.json` on EVERY edit (and keep root `skills/wscommander/SKILL.md` identical).
  - Keep `public/.well-known/mcp/server-card.json` & `SERVER_CARD` `description <= 100` chars with **NO `tools[]` field**.
  - Keep `public/.well-known/ai-catalog.json` free of `trustManifest`.
  - Keep YAML frontmatter (`---`) and balanced (even-numbered) triple-backtick code fences in all `.md` files.
  - Confirm every URL listed in `/llms.txt` returns HTTP `200`, delete `.wrangler/` before committing, and verify live via `npx --yes ax@0.15 audit https://wscommander.com --force --json` (target Grade A `>= 87/100`).
- **Post-deploy publication:**
  - Validate and publish `server.json` to the Official MCP Registry (`mcp-publisher validate ./server.json`, `mcp-publisher login http` with operator-local key `~/.config/wscommander/mcp-registry-ed25519.pem`, `mcp-publisher publish ./server.json`).
  - Submit updated URLs to IndexNow (`https://api.indexnow.org/indexnow` with key in `~/.config/wscommander/indexnow.key`).
