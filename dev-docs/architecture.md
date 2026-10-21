# Current architecture

## Scope and module boundary

Wscommander is a Swift macOS application with a native AppKit front end and a Foundation/Darwin-oriented `WscommanderCore` framework. The app target is under `Sources/WscommanderApp/`; reusable state, filesystem workflows, providers, and domain contracts are under `Sources/WscommanderCore/`. There are no third-party package dependencies. The product targets macOS 13 and supports local directories, read-only ZIP and TAR-family archive browsing, supported system-bsdtar formats, and FTP/SFTP remote locations. This implements the native Swift/AppKit direction recorded in [ADR 0001](decisions/0001-native-swift-appkit.md), the typed pane-location model recorded in [ADR 0002](decisions/0002-typed-pane-locations-and-providers.md), and archive-backend constraints in [ADR 0003](decisions/0003-archive-backends.md).

### AppKit layer

`AppDelegate` constructs the split workspace, owns active-pane choice, installs native toolbar and menus, connects pane actions to typed location-aware operations, opens search/rename/Inspector/remote-connection windows, and schedules workspace persistence. `PaneViewController` owns each pane's typed tabs, `PaneEntry` listings and ID-backed selection, sortable table columns, path/volume popup, quick filter, selection/status, current listing task, prepare/commit navigation state, and local-directory watch. It talks to `PaneLocationRouter` for location-specific listing and navigation while keeping AppKit presentation provider-agnostic. `CommanderTableView` maps keyboard commands to pane callbacks; `FileOperationPresenter` presents queued local and pane operations with conflicts, progress, cancellation, and summaries. `CommanderUtilityMenus` consumes only local `PaneEntryReference` selections: menu validation disables commands on archive/remote active panes, and commands that need an opposite-pane destination or both synchronization roots require those locations to be local. `RemoteProfileStore` persists non-secret connection profiles, with credentials kept in Keychain. Focused search, rename, Inspector, and remote-connection controllers own their AppKit interfaces.

### Core modules and contracts

- `Core.swift`: legacy `FileEntry` / `DirectoryView` local listing contracts, `DirectorySort`, typed `PaneNavigation` with prepare/commit `NavigationPlan`, typed-tab `WorkspaceState`, and versioned `WorkspaceStore`.
- `PaneLocationProvider.swift`: `PaneLocation`, stable entry identifiers/references, capabilities and connection state, provider/router contracts, and local, archive, and remote listing providers. `ArchiveDirectoryCache` holds ZIP, TAR, and external-format directory indexes in a bounded LRU keyed by standardized path, inode, modification time, and size.
- `FileOperations.swift`: `FileOperation`, conflict/outcome/progress/report values, `FileOperations` / `LocalFileOperations`, and `FileSystemCapabilities` / Darwin implementation for volume identity, case sensitivity, and clone attempts.
- `DirectoryWatching.swift`: change batches, coalescing and generation-tagged watch state, `DirectoryWatching` / `FSEventsDirectoryWatcher`, and stoppable `DirectoryWatchSession`.
- `DirectorySearching.swift`: search request/result/progress/report and `DirectorySearching` / `LocalDirectorySearcher` for filesystem traversal and optional bounded text matching. App-side `SpotlightDirectorySearcher` adapts the same contract to Spotlight.
- `BatchRenaming.swift`: rules, preview pairs/plans/issues and `BatchRenamePlanner`; filesystem seam and `BatchRenameExecutor` provide validation, staged execution, progress, outcomes, and rollback attempts.
- `FileInspector.swift` and `PagedFileReader.swift`: bounded regular-file inspection plus page-based reads and search for Lister text/hex navigation.
- `Checksums.swift`: explicit SHA-256 compute and verify operations, returning digest and bytes read.
- `ArchiveFormat.swift` detects common archive and compressed-stream signatures; `ArchiveReader` / `ArchiveWriter` provide the archive seam, with native ZIP and plain TAR implementations plus a cancellable bsdtar reader for supported external formats. Gzip streams expose one virtual entry; TAR.GZ and common system-bsdtar formats are readable. `FileUtilities.swift`, `FileComparison.swift`, `ZipArchive.swift`, `TarArchive.swift`, `TarArchiveWriter.swift`, `BsdtarArchive.swift`, `CompressedStreamArchive.swift`, `DirectorySync.swift`, `DirectoryHotlist.swift`, `BranchListing.swift`, `FileAttributesEditing.swift`, `DuplicateFinder.swift`, and `LinkCreation.swift` provide local filesystem engines for split/checksum utilities, byte/text comparison, ZIP/TAR archives, compare/sync planning and execution, favorites/tree-like listings, metadata changes, duplicate searches, and link creation.
- `CommandLineInterpreter.swift` and `UserCommands.swift`: command parsing/execution and parameterized user-command persistence.
- `DirectoryTree.swift` and `SearchCriteria.swift`: lazy directory-tree state and criteria-driven local traversal/content search.
- `ListingExport.swift` and `FileEncoding.swift`: listing/selection export and streaming Base64/uuencode codecs.
- `PaneOperation.swift` and `PaneOperationQueue.swift`: typed cross-location operation plans, outcomes, byte progress, conflict handling, and execution through the serial pausable operation queue, including cancellable ZIP creation.
- `RemoteFileSystem.swift`, `FTPClient.swift`, and `SFTPClient.swift`: remote filesystem contracts and FTP/FTPS and SSH/SFTP clients. AppKit connects stored non-secret profiles to these providers and obtains credentials separately; TLS FTPS behavior and live external-server behavior are not implied by the injected SFTP smoke transport.

