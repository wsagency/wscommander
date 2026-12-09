---
id: maintenance
slug: maintenance
helpTopicID: maintenance
order: 7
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

## Smart App Uninstaller

Open Commands > Uninstall Application… (or right-click an .app bundle) to inspect bundle identifiers, Application Support, Preferences, Caches, Containers, LaunchAgents/Daemons, and .pkg receipts before cleanup.

- Checks for running app processes and enforces system/SIP protection automatically.
- Removes only the items you keep checked and routes deletions safely through WS Commander's Trash queue.

## Safe Cleaner & Project Purge

Open Commands > Safe Cleaner & Project Purge… to reclaim space across safe developer/system caches, old installers, and marker-verified project build directories (node_modules, .build, DerivedData, target, dist, .venv, Pods).

- Every purgeable build folder requires verified project markers (such as package.json or Package.swift) before selection.
- Protect paths permanently with the persistent JSON whitelist; all deletions go through Trash with live operation tracking.
