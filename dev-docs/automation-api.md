# Automation API v1 reference

Design and rationale: [ADR 0007](decisions/0007-local-automation-api-and-mcp.md). The schemas in `WscommanderCore` (`AutomationMethod.parameterSchema`) are authoritative; `api.methods` returns them.

## Connection

- Socket: `~/Library/Application Support/Wscommander/ipc/api.sock` (exists only while Settings > Automation > Enable is on).
- Framing: one JSON-RPC 2.0 object per line, UTF-8, at most 1 MiB per line.
- Request: `{"jsonrpc":"2.0","id":1,"method":"pane.list","params":{"pane":"left"}}`. `id` is a string or integer. `params` is an object and may be omitted when a method has no required parameters.
- Reply: `{"jsonrpc":"2.0","id":1,"result":{…}}` or `{"jsonrpc":"2.0","id":1,"error":{"code":1002,"message":"…","data":{"code":"permissionDenied"}}}`.
- Notification (no `id`, no reply): `api.cancel` with `{"id":<request id>}` cancels an in-flight request on the same connection.
- Requests on one connection run concurrently, up to 4 at a time; 12 more wait their turn. Across all connections 8 run and 24 wait. A request beyond these limits is answered `busy` at once. Wait for a reply before sending a request that depends on it.
- A request `id` must not be reused while its request is unanswered; a duplicate is answered `invalidRequest`.
- Closing the connection cancels its unanswered requests and stops the searches it started; a `search.start` that has not been answered yet starts no search. Operations already queued stay in the app's queue.
- A request that changes files is checked twice: when it arrives, and again in the main-thread turn in which the app gives the operation its queue row or changes a queue row. The second check covers what changed while the request waited: a closed connection or an `api.cancel` ends it with `cancelled`, and a switch that was turned off ends it with `permissionDenied` or `destructiveNotAllowed`. Nothing is queued and no queue row is controlled in those cases. `command.run` is checked in the turn that invokes its command in the same way, for the connection and the cancellation.
- An operation that has its queue row and has not started is withdrawn when the user turns off a switch it was queued under: the API itself, "Allow file changes", or, for a request that relied on it (`overwrite`/`overwriteOlder`, unconfirmed Trash or delete), "Allow destructive operations without confirmation". It ends as `cancelled` without running, and stays ended when the switch is turned on again. The queue asks the same question once more in the step that starts an operation. Closing the connection or `api.cancel` does not withdraw a queued operation or stop a running one.
- An operation that is already running is asked again as it goes; see [Switches turned off while an operation runs](#switches-turned-off-while-an-operation-runs).
- Read your replies: a connection with more than 16 MiB of unread replies is closed.

```sh
printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"app.state"}' \
  | nc -U "$HOME/Library/Application Support/Wscommander/ipc/api.sock"
```

## Types

**TypedPath** names a location or an entry. `type` selects the other keys; unknown keys are rejected.

| `type` | Keys | Rules |
|---|---|---|
| `local` | `path` | Absolute, no NUL, at most 4096 bytes; `.`, `..`, and empty components are removed lexically. `~` is not expanded. |
| `archive` | `archive`, `path` | `archive` follows the local rules. `path` is relative inside the archive, without leading `/`, `.`/`..`, or empty components; `""` is the archive root (or the whole archive as an operation source). |
| `remote` | `profile`, `path` | `profile` is a saved profile id. `path` is absolute and normalized. The profile must already be connected in the app, and still be when the operation runs: after Disconnect Remote nothing reconnects it but the user's Connect, and only once that Connect's first listing has succeeded. While a Connect is under way the profile is not connected. |

For native S3 and WebDAV profiles, the remote root is the configured bucket or HTTPS folder. Use decoded names in `path`. The client encodes them for HTTP. `remote.profiles` reports the protocol as `s3` or `webdav`. The username is empty for S3 and Bearer authentication. Access key IDs, secret keys, passwords and tokens are excluded from these responses.

**Pane selector:** `"left"`, `"right"`, `"active"`, or `"inactive"`.

**Entry:** `{"name","kind":"file|directory|symbolicLink","size"?,"modified"? (ISO 8601),"attributes"?,"path":TypedPath}`.

**Operation status:** `{"operationId","kind","title","origin":"api|user","client"?,"state","progress":{"completedItems","totalItems","bytes","currentPath"?},"bytesPerSecond"?,"items"?:[{"source"?,"destination"?,"outcome","message"?}],"itemsTruncated"?}`. An item's `outcome` is `completed`, `skipped`, `failed`, `cancelled`, `unsupported`, `partial`, or `copied`. `copied` is a move that copied the item and kept its source, with the reason in `message`; it does not make the operation `failed` (see [Uploads to a server](#uploads-to-a-server)). `state` is `awaitingConfirmation`, `declined`, `queued`, `running`, `paused`, `completed`, `failed`, `cancelled`, or `removed`. `declined` means nothing was queued: the user declined the confirmation, or confirmed after the client had disconnected or after "Allow file changes" was turned off. `cancelled` also covers an operation that was withdrawn before it started because its switch was turned off. An operation that was stopped while it ran is `failed`, and the items it did not complete carry the message “Stopped: permission revoked. …”. `items` is present once the operation has ended (at most 500).

## Permission tiers

| Tier | Needs | Meaning |
|---|---|---|
| read | Enable | No change to files or to the app's view. |
| view | Enable | Changes pane location, tabs, selection, or the active pane only. |
| mutating | Enable + Allow file changes | Queues a file operation or controls the queue. |

Trash and delete additionally wait for the user's confirmation sheet, and `onConflict` values `overwrite`/`overwriteOlder` are refused, unless "Allow destructive operations without confirmation" is on.

"destructive" in the Tier column (and in `api.methods` and the MCP `destructiveHint`) means the method can remove or replace existing data in some configuration, for example when a conflict is answered with Overwrite. It does not depend on the current switches.

## Methods

| Method | MCP tool | Tier | Parameters | Result |
|---|---|---|---|---|
| `api.hello` | — | read | `client?:{name,version?}`, `apiVersion?` | `apiVersion`, `app:{name,version,build}`, `permissions:{mutations,unattendedDestructive}` |
| `api.methods` | — | read | — | `methods:[{name,tier,destructive,tool?,schema}]` |
| `app.state` | `get_state` | read | — | `activePane`, `panes:{left,right}` (location, display path, tabs, view mode, sort, hidden files, listing generation/loading/count, cursor, selection count, capabilities, connection state, status), `permissions`, `pendingOperations` |
| `pane.list` | `list_directory` | read | `pane` **or** `location:TypedPath`; `offset?` (0), `limit?` (500, max 5000), `includeHidden?` (location only) | `location`, `entries`, `total`, `offset`, `nextOffset?` |
| `pane.selection` | `get_selection` | read | `pane`, `offset?`, `limit?` | `cursor?`, `entries`, `total`, `nextOffset?` |
| `file.info` | `get_file_info` | read | `path:TypedPath` | Entry plus, for local paths, `created`, `accessed`, `permissions`, `mode`, `owner`, `group`, `hidden`, `symlinkTarget?` |
| `file.readText` | `read_text_file` | read | `path` (local regular file), `offset?` (bytes), `maxBytes?` (65536, max 1048576), `encoding?` | `text`, `encoding`, `offset`, `bytesRead`, `fileSize`, `nextOffset?` |
| `search.start` | `search_start` | read | `roots:[TypedPath local]` **or** `pane`; `name?` (`*`), `nameRegex?`, `content?`, `contentRegex?`, `caseSensitive?`, `maxDepth?`, `maxResults?` (1000, max 10000) | `searchId` |
| `search.results` | `search_results` | read | `searchId`, `offset?`, `limit?` (500) | `state:"running|finished|cancelled|failed"`, `matches`, `total`, `visited`, `issues`, `nextOffset?`, `error?` |
| `search.stop` | `search_stop` | read | `searchId` | `stopped` |
| `checksum.compute` | `checksum` | read | `path` (local file), `algorithm?` (`sha256`; `crc32`, `md5`, `sha1`, `sha384`, `sha512`, `sha3-256`, `sha3-512`, `blake3`) | `algorithm`, `digest`, `size` |
| `compare.directories` | `compare_directories` | read | `left`, `right` (local), `recursive?`, `compareContents?`, `dateToleranceSeconds?`, `include?`, `includeIdentical?`, `direction?` (`leftToRight`, `rightToLeft`, `both`), `limit?` (1000, max 5000) | `comparisons:[{relativePath,difference,isDirectory}]`, `actions?:[{relativePath,action,overwritesExisting}]` (sync preview, never executed), `total`, `truncated`, `inaccessible`. The comparison stops once `limit` is exceeded: `truncated` is then true and `total` counts only the returned comparisons. Trees of more than 200,000 entries are refused with `unsupportedLocation` |
| `operation.list` | `list_operations` | read | — | `operations:[status]` |
| `operation.status` | `get_operation` | read | `operationId` | status |
| `command.list` | `list_commands` | read | — | `commands:[{id,title,category,available,automation:"view|denied"}]` |
| `remote.profiles` | `list_remote_profiles` | read | — | `profiles:[{id,protocol,host,port,username,connected}]` |
| `pane.navigate` | `navigate_pane` | view | `pane`; `location:TypedPath` **or** `action:"up|home|back|forward|refresh"`; `select?` (entry name), `timeoutMs?` (10000, max 60000) | pane state, `changed` |
| `pane.activate` | `activate_pane` | view | `pane` | `activePane` |
| `pane.select` | `select_entries` | view | `pane`, `mode:"replace|add|remove|all|none|invert"`, `names?`, `pattern?` (wildcards, with `add`/`remove`) | `selected`, `selectedCount`, `missing`, `cursor?` |
| `tab.open` | `open_tab` | view | `pane`, `location?`, `timeoutMs?` | pane state |
| `tab.close` | `close_tab` | view | `pane`, `index?` | pane state |
| `tab.select` | `select_tab` | view | `pane`, `index`, `timeoutMs?` | pane state |
| `operation.copy` | `copy` | mutating, destructive | `sources:[TypedPath]`, `destination:TypedPath`, `name?` (single source), `onConflict?` (`ask`, `skip`, `keepBoth`, `overwrite`, `overwriteOlder`) | status |
| `operation.move` | `move` | mutating, destructive | as copy | status |
| `operation.rename` | `rename` | mutating, destructive | `path`, `newName`, `onConflict?` | status |
| `operation.mkdir` | `create_directory` | mutating | `parent:TypedPath`, `name` | status |
| `operation.pack` | `pack` | mutating, destructive | `sources:[local]`, `destination` (local folder), `name`, `format?` (`zip`, `tar`, `tarGzip`, `tarXZ`, `tarBzip2`, `sevenZip`), `compression?` (`deflate`, `store`), `onConflict?` | status |
| `operation.extract` | `extract` | mutating, destructive | `archives:[local]` (ZIP, TAR, compressed TAR, or a gzip, xz, or bzip2 stream; see [Archive formats](#archive-formats)), `destination`, `separateSubdirectories?`, `fileMask?`, `onConflict?` | status |
| `operation.trash` | `trash` | mutating, destructive | `paths:[local]` | status (`awaitingConfirmation` unless unattended) |
| `operation.delete` | `delete` | mutating, destructive | `paths:[TypedPath]` | status (`awaitingConfirmation` unless unattended) |
| `operation.control` | `control_operation` | mutating | `operationId`, `action:"pause|resume|cancel|remove"` | `accepted`, `operation` (status) |
| `command.run` | `run_command` | view | `id` (a command on the [allow-list](#commands-run_command-may-invoke)) | `invoked` |

`operation.copy`/`move` with archive sources extract those entries; with an archive destination they add to a writable archive. `operation.extract` unpacks whole archive files. Which archive formats an API operation can extract and change is narrower than in the app; see [Archive formats](#archive-formats). Pack never removes its sources through the API. Sources of one call must all be local, all in one archive, or all on one remote profile; transfers between two remote locations are not supported. A rename onto a name that is already taken is always a conflict (`onConflict`, default `ask`); see [Rename onto an existing name](#rename-onto-an-existing-name). `operation.mkdir` only adds: a name that is already taken, by a file or a folder, fails the item (also inside an archive); nothing is asked and nothing is replaced, so `create_directory` is not marked destructive. `/`, top-level folders, volume roots, the home folder, and the folders that contain it are refused as move, rename, trash, or delete targets, also when they are named through a symbolic link or another alias (a symbolic link to such a folder is itself an ordinary entry). The sources are checked again when the operation runs, immediately before each step that renames, moves away, or removes a source (also after a conflict decision, and before the source removal that ends a cross-volume or cross-provider move); an operation whose source has become a protected location fails that item. This protection is API-only: operations the user starts in the app are not checked against it. `operation.control` acts on the queue rows of operations that were queued through the API (`origin: "api"`), by this client or another one; an operation that is still `awaitingConfirmation` can only be answered by the user. An operation the user started (`origin: "user"`) is listed by `operation.list` and `operation.status` and cannot be paused, resumed, cancelled, or removed by a client: every action on it is refused with `permissionDenied` (“This operation was not started through automation. …”). Such an operation carries none of the API's permissions, so a client that resumed one the user had paused would start work that no switch withdraws or stops. `search.start` searches the local filesystem (not inside archives), at most four searches run at a time, and a search ends after visiting 1,000,000 entries (reported in `issues`). `command.run` returns once the command has been invoked, which happens in the same main-thread turn as its second check; it does not wait for a dialog the command opens. See [Commands run_command may invoke](#commands-run_command-may-invoke).

## Commands run_command may invoke

`command.run` is an allow-list. It invokes a command only when the command cannot change a file, and it needs no switch beyond "Enable". `command.list` gives each command's `automation` value: `view` for a command on the list, `denied` for every other one. A `denied` command is refused with `commandUnavailable`, whatever the switches say, and is not invoked. A command that a later version adds is `denied` until it is put on the list.

| Group | Command ids |
|---|---|
| Navigation | `navigation.back`, `navigation.forward`, `navigation.goParent`, `navigation.goHome`, `navigation.refresh`, `navigation.openLocation`, `pane.openDirectoryInNewTab`, `pane.openDirectoryInOtherPaneTab`, `view.chooseDirectoryFromTree` |
| Panes and tabs | `pane.switch`, `pane.swap`, `pane.targetEqualsSource`, `pane.newTab`, `pane.closeTab`, `pane.nextTab`, `pane.previousTab`, `pane.focusTabs` |
| Cursor and selection | `pane.cursorLeft`, `pane.cursorRight`, `pane.cursorUp`, `pane.cursorDown`, `pane.markCurrent`, `pane.selectAll`, `pane.selectGroup`, `pane.unselectGroup`, `pane.invertSelection`, `pane.quickSearch`, `mark.loadSelection`, `mark.restoreClipboardSelection`, `mark.compareDirectories`, `mark.showOnlySelected`, `mark.restoreView` |
| View and sorting | `view.modeFull`, `view.modeBrief`, `view.modeThumbnails`, `view.sortAscending`, `view.sortDescending`, `view.toggleHiddenFiles`, `view.toggleDirectoryTree`, `view.toggleCommandOutput`, `view.toggleUserCommandBar`, `view.branch`, `view.branchSelectedDirectories`, `view.cancelBranchListing` |
| Windows | `application.about`, `search.find`, `window.showOperations`, `commandLine.focus` |
| Lister (when its window is open) | `lister.close`, `lister.nextFile`, `lister.previousFile`, `lister.reload`, `lister.toggleWrap`, `lister.find`, `lister.findNext`, `lister.findPrevious`, `lister.goToOffset`, `lister.pageDown`, `lister.pageUp`, `lister.modeText`, `lister.modeHex`, `lister.modeImage`, `lister.imageActualSize`, `lister.imageFit`, `lister.imageZoomIn`, `lister.imageZoomOut`, `lister.fontIncrease`, `lister.fontDecrease`, `lister.fontReset` |

Some of these open a dialog or a window in which the user then works (Select Group, Load Selection, Find); the client's call has returned by then, and what the user does there is the user's own.

Every command that can create, change, move, rename, link, trash, or delete anything is `denied`: its message says that it is “not available through automation; use the dedicated tool”, and names that tool where there is one.

| Denied command | Use instead |
|---|---|
| `file.copy` | `operation.copy` (`copy`) |
| `file.move` | `operation.move` (`move`) |
| `file.rename`, `file.renameInPlace` | `operation.rename` (`rename`) |
| `file.createFolder` | `operation.mkdir` (`create_directory`) |
| `archive.pack` | `operation.pack` (`pack`) |
| `archive.unpack` | `operation.extract` (`extract`) |
| `file.trash` | `operation.trash` (`trash`) |
| `file.deletePermanently` | `operation.delete` (`delete`) |
| `file.cutClipboard`, `file.copyClipboard`, `file.pasteClipboard`, `file.pasteMove`, `mark.copyNames`, `mark.copyPaths`, `mark.copyDetails` (the clipboard), `mark.saveSelection`, `file.newTextFile`, `file.downloadNow`, `file.removeDownload`, `file.batchRename`, `file.undoLastBatchRename`, `edit.undo`, `edit.redo`, and every `utility.*` command (Split, Combine, Create and Verify Checksums, Compare by Content, Change Attributes, Create Symbolic Link, Create Hard Link, Encode, Decode, Synchronize Directories, Find Duplicate Files) | nothing: they are used in the app |

Also `denied`, for other reasons: commands that quit or close the window, open Settings, launch an application or a shell (`pane.open`, `file.inspect`, `file.edit`, `file.revealFinder`, `file.openTerminal`, `file.share`, the command line), connect to or disconnect from a server, change the hotlist, open a menu that tracks the mouse, or work only inside another window.

`denied` as well: the four commands that hand a file to a renderer which follows what the file refers to. `lister.modeWeb` loads it into WebKit, which runs the page's scripts and requests its stylesheets, images, and anything a script asks for. `lister.modePreview`, `view.quickLook`, and `view.quickViewPane` give it to the system's Quick Look, which runs no scripts but requests the stylesheets and images an HTML file names, also from the network (observed with `qlmanage -p` against a loopback listener). A client that can choose such a file, or write one, would have WS Commander send a request of its choosing. Their message says so: “it shows a file with WebKit or the system's Quick Look, which load what the file refers to from the network”.

The Quick View pane, which only the user opens, follows the user's cursor and not a client's. After `pane.navigate`, `pane.select`, `pane.activate`, a tab method, or a command a client ran changed the cursor, the selection, or the location of the pane, also when the cursor is placed later, as the listing arrives, the pane shows “Preview paused: an automation client changed the cursor or the selection. Move the cursor to preview again.” and gives nothing to Quick Look. The same holds when a pane is listed again while an operation a client queued has not finished, or because it finished. The preview resumes when the user moves the cursor or the selection, navigates, or opens the pane again. The Quick Look panel shows the items the user opened it for and does not follow the cursor.

Listings and deferred cursor changes preserve their origin. A background listing that finishes during an unrelated key press leaves a paused preview paused.

The Lister commands that stay (`lister.nextFile`, `lister.previousFile`, `lister.reload`) let a client choose the file the Lister shows. The Lister shows such a file by itself, from the file's bytes: an HTML file as its source in Text mode, and a file it would give to Quick Look (PDF, media, office documents) in Hex mode. This holds for that file until the user chooses Web or Preview in the Lister, moves to another file, or opens one. The modes a client may select are Text, Hex, and Image. In the app, for the user, nothing changes: an HTML file the user opens or moves to is shown in Web mode as before, with scripts and network access.

Markdown files use the native Markdown preview, which displays HTML and external asset references as inert text. Automatic viewer fallback is skipped when a client chooses or reloads the file.

A command invoked through the registry runs as the user's own work: outside the request's permission, which can be withdrawn while the work waits or runs, and without the protected locations. That is why no switch makes a file-changing command available here.

## Archive formats

An API operation never starts a program that is given a path to write to (bsdtar extracting, an external archiver extracting or changing an archive): what such a program writes cannot be told from something another program puts in its place while it runs. What an API operation can do with an archive is therefore narrower than what the app can do for the user.

| Format | Extract (`operation.extract`, `operation.copy`/`move` with archive sources) | Change (`operation.copy`/`move` into it, `operation.rename`, `operation.mkdir`, `operation.delete`, a move out of it) | Create (`operation.pack`) |
|---|---|---|---|
| ZIP | yes | yes | yes |
| TAR | yes (a TAR whose names are not UTF-8: refused) | yes | yes |
| Compressed TAR (`.tar.gz`, `.tgz`, `.tar.xz`, `.tar.bz2`) | yes, read by WS Commander itself (copy only: a move is a change) | refused | yes |
| gzip, xz, bzip2 stream of one file | yes | no (read-only) | no |
| 7z | refused | no (read-only) | yes |
| RAR, ISO, CAB, LZH, XAR, AR, CPIO | refused | no (read-only) | no |
| Formats of an external archiver definition | refused | refused | no |

"Refused" for an operation that was queued means its item ends as `failed` with one of these messages, which begin with the archive's name in quotation marks: *“name” cannot be extracted through automation: its format is unpacked by a separate program that writes the files itself. Extract it in WS Commander.* or *“name” cannot be changed through automation: its format is rewritten by a separate program that writes the files itself. Change it in WS Commander.* Nothing is created, changed, or asked. `operation.copy`, `operation.move`, and `operation.mkdir` into a compressed TAR are refused when the request arrives, with `unsupportedLocation`. A copy out of a compressed TAR works; a move out of one is refused as a change, before anything is extracted, because the entry could not be removed from the archive afterwards.

What an API operation extracts has a budget, because a small archive can expand to any size and the size an entry states is the archive's claim: all API operations together hold at most 8 GiB of extracted data at a time, and the volume a piece is written to keeps 1 GiB free. Every piece is asked for before it is written, for ZIP (stored and deflated entries), TAR, compressed TAR, and gzip, xz, and bzip2 streams. What is extracted counts until the operation has handed it over and removed the folder it extracted into. A compressed TAR is decompressed into a temporary file that WS Commander holds open without a name, in the temporary folder, and read from there: it counts twice while it is extracted, as that decompressed archive and as the entries read out of it, so it needs room for its data twice, and the largest one that is extracted in full expands to 4 GiB. A ZIP entry that holds more than its stated size is cut off before the excess is written. An archive that does not fit is not extracted, what was written of it is discarded, and the item fails with *“name” was not extracted: the archive expands beyond the allowed size. Automation operations may hold 8 GB of decompressed data at a time and leave 1 GB free on the volume. Extract it in WS Commander.* A compressed TAR with more than 1,000,000 entries is refused as invalid. In the app such archives are extracted without these limits. A TAR, compressed or not, in the app as well, is refused as invalid when an entry's path or link target is longer than 4,096 bytes, or when all of them together are longer than 256 MiB. A compressed TAR is read like a TAR: an archive that holds symbolic or hard links is not extracted (the item fails), and extended attributes that macOS `tar` stored as `._name` entries come out as those files. An xz file with more than one stream is refused. Listing (`pane.list`, `pane.navigate`) works for every format the app reads.

When a file from the extraction folder has to be copied into place, the API checks the space on the destination volume and counts that copy while it is being written. A rename or filesystem clone reuses the existing data. If the destination runs out of room for a copy, the item fails and any files already put in place remain.

## Rename onto an existing name

`operation.rename` never merges folders, never replaces a folder or puts a folder where a file is, and never deletes the existing entry before it renames. `keepBoth` (the entry gets a free name such as `name (2).ext`) and `skip` work everywhere. `overwrite` and `overwriteOlder` apply only where the table says Overwrite; elsewhere the request falls back to asking the user, whose sheet then offers Keep Both, Skip, and Cancel. An Overwrite answer that does not apply fails the item and changes nothing. `operation.move` with a `name` keeps the move rules (folders merge).

| Location | File onto file | File onto folder, folder onto file, folder onto folder |
|---|---|---|
| Local | Overwrite (staged swap, source and destination identity re-checked), Keep Both, Skip | Keep Both, Skip |
| Archive (writable) | Overwrite (the archive is rewritten to a staged copy, only while it is still the file the entries were read from), Keep Both, Skip | Keep Both, Skip |
| SFTP with `posix-rename@openssh.com` | Overwrite (one atomic request), Keep Both, Skip | Keep Both, Skip |
| SFTP without the extension | Keep Both, Skip | Keep Both, Skip |
| FTP | Keep Both, Skip | Keep Both, Skip |

A conflict answer holds for what was there when the question was asked. Before the rename is carried out, the source and the item that has the name must still be the same items (device, inode, and type for a local source; for a local file that is replaced also its size and modification and change times; for an archive, the same archive file by device, inode, size, and modification and change times, with both entries still of the same kind). Otherwise the item fails and nothing is renamed or replaced.

FTP has no rename that refuses an existing name. A rename (also the one Keep Both performs) is sent by itself only when the server has shown the new name to be unused with both machine-readable answers: `MLST` answered 550 for the exact name, and every record of the folder's `MLSD` listing follows the RFC 3659 grammar and none has the name in any letter case. `LIST`, a 550 from `SIZE`, and an `MLSD` reply with a malformed record are never such proof.

On a server that cannot give that proof (for example vsftpd, which has neither `MLST` nor `MLSD`), a rename onto a name that is not known to be taken asks the user with a warning sheet: “This server cannot confirm that “name” is unused. If you continue, the rename might replace an existing item with that name.” with **Continue** and **Cancel**. No parameter and no switch answers this sheet: `onConflict` does not apply to it, and "Allow destructive operations without confirmation" does not skip it. While it is open the operation is `running`; Cancel ends it as `cancelled` with nothing renamed, and Continue renames after one more lookup of the name. A name the server does report as taken (through `MLST`, `SIZE`, or a listing) is not a warning but the conflict in the table above, also when it turns up after Continue.

## Uploads to FTP

An upload (`operation.copy`/`move` to an FTP location) publishes its staged file under the final name without a decision only under the same proof, checked before the transfer and again before the final rename. On a server that cannot give it, the upload is a conflict even when the name may be new: `ask` shows the conflict sheet, `skip` skips the item, `keepBoth` falls back to asking (remote destinations have no Keep Both), and `overwrite` replaces a file that is there. This holds for every source: a local file, and each file of an archive entry or archive folder, which is asked about one by one. With a decision to overwrite, what has the name is looked up again after the data has arrived: only an entry the server reports as a file is replaced. A folder, or an entry whose kind the server does not tell, is never replaced or moved aside; that item fails. The staged file is given the name with one `RNTO`, which replaces the file on most servers. Where the server refuses, the old file is renamed aside first; it is put back, if the upload cannot be published, only when the server shows the name to be unused (`MLST` and `MLSD`), and it is deleted afterwards only while the server shows that its backup name still holds it (the `unique` fact of `MLST`, or a digest). Otherwise it stays under that name and the item fails with “Replacement was installed, but the previous destination could not be removed; it remains at <path>.”

A file that was set aside is put back, when the upload cannot be published, only while the server shows that its backup name still holds it (the `unique` fact or a digest, recorded before it was renamed) and that its own name is unused. On a server that gives neither a `unique` fact nor a digest it stays under the backup name, and the item fails with “The existing file was set aside as <path>. That name could not be confirmed to still hold it, so nothing was put back.”

Uploads to SFTP follow the same rules, with one request where FTP has `RNFR`/`RNTO`; on a server without `posix-rename@openssh.com` a replaced file is set aside like on FTP and is identified by a digest (`check-file`, `md5-hash`). On such a server the staged file is compared twice, by the server's digest: before the old file is set aside, and again when that rename has been answered, directly before the rename that publishes. If another client put a different file under the staged name in between, nothing is published, and the old file gets its name back while its backup name still holds it.

## Uploads to a server

An upload arrives under a temporary name (`.ws-` and random characters) and is then renamed. That name is only a name: another client of the server can rename the file away and put its own there. What WS Commander compares before it renames or deletes the temporary file depends on whether the server computes a cryptographic digest of a file (SFTP `check-file` or `md5-hash`; FTP `HASH`, `XSHA256`, `XSHA512`, `XSHA1`, `XMD5`). OpenSSH's SFTP server and vsftpd compute none. The same rules hold for F5/F6 in the app.

| | Server computes a digest | Server computes none (OpenSSH) |
|---|---|---|
| `operation.copy` to a name that is unused | compared by the server's digest, then renamed | renamed as it is; nothing is compared or read back |
| `operation.copy` that replaces a file (`overwrite`, `overwriteOlder`, or the user's Overwrite) | compared by the server's digest, then replaced | SFTP with `posix-rename@openssh.com`: read back and compared, then replaced in one request. SFTP without it: refused (below). FTP: read back and compared, then `RNTO` |
| `operation.move` to the server | uploaded like a copy; the source is removed once the server's digest of the file under the final name is the source's | **copy only**: uploaded like a copy, the source is kept, the item's `outcome` is `copied` |
| a temporary file that is not published (cancelled, failed, stopped) | deleted on the server's digest, also after an interrupted upload | read back and compared, then deleted |

**A move to a server that computes no digest copies and keeps its source.** The item ends with `outcome: "copied"` and the message *“name” was copied; its source was kept because the server cannot verify the upload.*; the operation goes on with its next item and ends as `completed` unless another item failed. This holds for a local file and for an archive entry, and for F6 in the app. Delete the source yourself once you have checked the upload, or use `operation.copy`. On a server that computes digests a digest that differs keeps the source and fails the item: *… was copied, but its source was kept: the file on the server and the source no longer have the same content.*

A read-back transfers the file a second time, and progress stands still meanwhile; it now happens only for a replacement and a cleanup on a server without digests. If the temporary name does not hold what was sent when it is compared, nothing is published: the item fails with “The uploaded file is no longer under its temporary name on the server, so nothing was put in place.”, the destination keeps what it had, and a different file under that name is not deleted either (“A temporary item was kept at <path>, because it could not be confirmed to be the one this operation created.”).

Not covered on a server that computes no digest: another client that swaps the temporary file while it is read back has its file put in the place of the file that is replaced, or deleted by the cleanup; and one that puts its own file under the temporary name of an upload to a new name has that file published under the new name (nothing is replaced, and a move keeps its source).

**An SFTP server that has neither `posix-rename@openssh.com` nor a digest extension gets no replacing upload**: nothing on it shows, directly before the rename that publishes, that the staged name still holds the upload. `overwrite` and `overwriteOlder` fail the item there with *“name” already exists and was not replaced: this server cannot replace a file safely. It offers neither an atomic rename nor a checksum of a file. Upload under another name, or skip the item.* Nothing is sent and nobody is asked. `keepBoth` uploads under a free name next to the file (`name (2).ext`), `skip` skips, and `ask` opens the conflict sheet, which offers Keep Both, Skip, and Cancel there. An upload to a name that is unused is carried out as on any server. OpenSSH's server has the extension and is not affected.

When the connection is lost before a rename is answered, the server may or may not have carried it out, and the item's message says where things may be: “The rename that sets the existing file aside was sent, and its answer did not arrive: if the file is missing, it is at <path>.”; “The rename that puts the upload in place was sent, and its answer did not arrive: the upload may be at <path>.” (a move keeps its source); and for `operation.rename` on a server, “The rename of <path> was sent, and its answer did not arrive: the item may now be at <path>.” Where the server lets the client see what happened, it looks first: a file that is still under its name, or that it can identify under the backup name, has its name back, and a staged upload that is still under its staged name was not published and is removed.

## Overwriting a local file

`overwrite`, `overwriteOlder`, and the user's Overwrite answer replace the local file that had the name when the question was asked, in the state it had then (device, inode, type, size, modification and change times). The new file is written under a staged name and swapped in after that comparison. This holds for copies and moves between local folders, extraction from an archive, downloads from FTP and SFTP, and `operation.pack` onto an existing archive name. If another file took the name, or the file changed, while the question was open or the transfer ran, it is not replaced on that answer. "Changed" includes a change of permissions or of an extended attribute such as a Finder tag: they move the file's change time, which is also the only thing that shows a file rewritten in place with its modification time put back. The conflict is then asked again, about the file as it is now. That repeated question is never answered by `onConflict` or by an earlier "apply to all" answer: it opens the conflict sheet (headed “The existing item changed”), whatever the switches say, and the operation is `running` until the user answers. Overwrite there replaces the file; Skip keeps it. A destination that has changed again after each of three repetitions fails the item with “The destination changed again after each answer about it, so it was not replaced”. A file that appears under a name that was free when the transfer began is a conflict like any other.

A file that was written next to the destination and could not be published (the folder stopped being writable, the conflict was skipped after the data had arrived, the operation was stopped) is removed. If it cannot be removed, the item fails and its message ends with “A temporary file could not be removed and remains at <full path>.” The same holds for every temporary entry an operation creates: a staged replacement, a rewritten archive, a staged upload on a server (the path is then the server's), and the folder an archive is extracted into (“A temporary folder could not be removed and remains at <full path>.”). An item that would have ended as `cancelled` is `failed` in that case, so that the path is reported.

A temporary entry is removed only while it is still the one the operation created (the same file or folder by device and file number, recorded when it was created), and it is put in a destination's place only then. If another program renamed it away and put something else under its name, that entry is neither removed nor published: the item fails with “A temporary item was kept at <full path>, because it could not be confirmed to be the one this operation created.” A file that was moved aside is given its name back only with a rename that replaces nothing.

The same holds inside a folder an operation works in (the folder an archive is extracted into, the folders archive rewrites use): the operation records every entry it creates there, hands over only recorded entries, and removes only recorded entries. Something another program put into such a folder, or put in the place of an entry there, is not copied to the destination, uploaded, packed, or deleted: the item fails, its message names up to three such entries with the sentence above, and the folder with “A temporary folder could not be removed and remains at <full path>.” The removal does not go into a volume mounted in the folder, and stops if the folder was moved. An archive rewrite whose own work folder cannot be removed fails in the same way, and the archive is left as it was. An API operation starts neither bsdtar to extract nor an external archiver (see [Archive formats](#archive-formats)), so everything in such a folder was created by WS Commander itself and recorded as it was created.

## Switches turned off while an operation runs

A running operation is not cancelled when the user turns off a switch in Settings > Automation. Before every later step it reads the switches again, also after every wait inside a step (a sheet, a listing, a comparison, a transfer, a connection), immediately before the change that follows it:

| Switch turned off | A running operation |
|---|---|
| "Allow destructive operations without confirmation" | `overwrite` and `overwriteOlder` stop answering: the next conflict opens the conflict sheet, as with `ask`. The same holds for an "apply to all" Overwrite the user gave in the sheet while the switch was on. An Overwrite that was given in either way for the file that was in transit is asked for again before that file's destination is replaced (in an archive destination, and for a rename onto a file on an SFTP server, the item fails instead). On a server this is asked before every command of the replacement, also between `RNFR` and `RNTO`. An unconfirmed `operation.trash` or `operation.delete` stops before its next removal. A Trash or delete the user confirmed continues. |
| "Allow file changes", or the API itself | The operation stops before its next file, item, overwrite, or removal. A copy between local folders finishes the file it is writing. A download, an upload, a new or rewritten archive, and a replacement arrive under a temporary name and are not published; the temporary file is removed. A move whose copy was complete keeps its source, also when the switch is turned off while the source is compared with the copy; a remote source that was set aside gets its name back. |

A stopped operation ends as `failed`. Each item it did not complete has the message “Stopped: permission revoked. A permission this operation needs was turned off in Settings > Automation while it was running.”; a move whose copy was complete says that the item was copied and its source kept, followed by that message, and a folder that was partly copied is named. Turning the switch on again does not give a running operation its permission back. Operations the user started in the app are not affected by the switches.

## Moves

A move that cannot rename (between volumes, or between a local folder, an archive, and a remote) copies and then removes the source. The removal takes only what the copy read: an archive entry is removed only from the archive file in the version it was extracted from (device, inode, size, modification and change times); local files moved into an archive or to a remote are removed only if they are unchanged since they were recorded before that read (device, inode, size, modification and change times), folders only when empty. Otherwise the copy stays, the source stays, and the item fails with a message naming what changed. A move keeps its whole source when a conflict inside it was skipped. Folders are removed through descriptors the operation holds open; a folder that is moved onto a protected location while it is being emptied stops the removal and fails the item.

A move from S3 or WebDAV compares the downloaded file with a second GET. Only a byte-for-byte match with a strong ETag allows DELETE, which carries that ETag in `If-Match`. WebDAV also checks that the resource is a file and still has the same ETag. A move to either service keeps the source unless the server supplies a matching whole-file SHA-256 checksum. An ETag alone cannot verify an upload. Multipart S3 uploads publish on completion, and WebDAV uploads publish by moving a staged file. Each publication checks the operation’s permission and overwrite decision again. A single S3 PUT of up to 8 MiB writes directly under a conditional final name and may finish after a switch changes.

A move from FTP or SFTP sets its source aside first: it renames the remote file to `.ws-` and six random characters in the same folder, downloads it from there, and deletes that name once the local copy is in place. A file another client writes under the source's own name during the move is therefore never deleted. The staged name is ten bytes, never longer than a name of ten bytes or more, so the staged path fits wherever the file's own does. For a shorter name the server may refuse the longer path; a dot and random characters as long as the name are then tried (two bytes for a one-byte name). Uploads use staged names of the same form.

Immediately before the delete, the file that has the staged name is compared with the local copy, because another client could have put a different file there during the download. A server that computes cryptographic digests is asked for one (SFTP `check-file` or `md5-hash`; FTP `HASH`, `XSHA256`, `XSHA512`, `XSHA1`, or `XMD5`, as named in `FEAT`; SHA-256, SHA-512, and SHA-384 before SHA-1 and MD5). A CRC (`XCRC`, `HASH` with CRC32) is never used: different files can share one. Any other server, including OpenSSH's and one that offers a CRC only, has the staged file read back in full and compared byte for byte: **a move from such a server transfers each file twice**, and its progress stands still during the second transfer. The outcomes:

| Situation | Remote source | Item |
|---|---|---|
| Download and local copy succeed | deleted (under its staged name) | `completed` |
| Download fails, is cancelled, or its local conflict is skipped | renamed back to its name | `failed`, `cancelled`, or `skipped` |
| The staged file does not have the content that was downloaded, or cannot be compared with it | renamed back to the source's name | `failed`: the local copy exists, “… was copied, but its source was kept: the file on the server no longer has the content that was downloaded.” (or “… its content on the server could not be compared with the downloaded copy (…)”) |
| The staged file's listed size or time differs from the source's before the move | renamed back | `failed` (“The source changed during the transfer, so it was kept”) |
| The server does not rename the source aside (refused, unsupported, no staged name fits its path limit, or an FTP server without `MLST` and `MLSD`, which cannot show the staged name to be unused) | untouched | `failed`: the local copy exists, “… was copied, but its source was kept: this server could not set it aside for the move.” |
| "Allow file changes" is turned off during the download or the comparison | renamed back to its name | `failed` (“Stopped: permission revoked. …”; after the download was published: “… was copied, but its source was kept: Stopped: permission revoked. …”) |
| The source cannot be renamed back (its name was taken meanwhile, or the connection was lost) | stays under its staged name | `failed`, and the message names the staged file |

What this does not cover: the time between the comparison and the delete request. A file put under the staged name in that time, or bytes a program on the server writes in that time through a handle it opened before the move, are deleted. On a server whose strongest digest is SHA-1 or MD5, a file crafted to have the downloaded file's digest is taken for it.

## Errors

| `error.code` | `data.code` | Meaning |
|---|---|---|
| -32700 | `parseError` | The line is not JSON. |
| -32600 | `invalidRequest` | Not a JSON-RPC 2.0 request object, the line is too long, or the `id` is still in use by an unanswered request. |
| -32601 | `methodNotFound` | Unknown method. |
| -32602 | `invalidParams` | Schema or value validation failed; `data.path` names the parameter. |
| -32603 | `internalError` | Unexpected failure. |
| 1002 | `permissionDenied` | The method needs "Allow file changes", or `operation.control` named an operation that was not started through automation. |
| 1003 | `destructiveNotAllowed` | The request needs "Allow destructive operations without confirmation". |
| 1004 | `notFound` | Path, entry, tab, operation, search, profile, or command does not exist. |
| 1005 | `unsupportedLocation` | The method does not support this location kind or target, or the archive format cannot be changed through the API. |
| 1006 | `notConnected` | The remote profile is not connected in the app. An operation that was queued while it was connected and runs after the user disconnected it is not refused with this code: it fails its items with “Remote location disconnected.” and opens no connection. |
| 1007 | `navigationFailed` | The pane kept its location; `message` is the pane status. |
| 1008 | `timeout` | The wait ended before the pane listing committed. |
| 1009 | `busy` | A limit was reached (connections, running and waiting requests, search sessions). |
| 1010 | `commandUnavailable` | The command is not on the `run_command` allow-list, or is not available for the current pane or selection. |
| 1011 | `ioError` | A filesystem call failed. |
| 1012 | `notText` | The file is binary. |
| 1013 | `unsupportedVersion` | `api.hello` asked for an API version this app does not have. |
| 1014 | `cancelled` | The request was cancelled. |
| 1015 | `appNotReady` | The main window is not available or the app is quitting. |

## MCP bridge

`wsc mcp` (`Contents/Helpers/wsc-mcp`) serves the tools above over stdio. `WSCOMMANDER_API_SOCKET` overrides the socket path. A failed API call becomes a tool result with `isError: true` whose text is the error message and code; an unknown tool is JSON-RPC `-32602`. Results are returned as a JSON text block and, for protocol revisions from `2025-06-18`, as `structuredContent`.

## Enforcing MCP Usage in AI Harnesses (`wsc guard`)

Agents connected to both a shell tool (`Bash`) and `wsc mcp` can otherwise bypass WS Commander's protected-path guards, confirmation sheets, and JSONL audit log unless the harness constrains shell file commands. WS Commander bundles self-contained harness guardrails directly inside `wsc`:

- `wsc guard print claude-hook` / `claude-settings` / `codex` / `prompt` — Print the canonical templates matching [`Scripts/agent-guard/`](../Scripts/agent-guard/).
- `wsc guard install claude-code [--dry-run]` — Installs `~/.claude/hooks/force-wscommander.js` (`PreToolUse` AST/segment hook blocking `rm`, `rmdir`, `unlink`, `mv`, `cp`, `ditto`, `rsync`, `scp`, `sftp`, `ftp`, `find -delete`, destructive `xargs`, and inline Python/Node/Ruby/Perl deletion calls while allowing `git`, `swift`, `xcodebuild`, `npm`, and `wsc`), and merges `permissions.deny` + `hooks.PreToolUse` non-destructively and idempotently into `~/.claude/settings.json` (creating `settings.json.bak` and aborting without clobbering on invalid JSON).
- `wsc guard install codex [--dry-run]` — Installs Codex Starlark `execpolicy` rules into `~/.codex/rules/wscommander.rules` without disturbing existing `.rules` files.

Run `sh Tests/wsc/test-wsc-guard.sh` (or pass a built `WS Commander.app/Contents/Resources/bin/wsc`) to verify template parity, non-destructive installation, and hook allow/deny behavior.
