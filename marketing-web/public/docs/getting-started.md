---
title: Getting Started & Full Disk Access — WS Commander Docs
description: How the dual-pane workspace, tabs, and Command Palette work, when to grant Full Disk Access, how automatic F1–F12 switching works, and where to change themes, Dock icons, and software updates.
canonical: https://wscommander.com/docs/getting-started
diataxis: tutorials
---

<!-- GENERATED FILE — DO NOT EDIT DIRECTLY. Edit docs/guide/*.md and run node Scripts/sync-docs.mjs -->

# Getting Started & Full Disk Access

Dual-pane workspace, macOS permissions, themes, and software updates

Tutorials · [Full Docs](/docs.md) · [Web page](/docs/getting-started) · [Edit on GitHub](https://github.com/wsagency/wscommander/edit/main/docs/guide/getting-started.md)

## Work in two panes

WS Commander shows two independent panes side by side. Each pane has its own tabs, path bar, history, and view mode, and the layout is restored the next time you open the app. Press Tab to switch between the panes and Cmd+U to swap their locations.

- Press Cmd+T to open a tab in the active pane, Option+Cmd+Left or Option+Cmd+Right to switch tabs, and Option+Cmd+W to close a tab.
- Press Cmd+K or Shift+Cmd+P to open the **Command Palette** and run any menu or navigation command by name.
- Press Option+Cmd+1 (**Full**), Option+Cmd+2 (**Brief**), or Option+Cmd+3 (**Thumbnails**) to change the view mode of the active tab.

## Grant Full Disk Access and set up function keys

macOS asks for permission the first time you open a standard folder such as Documents or Downloads. Grant Full Disk Access so that Find Files, folder sizing with Space, Branch View, Smart App Uninstaller, and Safe Cleaner can read protected `~/Library` and backup paths without repeated prompts.

- Choose **WS Commander > Welcome & Setup…** at any time to check Full Disk Access and open System Settings at the right page.
- If a local folder shows a macOS permission error, click **Grant Full Disk Access…** in the status bar.
- Turn on **Settings > Keyboard > Use F1–F12 as standard function keys while active** to switch the hardware function keys automatically whenever WS Commander is in front.

> **Tip:** If you leave that setting off, hold Fn while you press a function key such as F5.

## Choose a theme, a Dock icon, and an update schedule

Open **Settings > Theme** to set the panel font and the chrome font separately and to choose one of 8 built-in themes, including Liquid Glass Light, Liquid Glass Dark, Commander Classic, Nord, Dracula, and Solarized Light. You can also build a custom preset with a live preview.

- Choose a Dock icon finish: Brushed Metal, Glass Auto, Glass White, Glass Dark, Glass Red, or Glass Blue.
- Choose **WS Commander > Check for Updates…**, or turn on the daily check in **Settings > General**. Updates are Developer ID signed and checked against their SHA-256 checksum before they are installed.

---

Next: [Navigation, Selection & Folder Sizing](/docs/navigation-selection.md) · [All topics](/docs/llms.txt)
