# Changelog

All notable changes are recorded here. This file has no release or version claims.

## Unreleased
- Prevented stale directory-listing results from replacing branch-view rows, and made the branch-view smoke wait for completed listings and the rendered, visible Path cell.
- Guarded pane-returning App Intents until both panes are initialized, bounded Find Files traversal at its result limit, and staged external-archive replacements with backup restoration on failure.
- Rephrased pane status summaries with Croatian genitive plural forms; localized capacity, command-line, placeholder, tooltip, and operation-summary text; expanded owned-file scanning and command-title catalog coverage.
- Added accessible pane side/location labels, marked-row summaries, and announcements for pane switches, navigation, and operation lifecycle changes.
- Added registry commands for focusing pane tabs and the command line, with menu/palette entries and bindings in both keyboard presets; Tab now switches panes.
- Localized additional pane, operation-panel, and Quick View strings; pane summaries now use Croatian-aware plural forms and locale-aware byte/date formatting.
- Added streaming SHA3-256, SHA3-512 and BLAKE3 checksums, extension-aware standard checksum verification, and XXE encode/decode alongside Base64 and UUE.
- Parallelized small-file tree copies with bounded per-directory workers and serialized conflict decisions; switched large streaming data to callback-enabled `fcopyfile(COPYFILE_DATA)` while preserving cancellation, progress, metadata, and partial-output behavior.
- Balanced the Find/Replace, Name mask/Extension mask, and Prefix/Suffix fields in Multi-Rename so paired controls share width and aligned label columns as the window resizes.
- Extracted pure pane filtering, sorting, row statistics, and status summaries into Core; moved metadata and volume-capacity request/cache ownership behind AppKit adapters.
- Reduced full AppKit smoke runtime by reusing in-memory large-list fixtures, shrinking unnecessary generated data, and cleaning phase-local files; added per-phase and teardown measurements.
- Moved Full-mode table configuration and cell rendering behind `FullPanePresentationAdapter`, retaining the pane façade’s navigation and selection callbacks.
- Moved Brief/Thumbnails collection layout, item rendering, thumbnail lifecycle, and collection data-source/delegate behavior behind `CollectionPanePresentationAdapter`.
- Added declarative external archiver definitions with fixed executable resolution, process-group execution, staged path-safe extraction, archive browsing/search/extraction routing, and explicitly read-only archives unless add/delete templates are supplied; documented Quick Look, Spotlight-column, and File Provider extension routes.
- Fixed external archiver placeholder expansion, staged-output validation, and built-in unar/unrar/7-Zip listing and extraction templates; added structured metadata parsing for lsar JSON, unrar technical listings, and 7-Zip technical listings. The built-ins are covered by recorded-format/fake-executable tests, not live tools on this host.
- Preserved whole-archive path and symlink validation when selected extraction falls back to an extract-all command; detect unrar technical-listing encryption from its `Flags: encrypted` field.
- Improved accessibility in secondary windows with localized control and table labels, keyboard focus order, and announcements for search, rename previews, and operation results; added a no-TCC in-process AppKit hierarchy and key-view audit. No live VoiceOver session was observed; main-window and pane work remains phase 2.
- Extracted branch listing, Quick Look panel lifecycle, drag/drop, tab-strip controls, and location popup behavior into pane adapters.
- Added six App Intents for opening/revealing folders and files, returning pane folders/selections, calculating checksums, and finding files, with localized Shortcuts phrases and in-process smoke coverage. Shortcuts, Spotlight, and Siri invocation remains unobserved.
- Added `tab=new` to the `wscommander://open` URL grammar and new-tab routing through the shared external-open handler.
- Added English and Croatian String Catalog resources and localized secondary windows, file utilities, directory tree, command line, and user command controls. Main-window and pane strings remain scheduled for phase 2.
- Removed the obsolete pane table-configuration wrapper now that `FullPanePresentationAdapter` owns table rendering and column updates.
- Localized Core file comparison, file encoding, and shell execution errors in English and Croatian.
- Localized Core file-operation, file utility, and link-creation errors in English and Croatian.
- Removed duplicate keys from the localization catalog.
- Added CRC-32 SFV and SHA-384 checksum creation and verification, including space-containing SFV filenames and ignored SFV comments.
- Added SFTP password authentication through a one-shot same-user askpass socket and explicit SHA256 host-key confirmation, retaining strict known_hosts checking and refusing changed keys.
- Added Find Files archive search: supported magic-detected archives are traversed as directories, archive entries honor name/size/date and content criteria, one nested level is searched, oversized content entries and archive issues are summarized, and Go to File navigates to the archive parent and selects the entry.
- Optimized forced-streaming copies of small files with descriptor-relative traversal, bulk child metadata, and a metadata-aware transfer path; large-file streaming remains above 1 GB/s.
- Split pane listing/selection state and app command registration into focused modules; make AppKit smoke wait for committed navigation, operation refreshes, and completed comparisons.
- Added independently persisted custom columns for each pane, with lazy cached local metadata, Finder tag colors, sortable headers, and provider-aware visibility.
- Added iCloud Drive status, Download Now/Remove Download actions, and source coordination for ubiquitous copy/move operations; real iCloud behavior remains unverified.
- Kept pane tables and collection views eligible as first responders so registry-routed pane switches retain keyboard focus.
- Fixed cursor placement after pane navigation across local, archive, and remote locations, including returning to nested archive containers
- Routed external application launches through an injectable launcher and replaced real app launches in the AppKit smoke with recorded request assertions.
- Added the network-volume address parser, NetFS mount/unmount engine, mounted-volume inspection, and versioned credential-free recent-server persistence.
- Added the full Settings window (`⌘,`) with General, Panels, Operations, Viewer/Editor/Terminal, Keyboard, Remote, and Advanced panes. Pane formatting and sorting update live; copy verification and clone choices are captured per queued operation; Trash/permanent-delete confirmations, external app bundle IDs, remote TLS/timeouts, and logging preferences now reach their consumers. F8 is labeled neutrally as Delete Selection because its configured local behavior may be permanent deletion.
- Fixed SFTP subprocess writes so a stalled reader cannot bypass the configured write timeout.
- Fixed SFTP pipe-write timeouts to measure lack of forward progress and preserve connections when a peer is slow but progressing; report zero-byte writes without leaking stale errno values.
- Report SFTP process-launch failures with their underlying POSIX causes and release askpass, pipe, and connection resources on failure
- Made pane-source smoke navigation deterministic and kept the Stop-search baseline off the AppKit main thread
- Kept asynchronous remote disconnections bound to the pane that initiated them
- Preserved generated smoke-home and askpass paths when creating their temporary directories
- Moved workspace persistence and operation-summary sheet sequencing behind dedicated coordinators
- Added an APFS copy benchmark comparing clone and forced-streaming copies, with byte/hash and shared-block verification plus a Core clone-verification test.
- Added an APFS directory-level clone fast path, removed duplicate source metadata lookups, copied symlinks directly through Darwin, and throttled copy progress to 50 ms or 1 MiB intervals.
- Extended batch-rename mask parsing with negative ranges, fill ranges, case markers (`[F]` and `[O]`), and fixed-calendar date-field coverage.
- Upgraded Batch Rename with mask ranges, counters, dates and case markers; regex/multi-pair search and replace; ordered previews, folder-reset counters, editable names, presets, remembered settings and identity-checked undo.
- Corrected negative range endpoints and case conversion so end-relative ranges are inclusive and capitalization lowercases each word remainder.
- Added format-detected archive browsing and safe staged extraction for ZIP, TAR, standalone gzip, TAR.GZ/XZ/BZ2, CPIO, and supported bsdtar formats; runtime-gated packing (including 7z), Pack/Unpack options, ZIP/TAR-family in-place mutation, and nested archive navigation. Process-backed archive work uses Core's shared process-group runner; member patterns are escaped and symlink entries are preserved without following them.
- Added Finder/Dock/command-line file opening, `wscommander://open` and `wscommander://reveal` URL handling, and Finder Services declarations.
- Added a stable Core command registry and shared AppKit dispatcher for menu, toolbar, function-bar, button-bar internal, and scoped keyboard actions. Added Total Commander/macOS Standard presets, editable command bindings, immediate key-equivalent/tooltip/label refresh, and a searchable palette ordered by recent use.
- Fixed exact-modifier function-key routing: Ctrl+F8 toggles the directory tree without invoking F8 Trash, Shift+F2 opens Compare Directories instead of F2 Rename, Pack is ⌥F5, Unpack is ⌥F9, Edit is F4, and New Text is ⇧F4.
- Fixed the home-safety runner to terminate its smoke child and remove its owned temporary home on exit, interrupt, and timeout signals.
- Fixed replace transfers to stage local copies, downloads, uploads, ZIP extraction, and ZIP packing before committing, preserving existing destinations on transfer failure; hardened ZIP extraction with descriptor-relative, no-follow parent traversal.
- Fixed FTP Unix LIST date parsing for recent-time and older-year entries.
- Defaulted new FTP profiles to explicit TLS and require a persisted, per-profile confirmation before plaintext FTP; malformed remote-profile data now surfaces errors without being overwritten. Search result metadata and selection save/load/restore work off the main thread, and text-diff option changes cancel stale comparisons.
- Added per-tab Full, Brief, and Thumbnails pane modes with a segmented toolbar, view-menu shortcuts, virtualized Quick Look thumbnail generation and bounded caching; workspace schema v7 persists each tab's mode.
- Added cancellable local Branch View and selected-directories Branch View with a relative Path column, plus a debounced Quick View pane that restores the inactive pane state.
- Kept large-list sorting off the AppKit hot path, cached listing and selection status aggregates, and moved cached volume-capacity refreshes off-main-thread.
- Fixed pane and workspace chrome backgrounds, active-pane borders, and table-header text across runtime light/dark appearance changes.
- Added typed local, archive, and remote pane locations with provider-based listings/navigation; workspace schema v6 persists typed tabs and recents, migrates v1–v5 local paths, and never stores remote credentials.
- Routed archive and FTP/SFTP browsing and location-aware file operations through the panes and operation queue, and wired F3 Lister navigation to the pane's ordered local files.
- Moved ZIP packing into the pane-operation queue with byte progress, pause/cancel cleanup, and explicit Replace/Skip conflict handling.
- Added a grouped, persisted directory hotlist (`Ctrl+D`/Commands), a lazy synchronized tree panel and chooser (`Ctrl+F8`/`⌥F10`), a visible command line with typed-location `cd`, bounded asynchronous shell output and Terminal handoff, and a persisted configurable user-command button bar beneath the toolbar.
- Wired safe local source/target/selection parameter expansion, Control+Return filename/full-path insertion, local-only Add Current Directory, and clear shell/parameter unavailability for archive and remote locations. AppKit home-safety smoke covers hotlist persistence/navigation, deep tree reveal/selection/chooser, command-line `cd`/shell/Terminal, insertion, and hostile `%N` argument quoting.
- Polished the main window with a full-width function-key bar and command row, a resizable command-output drawer hidden while idle (`Ctrl+O`), a styled tree sidebar with remembered width (`Ctrl+F8`) that auto-collapses below 900 pt window width, and a compact full-width user-command bar with an Edit buttons… affordance and empty-state visibility behavior. Set the minimum window size to 760×520; responsive pane columns preserve readable content at narrow widths.

