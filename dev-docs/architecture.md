# Current architecture

## Scope and module boundary

Wscommander is a Swift macOS application with a native AppKit front end and a Foundation/Darwin-oriented `WscommanderCore` framework. The app target is under `Sources/WscommanderApp/`; reusable state, filesystem workflows, and domain contracts are under `Sources/WscommanderCore/`. There are no third-party package dependencies. The product targets macOS 13 and supports local file URLs; archives, remote filesystems, plug-ins, and a background operation queue are outside the current implementation. This implements the native Swift/AppKit direction recorded in [ADR 0001](decisions/0001-native-swift-appkit.md).

### AppKit layer

`AppDelegate` constructs the split workspace, owns the active-pane choice, installs the native toolbar and menus, connects pane actions to operations, opens search/rename/Inspector windows, and schedules workspace persistence. `PaneViewController` owns each pane's tabs, rich sortable table columns, path/volume popup, quick filter, selection/status, current listing task, navigation state, and directory watch. `CommanderTableView` maps keyboard commands to the same pane callbacks used by the function-key bar. `FileOperationPresenter` connects core operations with conflict choices, progress, cancellation, and status presentation. `SearchWindowController`, `BatchRenameWindowController`, and `FileInspectorWindowController` are focused AppKit interfaces around core contracts. Quick Look, Finder reveal, Terminal handoff, and the sharing picker use macOS public interfaces.

### Core modules and contracts

- `Core.swift`: `FileEntry`, `DirectoryView`, `DirectoryListing` / `LocalDirectoryListing`, `DirectorySort`, `PaneNavigation` and its prepare/commit `NavigationPlan`, plus versioned `WorkspaceState` / `WorkspaceStore`.
- `FileOperations.swift`: `FileOperation`, conflict/outcome/progress/report values, `FileOperations` / `LocalFileOperations`, and `FileSystemCapabilities` / Darwin implementation for volume identity, case sensitivity, and clone attempts.
- `DirectoryWatching.swift`: change batches, coalescing and generation-tagged watch state, `DirectoryWatching` / `FSEventsDirectoryWatcher`, and stoppable `DirectoryWatchSession`.
- `DirectorySearching.swift`: search request/result/progress/report and `DirectorySearching` / `LocalDirectorySearcher` for filesystem traversal and optional bounded text matching. App-side `SpotlightDirectorySearcher` adapts the same contract to Spotlight.
- `BatchRenaming.swift`: rules, preview pairs/plans/issues and `BatchRenamePlanner`; filesystem seam and `BatchRenameExecutor` provide validation, staged execution, progress, outcomes, and rollback attempts.
- `FileInspector.swift`: bounded `FileInspectionRequest` / result and `LocalFileInspector` for read-only regular-file text/hex inspection.
- `Checksums.swift`: explicit SHA-256 compute and verify operations, returning digest and bytes read.
- `FileUtilities.swift`, `FileComparison.swift`, `ZipArchive.swift`, `DirectorySync.swift`, `DirectoryHotlist.swift`, `BranchListing.swift`, `FileAttributesEditing.swift`, `DuplicateFinder.swift`, and `LinkCreation.swift`: local filesystem engines for split/checksum utilities, byte/text comparison, ZIP archives, compare/sync planning and execution, favorites/tree-like listings, metadata changes, duplicate searches, and link creation.
- `CommandLineInterpreter.swift` and `UserCommands.swift`: command parsing/execution and parameterized user-command persistence.
- `DirectoryTree.swift` and `SearchCriteria.swift`: lazy directory-tree state and criteria-driven local traversal/content search.
- `ListingExport.swift` and `FileEncoding.swift`: listing/selection export and streaming Base64/uuencode codecs.
- `RemoteFileSystem.swift`, `FTPClient.swift`, and `SFTPClient.swift`: async remote filesystem/credential contracts with FTP/FTPS and SSH/SFTP clients. These are core APIs only; AppKit integration is pending, TLS FTPS behavior and live SSH/SFTP paths are unobserved.

These boundaries keep AppKit presentation out of the core workflow models; asynchronous work reports values/progress that the controllers present.

## Navigation as a transaction

Each pane maintains independent `PaneNavigation`. Callers prepare an action into a plan containing destination and the origin/revision that produced it. The pane asynchronously loads the proposed destination while its committed location/history remain unchanged. Only a successful, non-cancelled listing commits the plan; a stale plan is rejected. A failed load displays an error and retains the prior location/history. Successful open actions update bounded recent locations and back/forward history. This is a state transaction, not a filesystem mutation.

## File-operation safety and cancellation

`LocalFileOperations` processes requested items into per-item outcomes. Existing destinations go through an explicit Skip, Replace, or Cancel-remaining decision. Replace removes the destination before replacement begins; cancellation or a later failure can therefore leave it absent or partial. Recursive copy preserves symbolic links rather than traversing them, uses APFS cloning when available and falls back to streaming copy; the streaming path copies metadata via Darwin `COPYFILE_METADATA`. Same-volume moves use exclusive rename; cross-volume moves copy first and remove the source only after copy success. Trash uses the macOS reversible Trash operation.

