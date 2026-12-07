---
title: WS Commander — Native macOS Dual-Pane File Manager for Speed & AI Agents
description: Free, MIT-licensed macOS dual-pane file manager in pure Swift 5 & AppKit with Darwin syscalls, Direct Copy (SMB), parallel queue, and a built-in 30-tool MCP server.
canonical: https://wscommander.com/
last-updated: 2026-12-07
---

# WS Commander

> **WS Commander** (`v1.0.14 Beta`, build `15`) is the free (`$0 USD`), MIT-licensed, zero-dependency Swift 5 and AppKit dual-pane macOS file manager matching ForkLift 4, Commander One, Nimble Commander, and Double Commander on `F3`–`F8` workflows — while uniquely pairing Darwin `clonefile`/`fcopyfile` speed with a built-in 30-tool local MCP server (`wsc mcp`) over a `0600` Unix socket for AI agents.

## Quick Facts

- **Download:** [WS-Commander-1.0.14-universal-notarized.zip](https://github.com/wsagency/wscommander/releases/download/v1.0.14/WS-Commander-1.0.14-universal-notarized.zip)
- **SHA-256:** `eafd3a0466d85e255d3449a027b835d9d8ba9ad99a5b4f6496018abfeb03b076`
- **Source & Organization:** [github.com/wsagency/wscommander](https://github.com/wsagency/wscommander) ([`@wsagency`](https://github.com/wsagency))
- **Creator & Publisher:** Kristijan Lukačin (`@klukacin`) · WEB solutions Ltd (WS Agency), Zagreb, Croatia
- **License & Price:** MIT Open Source · `$0 USD` forever
- **Docs & Comparison Guides:** [`/compare/total-commander-alternatives-mac`](/compare/total-commander-alternatives-mac.md) · [`/docs/mcp-server`](/docs/mcp-server.md) · [`/mcp`](/mcp.md) · [`/docs`](/docs.md) · [`/developers`](/developers.md) · [`/openapi.json`](/openapi.json) · [`/llms.txt`](/llms.txt)

## Six Key Differentiators

1. **Built-in 30-Tool MCP Server (`wsc mcp`) & Private Socket API:** Connect Claude Code, Claude Desktop, and OpenAI Codex safely over an owner-only `0600` Unix socket (`api.sock`). Off by default; three independent switches govern read/navigate, file changes, and unconfirmed destructive actions, with protected system/home paths and `automation-audit.jsonl` audit logging.
2. **Parallel `Run Now` Queue + `F2` Handoff:** Hand foreground `F5`/`F6` transfers to the background queue mid-flight (`F2`) or promote disjoint operations (`Run Now`) while overlapping paths stay safely serialized.
3. **Direct Copy (SMB) Offload:** Moves files directly between a source Mac and NAS over SSH (`Source Mac -> NAS`) with metadata fingerprint verification instead of double-hopping through your workstation.
4. **Automatic Per-App `F1`–`F12` Switcher + Total Commander Muscle Memory:** Built-in IOKit switcher enables standard function keys while focused and preserves `F3` Lister, `F4` Editor, `F5` Copy, `F6` Move, `F7` MkDir, `F8` Delete, `Insert`, `+`, `-`, `*`.
5. **100% Swift 5, AppKit & Darwin Syscalls:** Zero Electron, zero SPM/CocoaPods dependencies; calls `getattrlistbulk`, APFS `clonefile`, `fcopyfile(COPYFILE_DATA)`, descriptor-relative `openat`, and Boyer–Moore–Horspool raw-byte scanning directly.
6. **Smart App Uninstaller, Safe Cleaner, Archives & Utilities:** Inspect `.app` receipts and caches cleanly via Trash, purge marker-verified dev build folders with a JSON whitelist, edit ZIP/TAR inline, browse SFTP/FTPS/Bonjour mounts, Batch Rename (`⌘⇧M`), Sync Directories, Duplicate Finder, Compare Directories (`⇧F2`), and compute 9 checksums (`BLAKE3`, `SHA3-512`, `CRC-32`, `SHA-256`).

## Verified Benchmarks (`Mac17,2` arm64 · macOS `27.2.1` · APFS · `swiftc -O`)

| Benchmark | Earlier | WS Commander Today | Speedup |
| --- | --- | --- | --- |
| Find Files content scan (4,000 files) | `21.5 MB/s` | `664.9 MB/s` | `30.9× faster` |
| CRC-32 checksum (`256 MiB`) | `593.7 MB/s` | `15,667.6 MB/s` | `26.4× faster` |
| Lister Go-to-Line (`2M` lines) | `364.2 MB/s` | `9,419.5 MB/s` | `25.9× faster` |
| Parallel ZIP Deflate create (`200` files) | `302.8 MB/s` | `2,675.5 MB/s` | `8.8× faster` |
| `1 GiB` Whole-Word Lister Find | `487.6 MB/s` | `3,231.2 MB/s` | `6.6× faster` |
| `100,000`-entry directory listing | `0.724 s` | `0.136 s` | `5.3× faster` |
| Binary Compare (`256 MiB`) | `5,451.5 MB/s` | `21,133.7 MB/s` | `3.9× faster` |
| Duplicate Finder (`75 MiB`) | `1,233.0 MB/s` | `3,804.7 MB/s` | `3.1× faster` |
| BLAKE3 (`256 MiB`) | `1,033.8 MB/s` | `1,596.6 MB/s` | `1.54× faster` |
| `1 GiB` streaming copy (`fcopyfile`) | — | `4,145 MB/s` (`0.259 s`) | Kernel copy |
| `1 GiB` Lister Find (ASCII / UTF-8 CI) | — | `4,361 MB/s` / `3,329.3 MB/s` | BMH raw bytes |

## Public Agent & API Links

- Documentation Portal: https://wscommander.com/docs
- Developer Portal & Sandbox: https://wscommander.com/developers
- MCP Server Guide & Tool List: https://wscommander.com/mcp
- Pricing ($0 MIT): https://wscommander.com/pricing
- About, Contact & Privacy: [About](/about.md) · [Contact](/contact.md) · [Privacy](/privacy.md)
