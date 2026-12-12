# Developer Contributor Guide

Step-by-step recipes for building WS Commander, changing it, testing the change, and preparing a pull request. [`CONTRIBUTING.md`](../CONTRIBUTING.md) is the short entry point with the workflow, the ground rules, and the pull request checklist; this guide holds the commands and the how-to detail.

Related references, which this guide links to instead of repeating:

- [`architecture.md`](architecture.md) — how the modules work and why.
- [`automation-api.md`](automation-api.md) — the local JSON-RPC and MCP method reference.
- [`decisions/`](decisions/) — architecture decision records.
- [`../CONTEXT.md`](../CONTEXT.md) — the domain glossary (pane, location, operation, …).
- [`../AGENTS.md`](../AGENTS.md) — release, notarization, and website invariants for maintainers.

## Contents

1. [Set up your environment](#1-set-up-your-environment)
2. [Tour of the codebase](#2-tour-of-the-codebase)
3. [Reuse before you add](#3-reuse-before-you-add)
4. [How do I…?](#4-how-do-i)
5. [Debugging](#5-debugging)
6. [Run every check before you push](#6-run-every-check-before-you-push)

## 1. Set up your environment

### Prerequisites

| Tool | Needed for | Notes |
|---|---|---|
| macOS 13.0 or later | Everything | The deployment target of every target is macOS 13.0. |
| Xcode 16 or later | App, Core tests, AppKit smoke | The project file uses the Xcode 16 format with synchronized folders, so older versions cannot open it. `xcodebuild` needs the full Xcode, not only the Command Line Tools. CI builds with the default Xcode of GitHub's `macos-latest` runner. |
| Node.js 22 | `marketing-web/`, `design-web/`, and the hook checks in `Tests/wsc/test-wsc-guard.sh` | Optional for app-only changes. CI uses Node 22. |
| `python3`, `/usr/bin/perl` | `Tests/wsc/test-wsc-guard.sh`, `Tests/wsc/test-direct-copy.pl` | `/usr/bin/perl` ships with macOS; `python3` comes with Xcode. |

There is nothing else to install. The app has **zero third-party dependencies**: no Swift packages, no CocoaPods, no vendored libraries. The two websites depend on `astro` only, plus `@astrojs/check` and `typescript` for type-checking. A pull request that adds a Swift or npm dependency will be asked to remove it.

### Clone and build without a signing identity

```sh
git clone https://github.com/wsagency/wscommander.git
cd wscommander

xcodebuild build \
  -project Wscommander.xcodeproj \
  -scheme Wscommander \
  -configuration Debug \
  -destination 'platform=macOS' \
  -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO

open "build/DerivedData/Build/Products/Debug/WS Commander.app"
```

`CODE_SIGNING_ALLOWED=NO` builds without an Apple Developer account. `-derivedDataPath build/DerivedData` keeps every build product under `build/`, which is ignored by Git. You can also open `Wscommander.xcodeproj` in Xcode and run the `Wscommander` scheme.

Two things to know about a locally built app:

- It reads and writes the same `~/Library/Application Support/Wscommander/` folder as an installed copy of WS Commander. The automated tests never touch that folder (see [the smoke test recipe](#run-the-appkit-smoke-tests-safely)), but the app you launch by hand does.
- macOS ties Files & Folders privacy grants to the code signature, so an unsigned build asks again after every rebuild. The README section [Stable local signing and file access](../README.md#stable-local-signing-and-file-access) explains how to keep the grants.

### Secret hygiene

- `.gitignore` already covers `build/`, `.wrangler/`, `node_modules/`, `dist/`, and `.astro/`. Do not force-add any of them.
- Never commit signing certificates or keys, App Store Connect `.p8` keys, API tokens, or anything from `~/.config/wscommander/`.
- Stage files by path (`git add <path>`), then read `git status --short` and `git diff --cached` before every commit.

### Remotes

Open pull requests against `main` of [`wsagency/wscommander`](https://github.com/wsagency/wscommander) on GitHub, from a fork or a branch. That repository is the only public one.

Maintainer checkouts name the public repository `github` and also carry an internal remote. Public commits and release tags go to `github` only, for example `git push -u github docs/my-change`. Never push them to the internal remote, and never put its address or other internal infrastructure details in commits, issues, or documentation.

## 2. Tour of the codebase

| Path | What it is | The rule to keep |
|---|---|---|
| `Sources/WscommanderCore/` | The headless engine, built as `WscommanderCore.framework`: listings, file operations, archives, `SFTPClient` and `FTPClient`, search, checksums, the command and key-binding catalogs, the automation API and MCP server (`AutomationMethods.swift`, `AutomationDispatcher.swift`, `AutomationMCP.swift`), `HelpCatalog` (generated from `docs/guide/`). | Foundation and Darwin only. It never imports `AppKit` or `Cocoa`; CI fails the pull request if it does. |
| `Sources/WscommanderApp/` | The AppKit application: `AppDelegate`, `CommandDispatcher` and the `*CommandRegistrar.swift` files, `PaneViewController` with its pane adapters, window controllers, `AutomationController`, `Localizable.xcstrings`. | Every user-facing string goes through `String(localized:)` and has Croatian (`hr`) and German (`de`) entries in the catalog (see [`TRANSLATING.md`](../TRANSLATING.md)). |
| `Sources/WscommanderLister/` and `Sources/WscommanderEditor/` | The F3 inspection and F4 editing frameworks. | Keep host commands, pane selection and remote queue orchestration in the app. Both frameworks use the app's string catalog. |
| `Sources/WscommanderViewerUI/` | AppKit helpers shared by Lister and Editor, including Markdown, syntax styling and image decoding. | Use Core for parsing and file I/O. |
| `Sources/wsc/wsc` | The `wsc` terminal launcher, a POSIX `/bin/sh` script copied into the app bundle. It also embeds the `wsc guard` payloads. | The embedded payloads stay byte-identical to the files in `Scripts/agent-guard/`. |
| `Sources/wsc-mcp/` | The `wsc-mcp` helper: a stdio-to-Unix-socket MCP bridge. `main.swift` only calls `AutomationBridge.run()`; the logic is in Core. | Keep it a thin entry point. |
| `Scripts/agent-guard/` | The canonical AI agent guard templates: `force-wscommander.js`, `claude-settings.json`, `codex-wscommander.rules`, `agent-policy-snippet.md`. | Edit here first, then mirror into `Sources/wsc/wsc`. |
| `Tests/WscommanderCoreTests/` | XCTest suite for Core. It runs unhosted, without launching the app. | New Core behavior comes with a test here. |
| `Tests/WscommanderAppSmoke/` | An executable that launches the real `AppDelegate` in an isolated home and drives the UI in-process. | It must never touch the real home folder. |
| `Tests/wsc/` | Shell and Perl tests for `wsc`, `wsc mcp`, `wsc guard`, and Direct SMB Copy. | |
| `Benchmarks/` | Stand-alone benchmark programs and their runner scripts. | Performance numbers in the README come from these. |
| `docs/guide/` | The user guide: one Markdown file per Help topic. `Scripts/sync-docs.mjs` generates the in-app Help catalog and the website guide from it. | Edit the guide files, never the generated outputs; see [Change Help and user-guide text](#change-help-and-user-guide-text). |
| `marketing-web/`, `design-web/` | Astro 5 static sites served by Cloudflare Workers at `wscommander.com` and `design.wscommander.com`. | No new npm dependencies; see the Workers invariants in [`../AGENTS.md`](../AGENTS.md). |

Two rules about Core deserve detail:

- **No AppKit.** If a feature needs a view, a window, or a pasteboard, put the decision logic in Core as plain values and keep only the presentation in the App. `PaneContextMenuLayout` (Core) and `PaneContextMenuController` (App) show the split.
- **No new `String(localized:)` in Core.** [`../AGENTS.md`](../AGENTS.md) asks for zero. Some existing Core error text is localized that way, so CI reports the count as a warning instead of failing. Do not add to it: return typed values or errors from Core and build the user-facing sentence in the App.

Where new files go:

- `Sources/WscommanderCore/`, `Tests/WscommanderCoreTests/` and the three Lister, Editor and ViewerUI framework folders are synchronized folders. A new `.swift` file there is part of its target as soon as it exists.
- `Sources/WscommanderApp/` uses explicit file references (only its `NetworkVolumes/` subfolder is synchronized). Add a new file to **both** the `Wscommander` app target and the `WscommanderAppSmoke` target, because the smoke compiles the production AppKit sources.

## 3. Reuse before you add

Most features already have a home. Look for it before you write a parallel mechanism:

| If you need… | Use | Not |
|---|---|---|
| A user action (menu item, shortcut, toolbar or function-bar button, palette entry) | One `CommandDefinition` in `BuiltInCommands.definitions` plus one handler on `CommandDispatcher` | A hand-built `NSMenuItem` or a private key handler |
| A file change (copy, move, rename, delete, pack, extract) | `PaneOperation` / `FileOperation` through the operation queue | A direct `FileManager` call from a view controller |
| A new kind of place to browse | A `PaneLocationProvider` | Special cases in `PaneViewController` |
| Something for scripts or AI agents | An `AutomationMethod` descriptor, which is also the MCP tool | A second transport or a separate tool list |
| A persisted preference | `ApplicationSettings` through `SettingsStore` and `SettingsCoordinator` | `UserDefaults` keys scattered across controllers |
| A string on screen | `String(localized:)` and the string catalog | A raw literal |
| Help or user-guide text | A section in `docs/guide/<topic>.md`, then `node Scripts/sync-docs.mjs` | An edit to `HelpCatalog.swift`, `generatedDocs.ts`, or the guide block in `docs.md` |

Each catalog has a Core test that fails when a registration is incomplete, so the tests tell you what you missed. [`architecture.md`](architecture.md) describes each of these mechanisms.

## 4. How do I…?

### Add a built-in command

A command is declared once in Core and then appears in the menu, the command palette, the keyboard settings, and the Help window.

1. **Declare it.** Add one `command(…)` line to `BuiltInCommands.definitions` in `Sources/WscommanderCore/CommandRegistry.swift`:

   ```swift
   command("view.myCommand", "My Command", .view, app, menu: ["View"],
           tc: [key(.character("j"), [.control])], availability: .localPane),
   ```

   The id is stable and unique. The second argument is the English title and also the localization key. `menu:` places the item; `CommandMenuBuilder` builds the menu from it. `availability:` decides when the command is enabled. The key shown is only an example: choose one that step 4 proves free.

2. **Classify it for automation.** In `AutomationCommandPolicy` (`Sources/WscommanderCore/AutomationMethods.swift`), add the id to exactly one set: `allowedCommands` only if the command cannot change a file, otherwise `fileChangingCommands` or `otherDeniedCommands`. If you put it on the allow-list, also add it to the table in [`automation-api.md`](automation-api.md#commands-run_command-may-invoke).

3. **Register a handler.** Add `dispatcher.register("view.myCommand") { [weak self] _ in … }` to the matching `Sources/WscommanderApp/*CommandRegistrar.swift` file (`Application`, `Connection`, `FileOperation`, `Pane`, `View`, or `Utility`). `AppDelegate.registerCommandHandlers()` calls all six. A command without a handler stays disabled, and registering an id that is not in the registry stops the app with a precondition failure.

4. **Bind keys and check for conflicts.** `tc:` sets the Total Commander preset and `mac:` the macOS Standard preset; a command without `mac:` uses its `tc:` bindings in both. A new default binding must not collide with another command in the same scope or with a shortcut macOS reserves. Add an assertion with `KeyBindingAnalyzer.conflicts(in:)` for both presets; `testPermanentDeleteCommandHasPresetBindingsAndNoConflicts` in `Tests/WscommanderCoreTests/CommandSettingsTests.swift` is the pattern to copy.

5. **Localize the title.** Add the title key with its Croatian (`hr`) and German (`de`) translations to `Sources/WscommanderApp/Localizable.xcstrings`. The catalog keeps **one entry per line**; add yours in the same form and leave every other line alone (see [`../TRANSLATING.md`](../TRANSLATING.md)):

   ```json
       "My Command" : { "localizations" : { "hr" : { "stringUnit" : { "state" : "translated", "value" : "Moja naredba" } }, "de" : { "stringUnit" : { "state" : "translated", "value" : "Mein Befehl" } } } },
   ```

   Edit the file as text. Saving it from Xcode's String Catalog editor rewrites all of it into multi-line JSON and makes the diff unreviewable. Check the result with `python3 Scripts/l10n-check.py --check --status`.

6. **Run the tests that guard these steps** (build the bundle first, see [the Core test recipe](#write-and-run-core-unit-tests)):

   ```sh
   python3 Scripts/l10n-check.py --check
   xcrun xctest \
     -XCTest WscommanderCoreTests.AutomationDispatcherTests/testCommandPolicyClassifiesEveryBuiltInCommandExactlyOnce,WscommanderCoreTests.KeyBindingTests,WscommanderCoreTests.CommandRegistryTests,WscommanderCoreTests.LocalizationCatalogTests \
     build/DerivedData/Build/Products/Debug/WscommanderCoreTests.xctest
   ```

   The first test fails on a command that is unclassified or classified twice. `LocalizationCatalogTests` and `l10n-check.py` fail on a missing title key, a missing or untranslated `hr`/`de` entry, or format specifiers that differ between languages.

### Add or update a local MCP tool

Every MCP tool is an automation API method. The tool list an MCP client receives is generated from the method catalog, so there is no separate tool definition to write.

1. **Describe the method.** In `Sources/WscommanderCore/AutomationMethods.swift`, add a case to `AutomationMethod` and an `entry(…)` to `descriptors`: the tier (`read`, `view`, or `mutating`), the tool name, a title, a summary written for a model to read, and the JSON Schema of the parameters. Set `destructive:` when the method can replace or remove existing data.

2. **Implement it.** Add the case to the dispatch `switch` in `Sources/WscommanderCore/AutomationDispatcher.swift`. Read-only work that needs no window runs in Core. Anything that touches panes or the operation queue goes through the `AutomationHost` protocol (`Sources/WscommanderCore/AutomationHost.swift`), which `Sources/WscommanderApp/AutomationController.swift` implements on the main actor and `FakeAutomationHost` in `Tests/WscommanderCoreTests/AutomationTestSupport.swift` implements for tests. A method that changes files submits a `PaneOperation` to the queue; it never changes files itself.

3. **Leave `AutomationMCP.swift` alone unless the protocol changes.** `MCPProtocol.tool(for:version:)` derives the tool name, description, input schema, and annotations from the descriptor. Edit `Sources/WscommanderCore/AutomationMCP.swift` only for MCP-level changes, such as `MCPProtocol.instructions` or a new protocol revision.

4. **Test it.** Add cases to `AutomationDispatcherTests` for parameter validation, permission tiers, and errors. The catalog tests in that class also pin which methods have no tool and which are destructive, so update those sets deliberately. `AutomationSocketTests`, `AutomationMCPServerTests`, and `MCPBridgeProcessTests` (all in `AutomationTransportTests.swift`) cover the socket, the MCP messages, and the built `wsc-mcp` helper. The `--phase api` smoke lane drives the real socket.

5. **Update the documentation that lists tools.**
   - The method table in [`automation-api.md`](automation-api.md#methods).
   - `MCP_TOOL_REFERENCE` in `marketing-web/src/data/mcpTools.ts`, which renders the tool tables on `wscommander.com/mcp` and `wscommander.com/docs/mcp-server`.
   - `LOCAL_MCP_TOOLS` in `marketing-web/worker/data.ts`, which serves `/api/v1/tools`.
   - If the number of tools changes, the count is written in many places. Find them with `git grep -n -e '30-tool' -e '30 tools' -e '30 local' -e '30 typed' -e '30 MCP'`. A change to either copy of `SKILL.md` also needs the `sha256:` update described in [`../AGENTS.md`](../AGENTS.md).

### Change Help and user-guide text

The offline Help window and the user guide on `wscommander.com/docs` show the same text. It is written once, in `docs/guide/*.md`, and `Scripts/sync-docs.mjs` generates the rest:

| Generated output | Used by |
|---|---|
| `Sources/WscommanderCore/HelpCatalog.swift` | The Help window (`HelpWindowController`) and its search |
| `marketing-web/src/data/generatedDocs.ts` | `GUIDE_TOPICS` and `DIATAXIS_META` render the docs sidebar (`src/layouts/DocsLayout.astro`) and one page per topic (`src/pages/docs/[slug].astro`); `GUIDE_DOC_ARTICLES` is appended to `DOC_ARTICLES` in `marketing-web/worker/data.ts`, which serves `/api/v1/docs`, `/api/mcp`, and `/ask` |
| `marketing-web/public/docs/<slug>.md` | The Markdown twin of each topic page, served for `Accept: text/markdown` |
| `marketing-web/public/docs-search.json` | The search dialog of the docs portal (`src/components/DocsSearchModal.astro`). Besides the guide it indexes the numbered sections of `public/docs.md` and `public/docs/mcp-server.md` and every tool in `src/data/mcpTools.ts`, so a change to one of those files also needs a regeneration |
| `marketing-web/public/docs.md` | Only the block between the `GENERATED USER GUIDE` comments; the rest of the file is written by hand |

1. **Edit the guide file.** Each file is one Help topic: YAML frontmatter, then `## ` sections. A section has exactly one body paragraph, then optional `- ` bullets (one line each), then optional `> **Note:**`, `> **Tip:**`, or `> **Warning:**` callouts (one line each), then at most one fenced code block. Inline, only `` `code` `` and `**bold**` are allowed. The parser is strict on purpose; the header of `Scripts/sync-docs.mjs` lists every frontmatter key and rule, and [`docs/STYLE_GUIDE.md`](../docs/STYLE_GUIDE.md) says how to write the text and which `diataxis` kind to choose.

2. **Regenerate and check.**

   ```sh
   node Scripts/sync-docs.mjs           # rewrite the generated outputs
   node Scripts/sync-docs.mjs --check   # what CI runs: exits 1 and prints the stale lines
   ```

   The script uses only the Node standard library; keep it that way. Commit the guide file and the regenerated outputs together.

3. **Run the consumers.** `HelpCatalogTests` and the `--phase help-system` smoke lane cover the app; `npx astro check && npm run build` in `marketing-web/` covers the site.

A new topic also needs a file named after its `id`, a new case in the exhaustive `localizedTopicTitle` switch in `Sources/WscommanderApp/HelpWindowController.swift` with its `hr` and `de` strings, and, if a Settings tab should open it, an entry in `SETTINGS_TAB_TOPICS` in the script. The web URL of a topic is `https://wscommander.com/docs/<slug>` (Markdown: `/docs/<slug>.md`), and `<slug>` is also its `/api/v1/docs/{slug}` address, so do not rename a published slug. A section heading becomes the anchor `/docs/<slug>#<heading-in-kebab-case>`, which search results and `HelpSectionLink` (`HELP_SECTION_LINKS` in the script) point at; renaming a heading changes its anchor. Add the new page to `marketing-web/public/sitemap.xml` and `marketing-web/public/docs/llms.txt` by hand.

### Write and run Core unit tests

Core tests live in `Tests/WscommanderCoreTests/`. Create the fixtures a test needs in a temporary directory and remove them afterwards. Inject file URLs into stores instead of relying on the real Application Support folder.

Build the test bundle once, then run it without `xcodebuild`:

```sh
xcodebuild build-for-testing \
  -project Wscommander.xcodeproj \
  -scheme Wscommander \
  -destination 'platform=macOS' \
  -derivedDataPath build/DerivedData \
  -only-testing:WscommanderCoreTests \
  CODE_SIGNING_ALLOWED=NO

# The whole Core suite
xcrun xctest build/DerivedData/Build/Products/Debug/WscommanderCoreTests.xctest

# One class: module name, a dot, then the class name
xcrun xctest -XCTest WscommanderCoreTests.ZipArchiveTests \
  build/DerivedData/Build/Products/Debug/WscommanderCoreTests.xctest

# One method: add a slash and the method name
xcrun xctest -XCTest WscommanderCoreTests.ZipArchiveTests/testBsdtarReadsARArchive \
  build/DerivedData/Build/Products/Debug/WscommanderCoreTests.xctest
```

Separate several filters with commas. Rebuild with the `xcodebuild build-for-testing` command after every source change; `xcrun xctest` runs whatever bundle is on disk.

**Known host quirk.** On macOS 27.2 and later, `ZipArchiveTests.testBsdtarReadsARArchive` fails because of the system's `/usr/bin/ar` and `bsdtar`, not because of WS Commander. CI tolerates exactly that one failure on exactly those hosts. If it is your only failure there, your change is fine; any other failure is real.

### Run the AppKit smoke tests safely

The smoke is an executable, `WscommanderAppSmoke`, that starts the real `AppDelegate` and exercises panes, operations, dialogs, and the automation API in-process. It is not run in CI, so run it locally for any change under `Sources/WscommanderApp/`. It opens real windows, so run it from a logged-in desktop session with the screen unlocked.

```sh
xcodebuild build \
  -project Wscommander.xcodeproj \
  -scheme WscommanderAppSmoke \
  -destination 'platform=macOS' \
  -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO

# The full smoke, with the home-safety check around it
Tests/WscommanderAppSmoke/verify-home-safety.sh \
  build/DerivedData/Build/Products/Debug/WscommanderAppSmoke

# One lane while you iterate
Tests/WscommanderAppSmoke/verify-home-safety.sh \
  build/DerivedData/Build/Products/Debug/WscommanderAppSmoke --phase settings
```

**How your own settings stay untouched.** Before it uses Foundation or AppKit, the smoke points `HOME` and `CFFIXED_USER_HOME` at an owner-only folder named `/Users/Shared/wscommander-smoke.*`, and it removes that folder when it ends. Onboarding state, settings, the workspace, and all fixtures live there. Two ways to run it:

- `verify-home-safety.sh` (recommended) creates the smoke home itself, passes it in `WSCOMMANDER_SMOKE_HOME`, and starts the smoke with a decoy `HOME` that contains a marker file and a workspace file. Afterwards it checks that the decoy is unchanged and that the smoke home is gone. It ends with `HOME SAFETY PASS`.
- Running the binary directly also works: without `WSCOMMANDER_SMOKE_HOME` it creates and removes its own smoke home. If you set the variable yourself, it must name an existing folder that you own and that matches `/Users/Shared/wscommander-smoke.*`; the smoke refuses any other path.

`WscommanderAppSmoke --help` prints the lane names and exits before it creates anything. `verify-home-safety.sh` checks the lane name against its own list, which does not include `help-system` yet; run that lane with the binary directly. A lane ends with `SMOKE PHASE PASS:`, the full run with `SMOKE PASS:`. The full smoke through `verify-home-safety.sh` is the one that counts before a pull request.

**The accessibility audit.** `runAccessibilityAuditSmoke` in `Tests/WscommanderAppSmoke/SmokeMain.swift` runs at the end of the full smoke and of every lane except `transfer-sheets`, `network-connect`, and `delete-no-trash`. It opens the main window and the secondary windows and fails the run when:

- an enabled control has no accessibility label and no title, or an icon-only button has no label or image description;
- a table has neither a label nor column headers, or any table column has an empty `.title`;
- a custom accessibility element has no label, or a control or table has no role;
- a toolbar item has no label, tooltip, or image description;
- a focusable control cannot be reached by following `nextKeyView` from the window's `initialFirstResponder`, the loop does not return to its start, or a window with focusable controls has no initial first responder.

So when you add UI: give every control a localized `setAccessibilityLabel`, give every `NSTableColumn` a non-empty `title` (also when the header is hidden), and connect new controls into the key-view loop. If you add a new window, add its controller to the `controllers` list in that function so the audit covers it. Each audited window prints an `ACCESSIBILITY AUDIT:` line with its control and violation counts.

### Verify `wsc guard` payload parity

`wsc guard print` and `wsc guard install` write files that are embedded in `Sources/wsc/wsc` as here-documents. The same files exist in `Scripts/agent-guard/`, and the two copies must match byte for byte.

1. Edit the canonical file in `Scripts/agent-guard/`.
2. Copy the same change into the matching here-document in `Sources/wsc/wsc`.
3. Run the test:

   ```sh
   sh Tests/wsc/test-wsc-guard.sh
   ```

It compares each `wsc guard print <claude-hook|claude-settings|codex|prompt>` output with its file using `cmp`, checks that installs are non-destructive and idempotent in a scratch `HOME`, and runs the hook against allow and block cases with `node`. To see one difference yourself:

```sh
sh Sources/wsc/wsc guard print claude-hook | diff - Scripts/agent-guard/force-wscommander.js
```

For other changes to the launcher, run `sh Tests/wsc/test-wsc.sh` and `sh Tests/wsc/test-wsc-mcp.sh` as well. All three scripts accept the path of a built `wsc` as an optional argument.

### Change the websites

```sh
cd marketing-web        # or design-web
npm ci
npm run dev             # local preview
npx astro check && npm run build
```

Both sites must type-check and build with zero errors and no new dependencies. Several pages have a Markdown twin in `marketing-web/public/` (for example `developers.astro` and `public/developers.md`); change both. Version numbers, the Workers configuration, and the discovery manifests follow the invariants in [`../AGENTS.md`](../AGENTS.md).

## 5. Debugging

### The automation socket

The API is off until **Settings › Automation › Enable local automation API** is on. Then the app listens on a Unix domain socket, with no TCP port:

```sh
ls -l "$HOME/Library/Application Support/Wscommander/ipc/"   # api.sock: mode 0600 in a 0700 folder

printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"app.state"}' \
  | nc -U "$HOME/Library/Application Support/Wscommander/ipc/api.sock"
```

Each line is one JSON-RPC 2.0 request; `api.methods` returns every method with its schema. If the socket file is missing, the API is off or the app is not running. `WSCOMMANDER_API_SOCKET` makes `wsc mcp` connect to a different socket path, which the bridge tests use.

### The audit log

Every API call is appended as one JSON object per line to `~/Library/Application Support/Wscommander/automation-audit.jsonl`, with the fields `time`, `client`, `pid`, `method`, `tier`, `target`, and `outcome`:

```sh
tail -f "$HOME/Library/Application Support/Wscommander/automation-audit.jsonl"
```

The file rotates to `automation-audit.jsonl.1` at 1 MiB. **Settings › Automation** shows the recent calls and the connected clients.

### Application logs

App code logs through `ApplicationLog.record(_:level:)` (`Sources/WscommanderApp/SettingsCoordinator.swift`), which writes to the unified log with subsystem `io.wsagency.Wscommander` and category `Application`. **Settings › Advanced › Logging level** sets what is recorded; the default is Warnings.

```sh
/usr/bin/log stream --level debug --predicate 'subsystem == "io.wsagency.Wscommander"'
```

The full path matters in zsh, where a bare `log` is a shell builtin. Use `ApplicationLog` instead of `print` in app code. Do not log file contents, credentials, or full paths.

### Benchmarks

Any performance claim needs a measurement. Each script in `Benchmarks/` compiles Core with `swiftc -O`, generates its fixtures in a temporary folder, prints the host and volume it ran on, and cleans up:

```sh
Benchmarks/run-listing-benchmark.sh
Benchmarks/run-copy-benchmark.sh
Benchmarks/run-search-benchmark.sh
Benchmarks/run-core-hotpaths-benchmark.sh
```

Run a benchmark before and after a change to a hot path, on an otherwise idle machine. Recorded results and their limits are in [`performance-results.md`](performance-results.md); add to that file when you change a published number.

## 6. Run every check before you push

Sections 4 and 5 show how to run one check at a time. Before you open a pull request, run them all:

```sh
# App and Core unit tests
xcodebuild -project Wscommander.xcodeproj -scheme Wscommander -destination 'platform=macOS' test

# AppKit smoke with the home-safety check (build the WscommanderAppSmoke scheme first)
Tests/WscommanderAppSmoke/verify-home-safety.sh build/DerivedData/Build/Products/Debug/WscommanderAppSmoke

# Launcher, MCP helper lookup, agent guard, Direct SMB Copy, and Homebrew Cask
sh Tests/wsc/test-wsc.sh && sh Tests/wsc/test-wsc-mcp.sh && sh Tests/wsc/test-wsc-guard.sh && /usr/bin/perl Tests/wsc/test-direct-copy.pl && sh Tests/packaging/test-update-homebrew-cask.sh

# Generated Help catalog and website guide match docs/guide/*.md
node Scripts/sync-docs.mjs --check && node Tests/docs/test-sync-docs.mjs

# Websites, only if you changed them
(cd marketing-web && npm ci && npx astro check && npm run build)
(cd design-web && npm ci && npx astro check && npm run build)
```

The `xcodebuild … test` line also runs the hosted UI tests in `Tests/WscommanderUITests/`, which need Xcode UI automation enabled on your Mac. Without it, run the Core suite as shown in [the Core test recipe](#write-and-run-core-unit-tests) instead.

CI (`.github/workflows/ci.yml`) repeats `Scripts/l10n-check.py --check`, `Scripts/sync-docs.mjs --check`, `Tests/docs/test-sync-docs.mjs`, the Core isolation check, the Core suite, the four launcher tests, and the Homebrew Cask updater test on every pull request. `.github/workflows/deploy.yml` type-checks and builds both websites. Neither runs the AppKit smoke, so say in the pull request which smoke run you did.

Then go through the [pull request checklist in `CONTRIBUTING.md`](../CONTRIBUTING.md#pull-request-checklist).