- Added pane-to-pane drag/drop (copy by default, Shift-drag to move) and Finder file-URL drops through the queued transfer presenter, on-demand file promises for archive/remote exports, file clipboard copy/cut/paste and paste-move, directory comparison marking, selected-only pane views, and reorderable per-pane tabs with Ctrl+Up shortcuts.

- Added core engines for split/combine and checksum files, binary/text comparison, ZIP create/extract, directory compare/sync, directory hotlist/tree/branch listing, metadata editing, duplicate finding, links, shell commands, user commands, search criteria, listing export, Base64/uuencode, and FTP/SFTP filesystems. Typed panes now expose archive browsing/operations and FTP/SFTP profiles, browsing, and transfers; utility menus expose local file tools. TLS FTPS and live external-server behavior remain unverified.
- Added Files, Commands, and Mark utility menus with split/combine, checksum creation/verification, text/binary comparison, directory-sync preview/execution, duplicate search results/Reveal/Select in Pane/confirmed Trash, recursive attributes, links, Base64/UUE, clipboard export, and selection save/load/restore. Load/Restore apply exact filename matches through the pane bulk-selection API and report missing names.
- Utility commands derive file operands from typed local `PaneEntry` references and validate every required pane location; nonlocal source/destination panes disable the affected actions.
- Updated the listing benchmark to compile the full Core source set after typed provider/navigation APIs were separated into provider modules.
- Upgraded F3 Inspector to a Lister with text, hex, image, and Quick Look preview modes; added bounded page reads, encoding selection, search/navigation, go-to-line/offset, pane-file navigation, zoom/wrap controls, and retained explicit SHA-256 compute/verify.
- Debug and Release home-safety smoke covers menu-driven .001/.crc split/combine, checksum create/verify, text comparison, sync plan/execute, duplicate grouping/Select in Pane, hidden attributes, symbolic/hard links, Base64/UUE round trips, clipboard names/paths/details, selection save/load/restore, and existing pane/search/archive/remote workflows; fixture bytes, metadata, and selection states are checked.
- Expanded pane listings with sortable Name, Ext, Size, Date, and Attributes columns, per-pane sort persistence (workspace schema v5), parent navigation, volume selection, selection statistics, and a native function-key bar.
- Polished pane layout with equal-width resizable panels, a flexible Name column, fixed metadata columns, compact single-line volume selectors, left-aligned tabs, and locale short date/time.
- Added an exact-case visible-entry selection API with optional extension, first-match scrolling, status refresh, and missing-name reporting.
- Added Commander wildcard group selection, Insert marking, background recursive directory sizing, F4 text editing and Shift+F4 new text files, toolbar commands, Swap Panes, and Target = Source.
- Added a native AppKit dual-pane workspace with independent directory navigation, recent locations, filtering, and persisted workspace settings.
- Added visible per-pane tabs with independent back/forward histories, native new/close/switch commands, and version 5 workspace persistence for tab paths, active indices, and independent sort modes; versions 1–4 migrate the legacy sort mode to both panes.
- Added asynchronous local listings, FSEvents-driven refresh, keyboard commands, Quick Look, and native Finder/Terminal/share integrations.
- Routed copy, move, rename, directory creation, and reversible Trash work through a serial pausable operation queue with aggregate progress, cancellation, conflict decisions, and per-operation summaries.
- Fixed queue cancellation and application termination while an overwrite conflict sheet is open: the sheet is dismissed and its pending conflict decision resumes exactly once as Cancel Remaining.
- Added complete traversal and separately labeled eventually consistent Spotlight search, previewable staged batch rename with best-effort rollback, and bounded read-only text/hex inspection with explicit SHA-256 compute/verify.
- Expanded Find Files with wildcard/substring include-exclude patterns, multi-root and depth controls, encoded text matching (including NOT-containing), size/date/age and attribute filters, batched results with Stop, Go to File, and versioned saved/last search templates. AppKit seeds selected-directory roots and routes Go to File to the active pane.
- Added core filesystem safeguards for symlink-preserving recursive copy, APFS clone fallback, cancellation/partial-output reporting, and collision-checked rename staging.
- Debug and Release home-safety smoke verifies rich columns and sort direction, parent-row Return, Insert advance/selection, semicolon Select Group, status text, F7 folder creation/selection, Home volume navigation, pane swapping, tab history, paused F5 copies, Inspector, FSEvents, conflict cancellation, and preservation of ordinary HOME.
- Hardened the AppKit smoke to create and clean up only its own verified temporary home, and added a fake-HOME regression script that checks an ordinary home and workspace file remain untouched.
- Added core test, AppKit smoke, UI-test, and listing benchmark entry points; current verification evidence and measured listing timings are described in the product plan and performance results.

### Performance

- Replaced per-entry `lstat` directory metadata calls with 256 KiB `getattrlistbulk` batches, preserving listing metadata while reducing the 100k-entry warm p50 from 0.724 s to 0.328 s.
