---
id: archives-network
slug: archives-network
helpTopicID: archivesNetwork
order: 5
category: Files & Transfers
title: Archives & Network Servers (SMB, SFTP, FTP)
subtitle: Inline ZIP/TAR browsing and mutation, 7z/RAR/TAR extraction, Bonjour & Keychain
symbolName: externaldrive.connected.to.line.below
keywords:
  - zip
  - tar
  - tar.gz
  - 7z
  - rar
  - pack
  - unpack
  - alt+f5
  - alt+f9
  - sftp
  - ftp
  - ftps
  - smb
  - afp
  - nfs
  - webdav
  - bonjour
  - connect to server
  - network volumes
  - keychain
  - posix-rename
summary: Browse and change ZIP and TAR archives like folders, pack and unpack with Option+F5 and Option+F9, and connect to SMB, AFP, NFS, WebDAV, SFTP, and FTP servers with Keychain-stored credentials.
---

## Working Inside Archives

Press Return on supported archives to browse their contents right inside a pane just like normal folders. Native writers support safe in-place ZIP and TAR-family updates.

- Press Option+F5 to Pack selected local items into the target pane and Option+F9 to Unpack selected archives.
- Find Files (Cmd+F) can also scan inside ZIP, TAR, TAR.GZ, and 7z archives (up to 16 MiB per entry for text content).

## Remote Connections & Network Volumes

Connect to SMB, AFP, NFS, and WebDAV shares with File > Connect to Server… (Ctrl+K) or manage active mounts and Bonjour discovery via Network Volumes… in any pane location menu.

- Use Ctrl+F for ad-hoc SFTP/FTP connections and Ctrl+N for saved profiles; credentials are stored in macOS Keychain, never workspace JSON.
- Transfers respect SFTP posix-rename@openssh.com and server checksum extensions, warning whenever an FTP server lacks MLST/MLSD safety proof.