These boundaries keep AppKit presentation out of the core provider and workflow models; asynchronous work reports values and progress for the controllers to present.

## Navigation as a transaction

Each pane maintains independent `PaneNavigation` over typed `PaneLocation` values. Callers prepare a destination plan containing the origin and revision; the pane asynchronously lists that destination while its committed location/history remain unchanged. Only a successful, non-cancelled listing commits the plan; a stale plan is rejected. A failed load retains prior location/history. Parent and child semantics are supplied by the location provider, including local ZIP entry, archive-root exit, and normalized remote paths. Successful open actions update bounded typed recent locations and back/forward history. This is a state transaction, not a filesystem mutation.

## File-operation safety and cancellation

`LocalFileOperations` processes requested items into per-item outcomes. Existing destinations go through an explicit Skip, Replace, or Cancel-remaining decision. Replace removes the destination before replacement begins; cancellation or a later failure can therefore leave it absent or partial. Recursive copy preserves symbolic links rather than traversing them, uses APFS cloning when available and falls back to streaming copy; the streaming path copies metadata via Darwin `COPYFILE_METADATA`. Same-volume moves use exclusive rename; cross-volume moves copy first and remove the source only after copy success. Trash uses the macOS reversible Trash operation.

Cancellation is cooperative at operation/chunk boundaries. An incomplete regular-file copy is removed where possible, completed earlier items remain, while a cancelled recursive directory copy can leave a partial destination tree that is reported. Cross-volume moves keep their source until copying finishes; source-removal failure is reported as a completed destination plus a partial outcome. Progress is coalesced before UI delivery. These are explicit partial-operation semantics, not all-or-nothing guarantees.

## FSEvents reconciliation

Each displayed pane watches its current local directory. FSEvents batches are hints, coalesced/debounced by the app; generation-tagged tokens reject stale events after a location change or stop. The app responds by loading a fresh directory listing, which is authoritative rather than interpreting event records as a complete change log. Dropped events require full reconciliation; ending a watch stops its stream and cancels pending refresh work. Core tests cover deterministic token/coalescer behavior and a bounded real-filesystem event check. Final Debug and Release AppKit smoke each observed an externally created file appear without manual refresh, confirming this UI path; dropped-event recovery and full lifecycle/latency acceptance remain unverified.

## Search distinction

The search window offers two explicitly distinct modes with a shared result/report shape. Complete search can target the active pane root, selected directories from a local pane, or local mounted volumes; Indexed search queries Spotlight within the active pane root.

