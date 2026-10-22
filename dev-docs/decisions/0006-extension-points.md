# Extension Points

**Status:** Accepted (2026-10-22).

## Decision

Wscommander supports external archivers through versioned JSON definitions. A definition contains argv arrays with literal arguments and named placeholders; expansion produces individual argv elements and never invokes a shell or interpolates a command line. An executable must be an absolute path or resolve from the fixed search directories `/opt/homebrew/bin`, `/usr/local/bin`, and `/usr/bin`. Processes run through `ProcessGroupRunner`, which owns process-group cancellation, bounded output and the progress-reset deadline. Definitions are inactive while their required executables are unavailable. User definitions live in `~/Library/Application Support/Wscommander/archivers.json`, override built-ins by id, and are validated independently; malformed documents are preserved as backups.

External extraction runs in a private staging directory. Archive paths are checked for absolute paths and parent traversal before extraction; extracted trees are checked for symlinks and traversal before entries enter the destination. Every selected name is passed as its own argument. Definitions should place `--` before names where the executable supports it. Password values are never logged. The optional password template records the tool's argv format, but Wscommander has no interactive external-password provider yet, so encrypted entries fail closed. If a future caller puts the password in argv, the platform may expose it to same-user process inspection; definitions must not store fixed secrets or use that mode where this visibility is unacceptable.

Viewer plugins map to macOS Quick Look extensions. Lister and Thumbnails already use Quick Look, so arbitrary in-process viewer plug-ins are not loaded. Content plugins map to Spotlight-attribute columns and are future work. Filesystem plugins are not loaded in-process; mounted volumes and File Provider are the supported integration routes.

## Consequences

- Native ZIP/TAR readers and system bsdtar retain precedence for formats they support; external definitions fill unsupported-format gaps, including RAR/CAB/LZH when a supported tool is installed.
- The extension point is declarative and out of process. A definition cannot load code into the app, and unavailable tools produce an actionable installation error.
- External archives are read-only unless both add and delete templates are present. Filesystem and content-plugin execution is explicitly outside this decision.
- Built-in external archiver protocols are exercised with recorded `lsar -j`, `unrar lt`, and `7z l -slt` fixtures and fake executables that enforce command-line semantics; live tool behavior remains unverified where those utilities are not installed.
- Quick Look and Spotlight retain their existing system extension surfaces; Wscommander does not invent a parallel plug-in ABI.

## Alternatives considered

- **Load arbitrary plug-in binaries in-process:** rejected because it would expand the app's code-execution and crash surface.
- **Shell command strings:** rejected because quoting and interpolation turn archive member names into command syntax.
- **Implement each format natively:** rejected as a large maintenance surface for formats already supported by installed tools.
