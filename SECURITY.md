# Security Policy

## Supported Versions

WS Commander is currently distributed as **1.0.x Public Beta** Universal Binary (`arm64` + `x86_64`) releases for macOS 13.0+. Security fixes ship in the latest Beta release.

| Version | Supported |
| --- | --- |
| Latest `1.0.x` Beta (`>= 1.0.15`) | Yes |
| Older `1.0.x` builds | Please upgrade (note: `<= 1.0.14` should be updated manually to `>= 1.0.15` for in-app auto-updater signature checks) |

## Security Architecture Highlights

- **Code Signing & Notarization:** Every official macOS release is signed with Developer ID (`WEB rjesenja d.o.o. (5X68L55TNU)`), notarized and stapled by Apple, and verified against `spctl` + `syspolicy_check`.
- **Auto-Updater Verification:** App > Check for Updates… downloads strictly over HTTPS from allowlisted hosts (`github.com`, `objects.githubusercontent.com`, `release-assets.githubusercontent.com`, `wscommander.com`), checks SHA-256 digests, validates `CFBundleIdentifier` + version, and verifies the extracted bundle with `/usr/bin/codesign --verify --deep --strict -R =...` against Team ID `5X68L55TNU`.
- **Local Automation API & MCP (`wsc mcp`):** Disabled by default (**Settings > Automation**), binds exclusively to owner-only Unix domain socket `~/Library/Application Support/Wscommander/ipc/api.sock` (`0600` inside `0700` dir, zero TCP listeners), and defaults destructive operations and protected roots to off / confirmation-gated.
- **Zero Secrets in Workspace State:** Remote profiles store credentials in macOS Keychain, never in JSON files.

## Reporting a Vulnerability

Please **do not report security vulnerabilities in public GitHub issues**.

Instead, report security issues privately via:

- **GitHub Private Vulnerability Reporting:** [Security Advisories](https://github.com/wsagency/wscommander/security/advisories/new) on `wsagency/wscommander`
- **Email:** [hello@ws.agency](mailto:hello@ws.agency)

Please include:
1. Affected version (`CFBundleShortVersionString` / build) and macOS version.
2. Clear reproduction steps or proof-of-concept.
3. Potential impact and any suggested remediation.

We aim to acknowledge reports promptly, validate fixes cleanly, and credit reporters in release advisories (unless anonymity is preferred).
