---
title: Lister (F3) & Built-In Text Editor (F4) — WS Commander Docs
description: Inspect files in Lister, edit local and remote text files with F4, and recover changes after an interrupted SFTP save.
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

## Edit a remote text file

In a connected SFTP or FTP pane, select a text file up to 32 MiB and press F4. The built-in editor opens a private working copy. Press F4 again on the same file to return to that window.

- On SFTP, press Cmd+S to queue your changes. Follow the transfer in **Window > Show/Hide Operations**. Wait for the result in the editor title bar before disconnecting. **Uploaded** means the server confirmed the saved contents with a checksum.
- If the remote file changed, choose **Overwrite Remote** to replace the version you reviewed. WS Commander checks it again when the upload starts.
- Choose **Save Copy…** to continue editing a local file, or **Cancel** to keep your changes in the editor without replacing the server file.
- On FTP and FTPS, press Cmd+S and choose a local destination. The available FTP commands cannot guarantee private staging, preserve permissions, and prevent overwriting another writer’s changes.

> **Note:** During an SFTP save, the file name can briefly disappear while WS Commander sets the original aside. The editor checks the displaced file, the uploaded contents and the permissions. SFTP v3 cannot prevent another writer from changing either file after a check.

## Recover a remote edit

If you remove a save from the queue, keep the editor open and press Cmd+S to retry on the same connection. If you disconnected or the result is uncertain, use **Save Copy…** to keep your changes locally.

- **Upload unconfirmed** means the editor read back your changes but could not verify the file now under that name. Without a server checksum, a read can finish on a file that someone else has already replaced. Each replacement keeps a hidden backup on the server. On close, the editor lists the paths and keeps a local copy of your latest save.
- After a failed save, the original name may be missing. WS Commander tries to restore the original only when the name is free and the server checksum and metadata still match the approved version. If the reply is lost, the app checks both names when it can.
- Refresh the remote folder and show hidden files. Check the paths in the alert. Compare the current file, the hidden backup and your local copy. Another writer may have changed the backup or replaced it with a different file.
- Restore a verified backup only if the original name is free. If another file has taken that name, keep both files and resolve the differences before removing either one.
- If you close the editor with changes still waiting for upload, note the local copy’s path in the alert. Open that file to recover your text.
- To stop pending uploads when quitting, choose **Keep Copies and Quit**. The app shows the paths of the verified copies.
- If the app cannot verify a local copy, it keeps your edits in memory and blocks quitting. Free disk space and choose **Retry** or save a copy from the open editor.

## Review a local Git repository

Open a folder in a local Git working tree. When the branch appears in the pane header, choose **View > Git Review**. The review opens in a separate split window. Choose the command again to close it. You need Apple Git from Command Line Tools or Xcode.

- Choose **Changed Files** to compare **Staged** changes against HEAD or **Unstaged** changes against the index. A file can appear twice. Moves appear as a deletion and an addition.
- Choose **Repository Files** for all tracked paths. Select **Codebase Tree** on the right to locate a file in the index.
- Choose **Unified Diff** or **Side by Side**. A plus marks an addition and a minus marks a deletion. A ␍ marks CRLF and a ␄ marks a missing final newline.
- Select a conflict to compare **Base**, **Ours** and **Theirs** in the diff pane. Review leaves the conflict unresolved.
- Choose **Blame** to see the commit and author for each line at HEAD or at the selected revision.
- Choose **Commits** or **Stashes** and select one of the most recent 100 entries. Compare its contents with its first parent. A stash can also contain untracked files.
- Press F3 to read the working file in Lister or F4 to open it in the built-in editor. These actions always use the local working copy. Historical rows have neither action.
- Choose **Refresh** after staging files or changing branches. The diff also refreshes when the selected working file changes.

> **Note:** Review reads local Git data only. Text comparison accepts UTF-8 files up to 2 MiB per side, 50,000 lines and 16 KiB per line, with an edit distance up to 4,096. Use F3 to inspect a binary or larger working file.

---

Previous: [Navigation, Selection & Folder Sizing](/docs/navigation-selection.md) · Next: [File Transfers, Parallel Queue & Direct SMB Copy](/docs/transfers-queue.md) · [All topics](/docs/llms.txt)
