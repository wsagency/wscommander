---
id: viewer-editor
slug: viewer-editor
helpTopicID: viewerEditor
order: 3
category: Files & Transfers
title: Lister (F3) & Built-In Text Editor (F4)
subtitle: 6-mode read-only file inspector and atomic metadata-preserving editor
symbolName: doc.text.magnifyingglass
keywords:
  - f3
  - lister
  - inspector
  - hex
  - text
  - image
  - preview
  - web
  - markdown
  - f4
  - shift+f4
  - editor
  - atomic
  - encoding
  - utf-8
  - syntax
  - sha-256
  - boyer moore
summary: Inspect files in the read-only F3 Lister (Text, Hex, Image, Preview, Web, and Markdown modes) and edit them in the F4 editor, which saves atomically and preserves metadata.
---

## Read-Only F3 Lister Modes

Press F3 to inspect large text files, binary dumps, images, Quick Look previews, HTML, or Markdown with bounded random-access paging and multi-GB/s Boyer–Moore–Horspool search.

- Press 1–5 to switch between Text, Hex, Image, Preview, and Web modes; Markdown files also render a formatted Markdown mode.
- Press W to toggle word wrap, N/P for next/previous sibling file, Cmd+F (or F7) to Find, Cmd+G / F3 for Find Next, and Cmd+L to jump to a line or 0x hex byte offset.
- Verify file integrity directly in the Lister using explicit SHA-256 Compute and Validate actions.

## Atomic Metadata-Preserving F4 Editor

Press F4 to edit the selected local file (or Shift+F4 to create and open a new text file) with automatic encoding and line-ending detection plus an optional live Markdown split preview.

- Saving stages changes into a sibling temporary file, copies POSIX permissions, ACLs, extended attributes, Finder tags, and creation timestamps, and atomically swaps it into place.
- Hard-linked or restricted-metadata files rewrite safely via a temporary backup so failed saves never corrupt originals.
- Configure external viewer/editor apps or per-extension overrides in Settings > Viewer, Editor & Terminal.
