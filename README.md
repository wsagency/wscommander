# Wscommander

Wscommander is a native macOS dual-pane file manager focused on keyboard-first local directory navigation. The app is implemented in Swift with AppKit; the filesystem and workspace logic are in a Foundation-only `WscommanderCore` framework. The deployment target is macOS 13.0. No third-party packages are used.

## Current slice

- Two side-by-side, independently navigable file panes, each with a visible tab strip. Tabs retain their own location and back/forward history; creating, switching, or closing a tab affects only its pane.
- Asynchronous local directory listings with cancellation, displayed name/size metadata, deterministic directory-first sorting, and hidden-file filtering.
- Rich Name, Ext, Size, Date, and Attributes columns with clickable sort headers, per-pane persisted sort, directory-first order, and a parent-directory row. Date and size presentation follows locale conventions; directory metadata, including mode-based attributes, is collected off the main thread.
- Commander marking with Insert, Cmd+A, wildcard Select/Unselect Group, inverted selection, and cancellable background recursive directory sizes. Pane status shows selected/total counts and sizes plus volume capacity; the location popup includes mounted volumes and Home.
- A native toolbar and clickable F3–F8 function bar (plus ⌥F4 Exit) mirror keyboard commands. F4 opens recognized text files in their associated editor; Shift+F4 creates an empty file exclusively and opens it, without overwriting an existing file or symlink. Swap Panes is Cmd+U; Target = Source is Cmd+Option+S.
- Per-pane FSEvents monitoring with debounced refresh, stale-watch rejection, and full-list reconciliation when events are dropped. Event delivery is only a hint; current directory listings remain authoritative.
- Live quick filtering, path entry, transactional home/up/back/forward/recent navigation, and error/status text. Failed directory loads do not alter the pane location or history.
- Versioned JSON workspace persistence for each pane's tab paths and active tab, sort order, hidden-file preference, recent locations, and window geometry.
- Multi-item copy/move, single-item rename, create-directory, and reversible move-to-Trash operations run through a serial FIFO queue. Window > Show/Hide Operations exposes per-operation states and aggregate progress with Pause (available before enqueue), Resume, and Cancel Active; each completion retains its conflict choices, result summary, and pane refresh behavior.
- System Quick Look for selected items (`Space` toggles the panel; View > Quick Look is also available), Reveal in Finder, Open in Terminal via the native file-URL handoff, and the macOS sharing picker for selected items.
- `⌘F` opens a Find Files window. General criteria search include/exclude filename patterns (plain terms without `*` or `?` match anywhere in the name), active-pane, selected-directory or local-volume roots, recursive depth, regular-expression names and text content (case, whole words, regex, UTF-8/UTF-16/Latin-1/Windows-1252, including NOT-containing); Advanced adds size/date/age and hidden/symlink/executable/files-only/directories-only filters. Search results stream in batches with Stop, size/date columns, Go to File, versioned JSON templates and remembered criteria. Indexed Spotlight remains available as a separately labeled, eventually consistent mode.
- Batch Rename (`⌘⇧M`) previews basename-only literal find/replace, prefix/suffix, basename and extension case transforms, and an ordered zero-padded counter. It validates filename components and volume-aware collisions before any mutation, stages all selected names to unique sibling paths to permit swaps/cycles, and reports per-item outcomes with best-effort rollback; it is not atomic.
- `F3` or File > Inspect Selected File… opens a read-only Lister for one selected regular file; directories and symlinks are rejected. Text and hex pages are read with bounded random access, while images use native image presentation and supported documents/media use Quick Look. Modes are Text/Hex/Image/Preview (`1`–`4`); `W` toggles wrapping, `N`/`P` changes files in the ordered pane listing, `F7` finds with next/previous navigation, and `⌘L` goes to a line or byte offset. Auto, UTF-8, UTF-16 LE/BE, ISO Latin-1, Windows-1250/1252, and MacRoman are selectable. SHA-256 remains explicit: Compute and Verify show the lowercase digest, bytes read, and expected-hex validation.
- Files, Commands, and Mark menus expose utility dialogs for split/combine, MD5/SHA checksum creation and verification, text/binary comparison (`⌘⌥D`), recursive directory synchronization with a reviewable plan and category filters, duplicate search with Reveal, Select in Pane and confirmed move-to-Trash, tri-state permissions/hidden/locked attributes (`⌘⌥A`), symbolic/hard links, Base64/UUE encoding and decoding, clipboard name/path/detail export, and selection save/load/restore. Long file operations run off the main thread with cancellation and surfaced outcomes; load/restore apply exact filename matches through the pane bulk-selection API and report missing names.
- Privacy-conscious signpost intervals around listings, file operations, batch rename, and both search modes; intervals contain no paths. Progress callbacks are coalesced before reaching the UI.
- Recursive copy preserves symlinks without traversing them. The streaming fallback copies bytes and uses public Darwin `COPYFILE_METADATA` support for stat, ACL, and extended-attribute metadata; fixture tests verify file and directory xattrs plus file permissions/modification time. Same-volume moves use exclusive atomic rename; cross-volume moves copy first and remove the source only after a successful copy. APFS clone attempts fall back to streaming copy.
- Commander shortcuts when a file table has focus: `Tab` switches panes; File > New Tab (`⌘T`), Close Tab (`⌘⌥W`), and Navigate > Next/Previous Tab (`⌘⌥→` / `⌘⌥←`) operate on the active pane without changing the existing `⌘W` Close Window command. `Return` opens folders or the selected file's default app, `Space` previews files or computes directory size, `Insert` marks and advances, `⌘A` selects all, `⌘=` / keypad `+` selects a wildcard group, `⌘-` / keypad `-` unselects a wildcard group, and keypad `*` inverts selection. `F3` inspects one selected file, `F4` edits text, `⇧F4` creates a text file, `Backspace` or `⌘↑` goes to parent, `⌘R` refreshes, `⌘⇧M` opens Batch Rename, `F2` rename, `F5` copy, `F6` move, `F7` new folder, and `F8` moves selection to Trash. Swap Panes: `⌘U`; Target = Source: `⌘⌥S`.

