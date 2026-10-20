# Changelog

All notable changes are recorded here. This file has no release or version claims.

## Unreleased
- Upgraded F3 Inspector to a Lister with text, hex, image, and Quick Look preview modes; added bounded page reads, encoding selection, search/navigation, go-to-line/offset, pane-file navigation, zoom/wrap controls, and retained explicit SHA-256 compute/verify.

- Added core engines for split/combine and checksum files, binary/text comparison, ZIP create/extract, directory compare/sync, directory hotlist/tree/branch listing, metadata editing, duplicate finding, hard/symbolic links, shell command parsing/execution, user commands, search criteria, listing export, Base64/uuencode, and FTP/SFTP remote filesystems. Utility menus are now exposed; ZIP/remote and several other engine-only capabilities remain outside the UI. TLS FTPS behavior and live SSH/SFTP paths remain unobserved.
- Added Files, Commands, and Mark utility menus with split/combine, checksum creation/verification, text/binary comparison, directory-sync preview/execution, duplicate search results/Reveal/Select in Pane/confirmed Trash, recursive attributes, links, Base64/UUE, clipboard export, and selection save/load/restore. Load/Restore apply exact filename matches through the pane bulk-selection API and report missing names.
- Debug and Release home-safety smoke pass with menu-driven .001/.crc split/combine, checksum create/verify, text comparison, sync plan/execute, duplicate grouping/Select in Pane, hidden attributes, symbolic/hard links, Base64/UUE round trips, clipboard names/paths/details, and selection save/load/restore; owned fixtures verify resulting bytes, metadata, and selected entries.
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
- Expanded Find Files with wildcard/substring include-exclude patterns, multi-root and depth controls, encoded text matching (including NOT-containing), size/date/age and attribute filters, batched results with Stop, Go to File, and versioned saved/last search templates.
- Added core filesystem safeguards for symlink-preserving recursive copy, APFS clone fallback, cancellation/partial-output reporting, and collision-checked rename staging.
- Debug and Release home-safety smoke verifies rich columns and sort direction, parent-row Return, Insert advance/selection, semicolon Select Group, status text, F7 folder creation/selection, Home volume navigation, pane swapping, tab history, paused F5 copies, Inspector, FSEvents, conflict cancellation, and preservation of ordinary HOME.
- Hardened the AppKit smoke to create and clean up only its own verified temporary home, and added a fake-HOME regression script that checks an ordinary home and workspace file remain untouched.
- Added core test, AppKit smoke, UI-test, and listing benchmark entry points; current verification evidence and measured listing timings are described in the product plan and performance results.

### Performance

- Replaced per-entry `lstat` directory metadata calls with 256 KiB `getattrlistbulk` batches, preserving listing metadata while reducing the 100k-entry warm p50 from 0.724 s to 0.328 s.
