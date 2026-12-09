---
id: maintenance
slug: maintenance
helpTopicID: maintenance
order: 7
diataxis: how-to
category: Tools
title: Smart App Uninstaller & Safe Cleaner
subtitle: Reviewable macOS app leftover cleanup and cache/build artifact Trash purge
symbolName: trash.slash
keywords:
  - uninstall
  - app uninstaller
  - leftovers
  - containers
  - launchagents
  - safe cleaner
  - project purge
  - node_modules
  - deriveddata
  - caches
  - whitelist
summary: Remove an app together with its reviewable leftovers using Smart App Uninstaller, and reclaim space from caches and marker-verified build folders with Safe Cleaner & Project Purge, always through Trash.
---

## Uninstall an app with its leftovers

Choose **Commands > Uninstall Application…**, or right-click an `.app` bundle, to see everything that belongs to the app before you remove it: bundle identifiers, Application Support, Preferences, Caches, Containers, LaunchAgents and LaunchDaemons, and `.pkg` receipts.

- WS Commander checks whether the app is still running, and it refuses to remove system paths and paths protected by SIP.
- Only the items you leave selected are removed, and they go to the Trash through the operations queue.

## Reclaim disk space with Safe Cleaner

Choose **Commands > Safe Cleaner & Project Purge…** to find developer and system caches, old installers, and project build folders such as `node_modules`, `.build`, `DerivedData`, `target`, `dist`, `.venv`, and `Pods`.

- A build folder is offered only when a project marker, such as `package.json` or `Package.swift`, confirms what it is.
- Add a path to the whitelist to protect it permanently. The whitelist is saved as a JSON file.
- Everything you remove goes to the Trash, and you can follow the progress in the Operations window.