Cancellation is cooperative. Cancel Active also dismisses an outstanding conflict sheet and cancels that operation; choosing Replace or Skip retains its existing behavior when cancellation is not requested. Application termination cancels and dismisses any conflict decision before waiting for queued operations to settle. An incomplete regular-file copy is removed; completed earlier items remain. A cancelled recursive directory copy retains its partially created destination tree and reports the location. A cross-volume move keeps its source until copying has completed; a source-removal failure is reported separately from the completed destination copy. Delete-to-Trash uses the macOS Trash and returns the resulting location. Choosing Replace explicitly removes the existing destination before starting the replacement, so cancellation or a later error can leave that destination absent or partial.

The AppKit UI does not yet expose archive or remote workflows, and plugins remain out of scope. Core-only engines now implement and test ZIP browsing/creation/extraction and FTP/FTPS/SFTP operations; TLS FTPS behavior and live SSH/SFTP paths remain unobserved.

## Build

Requires Xcode with the macOS SDK. From the repository root:

```sh
xcodebuild build \
  -project Wscommander.xcodeproj \
  -scheme Wscommander \
  -configuration Debug \
  -destination 'platform=macOS' \
  -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO
```

## Run

After building:

```sh
open build/DerivedData/Build/Products/Debug/Wscommander.app
```

The unhosted core suite exercises navigation, sorting/filtering, workspace persistence/migration, temporary-fixture file operations, direct search name/content matching and safeguards, batch-rename transforms/counters/Unicode/invalid names, volume-aware collisions, swaps/cycles, cancellation and rollback reporting, bounded file inspection, paged text/hex reads, encoding detection, cross-page searches, line offsets, 3 GB sparse-file random access, SHA-256 known vectors, byte counts, malformed expected digests, deterministic watch-state behavior, FIFO queue aggregation/pause/resume/cancellation and bounded completed history, and a bounded real-filesystem FSEvents notification. Spotlight queries are intentionally not tested against temporary directories because their indexing is eventually consistent. Build and run the suite directly:

