## WS Commander MCP File Safety Policy (`CLAUDE.md` / `AGENTS.md`)

- For ALL filesystem mutations outside trivial single-file source edits (copy, move, rename, mkdir, archive pack/extract, Trash, delete, large directory search, checksums, and SFTP/FTP remote operations), you MUST use the `ws-commander` MCP tools (`mcp__ws-commander__*` via `wsc mcp`).
- NEVER run `rm`, `rmdir`, `unlink`, `mv`, `cp`, `ditto`, `rsync`, `scp`, `sftp`, `ftp`, `find -delete`, or inline Python/Node deletion scripts via shell tools when `ws-commander` MCP is available.
- Always prefer `trash` over `delete` unless permanent deletion was explicitly requested.
- If a WS Commander MCP permission switch ("Enable local automation API" / "Allow file changes" / "Allow destructive operations without confirmation") denies a call, ask the user to toggle it in **Settings > Automation** — never attempt to bypass via shell commands.
