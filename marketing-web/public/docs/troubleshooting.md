---
title: Troubleshooting & Reporting Issues — WS Commander Docs
description: Resolve permission, update, and network discovery problems, find the logging and reset options, report bugs on GitHub, and read the license and trademark terms.
canonical: https://wscommander.com/docs/troubleshooting
diataxis: explanation
---

<!-- GENERATED FILE — DO NOT EDIT DIRECTLY. Edit docs/guide/*.md and run node Scripts/sync-docs.mjs -->

# Troubleshooting & Reporting Issues

Diagnostic logs, settings reset, update verification & GitHub feedback

Explanation · [Full Docs](/docs.md) · [Web page](/docs/troubleshooting) · [Edit on GitHub](https://github.com/wsagency/wscommander/edit/main/docs/guide/troubleshooting.md)

## Fix common problems

Most problems with permissions, updates, and network discovery are resolved by checking Full Disk Access, the update channel, or the application log. Find the entry that matches what you see.

- A folder in `~/Library` or on an external volume shows a permission error: macOS has not granted access. Grant Full Disk Access in System Settings, then click **Re-check Status** in **Welcome & Setup…**.
- **Check for Updates…** fails on version 1.0.14 or earlier: signature verification in the updater was fixed in version 1.0.15. Install the current build once from GitHub Releases; later updates install from the app.
- You need more detail, or you want a clean start: change the log level or reset all settings in **Settings > Advanced**.

## Report a bug

Open a bug report or a feature request on GitHub, and include your WS Commander version, your macOS version, and the steps that reproduce the problem.

> **Warning:** Remove private paths, host names, and credentials from logs and screenshots before you post them.

## License and trademarks

The WS Commander source code is open source under the MIT License. The WS Commander name, the WS monogram, the WS Agency logos, and all app icons are reserved by WEB solutions Ltd (WS Agency) and are not covered by that license. A fork or a redistributed modified version must use a different product name and replace the logos and app icons unless you have written permission. See `TRADEMARK.md` in the GitHub repository for the full policy.

---

Previous: [Keyboard Shortcuts Reference](/docs/keyboard-shortcuts.md) · [All topics](/docs/llms.txt)
