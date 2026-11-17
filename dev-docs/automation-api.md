# Automation API v1 reference

Design and rationale: [ADR 0007](decisions/0007-local-automation-api-and-mcp.md). The schemas in `WscommanderCore` (`AutomationMethod.parameterSchema`) are authoritative; `api.methods` returns them.

## Connection

- Socket: `~/Library/Application Support/Wscommander/ipc/api.sock` (exists only while Settings > Automation > Enable is on).
- Framing: one JSON-RPC 2.0 object per line, UTF-8, at most 1 MiB per line.
- Request: `{"jsonrpc":"2.0","id":1,"method":"pane.list","params":{"pane":"left"}}`. `id` is a string or integer. `params` is an object and may be omitted when a method has no required parameters.
- Reply: `{"jsonrpc":"2.0","id":1,"result":{…}}` or `{"jsonrpc":"2.0","id":1,"error":{"code":1002,"message":"…","data":{"code":"permissionDenied"}}}`.
- Notification (no `id`, no reply): `api.cancel` with `{"id":<request id>}` cancels an in-flight request on the same connection.
- Requests on one connection run concurrently. Wait for a reply before sending a request that depends on it.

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
| `remote` | `profile`, `path` | `profile` is a saved profile id. `path` is absolute and normalized. The profile must already be connected in the app. |

**Pane selector:** `"left"`, `"right"`, `"active"`, or `"inactive"`.

**Entry:** `{"name","kind":"file|directory|symbolicLink","size"?,"modified"? (ISO 8601),"attributes"?,"path":TypedPath}`.

**Operation status:** `{"operationId","kind","title","origin":"api|user","client"?,"state","progress":{"completedItems","totalItems","bytes","currentPath"?},"bytesPerSecond"?,"items"?:[{"source"?,"destination"?,"outcome","message"?}],"itemsTruncated"?}`. `state` is `awaitingConfirmation`, `declined`, `queued`, `running`, `paused`, `completed`, `failed`, `cancelled`, or `removed`. `items` is present once the operation has ended (at most 500).

## Permission tiers

| Tier | Needs | Meaning |
|---|---|---|
| read | Enable | No change to files or to the app's view. |
| view | Enable | Changes pane location, tabs, selection, or the active pane only. |
| mutating | Enable + Allow file changes | Queues a file operation or controls the queue. |

Trash and delete additionally wait for the user's confirmation sheet, and `onConflict` values `overwrite`/`overwriteOlder` are refused, unless "Allow destructive operations without confirmation" is on.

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
| `compare.directories` | `compare_directories` | read | `left`, `right` (local), `recursive?`, `compareContents?`, `dateToleranceSeconds?`, `include?`, `includeIdentical?`, `direction?` (`leftToRight`, `rightToLeft`, `both`), `limit?` (1000, max 5000) | `comparisons:[{relativePath,difference,isDirectory}]`, `actions?:[{relativePath,action,overwritesExisting}]` (sync preview, never executed), `total`, `truncated`, `inaccessible` |
| `operation.list` | `list_operations` | read | — | `operations:[status]` |
| `operation.status` | `get_operation` | read | `operationId` | status |
| `command.list` | `list_commands` | read | — | `commands:[{id,title,category,available,automation:"view|mutating|denied"}]` |
| `remote.profiles` | `list_remote_profiles` | read | — | `profiles:[{id,protocol,host,port,username,connected}]` |
| `pane.navigate` | `navigate_pane` | view | `pane`; `location:TypedPath` **or** `action:"up|home|back|forward|refresh"`; `select?` (entry name), `timeoutMs?` (10000, max 60000) | pane state, `changed` |
| `pane.activate` | `activate_pane` | view | `pane` | `activePane` |
| `pane.select` | `select_entries` | view | `pane`, `mode:"replace|add|remove|all|none|invert"`, `names?`, `pattern?` (wildcards, with `add`/`remove`) | `selected`, `selectedCount`, `missing`, `cursor?` |
| `tab.open` | `open_tab` | view | `pane`, `location?`, `timeoutMs?` | pane state |
| `tab.close` | `close_tab` | view | `pane`, `index?` | pane state |
| `tab.select` | `select_tab` | view | `pane`, `index`, `timeoutMs?` | pane state |
| `operation.copy` | `copy` | mutating | `sources:[TypedPath]`, `destination:TypedPath`, `name?` (single source), `onConflict?` (`ask`, `skip`, `keepBoth`, `overwrite`, `overwriteOlder`) | status |
| `operation.move` | `move` | mutating, destructive | as copy | status |
| `operation.rename` | `rename` | mutating | `path`, `newName` | status |
| `operation.mkdir` | `create_directory` | mutating | `parent:TypedPath`, `name` | status |
| `operation.pack` | `pack` | mutating | `sources:[local]`, `destination` (local folder), `name`, `format?` (`zip`, `tar`, `tarGzip`, `tarXZ`, `tarBzip2`, `sevenZip`), `compression?` (`deflate`, `store`), `onConflict?` | status |
| `operation.extract` | `extract` | mutating | `archives:[local]`, `destination`, `separateSubdirectories?`, `fileMask?`, `onConflict?` | status |
| `operation.trash` | `trash` | mutating, destructive | `paths:[local]` | status (`awaitingConfirmation` unless unattended) |
| `operation.delete` | `delete` | mutating, destructive | `paths:[TypedPath]` | status (`awaitingConfirmation` unless unattended) |
| `operation.control` | `control_operation` | mutating | `operationId`, `action:"pause|resume|cancel|remove"` | `accepted`, `operation` (status) |
| `command.run` | `run_command` | per command | `id` | `invoked` |

