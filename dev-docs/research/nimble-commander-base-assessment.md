# Nimble Commander derivative versus original Swift/AppKit application

## Decision context

This assessment records the evidence behind Wscommander's choice of an original Swift macOS app using an AppKit-first architecture rather than deriving from Nimble Commander. The target Wscommander repository started empty. Nimble Commander is a relevant mature product and behavioral reference, but adopting it would mean taking on its application architecture, build setup, dependencies and license model rather than reusing only a small independent dual-pane component.

## Upstream checkout and source evidence

- Upstream was cloned to `/tmp/wscommander-nimble` for inspection. The checkout was clean at commit `556771b1c9f8eda0f3073a382880b01de5e95afb`, dated 2026-10-18; `git submodule status` reported no submodules.
- Upstream `README.md` describes Nimble Commander as a fast, keyboard-focused dual-pane macOS file manager and states GPL version 3. `Docs/Help.md` documents panel/navigation, command keys, per-pane history, sandboxed and direct-download editions, and their differences. It also covers a broad mature feature set including file operations, viewers, terminal and connections. These are evidence that the project has meaningful integrated product scope; they are not claims that Wscommander implements those features.
- `Docs/Building.md` describes approximately 150K SLoC in C++, Objective-C++ and Swift, and 10 subprojects: Base, Config, CUI, Operations, Panel, RoutedIO, Term, Utility, VFS, VFSIcon and Viewer. The Xcode project is `Source/NimbleCommander/NimbleCommander.xcodeproj`. `xcodebuild -list` successfully parsed the project and discovered app, library, unit-test and integration-test schemes. The unsigned app scheme has a 21-target dependency graph.
- `3rd_Party/README.md` says dependencies are manually bootstrapped, statically linked, and precompiled artifacts are retained in-tree. Its inventory includes Boost, curl, OpenSSL, libarchive, libssh2, zstd, zlib, Sparkle, Catch2, GoogleTest, fmt and others. No Git submodules were initialized or listed; dependencies are chiefly vendored/prebuilt under `3rd_Party/`.
- `Docs/Help.md` documents macOS 12–26 support and x86_64 plus arm64. `Docs/Building.md` requires Xcode 26.5. The inspected environment had Xcode 26.2 with macOS 26.2 SDK, so the documented required Xcode version was unavailable.

## Build feasibility limits

Build discovery was not a source build. `xcodebuild -list -project Source/NimbleCommander/NimbleCommander.xcodeproj` succeeded. A no-compile `xcodebuild -dry-run ... -scheme NimbleCommander-Unsigned ... build` resolved a 21-target graph but exited 65 with `error: -dry-run is not yet supported in the new build system`. That is a limitation of this discovery invocation, not evidence of a source compilation failure. **No actual compilation or tests were run.** Upstream documents Xcode 26.5, newer than the inspected Xcode 26.2, and the project has substantial dependency/bootstrap and generated build steps. A meaningful build feasibility check requires the documented Xcode version and dependency setup (`3rd_Party/bootstrap.sh`); integration tests can additionally require Docker per `Docs/Building.md`.

## License evidence and limits

Upstream `README.md` identifies GPLv3; `LICENSE.md` contains the GNU GPL version 3 text. Sections 4 and 5 concern license/notice and source-conveyance terms when conveying covered modified source/object-code; section 6 describes corresponding-source choices for binaries. This is a factual description of the repository's declared license and text, **not legal advice** about applicability to a proposed product or distribution. Legal applicability depends on the particular product, combination and distribution circumstances. Any derivative or code reuse requires review of the applicable license terms, third-party licenses and intended distribution policy. Nimble supports both a Mac App Store sandboxed edition and a standalone edition (`Docs/Help.md`); neither distribution model should be presumed compatible or incompatible without that review.

## Comparative assessment

| Criterion | Nimble Commander derivative | Original Swift/AppKit app |
|---|---|---|
| Immediate reuse | High: mature dual panes, keyboard navigation, file operations, VFS/remote filesystems, viewer/terminal, persistence/settings, tests and established performance work. | Lower: implement core behaviors anew; the empty target has no legacy code to preserve. Nimble's public guide can inform requirements without copying code. |
| License/distribution | GPLv3 is the upstream project license; distribution consequences require legal and product review. | Fewer external licensing considerations for original implementation code; future dependencies still need license review and Apple platform compliance. |
| Fit to architecture | Requires adopting a C++/Objective-C++/Swift application with broad subproject and build infrastructure. | Direct fit to the proposed minimal Swift/AppKit architecture, native macOS integration and small number of conceptual seams. |
| Toolchain/build friction | Confirmed Xcode project and 21-target app dependency graph; documented Xcode 26.5 was unavailable in the inspected Xcode 26.2 environment. Dependencies are bootstrapped and vendored. Actual compilation remains unverified. | A new project can be established with the selected installed Swift/Xcode toolchain, but implementation and build feasibility have not yet been demonstrated in this documentation-only assessment. |
| Ongoing maintenance | Inherits project conventions, vendored dependency refreshes, multi-language code and build infrastructure; also gains upstream fixes. | Own behavior and bugs, but can begin with fewer dependencies and idiomatic macOS APIs. |
| Native performance/integration | Existing product is speed-oriented and deeply integrated. Maturity may benefit it; language alone does not establish comparative performance. | Swift/AppKit and public Foundation/AppKit/Quick Look/security APIs can support native behavior. Relative performance is unmeasured; fixture-based benchmarks are required. |

## Recorded rationale

Given the greenfield target and lack of a stated GPL-compatible distribution requirement, the original Swift/AppKit approach is the selected product fit. Nimble remains a valuable behavioral reference. Reconsider a derivative only if GPLv3-compatible distribution is acceptable after appropriate review, reuse of its broad mature feature set outweighs the architectural/build tradeoffs, and a real build is demonstrated with the upstream-documented toolchain and dependency setup. No Nimble code was copied into Wscommander.

## Inspected paths and upstream pointers

Local inspected checkout paths:

- `/tmp/wscommander-nimble/README.md`
- `/tmp/wscommander-nimble/Docs/Building.md`
- `/tmp/wscommander-nimble/Docs/Help.md`
- `/tmp/wscommander-nimble/3rd_Party/README.md`
- `/tmp/wscommander-nimble/LICENSE.md`
- `/tmp/wscommander-nimble/Source/NimbleCommander/NimbleCommander.xcodeproj`
- `/tmp/wscommander-nimble/.github/workflows/build.yml`

Upstream repository: [Nimble Commander](https://github.com/mikekazakov/nimble-commander). This assessment preserves observations made against the commit stated above; upstream files and release/build requirements may change later.
