# Local Automation API and MCP Server

**Status:** Accepted (2026-11-17).

## Decision

WS Commander exposes a versioned local automation API (v1) owned by the running app, plus an MCP server that bridges to it, so scripts and AI agents (Claude Code, Claude Desktop, Codex) can read pane state, navigate, and queue file operations. The reference for methods, parameters, and errors is [automation-api.md](../automation-api.md).

### Transport

The app listens on a Unix-domain stream socket at `~/Library/Application Support/Wscommander/ipc/api.sock`. The `ipc` directory is created with mode 0700 and verified to be a real directory owned by the user before `bind`, so the socket is never reachable during the window before its own `chmod 0600`. Every accepted connection is checked with `getpeereid`; a peer with another UID is closed without a reply. There is no TCP, UDP, or Bonjour listener and no Mach service. A stale socket file is replaced only when nothing answers on it; a live endpoint owned by another running copy is left alone and reported in Settings.

Messages are JSON-RPC 2.0, one UTF-8 JSON object per line, in both directions (the framing MCP recommends for custom byte-stream transports). A connection may have several requests in flight; replies carry the request `id`. A line is limited to 1 MiB and the app accepts at most 8 connections.

Work is bounded. A connection runs at most 4 requests at a time and keeps 12 more waiting; across all connections 8 run and 24 wait. A request beyond either bound, and a request whose `id` is still in use on its connection, is refused at once (`busy`, `invalidRequest`) instead of starting a task. Replies are queued per connection and written by that connection's own thread, so neither a request nor `stop()` ever waits for a client to read; a client that lets more than 16 MiB of replies pile up is disconnected. Turning the API off or quitting shuts every socket down without waiting for its client.

A Unix socket was chosen over XPC because an XPC Mach service needs a launchd registration (a LaunchAgent or `SMAppService`) to be discoverable by an unrelated command-line client, which adds an install step and a second lifecycle; an anonymous XPC listener cannot be found by the bridge at all. The socket follows the pattern already used for the SSH askpass channel (private directory, 0600 socket, peer-UID check), is exercised by a stub endpoint in tests without launching the app, and is usable from a shell with `nc -U`.

### MCP packaging

`wsc` is a POSIX `sh` script and cannot translate MCP tool calls into API requests, so the bridge is a separate small Swift command-line target, `wsc-mcp`. It links `WscommanderCore` (which holds the tool catalog, the MCP message handling, and the socket client) and is installed at `WS Commander.app/Contents/Helpers/wsc-mcp`, the bundle location for helper executables, with `@executable_path/../Frameworks` on its runpath. `wsc mcp` resolves its own location through symbolic links and `exec`s that helper, so a client configuration is:

```json
{ "command": "/Applications/WS Commander.app/Contents/Resources/bin/wsc", "args": ["mcp"] }
```

`mcp` is reserved as the first `wsc` argument; a folder named `mcp` is opened with `wsc ./mcp`.

The bridge speaks MCP over stdio and is dual-era. Requests carrying `_meta["io.modelcontextprotocol/protocolVersion"]` are served statelessly under revision `2026-07-28` (`server/discover`, `resultType`, caching hints on `tools/list`). An `initialize` request selects the handshake-based revisions `2025-11-25`, `2025-06-18`, `2025-03-26`, and `2024-11-05` for that process. A request with neither is rejected with `-32602`. Tool definitions and `initialize`/`server/discover`/`tools/list` are answered from the static catalog and never need the app.

**When the app is not running** (or the API is off) the bridge does not launch it. A tool call returns a tool error (`isError: true`) that says to open WS Commander and enable Settings > Automation. The API is opt-in, the bridge cannot turn it on, and starting a GUI file manager because an agent listed its tools would surprise the user. The bridge connects lazily and reconnects on the next call, so starting the app later needs no client restart.

### Security model

- **Off by default.** `automation.enabled` is false in new and migrated settings; while it is false there is no socket. Reset All Settings turns it off.
- **Three permission tiers**, fixed per method in Core:
  - *read*: returns state or file data, changes nothing;
  - *view*: changes only WS Commander's own view state (pane location, tabs, selection, active pane). These need only the main toggle, as `wscommander://` links already navigate panes;
  - *mutating*: changes files. These need the separate `automation.allowMutations` toggle and otherwise fail with `permissionDenied`.
