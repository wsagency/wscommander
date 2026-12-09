---
title: Archives & Network Servers (SMB, SFTP, FTP) — WS Commander Docs
description: Browse and change ZIP and TAR archives like folders, pack and unpack with Option+F5 and Option+F9, and connect to SMB, AFP, NFS, WebDAV, SFTP, and FTP servers with Keychain-stored credentials.
canonical: https://wscommander.com/docs/archives-network
diataxis: how-to
---

<!-- GENERATED FILE — DO NOT EDIT DIRECTLY. Edit docs/guide/*.md and run node Scripts/sync-docs.mjs -->

# Archives & Network Servers (SMB, SFTP, FTP)

Inline ZIP/TAR browsing and mutation, 7z/RAR/TAR extraction, Bonjour & Keychain

How-To Guides · [Full Docs](/docs.md) · [Web page](/docs/archives-network) · [Edit on GitHub](https://github.com/wsagency/wscommander/edit/main/docs/guide/archives-network.md)

## Browse and change archives

Press Return on a supported archive to open it in the pane like a folder. WS Commander writes changes to ZIP and TAR-family archives in place, so you do not unpack them first.

- Press Option+F5 to pack the selected local items into the other pane, and Option+F9 to unpack the selected archives.
- Find Files (Cmd+F) can search inside ZIP, TAR, TAR.GZ, and 7z archives, and reads up to 16 MiB of text per entry.

## Connect to servers and network volumes

Choose **File > Connect to Server…** (Ctrl+K) to mount SMB, AFP, NFS, and WebDAV shares. To see active mounts and the servers found with Bonjour, choose **Network Volumes…** from the location menu of either pane.

- Press Ctrl+F to open a one-time SFTP or FTP connection, or Ctrl+N to connect with a saved profile.
- Passwords are stored in the macOS Keychain, never in the workspace JSON file.
- SFTP transfers use the `posix-rename@openssh.com` extension and the server checksum extensions when the server offers them.

> **Note:** WS Commander warns you when an FTP server does not support `MLST` or `MLSD`, which it relies on to transfer files safely.

---

Previous: [File Transfers, Parallel Queue & Direct SMB Copy](/docs/transfers-queue.md) · Next: [Find Files, Batch Rename, Sync & Utilities](/docs/search-utilities.md) · [All topics](/docs/llms.txt)
