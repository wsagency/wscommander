# Contributing to WS Commander

Thank you for your interest in contributing to **WS Commander**! All issues, feature requests, and pull requests are tracked publicly on [GitHub](https://github.com/wsagency/wscommander).

## Workflow

1. **Search existing issues** or open a new [Bug Report / Feature Request](https://github.com/wsagency/wscommander/issues/new/choose) before starting larger work so we can align on scope.
2. **Fork or branch** from `main` using a descriptive branch name (`feat/...`, `fix/...`, `docs/...`).
3. **Keep PRs focused** and reference the corresponding issue (`Closes #123`) using the PR template.

## Architecture & Core Rules

WS Commander is written in pure **Swift 5** and **AppKit** with **zero third-party runtime dependencies**:

- **`Sources/WscommanderCore/` (`WscommanderCore.framework`)**
  - Pure `Foundation` + Darwin syscalls (`getattrlistbulk`, `clonefile`, `fcopyfile`, `zlib`, `CryptoKit`, raw-byte Boyer–Moore–Horspool, `SFTPClient`, `FTPClient`).
  - **Must remain strictly `AppKit`-free** and free of UI localization calls (`String(localized:)`).
- **`Sources/WscommanderApp/` (`WS Commander.app`)**
  - Native macOS (`13.0+`) dual-pane AppKit UI, keyboard routing, F3 Lister, F4 Editor, Settings, Help window, Smart App Uninstaller, Safe Cleaner, and local Automation API.
  - All user-facing UI prose uses `String(localized:)` backed by `Sources/WscommanderApp/Localizable.xcstrings` (`en` and `hr` verified by `LocalizationCatalogTests`).
- **`Sources/wsc/`, `Sources/wsc-mcp/`, & `Scripts/agent-guard/`**
  - POSIX `/bin/sh` launcher (`wsc`), MCP stdio-to-Unix-socket bridge (`wsc-mcp`), and deterministic AI agent guard rules (`wsc guard`).
  - Embedded payloads in `Sources/wsc/wsc` must stay byte-identical to `Scripts/agent-guard/` (enforced by `Tests/wsc/test-wsc-guard.sh`).
- **`marketing-web/` & `design-web/`**
  - Astro 5 static SSG + Cloudflare Workers (`wscommander.com` and `design.wscommander.com`), kept free of new npm dependencies.

## Building & Running Tests

```bash
# Core + App unit tests
xcodebuild -project Wscommander.xcodeproj -scheme Wscommander -destination 'platform=macOS' test

# Headless Core unit tests only
xcodebuild build-for-testing -project Wscommander.xcodeproj -scheme Wscommander -destination 'platform=macOS' -derivedDataPath build/DerivedData -only-testing:WscommanderCoreTests CODE_SIGNING_ALLOWED=NO
xcrun xctest build/DerivedData/Build/Products/Debug/WscommanderCoreTests.xctest

# AppKit smoke tests
xcodebuild build -project Wscommander.xcodeproj -scheme WscommanderAppSmoke -destination 'platform=macOS' -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO
build/DerivedData/Build/Products/Debug/WscommanderAppSmoke all

# CLI, MCP dispatcher, Agent Guard, and Direct SMB Copy tests
sh Tests/wsc/test-wsc.sh
sh Tests/wsc/test-wsc-mcp.sh
sh Tests/wsc/test-wsc-guard.sh
/usr/bin/perl Tests/wsc/test-direct-copy.pl

# Marketing & Design System sites
(cd marketing-web && npm ci && npx astro check && npm run build)
(cd design-web && npm ci && npx astro check && npm run build)
```

## Localization & Safety Expectations

- If you add a built-in command to `BuiltInCommands.definitions`, classify it explicitly in `AutomationCommandPolicy` (`Sources/WscommanderCore/AutomationMethods.swift`), add keyboard conflict checks if bound by default, and add its title key + Croatian translation to `Sources/WscommanderApp/Localizable.xcstrings`.
- Never commit private signing keys, credentials, `.wrangler/` directories, or `build/` outputs.
- Please report security vulnerabilities privately as described in [SECURITY.md](SECURITY.md) rather than in a public issue.

## License

By contributing to WS Commander, you agree that your contributions will be licensed under the [MIT License](LICENSE).

The MIT License covers the source code only. The WS Commander name, the WS monogram and WS Agency logos, and all app icons are reserved brand assets under [TRADEMARK.md](TRADEMARK.md). Contributing does not grant you any rights in them, and a fork you distribute must use its own name, logos, and app icons.
