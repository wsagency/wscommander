---
title: Lister (F3) & Built-In Text Editor (F4) — WS Commander Docs
description: Inspect files in the read-only F3 Lister (Text, Hex, Image, Preview, Web, and Markdown modes) and edit them in the F4 editor, which saves atomically and preserves metadata.
canonical: https://wscommander.com/docs/viewer-editor
diataxis: how-to
---

<!-- GENERATED FILE — DO NOT EDIT DIRECTLY. Edit docs/guide/*.md and run node Scripts/sync-docs.mjs -->

# Lister (F3) & Built-In Text Editor (F4)

6-mode read-only file inspector and atomic metadata-preserving editor

How-To Guides · [Full Docs](/docs.md) · [Web page](/docs/viewer-editor) · [Edit on GitHub](https://github.com/wsagency/wscommander/edit/main/docs/guide/viewer-editor.md)

## Inspect a file in Lister

Select a file and press F3 to open it in Lister, the read-only viewer. Lister pages through large text files, binary data, images, Quick Look previews, HTML, and Markdown without loading the whole file, and it searches with Boyer–Moore–Horspool at several gigabytes per second.

- Press 1 through 5 to switch between **Text**, **Hex**, **Image**, **Preview**, and **Web** modes. Markdown files also offer a formatted **Markdown** mode.
- Press W to turn word wrap on or off, and N or P to open the next or previous file in the folder.
- Press Cmd+F or F7 to find text, Cmd+G or F3 to find the next match, and Cmd+L to go to a line number or a `0x` hexadecimal byte offset.
- Use the SHA-256 compute and validate actions to check the integrity of the file you are viewing.

## Open a local file as text

Select one file and choose **File > Open as Text** to read its source or **File > Force Edit as Text** to use the built-in editor. These commands bypass your usual apps for this file. You can also right-click the file to choose either command.

- To make F3 and F4 use the built-in tools for matching files, enter extensions or filename patterns in **Settings > Viewer, Editor & Terminal > View as Text patterns**. These rules take priority over file extension overrides.
- Separate entries with semicolons, as in `tfstate; *.log.?; .env.*`. Matching ignores case. Use `*` for any number of characters and `?` for one.
- If Lister detects binary data, it shows **Hex**. Press 1 to inspect a read-only text approximation. The built-in editor refuses to edit binary data.

## Edit a file

Select a local file and press F4 to edit it, or press Shift+F4 to create a text file and open it. The editor detects the text encoding and the line endings, and it can show a live Markdown preview next to the text.

- When you save, the editor writes to a temporary file next to the original, copies the POSIX permissions, ACLs, extended attributes, Finder tags, and creation date, and then replaces the original in one atomic step.
- For hard-linked files and files with restricted metadata, the editor rewrites the file through a temporary backup, so a failed save leaves the original intact.
- To use another app, or a different app for each file extension, open **Settings > Viewer, Editor & Terminal**.

---

Previous: [Navigation, Selection & Folder Sizing](/docs/navigation-selection.md) · Next: [File Transfers, Parallel Queue & Direct SMB Copy](/docs/transfers-queue.md) · [All topics](/docs/llms.txt)
