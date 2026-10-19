# Changelog

All notable changes are recorded here. This file has no release or version claims.

## Unreleased

- Added a native AppKit dual-pane workspace with independent directory navigation, recent locations, filtering, and persisted workspace settings.
- Added asynchronous local listings, FSEvents-driven refresh, keyboard commands, Quick Look, and native Finder/Terminal/share integrations.
- Added local copy, move, rename, directory creation, and reversible Trash workflows with conflict decisions, progress, cancellation, per-item outcomes, same-volume exclusive moves, and cross-volume copy-before-remove behavior.
- Added complete traversal and separately labeled eventually consistent Spotlight search, previewable staged batch rename with best-effort rollback, and bounded read-only text/hex inspection with explicit SHA-256 compute/verify.
- Added core filesystem safeguards for symlink-preserving recursive copy, APFS clone fallback, cancellation/partial-output reporting, and collision-checked rename staging.
- Final Debug and Release AppKit smoke verified an F5 copy by exact destination bytes and observed an externally created file appear through FSEvents without a manual refresh.
- Hardened the AppKit smoke to create and clean up only its own verified temporary home, and added a fake-HOME regression script that checks an ordinary home and workspace file remain untouched.
- Added core test, AppKit smoke, UI-test, and listing benchmark entry points; current verification evidence and measured listing timings are described in the product plan and performance results.
