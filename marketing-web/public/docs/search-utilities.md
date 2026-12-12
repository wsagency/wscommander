---
title: Find Files, Batch Rename, Sync & Utilities — WS Commander Docs
description: Find files by name, content, size, date, and attributes, batch-rename with live previews and Undo, synchronize and compare directories, and compute checksums.
canonical: https://wscommander.com/docs/search-utilities
diataxis: how-to
---

<!-- GENERATED FILE — DO NOT EDIT DIRECTLY. Edit docs/guide/*.md and run node Scripts/sync-docs.mjs -->

# Find Files, Batch Rename, Sync & Utilities

Parallel search, multi-rename masks, directory sync, duplicates & checksums

How-To Guides · [Full Docs](/docs.md) · [Web page](/docs/search-utilities) · [Edit on GitHub](https://github.com/wsagency/wscommander/edit/main/docs/guide/search-utilities.md)

## Find files

Press Cmd+F to search the active pane, the selected folders, or whole local volumes. You can match file names by wildcard or regular expression, and filter by content, size, date, age, file attributes, and archive contents.

- Content search reads UTF-8, UTF-16, Latin-1, and Windows-1252 text, with case-sensitive, whole-word, and NOT options.
- Turn on **Search in archives** to look inside nested ZIP, TAR, and 7z entries.
- Save a search as a reusable JSON template, or switch to indexed Spotlight search.

## Work with search results in a pane

After a search finishes, click **Feed to Pane** or press Cmd+Return. The active local tab shows the local matches and their parent folders. Entries inside archives stay in **Find Files**.

- Mark rows and press F5 to copy or F6 to move them to the other pane. If two items would have the same name, transfer them separately.
- Press Shift+Cmd+M to rename items in their own folders. Select folders separately from their contents.
- For a relative copy or move destination, WS Commander uses the selected items’ folder. For items from different folders, enter an absolute path or a path starting with `~/`.
- Inserting a result into the command line uses its full path.
- Refresh to remove missing or replaced items from the list. Run a new search to find new matches.
- Click **Exit Search** or go up to return to the tab’s folder. The results last only for this session.

> **Warning:** F8 acts on the original items in their respective folders.

## Rename many files at once

Select files and press Shift+Cmd+M to open Batch Rename. It shows the old and new names side by side while you type.

- Combine search-and-replace pairs, regular expressions, case changes, and placeholders for name, range, counter, parent folder, and date.
- Use per-folder counters, and save the rules you reuse as presets.
- Undo restores the previous names after it checks that the files have not been modified since the rename.

## Compare, synchronize, and verify files

Choose **Commands > Synchronize Directories…** to compare two folders recursively and review the copy and delete plan before anything changes. Press Shift+F2 to compare the folders in the two panes and highlight the differences in place.

- The **Files** menu contains **Split File…**, **Combine Files…**, **Compare by Content…** (Option+Cmd+D) for binary and text files, and **Change Attributes…** (Option+Cmd+A).
- Checksums cover CRC-32, MD5, SHA-1, SHA-256, SHA-384, SHA-512, SHA3-256, SHA3-512, and BLAKE3.
- The same menu creates symbolic links and hard links, and encodes or decodes Base64, UUE, and XXE.

---

Previous: [Archives & Network Servers (SMB, SFTP, FTP)](/docs/archives-network.md) · Next: [Smart App Uninstaller & Safe Cleaner](/docs/maintenance.md) · [All topics](/docs/llms.txt)