`operation.copy`/`move` with archive sources extract those entries; with an archive destination they add to a writable archive. `operation.extract` unpacks whole archive files. Pack never removes its sources through the API. Sources of one call must all be local, all in one archive, or all on one remote profile; transfers between two remote locations are not supported. `/`, top-level folders, volume roots, and the home folder are refused as move, rename, trash, or delete targets. `operation.control` acts on queue rows; an operation that is still `awaitingConfirmation` can only be answered by the user. `search.start` searches the local filesystem (not inside archives), and at most four searches run at a time. `command.run` returns as soon as the command is dispatched; a command that opens a dialog waits for the user there.

## Errors

| `error.code` | `data.code` | Meaning |
|---|---|---|
| -32700 | `parseError` | The line is not JSON. |
| -32600 | `invalidRequest` | Not a JSON-RPC 2.0 request object, or the line is too long. |
| -32601 | `methodNotFound` | Unknown method. |
| -32602 | `invalidParams` | Schema or value validation failed; `data.path` names the parameter. |
| -32603 | `internalError` | Unexpected failure. |
| 1002 | `permissionDenied` | The method needs "Allow file changes". |
| 1003 | `destructiveNotAllowed` | The request needs "Allow destructive operations without confirmation". |
| 1004 | `notFound` | Path, entry, tab, operation, search, profile, or command does not exist. |
| 1005 | `unsupportedLocation` | The method does not support this location kind or target. |
| 1006 | `notConnected` | The remote profile is not connected in the app. |
| 1007 | `navigationFailed` | The pane kept its location; `message` is the pane status. |
| 1008 | `timeout` | The wait ended before the pane listing committed. |
| 1009 | `busy` | A limit was reached (connections, search sessions). |
| 1010 | `commandUnavailable` | The command is not automatable or not available now. |
| 1011 | `ioError` | A filesystem call failed. |
| 1012 | `notText` | The file is binary. |
| 1013 | `unsupportedVersion` | `api.hello` asked for an API version this app does not have. |
| 1014 | `cancelled` | The request was cancelled. |
| 1015 | `appNotReady` | The main window is not available or the app is quitting. |

## MCP bridge

`wsc mcp` (`Contents/Helpers/wsc-mcp`) serves the tools above over stdio. `WSCOMMANDER_API_SOCKET` overrides the socket path. A failed API call becomes a tool result with `isError: true` whose text is the error message and code; an unknown tool is JSON-RPC `-32602`. Results are returned as a JSON text block and, for protocol revisions from `2025-06-18`, as `structuredContent`.
