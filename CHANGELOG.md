# Changelog

All notable changes are recorded here. This file has no release or version claims.

## Unreleased

- Added a native AppKit dual-pane workspace with independent directory navigation, recent locations, filtering, and persisted workspace settings.
- Added visible per-pane tabs with independent back/forward histories, native new/close/switch commands, and version 4 persistence for tab paths and active indices.
- Added asynchronous local listings, FSEvents-driven refresh, keyboard commands, Quick Look, and native Finder/Terminal/share integrations.
- Routed copy, move, rename, directory creation, and reversible Trash work through a serial pausable operation queue with aggregate progress, cancellation, conflict decisions, and per-operation summaries.
- Fixed queue cancellation and application termination while an overwrite conflict sheet is open: the sheet is dismissed and its pending conflict decision resumes exactly once as Cancel Remaining.
- Added complete traversal and separately labeled eventually consistent Spotlight search, previewable staged batch rename with best-effort rollback, and bounded read-only text/hex inspection with explicit SHA-256 compute/verify.
- Added core filesystem safeguards for symlink-preserving recursive copy, APFS clone fallback, cancellation/partial-output reporting, and collision-checked rename staging.
- Debug and Release AppKit home-safety smoke verified per-pane tab history/switch/close, two F5 operations held while paused then resumed with exact-byte verification, Inspector, FSEvents refresh, and preservation of the ordinary HOME.
- Hardened the AppKit smoke to create and clean up only its own verified temporary home, and added a fake-HOME regression script that checks an ordinary home and workspace file remain untouched.
- Added core test, AppKit smoke, UI-test, and listing benchmark entry points; current verification evidence and measured listing timings are described in the product plan and performance results.