Cancellation is cooperative at operation/chunk boundaries. An incomplete regular-file copy is removed where possible, completed earlier items remain, while a cancelled recursive directory copy can leave a partial destination tree that is reported. Cross-volume moves keep their source until copying finishes; source-removal failure is reported as a completed destination plus a partial outcome. Progress is coalesced before UI delivery. These are explicit partial-operation semantics, not all-or-nothing guarantees.

## FSEvents reconciliation

Each displayed pane watches its current local directory. FSEvents batches are hints, coalesced/debounced by the app; generation-tagged tokens reject stale events after a location change or stop. The app responds by loading a fresh directory listing, which is authoritative rather than interpreting event records as a complete change log. Dropped events require full reconciliation; ending a watch stops its stream and cancels pending refresh work. Core tests cover deterministic token/coalescer behavior and a bounded real-filesystem event check. Final Debug and Release AppKit smoke each observed an externally created file appear without manual refresh, confirming this UI path; dropped-event recovery and full lifecycle/latency acceptance remain unverified.

## Search distinction

The search window offers two explicitly distinct modes with a shared result/report shape:

- **Complete** uses local filesystem traversal under the selected pane root. It can match names and optionally bounded UTF-8 file contents; it does not traverse symlinks, reports inaccessible paths, and skips binary or over-1 MiB content files. “Complete” describes traversal mode, not a guarantee that every content byte/file is searched despite these documented limits.
- **Indexed** uses Spotlight metadata queries. It is eventually consistent and can omit new, unindexed, inaccessible, or stale items; it is an acceleration path rather than a completeness contract.

Search tasks can be cancelled, and the window discards stale progress/results from superseded requests.

## Batch rename staging and rollback

`BatchRenamePlanner` creates a basename-focused preview without changing the filesystem. It supports literal replacement, prefix/suffix, basename and extension case transforms, and ordered zero-padded counters. The executor validates names, source identity, same-directory scope, volume-aware duplicate targets, and collisions outside the selection before mutation. It stages each changed source to a unique sibling path using exclusive rename, then commits staged entries to requested destinations; this supports swaps and cycles. On cancellation or failure it attempts reverse renames and reports items it could not restore with their partial locations. It is a best-effort rollback, not an atomic transaction. The AppKit smoke verifies preview/reopen without applying it; core tests cover executor behavior.

## Inspector and checksum boundaries

The read-only Inspector accepts one regular file only; it rejects directories and symbolic links and uses no-follow open plus identity checks. It reads a bounded prefix (64 KiB default; selectable limits in the UI), displays text when UTF-8 or the selected fallback encoding decodes it, and provides offset/hex/ASCII output with truncation state. Inspection does not compute a digest. SHA-256 compute/verify is a separate explicit action, streams bytes through a bounded buffer, checks cancellation, and reports lowercase digest and bytes read; expected digests must be exactly 64 hexadecimal characters. Neither feature edits file contents.

## Persistence

`WorkspaceStore` reads and writes versioned JSON at `~/Library/Application Support/Wscommander/workspace.json`, supports migration-compatible reads of versions 1 through 5, and atomically writes the current version. Persisted state covers left/right tab paths and active indices, independent left/right sort modes, hidden-file preference, recent paths, and window geometry. Navigation histories and selection are not persisted.

## Verification entry points

- Core tests: `Tests/WscommanderCoreTests/`; build the `WscommanderCoreTests` target and run the unhosted `.xctest` bundle. The suite covers navigation/persistence, fixture file operations, search, batch rename, Inspector/checksums, and watcher state/events.
- AppKit smoke: `Tests/WscommanderAppSmoke/` via the `WscommanderAppSmoke` scheme. The process creates a unique `/tmp/wscommander-smoke.*` directory with Darwin before any Foundation/AppKit use, overrides and verifies `HOME` and `CFFIXED_USER_HOME`, and limits cleanup to that created home. `verify-home-safety.sh` checks execution with a separate fake ordinary HOME preserves its marker and preexisting workspace file and removes the owned smoke home. The smoke exercises real pane tables, Tab/path navigation, Quick Look, direct/Indexed search probes, batch preview/reopen without Apply, Inspector text plus on-demand digest/verification, F5 copy followed by exact-byte verification, and external file creation followed by FSEvents refresh without manual refresh. It is not XCUITest and does not establish Finder, Terminal, Share, or Spotlight fixture-index behavior.
- UI XCTest: `Tests/WscommanderUITests/` via the `Wscommander` scheme; the pane-navigation UI target is a separate host-automation entry point and is not part of the unhosted smoke.
- Listing benchmark: `Benchmarks/run-listing-benchmark.sh` measures complete core directory-listing calls on generated 1k/10k/100k-entry fixtures. Results and limitations are in [performance-results.md](performance-results.md); these timings are not application UI latency measurements.
