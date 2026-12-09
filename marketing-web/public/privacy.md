---
title: Privacy Policy — WS Commander macOS App & wscommander.com
description: Zero telemetry or analytics inside the WS Commander macOS application and zero tracking cookies on wscommander.com.
canonical: https://wscommander.com/privacy
last-updated: 2026-12-09
---

# Privacy Policy

Effective `2026-12-04` · Operated by **WEB solutions Ltd (WS Agency)**, Markuševečka cesta 115, HR-10000 Zagreb, Croatia.

## 1. WS Commander macOS Application

- **Zero Telemetry & Zero Analytics:** WS Commander contains no tracking SDKs, crash-phone-home services, usage telemetry, or account sign-in requirements.
- **No Network Listeners:** All file management runs locally on your Mac. Keychain items and SFTP/FTP credentials are never returned by the Automation API or `wsc mcp`.
- **Owner-Only Local Socket:** Enabling *Settings -> Automation* opens only a mode-`0600` Unix domain socket (`~/Library/Application Support/Wscommander/ipc/api.sock`) inside a mode-`0700` folder and logs automation calls locally to `automation-audit.jsonl` on your disk.

## 2. wscommander.com Website & Public APIs

- **Zero Cookies & Trackers:** We set no advertising cookies and run no third-party analytics trackers. UI theme and motion preferences live strictly in your browser `localStorage`.
- **Public Read-Only APIs:** Queries sent to `/api/v1/*`, `/api/mcp`, and `/ask` require no credentials and are not persisted as user profiles. Traffic routes via Cloudflare edge infrastructure with standard transient edge rate-limit protections.

## 3. Contact

Privacy questions may be sent to [`hello@ws.agency`](mailto:hello@ws.agency).

## 4. Licensing & Trademarks

The WS Commander source code is open source under the [MIT License](https://github.com/wsagency/wscommander/blob/main/LICENSE). The WS Commander name, the WS monogram and WS Agency logos, and all app icons are reserved by WEB solutions Ltd and are not covered by that license. See the [Trademark Policy](https://github.com/wsagency/wscommander/blob/main/TRADEMARK.md).
