---
id: transfers-queue
slug: transfers-queue
helpTopicID: transfersQueue
order: 4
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

## Foreground F5/F6, F2 Queue & Parallel Run Now

F5 Copies and F6 Moves open an editable destination sheet between local panes (toggleable in Settings > Operations) and start cleanly in the foreground using APFS clonefile or COPYFILE_METADATA streaming.

- Press Queue (F2) during F5/F6 setup or mid-transfer to hand an operation off to the background queue.
- Open Window > Show/Hide Operations (Shift+Cmd+O) to monitor active throughput, inspect Completed destination links, or click Run Now on non-overlapping queued tasks.
- F8 moves to Trash by default; Shift+F8 deletes permanently after explicit confirmation.

## Direct Copy (SMB) Offload

Opt-in Direct Copy orchestrates copies directly from a source Mac to a destination NAS share over SSH without bouncing file bytes through the controlling workstation.

- Validates source/destination mount alignment before transferring bytes and detects concurrent source/destination replacements.
- Supports optional SHA-256 readback verification of transferred files.
