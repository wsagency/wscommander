---
title: Archives & Network Servers (SMB, SFTP, FTP) — WS Commander Docs
description: Browse and change ZIP and TAR archives like folders, pack and unpack with Option+F5 and Option+F9, and connect to SMB, AFP, NFS, WebDAV, S3, R2, SFTP, and FTP servers with Keychain-stored credentials.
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

## Browse an S3 bucket or WebDAV folder

Press Ctrl+F and select **S3 / R2** or **WebDAV**. Enter the **HTTPS endpoint** without credentials or query parameters. Use the final server address because WS Commander refuses redirects. Leave **Initial path** at `/` to open the bucket or WebDAV folder itself.

- For Amazon S3, enter the regional endpoint such as `https://s3.eu-west-1.amazonaws.com`, the bucket name, and the signing region such as `eu-west-1`. Select **Virtual host** to put the bucket name before the server name.
- For Cloudflare R2, use your account’s S3 endpoint, **Path style**, and the signing region `auto`. For other S3 services, use the endpoint and region from your provider. Enter the access key ID and secret access key.
- For WebDAV, include the folder in the endpoint. Select **Basic** for a username and password or **Bearer** for a token.
- To require a specific certificate in addition to macOS verification, enter its 64-digit hexadecimal SHA-256 fingerprint. To save your secret, select **Remember secret in Keychain**.
- Choose **Connect**. Press F5 to copy a file or F6 to move it. To download a WebDAV folder’s contents, open the folder and select the files.
- To copy or move within one WebDAV account, open the same profile in both panes. WebDAV uploads require a strong ETag on the temporary file and support for MOVE.

> **Note:** A strong ETag identifies a file version. WS Commander checks this version before overwriting a remote file or removing a move source from the server. If the server cannot verify an upload with a supported checksum, F6 keeps the local source.

> **Note:** S3 uploads use up to 10,000 parts of 8 MiB each. S3 folder names represent prefixes. You can rename individual objects. You can delete an empty folder only if the server lists a zero-byte folder marker with a strong ETag.

---

Previous: [File Transfers, Parallel Queue & Direct SMB Copy](/docs/transfers-queue.md) · Next: [Find Files, Batch Rename, Sync & Utilities](/docs/search-utilities.md) · [All topics](/docs/llms.txt)