```sh
xcodebuild build-for-testing \
  -project Wscommander.xcodeproj \
  -scheme Wscommander \
  -destination 'platform=macOS' \
  -derivedDataPath build/DerivedData \
  -only-testing:WscommanderCoreTests \
  CODE_SIGNING_ALLOWED=NO
xcrun xctest build/DerivedData/Build/Products/Debug/WscommanderCoreTests.xctest
```

The unhosted AppKit smoke target compiles production app view/controller sources (excluding `main.swift`), launches `AppDelegate` against fixtures under a smoke-owned temporary home, and exercises a superseded listing that fails after a newer path commits to verify stale errors do not overwrite current pane state. It then exercises real tables/navigation plus a right-pane tab creation, path navigation, return to the original tab, back/forward history verification, and close while checking that the left pane stayed put. It also opens the Operations window, pauses before enqueue, sends two distinct F5 copies through the real tables, verifies both destinations remain absent until Resume, dismisses both real operation summaries, and checks exact destination bytes. It creates a destination conflict to verify Cancel Active dismisses the open conflict sheet, preserves source and preexisting destination bytes, and presents a handled cancellation summary. A final conflict invokes `AppDelegate.applicationShouldTerminate`, verifies `.terminateLater`, waits for the sheet to dismiss, the operation to become Cancelled, and source/destination bytes to remain unchanged, then stops the smoke-owned run loop. This command-line harness verifies the termination delegate/cancellation path; it does not claim OS-natural Quit delivery. Quick Look, direct and Indexed search probes, batch preview/reopen without Apply, F3 text inspection with on-demand SHA-256 compute/verify, and a file created outside the left pane appearing through FSEvents are also exercised. It does not use XCUITest or Accessibility automation, and it never asks Spotlight to index temporary fixtures:

The Debug and Release home-safety runs exercise the rich pane columns and sort direction, parent-row Return, Insert advance/selection, the semicolon-delimited Select Group prompt, status text, the F7 prompt and selected-folder creation, Home in the volume popup, and Swap Panes. The same owned-home smoke also covers utility engine round trips and menu-driven Split → Combine (including .crc), checksum create/verify, Compare by Content, Synchronize preview/execute, duplicate grouping and Select in Pane, hidden attributes, symbolic/hard links, Base64/UUE encode/decode, Copy Names/Paths/Details, and Save/Load/Restore Selection.

```sh
xcodebuild build \
  -project Wscommander.xcodeproj \
  -scheme WscommanderAppSmoke \
  -destination 'platform=macOS' \
  -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO
build/DerivedData/Build/Products/Debug/WscommanderAppSmoke
Tests/WscommanderAppSmoke/verify-home-safety.sh \
  build/DerivedData/Build/Products/Debug/WscommanderAppSmoke
```
The smoke always creates, verifies, and cleans up its own unique temporary home; it does not require HOME overrides. `verify-home-safety.sh` launches the smoke with a separate ordinary fake HOME and verifies its marker and preexisting workspace file are unchanged, no fixtures were written there, and the printed owned home was removed. Pass either Debug or Release smoke binary to this regression script.

The shared scheme also contains a host XCUITest configured to exercise Tab pane switching and path navigation. It was not run for the AppKit smoke integration; the unhosted smoke target avoids Accessibility permission and UI-test hosting requirements. If needed on a macOS host where Xcode UI automation is enabled, the XCTest target can be run separately:

```sh
xcodebuild test \
  -project Wscommander.xcodeproj \
  -scheme Wscommander \
  -destination 'platform=macOS' \
  -derivedDataPath build/DerivedData \
  -only-testing:WscommanderUITests \
  CODE_SIGNING_ALLOWED=YES \
  CODE_SIGN_IDENTITY=-
```

Workspace settings are stored at `~/Library/Application Support/Wscommander/workspace.json`.
