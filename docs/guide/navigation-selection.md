---
id: navigation-selection
slug: navigation-selection
helpTopicID: navigationSelection
order: 2
category: Basics
title: Navigation, Selection & Folder Sizing
subtitle: Tabs, volume badges, marquee drag-select, Space sizing, Branch View & Quick View
symbolName: folder.badge.gearshape
keywords:
  - navigation
  - tabs
  - volumes
  - server
  - badge
  - tooltip
  - selection
  - marquee
  - drag
  - insert
  - space
  - folder size
  - calculate
  - esc
  - cancel
  - branch view
  - quick view
  - tree
  - hotlist
  - command line
  - quick search
  - filter
  - columns
summary: Switch volumes and network locations, mark files with Insert or marquee drag, size folders in parallel with Space, and open Branch View or the Quick View pane.
---

## Locations, Server Badges & Tooltips

The pane location bar and popup menu group locations into Current, Volumes, Network (active mounts + remembered recent hosts), and Recent, displaying compact base · host badges and detailed hover tooltips with protocol and server URL.

- Press Option+F1 (left pane) or Option+F2 (right pane) to open the volume switcher and filter by folder name or host.
- Press Ctrl+D for Directory Hotlist, Ctrl+F8 to toggle the sidebar Directory Tree, or Option+F10 to open the tree chooser sheet.
- Type directly in a pane for Quick Search / Filter, or press Ctrl+L to focus the bottom shell command line.

## Commander Marking & Marquee Drag Selection

Selection stays sticky while moving the cursor with arrow keys. Mark individual rows with Insert or rubber-band drag across empty rows, secondary columns, the '..' row, or the 14 pt left gutter.

- Hold Cmd, Shift, or Space while dragging to toggle or paint row selections without triggering Finder file drag.
- Use Cmd+= / Keypad + and Cmd+- / Keypad - for wildcard Select/Unselect Group, Keypad * to invert, and Shift+Cmd+A to Deselect All.

## Fast Parallel Folder Sizing, Branch View & Quick View

Press Space on selected local folders (even mixed with files) to compute recursive sizes in parallel via Darwin getattrlistbulk. Live progress spinners and partial byte counts render directly inside the Size column and status bar.

- Press Esc to cancel active recursive folder sizing at any time; ambient FSEvents reloads preserve running calculations.
- Press Space on a single regular file to toggle system Quick Look.
- Press Option+Cmd+B for Branch View (Option+Shift+Cmd+B for selected folders), or Option+Cmd+Q for the split Quick View Pane.
