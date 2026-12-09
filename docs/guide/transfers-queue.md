---
id: transfers-queue
slug: transfers-queue
helpTopicID: transfersQueue
order: 4
diataxis: how-to
category: Files & Transfers
title: File Transfers, Parallel Queue & Direct SMB Copy
subtitle: APFS clonefile, F5/F6 destination sheets, F2 Queue, Run Now & Direct Copy
symbolName: arrow.left.arrow.right.circle
keywords:
  - f5
  - f6
  - copy
  - move
  - queue
  - f2
  - run now
  - operations
  - apfs
  - clonefile
  - checksum
  - sha-256
  - conflict
  - direct copy
  - smb
  - ssh
  - nas
  - trash
  - f8
  - shift+f8
summary: Copy and move with F5/F6, hand transfers to the background queue with F2, run non-overlapping tasks in parallel with Run Now, and offload NAS copies with Direct Copy (SMB).
---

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
