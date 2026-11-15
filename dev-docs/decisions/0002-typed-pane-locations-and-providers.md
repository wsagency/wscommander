# Typed Pane Locations and Providers
**Status:** Accepted and implemented (2026-10-20). App panes, workspace v6 persistence, archive/remote operations, and provider-backed navigation use this boundary; the remaining limitations are implementation scope rather than an unresolved location-model decision.

*Note (2026-11-16):* the workspace schema is now v7 (adding per-tab view modes) and still migrates v1–v6; the typed-location boundary recorded here is unchanged.

Represent pane addresses as typed local, archive, or remote locations and route listing, navigation, and location-aware operations through providers instead of coercing every pane into a filesystem path; this preserves each source's identity and capabilities while allowing one provider-agnostic pane model. Persist typed tabs and recents in workspace schema v6, migrate v1–v5 local paths, and persist remote profile identifiers only, never credentials. Revisit this boundary if a new location type cannot be represented or operated through the existing provider contract without leaking source-specific behavior into the UI.
