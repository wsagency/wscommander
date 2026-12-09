---
title: Smart App Uninstaller & Safe Cleaner — WS Commander Docs
description: Remove an app together with its reviewable leftovers using Smart App Uninstaller, and reclaim space from caches and marker-verified build folders with Safe Cleaner & Project Purge, always through Trash.
canonical: https://wscommander.com/docs/maintenance
diataxis: how-to
---

<!-- GENERATED FILE — DO NOT EDIT DIRECTLY. Edit docs/guide/*.md and run node Scripts/sync-docs.mjs -->

# Smart App Uninstaller & Safe Cleaner

Reviewable macOS app leftover cleanup and cache/build artifact Trash purge

How-To Guides · [Full Docs](/docs.md) · [Web page](/docs/maintenance) · [Edit on GitHub](https://github.com/wsagency/wscommander/edit/main/docs/guide/maintenance.md)

## Uninstall an app with its leftovers

Choose **Commands > Uninstall Application…**, or right-click an `.app` bundle, to see everything that belongs to the app before you remove it: bundle identifiers, Application Support, Preferences, Caches, Containers, LaunchAgents and LaunchDaemons, and `.pkg` receipts.

- WS Commander checks whether the app is still running, and it refuses to remove system paths and paths protected by SIP.
- Only the items you leave selected are removed, and they go to the Trash through the operations queue.

## Reclaim disk space with Safe Cleaner

Choose **Commands > Safe Cleaner & Project Purge…** to find developer and system caches, old installers, and project build folders such as `node_modules`, `.build`, `DerivedData`, `target`, `dist`, `.venv`, and `Pods`.

- A build folder is offered only when a project marker, such as `package.json` or `Package.swift`, confirms what it is.
- Add a path to the whitelist to protect it permanently. The whitelist is saved as a JSON file.
- Everything you remove goes to the Trash, and you can follow the progress in the Operations window.

---

Previous: [Find Files, Batch Rename, Sync & Utilities](/docs/search-utilities.md) · Next: [CLI (wsc), Local MCP Server & Agent Guard](/docs/automation-mcp.md) · [All topics](/docs/llms.txt)
