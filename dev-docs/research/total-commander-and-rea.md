# Total Commander feature inventory and `morluto/rea` analysis

## Scope and identity

**Verified.** The vendor says Windows Commander became Total Commander in 2002 after the Windows trademark owner raised concerns; the change was effective with version 5.0 ([name-change notice](https://www.ghisler.com/name.htm), [FAQ](https://www.ghisler.com/efaqgeneral.htm)). The current vendor feature page is a maintained product inventory and version history provides implementation changes; this report groups the documented features by workflow, rather than reproducing the vendor's page order ([feature list](https://www.ghisler.com/featurel.htm), [version history](https://www.ghisler.com/history.txt)).

**Current/version caveat.** The feature page contains longstanding capabilities and some dated wording (including legacy systems/formats). The history file is current and establishes ongoing changes (example: Total Commander 11.58 release dated 2026-07-01), but a changelog is not an exhaustive feature specification ([history](https://www.ghisler.com/history.txt)). The product is documented as Windows software, with 32/64-bit versions; it is not a macOS build ([feature list](https://www.ghisler.com/featurel.htm), [FAQ](https://www.ghisler.com/efaqgeneral.htm)). Exact support may depend on version, architecture, installed plugins and external components.

## Feature inventory by workflow

### Navigate, orient, and launch

- Two file panels provide source/destination orientation; direct access to network neighborhood and Windows shell locations is listed ([official feature list](https://www.ghisler.com/featurel.htm)).
- Users can launch commands/programs with parameters from a command line, including passing the current directory/file; configurable button bar, Start menu and main menu expose frequently used commands ([feature list](https://www.ghisler.com/featurel.htm)).
- Tabbed directories, directory history, hotlist, tree view and configurable panel layout are documented in the official help and configuration topics ([help index](https://www.ghisler.com/english/help/), [configuration reference](https://www.ghisler.com/english/help/configuration.htm)).
- Drag and drop interoperates with Explorer/Desktop; keyboard navigation includes direct command execution via Ctrl+Enter and Ctrl+Shift+Enter ([feature list](https://www.ghisler.com/featurel.htm)).
- List presentation includes thumbnails, custom columns and configurable display modes ([feature list](https://www.ghisler.com/featurel.htm)).

### Select and perform file operations

- Recursive tree copying, moving, renaming and deletion are built-in; overwrite dialogs can expose image previews and custom fields ([feature list](https://www.ghisler.com/featurel.htm)).
- Selection can be by patterns, size, date and contents; prior selection can be restored after an operation; duplicate-file search is included ([feature list](https://www.ghisler.com/featurel.htm)).
- Multi-rename supports rule-based batch naming and direct editing in a text editor; official page documents Ctrl+M ([feature list](https://www.ghisler.com/featurel.htm)). Recent history adds numerous rename-mask fields, counters, Unicode-range handling and clipboard placeholders, demonstrating substantial configurability ([history](https://www.ghisler.com/history.txt)).
- Split/combine large files and UUE/XXE/MIME encode/decode operations are included ([feature list](https://www.ghisler.com/featurel.htm)).
- Current history records checksum generation/verification and CRC/Blake3-related controls, but the historical list is needed to establish exact algorithms/options of a given version ([history](https://www.ghisler.com/history.txt)).
- Progress, overwrite/skip/rename decisions, background tasks and newer cloud/encrypted archive safeguards are reflected in the version history; inspect the specific version before promising semantics ([history](https://www.ghisler.com/history.txt)).

### Search, compare, and synchronize

- Search supports filenames and full text across multiple drives, including inside archives; criteria include pattern, size, date and content ([feature list](https://www.ghisler.com/featurel.htm)).
- Duplicate finder is a separate workflow. Search results can be fed to a panel/list for subsequent operations (current help and history) ([help](https://www.ghisler.com/english/help/), [history](https://www.ghisler.com/history.txt)).
- Compare by content is built in, with a text editor; synchronization handles subdirectories and can compare a directory with a ZIP archive ([feature list](https://www.ghisler.com/featurel.htm)). Current history documents additional archive comparisons, binary/text differences and encryption handling ([history](https://www.ghisler.com/history.txt)).

### View, inspect, and edit

- Lister, the built-in viewer, handles files of any size and offers hex, binary and text views, selectable ASCII/DOS or ANSI/Windows character sets, line width/font-size controls and UTF-8 support ([feature list](https://www.ghisler.com/featurel.htm)).
- It also supports bitmap, HTML and Unicode viewing; other formats can be supplied through viewer plugins or configured external viewers ([feature list](https://www.ghisler.com/featurel.htm), [Lister help](https://www.ghisler.com/english/help/lister.htm)).
- Quick View places preview beside the file list; media and other previews can be extended using plugins ([Lister help](https://www.ghisler.com/english/help/lister.htm), [addons](https://www.ghisler.com/addons.htm)).
- Compare-by-content includes a built-in text editor; edit operations can be invoked for files and batch-generated names/templates are exposed in current history ([feature list](https://www.ghisler.com/featurel.htm), [history](https://www.ghisler.com/history.txt)).
- Encoding is a real usability axis: Lister can use text encodings/code pages and current history documents manual codepage configuration and UTF-8/hex behavior ([feature list](https://www.ghisler.com/featurel.htm), [history](https://www.ghisler.com/history.txt)).

### Archives as locations

- Archives are navigated as subdirectories: users copy to/from archive contents using normal panel workflows; direct archive-to-archive copying is documented ([feature list](https://www.ghisler.com/featurel.htm)).
- Built-in ZIP-compatible packing; internal unpackers documented for ZIP, ARJ, LZH, TAR, GZ, CAB, RAR and ACE. Additional packers can be added as plugins ([feature list](https://www.ghisler.com/featurel.htm)).
- The page also describes calling external archive programs and background packing; format capability should be checked against current version/plugin state rather than inferred from legacy page examples ([feature list](https://www.ghisler.com/featurel.htm), [addons](https://www.ghisler.com/addons.htm)). Current history references 7-Zip/Zstandard and encrypted archive behavior ([history](https://www.ghisler.com/history.txt)).

### Remote files and networks

- Built-in FTP client supports public FTP servers and some mainframes; FTP/WWW proxies, SOCKS4/5, FXP server-to-server transfers, resume, deferred download list and background downloads are enumerated ([feature list](https://www.ghisler.com/featurel.htm)).
- FTPS over SSL/TLS is documented with an external OpenSSL dependency; this is a specific historical dependency, so verify current packaging before treating it as required ([feature list](https://www.ghisler.com/featurel.htm)).
- File-system plugins expose additional remote/virtual sources; addons list plugin types and implementations ([addons](https://www.ghisler.com/addons.htm), [plugin help](https://www.ghisler.com/english/help/plugins.htm)).

### Configure, extend, and automate

- Configurable menus, button bar, Start menu and keyboard shortcuts; user commands can pass selected filenames/current paths to external programs ([feature list](https://www.ghisler.com/featurel.htm), [configuration help](https://www.ghisler.com/english/help/configuration.htm)).
- Plugin families extend archive packing/unpacking, filesystems, content columns/search, viewers and other functions ([addons](https://www.ghisler.com/addons.htm), [plugin documentation](https://www.ghisler.com/english/help/plugins.htm)).
- The official feature list identifies language availability and translated help, though its list is dated; current language packs are discoverable via official languages page ([feature list](https://www.ghisler.com/featurel.htm), [languages](https://www.ghisler.com/languages.htm)).
- The vendor publishes Windows 32/64-bit availability; legacy features in the feature page do not imply current support on every Windows version or architecture. Current release notes label changes by 32/64-bit where applicable ([feature list](https://www.ghisler.com/featurel.htm), [history](https://www.ghisler.com/history.txt)).

## `morluto/rea`: what was analyzed

**Verified.** The user-provided repository is a reverse-engineering toolkit, consistent with analyzing the official Windows Commander/Total Commander binary; its README describes reverse-engineering tooling ([repository README](https://github.com/morluto/rea/blob/main/README.md)). I cloned source to `/tmp/wscommander-research/rea` and inspected the repository root/tree and README. The checkout contains analysis tooling and integrations, not a file-manager product implementation. I did **not** obtain, inspect or reverse-engineer a Total Commander executable, run rea, or confirm that a particular binary/version or analysis result is present in its repository. No binary was downloaded or executed.

**Recommendation.** Treat the vendor's official documentation above as the verified feature inventory. Rea can be used as tooling for a future binary-level study if the exact target executable, version and permitted analysis scope are supplied; this report makes no binary-derived behavioral claims.
