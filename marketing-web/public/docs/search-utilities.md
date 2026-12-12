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

## Preview and run a folder sync

Open a different local folder or mounted share in each pane. Choose **Commands > Synchronize Directories…** or find the command with Shift+Cmd+P. Check both paths before you choose a mode. The arrows point to the destination.

- Choose **Update** to copy new and newer files and keep extra files. Choose **Mirror** to also replace differences and remove extras. Choose **Custom** to set a rule for each difference.
- Choose **Two-way** to track changes since the last successful run. Enter a **Profile name** and click **Save profile** before the first preview. Select the same **Sync profile** on later runs to reuse the folders and history.
- Compare by **Time and size**, **Content (BLAKE3)** or **Size only**. Two-way sync also checks file contents to detect edits on both sides.
- Separate **Include** and **Exclude** patterns with `;`. Use `*.txt` for names, `photos/*.jpg` for paths and `.git/` for folders. **Max bytes** skips a pair if either file exceeds the limit.
- Click **Preview**. Check the actions you want to run, including parent folders for new files. Hidden rows stay out of the run. Review both names of a rename. For a two-way file conflict, choose a direction under **Action** or leave **Skip** selected.
- Click **Synchronize** to apply the selected changes and record matching paths for two-way sync. If the run stops, check completed files and preview again.

## Keep or remove previous files

Before you click **Preview**, choose how to handle **Replaced and removed files**. Replacements and removals start unchecked. Select the changes you want, click **Synchronize**, then check the folders, counts and policy before you confirm. Sync removes folders only when empty.

- Choose **Keep versions** (the default) to keep previous files under `.wscommander-versions` in each affected folder. Press Shift+Cmd+. in Finder to see hidden folders. Open the timestamped folder and follow the original relative path to recover a file.
- To use a different location, click **Choose Folder…**. Pick an existing folder outside both sync trees and the profile store, on the same volume as each file you replace or remove. Clear the path to use the default.
- To limit retention, save **Max versions** or **Max days** in a profile. The count applies to each path on each side. Review the expired count on a later preview and select **Trash expired versions** to move those versions to the Trash. Changing the version folder leaves earlier history in place.
- Choose **Move to Trash** to recover previous files from the macOS Trash. If the volume has no Trash, sync stops.

> **Warning:** **Permanently delete** discards the previous files without keeping versions or using the Trash. You cannot undo this. Scheduled runs, watches and `wsc sync` only add new items, regardless of the policy.

## Schedule a saved sync or watch for changes

Save a profile with a unique name while both folders are available. Open it from **Commands > Saved sync profiles** or the arrow beside **Synchronize Directories…** in the toolbar. Automatic sync starts off. It copies new files and folders only.

- Choose **Every (minutes)** and enter 1–1440 minutes, or choose **Daily at** and enter a local time such as `09:15`. Your LaunchAgent runs while you are logged in, even after you quit WS Commander.
- Select **Watch folders** and set **Delay in seconds** to 1–3600. Keep WS Commander open. Changes under either folder and reconnecting a matching volume trigger a fresh comparison after the delay. Some network shares do not send file events. Use a schedule for those shares.
- Choose **Apply schedule and watch**, check the paths and select **Allow automatic sync**. Allow notifications in macOS to receive failure alerts. The private log is `~/Library/Application Support/Wscommander/Sync/runs.log`.
- To disable both triggers, choose **Off**, clear **Watch folders** and choose **Apply schedule and watch**. Do this before editing the profile or moving the app. You can turn them off even when a drive is disconnected.
- If a run stops for review, choose **Preview**. Resolve conflicts, replacements, renames and removals manually. Automatic runs never prune versions. If a folder or volume has a different identity, check the mount and create a new profile.

---

Previous: [Archives & Network Servers (SMB, SFTP, FTP)](/docs/archives-network.md) · Next: [Smart App Uninstaller & Safe Cleaner](/docs/maintenance.md) · [All topics](/docs/llms.txt)