- **Destructive operations keep their confirmation.** Trash and permanent delete always present the app's confirmation sheet, naming the requesting client, regardless of the user's own "Confirm destructive operations" preference; the call returns at once with state `awaitingConfirmation` and the operation is queued only if the user confirms. A pending confirmation can be answered only by the user. A conflict (an existing destination) is resolved through the app's conflict sheet (`onConflict: "ask"`, the default). This includes a rename onto a name that is taken, in a local folder, an archive, and on FTP and SFTP: the rename never replaces by itself. FTP has no exclusive rename, so the client looks the new name up before `RNTO` and treats an occupied name as a conflict; if the server cannot answer, the rename fails. Replacing on a remote removes the approved file first and never removes a folder. The non-destructive policies `skip` and `keepBoth` may be chosen by the client. `overwrite` and `overwriteOlder`, and unconfirmed Trash/delete, are accepted only when the third toggle, `automation.allowUnattendedDestructive`, is on; otherwise they fail with `destructiveNotAllowed`. An automatic `overwrite` still never replaces a file with a folder or a folder with a file.
- **One queue.** Every operation is a `PaneOperation` (or `FileOperation.trash`) submitted through `FileOperationPresenter`, so it has a row in the Operations window, shares `OperationAdmissionOrder` with user operations, and can be paused, cancelled, or removed by the user. It carries the user's operation settings snapshot (verification, clone use). The API has no code path that writes, moves, or deletes files itself, so the engine's merge, staged-replacement, and verified-source-removal rules apply unchanged. A `PaneOperation` carries its conflict policy (default `ask`); a preset policy returns only answers the conflict sheet could have given, and falls back to the sheet where that answer does not apply (Keep Both on a destination without it, Overwrite on a file/folder clash).
- **Typed, validated arguments.** Locations and entries are objects (`{"type":"local","path":…}`, `{"type":"archive","archive":…,"path":…}`, `{"type":"remote","profile":…,"path":…}`), never concatenated strings. Local and archive-file paths must be absolute, free of NUL, and are standardized lexically; archive inner paths must be relative without `.`/`..`/empty components; names are single components. Parameters are checked against the method's JSON Schema (unknown keys are rejected) before typed decoding.
- **Protected roots.** `/`, top-level folders such as `/Users`, volume roots, the home folder, and the folders that contain it cannot be moved, renamed, trashed, or deleted through the API, whatever the settings say. The check (`ProtectedLocations`) resolves the entry's parent folder through every symbolic link and compares both the resulting path and the entry's device and inode, so another name for a protected folder is recognized; the last component is taken as it is, so a symbolic link to a protected folder is an ordinary entry. The request is checked, and each source is checked again by the engine immediately before it is renamed, moved, deleted, or trashed, because the path can come to mean something else while the operation waits for a confirmation or for the queue. A change in the instant between that check and the system call is not excluded.
- **No secrets, no launching.** Remote profiles are reported as id, protocol, host, port, user name, and connection state only. The API never reads the Keychain, never starts a remote connection or credential prompt, never opens a file with an application, and never runs a shell command. `command.run` works from an explicit per-command policy table: unlisted commands, commands that launch applications or shells, and destructive commands (which have dedicated operation methods) are refused.
- **Visible and audited.** While a client is connected the main window's title bar names it in the window subtitle ("Automation client connected: …"); Settings > Automation lists connected clients. Every request is appended to `automation-audit.jsonl` (mode 0600, rotated at 1 MiB) with time, client, method, tier, target summary, and outcome; Settings shows the recent entries. Before writing or rotating, the opened file must be a regular file with one name, owned by the user, and not a symbolic link, and it is set to 0600 even when it already existed with another mode; otherwise nothing is written to disk.

### API surface and concurrency

v1 covers app/pane state, navigation, tabs, selection, listing (pane or any typed location), file info, bounded text reads through the Lister's `PagedFileReader`, headless search sessions (start/poll/stop), checksums, read-only compare/sync preview, queued copy/move/rename/mkdir/pack/extract/trash/delete, operation status and control, and registry commands. Each method has one JSON Schema used both for validation and as the MCP tool's `inputSchema`; MCP tools map one-to-one to methods and carry `readOnlyHint`/`destructiveHint`/`idempotentHint`/`openWorldHint`. `destructiveHint` states the most a tool can do, independent of the current switches: it is true for copy, move, rename, create_directory, pack, and extract (a conflict can end in a replacement) as well as trash, delete, and run_command. Long work never blocks a call: operations return an `operationId`, searches a `searchId`.

Requests are decoded, validated, and authorized off the main actor in Core (`AutomationDispatcher`). View and queue calls hop to the main actor through the `AutomationHost` protocol implemented by the app's `AutomationController`; listing, file info, text reads, checksums, comparison, and search run off the main actor. Navigation waits until the pane has finished loading (it checks the pane's loading flag every 20 ms, bounded by the caller's timeout) and then verifies that the pane shows the requested location; a folder that cannot be listed leaves the pane where it was and is reported as `navigationFailed`. An `api.cancel` notification cancels that request's task; closing a connection cancels every task of the connection, running or waiting, and stops the searches it started. `compare.directories` ends as soon as it has more results than its `limit`, refuses folder trees of more than 200,000 entries instead of reading them into memory, and a search ends after visiting 1,000,000 entries; both observe cancellation while they walk.

Versioning: `api.hello` reports `apiVersion: 1`. Additions (methods, optional parameters, result fields) keep the version; a breaking change becomes version 2 and a client asking for an unsupported version gets `unsupportedVersion`. Errors use JSON-RPC codes for envelope faults and positive application codes with a stable string in `error.data.code`. Wire messages are English and are not localized.

## Consequences

- The app gains a second executable to sign and a new always-validated entry point; both stay inert until the user enables the API.
- API operations finish without the modal "Operation complete" summary sheet; the result is in `operation.status`, the pane status line, the Operations window, and the audit log. This keeps an agent's batch from stacking sheets.
- Remote locations are reachable only after the user has connected the profile in the app.
- `PaneOperation` gains a conflict policy that defaults to asking; existing callers are unchanged.

## Alternatives considered

- **XPC service:** rejected for the launchd registration and discovery cost described above.
- **Localhost HTTP/WebSocket:** rejected; a network listener is reachable by other users and by browsers.
- **Extending `wscommander://`:** rejected; any web page can trigger a URL, there is no reply channel, and it must stay navigation-only.
- **MCP inside the app process (Streamable HTTP):** rejected for the same listener reason, and because stdio is what the target clients launch.
- **Bridge launches the app:** rejected, see above.
- **Letting `command.run` invoke any registry command:** rejected; commands such as Open Selected Entry execute files.