- **Complete** traverses the requested local scope. It supports name patterns and optional bounded file-content matching; it does not traverse symlinks, reports inaccessible paths, and skips binary or over-1 MiB content files. “Complete” describes traversal mode, not a guarantee that every content byte/file is searched despite these documented limits.
- **Indexed** uses Spotlight metadata queries. It is eventually consistent and can omit new, unindexed, inaccessible, or stale items; it is an acceleration path rather than a completeness contract.

The AppDelegate connects the search result’s go-to-file action to `PaneViewController.reveal(_:)`, which navigates the active pane to the result’s parent and selects the result after its listing commits. Search tasks can be cancelled, and the window discards stale progress/results from superseded requests.

## Batch rename staging and rollback

`BatchRenamePlanner` creates a basename-focused preview without changing the filesystem. It supports literal replacement, prefix/suffix, basename and extension case transforms, and ordered zero-padded counters. The executor validates names, source identity, same-directory scope, volume-aware duplicate targets, and collisions outside the selection before mutation. It stages each changed source to a unique sibling path using exclusive rename, then commits staged entries to requested destinations; this supports swaps and cycles. On cancellation or failure it attempts reverse renames and reports items it could not restore with their partial locations. It is a best-effort rollback, not an atomic transaction. The AppKit smoke verifies preview/reopen without applying it; core tests cover executor behavior.

## Inspector and checksum boundaries

The read-only Lister accepts one regular file only; Core rejects directories and symbolic links and uses no-follow open plus identity checks. The UI provides bounded text and paged hex modes, recognized-image viewing, Quick Look previews for supported documents/media, sibling navigation from the pane's ordered local files, and text/hex search and offset navigation. It never edits file contents. SHA-256 compute/verify is a separate explicit action, streams bytes through a bounded buffer, checks cancellation, and reports lowercase digest and bytes read; expected digests must be exactly 64 hexadecimal characters.

## Persistence

`WorkspaceStore` reads and writes versioned JSON at `~/Library/Application Support/Wscommander/workspace.json`, migrates versions 1 through 5, and atomically writes schema v6. V6 persists typed left/right tab locations and active indices, independent sort modes, hidden-file preference, typed recent locations, and window geometry; remote locations persist profile identifiers and paths but never credentials. Remote tabs restore as disconnected placeholders. Navigation histories and selection are not persisted.

## Verification entry points

- Core tests: `Tests/WscommanderCoreTests/`; build the `WscommanderCoreTests` target and run the unhosted `.xctest` bundle. The suite covers navigation/persistence, fixture file operations, search, batch rename, Inspector/checksums, and watcher state/events.
- AppKit smoke: `Tests/WscommanderAppSmoke/` via the `WscommanderAppSmoke` scheme. The process creates a unique, owner-only `/Users/Shared/wscommander-smoke.*` directory with Darwin before any Foundation/AppKit use, overrides and verifies `HOME` and `CFFIXED_USER_HOME`, and limits cleanup to that created home. This non-symlink fixture path lets the root directory tree reveal deep smoke fixtures without traversing `/tmp` symlink aliases. `verify-home-safety.sh` checks that a separate fake ordinary HOME retains its marker and preexisting workspace file while the owned smoke home is removed. The smoke exercises real-pane navigation and tabs, stale-listing regressions, queued operations and conflicts/cancellation, Quick Look, search, batch preview, Inspector and FSEvents; typed-location ZIP/archive and remote/SFTP flows; menu-triggered Pack/Unpack with byte progress, `unzip -t` validation, and partial-Pack cleanup; utility dialogs; hotlist persistence/navigation; tree reveal/selection/chooser; command-line `cd`/shell/Terminal execution and filename insertion; and shell-safe `%N` expansion. Light/dark previews are written to `/tmp/wscommander-advanced-light.png` and `/tmp/wscommander-advanced-dark.png`. It is not XCUITest and does not establish external-server, Finder, Share, or Spotlight fixture-index behavior.
- UI XCTest: `Tests/WscommanderUITests/` via the `Wscommander` scheme; the pane-navigation UI target is a separate host-automation entry point and is not part of the unhosted smoke.
- Listing benchmark: `Benchmarks/run-listing-benchmark.sh` measures complete core directory-listing calls on generated 1k/10k/100k-entry fixtures. Results and limitations are in [performance-results.md](performance-results.md); these timings are not application UI latency measurements.
