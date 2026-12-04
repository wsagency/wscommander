# AGENTS.md — AI Coding Agent Guide for WS Commander

Welcome to **WS Commander** — the native macOS (`13.0+`) dual-pane file manager written in pure Swift 5 and AppKit with zero third-party dependencies.

## Quick Links

- Product homepage & agent index: https://wscommander.com · https://wscommander.com/llms.txt
- API & CLI documentation: https://wscommander.com/docs · https://wscommander.com/developers
- Public Docs MCP Server (Streamable HTTP): https://wscommander.com/api/mcp
- Design System: https://design.wscommander.com · https://design.wscommander.com/llms.txt
- Local Automation Specification: [`dev-docs/automation-api.md`](dev-docs/automation-api.md)

## Repository Architecture

1. **`Sources/WscommanderCore/` (`WscommanderCore` framework)**
   - Headless core library — MUST remain `AppKit`-free and free of UI localization calls (`String(localized:)`).
   - Direct Darwin syscalls & high-throughput paths: `getattrlistbulk`, APFS `clonefile`, `fcopyfile`, descriptor-relative `openat`, Boyer–Moore–Horspool raw-byte scanning, `zlib.crc32_z`, parallel ZIP Deflate, `LinearMyers` text diff, `AppUninstaller`, `SafeCleaner`, SFTP/FTP clients.
2. **`Sources/WscommanderApp/` (`WS Commander.app`)**
   - Native AppKit dual-pane UI (`macOS 13.0+`), F1–F12 IOKit function-key switcher, Liquid Glass themes, Smart App Uninstaller, Safe Cleaner, and Settings › Automation.
3. **`Sources/wsc/` & Automation Server**
   - Embedded CLI binary (`/Applications/WS Commander.app/Contents/Resources/bin/wsc`) and `wsc mcp` stdio bridge over owner-only Unix socket `~/Library/Application Support/Wscommander/ipc/api.sock` (`0600` in `0700` dir).
4. **`marketing-web/` (`https://wscommander.com`) & `design-web/` (`https://design.wscommander.com`)**
   - Astro 5 static SSG + Cloudflare Workers (`ASSETS` binding + Markdown content negotiation + REST `/api/v1/*` + Streamable HTTP `/api/mcp` + NLWeb `/ask`). Deployed automatically on push to `main` via `.github/workflows/deploy.yml`.

## Build & Verification Commands

```bash
# macOS Core + App unit tests
xcodebuild -project Wscommander.xcodeproj -scheme Wscommander -destination 'platform=macOS' test

# Marketing website (wscommander.com)
cd marketing-web && npm ci && npx astro check && npm run build

# Design system website (design.wscommander.com)
cd design-web && npm ci && npx astro check && npm run build
```

## Remotes Warning

- Public repository mirror: `github` (`https://github.com/wsagency/wscommander`). Push public changes here ONLY when requested.
- Do not modify or expose internal-only remotes.
