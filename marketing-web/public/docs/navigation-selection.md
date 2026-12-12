---
title: Navigation, Selection & Folder Sizing — WS Commander Docs
description: Switch volumes and network locations, mark files with Insert or marquee drag, size folders in parallel with Space, and open Branch View or the Quick View pane.
canonical: https://wscommander.com/docs/navigation-selection
diataxis: how-to
---

<!-- GENERATED FILE — DO NOT EDIT DIRECTLY. Edit docs/guide/*.md and run node Scripts/sync-docs.mjs -->

# Navigation, Selection & Folder Sizing

Tabs, volume badges, marquee drag-select, Space sizing, Branch View & Quick View

How-To Guides · [Full Docs](/docs.md) · [Web page](/docs/navigation-selection) · [Edit on GitHub](https://github.com/wsagency/wscommander/edit/main/docs/guide/navigation-selection.md)

## Switch locations and volumes

The location bar and its pop-up menu group locations into **Current**, **Volumes**, **Network** (active mounts and recently used hosts), and **Recent**. Network locations show a compact `base · host` badge, and a tooltip with the protocol and server URL appears when you hover over one.

- Press Option+F1 (left pane) or Option+F2 (right pane) to open the volume switcher, then type to filter by folder name or host.
- Press Ctrl+D to open the **Directory Hotlist**, Ctrl+F8 to show or hide the **Directory Tree** sidebar, or Option+F10 to open the tree chooser.
- Type in a pane to start Quick Search or a filter, or press Ctrl+L to move to the command line at the bottom of the window.

## Mark files and select by dragging

Marked files stay marked while you move the cursor with the arrow keys. Press Insert to mark one row, or drag a selection rectangle starting from an empty row, a secondary column, the `..` row, or the 14 pt gutter at the left edge.

- Hold Cmd, Shift, or Space while you drag to toggle or paint the selection without starting a file drag.
- Press Cmd+= or Keypad + to select a group by wildcard, and Cmd+- or Keypad - to unselect a group.
- Press Keypad * to invert the selection, and Shift+Cmd+A to deselect all.

## Inspect files and folders

Select one or more items and press Cmd+I, or right-click the selection and choose **Get Info**. The window shows the selection as it was when you opened it.

- For local folders, wait for the total size and item count. Close the window to stop counting.
- For one local file, choose SHA-256, BLAKE3, or CRC-32 and click **Calculate**.
- To rename a writable local item, edit its name and click **Rename**. The **Locked** and **Hidden** checkboxes change the item immediately.
- For archive and remote entries, you can inspect the listing details without downloading the files.

## Size folders and open Branch View or Quick View

Select local folders, with or without files, and press Space to calculate their total sizes in parallel. A progress spinner and the bytes counted so far appear in the **Size** column and in the status bar.

- Press Esc to cancel a size calculation. A folder reload caused by file-system changes does not interrupt a running calculation.
- Press Space on a single file to open or close Quick Look.
- Press Option+Cmd+B to open Branch View, a flat list of every file under the current folder, or Option+Shift+Cmd+B to open it for the selected folders only.
- Press Option+Cmd+Q to open the Quick View pane, which previews the file under the cursor in place of the inactive pane.

---

Previous: [Getting Started & Full Disk Access](/docs/getting-started.md) · Next: [Lister (F3) & Built-In Text Editor (F4)](/docs/viewer-editor.md) · [All topics](/docs/llms.txt)
