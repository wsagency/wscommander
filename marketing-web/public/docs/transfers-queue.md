---
title: File Transfers, Parallel Queue & Direct SMB Copy — WS Commander Docs
description: Copy and move with F5/F6, hand transfers to the background queue with F2, run non-overlapping tasks in parallel with Run Now, and offload NAS copies with Direct Copy (SMB).
canonical: https://wscommander.com/docs/transfers-queue
diataxis: how-to
---

<!-- GENERATED FILE — DO NOT EDIT DIRECTLY. Edit docs/guide/*.md and run node Scripts/sync-docs.mjs -->

# File Transfers, Parallel Queue & Direct SMB Copy

APFS clonefile, F5/F6 destination sheets, F2 Queue, Run Now & Direct Copy

How-To Guides · [Full Docs](/docs.md) · [Web page](/docs/transfers-queue) · [Edit on GitHub](https://github.com/wsagency/wscommander/edit/main/docs/guide/transfers-queue.md)

## Copy and move files

Select files and press F5 to copy them or F6 to move them to the other pane. A destination sheet opens so that you can edit the target path first; for transfers between local panes you can turn the sheet off in **Settings > Operations**. Transfers start in the foreground and use APFS `clonefile` or `COPYFILE_METADATA` streaming.

- Press F2 (**Queue**) in the destination sheet or during a transfer to hand the operation to the background queue.
- Choose **Window > Show/Hide Operations** (Shift+Cmd+O) to watch throughput, open the destination of a completed transfer, or click **Run Now** to start a queued task that does not overlap a running one.
- Press F8 to move the selection to the Trash.

> **Warning:** Shift+F8 deletes the selection permanently after you confirm. Files deleted this way are not moved to the Trash.

## Copy from a Mac to a NAS with Direct Copy (SMB)

Direct Copy is an opt-in mode that copies from a source Mac straight to a NAS share over SSH, so the file data does not pass through the Mac you are working on.

- Before any data moves, Direct Copy checks that the source and destination mounts line up. During the transfer, it detects when a source or destination file is replaced.
- You can turn on SHA-256 read-back verification of the transferred files.

---

Previous: [Lister (F3) & Built-In Text Editor (F4)](/docs/viewer-editor.md) · Next: [Archives & Network Servers (SMB, SFTP, FTP)](/docs/archives-network.md) · [All topics](/docs/llms.txt)
