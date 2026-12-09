// Ground-truth dataset served by the Cloudflare Worker (/api/v1/*, /api/mcp, /ask, WebMCP backing).
// Keep aligned with marketing-web/src/data/site.ts, Benchmarks.astro, and TechSection.astro.
// User-guide articles come from docs/guide/*.md through Scripts/sync-docs.mjs (src/data/generatedDocs.ts).

import { GUIDE_DOC_ARTICLES } from '../src/data/generatedDocs';

export const RELEASE_INFO = {
  product: 'WS Commander',
  version: '1.0.17',
  stage: 'Beta',
  versionLabel: '1.0.17 Beta',
  build: '18',
  releaseDate: '2026-12-09',
  minMacOS: '13.0',
  testedThroughMacOS: '27.2',
  architecture: ['arm64', 'x86_64'],
  license: 'MIT',
  priceUsd: 0,
  signedAndNotarized: true,
  developerId: 'WEB rjesenja d.o.o. (5X68L55TNU)',
  notaryStatus: 'Apple Notarized (Accepted & stapled)',
  downloadUrl:
    'https://github.com/wsagency/wscommander/releases/download/v1.0.17/WS-Commander-1.0.17-universal-notarized.zip',
  downloadFile: 'WS-Commander-1.0.17-universal-notarized.zip',
  sha256: 'c9b323d02e7022e04b956cd29d557664357441a82152efef5d38de9cdf60054b',
  sha256SumsUrl:
    'https://github.com/wsagency/wscommander/releases/download/v1.0.17/SHA256SUMS.txt',
  releaseNotesUrl: 'https://github.com/wsagency/wscommander/releases/tag/v1.0.17',
  repositoryUrl: 'https://github.com/wsagency/wscommander',
  websiteUrl: 'https://wscommander.com',
  designSystemUrl: 'https://design.wscommander.com',
  wscBinaryPath: '/Applications/WS Commander.app/Contents/Resources/bin/wsc',
  ipcSocketPath: '~/Library/Application Support/Wscommander/ipc/api.sock',
  auditLogPath: '~/Library/Application Support/Wscommander/automation-audit.jsonl',
} as const;

export interface BenchmarkEntry {
  id: string;
  category: 'listing' | 'copy' | 'search' | 'checksum' | 'archive' | 'compare';
  title: string;
  unit: string;
  better: 'lower' | 'higher';
  before: number | null;
  after: number;
  beforeLabel: string;
  afterLabel: string;
  gain: string;
  baselineImplementation: string;
  environment: string;
}

export const BENCHMARKS: BenchmarkEntry[] = [
  {
    id: 'find-files-content-4000',
    category: 'search',
    title: 'Find Files content scan (4,000 files)',
    unit: 'MB/s',
    better: 'higher',
    before: 21.5,
    after: 664.9,
    beforeLabel: '21.5 MB/s',
    afterLabel: '664.9 MB/s',
    gain: '30.9x faster',
    baselineImplementation: 'Sequential String decode',
    environment: 'Mac17,2 (arm64), macOS 27.2.1, local APFS, swiftc -O',
  },
  {
    id: 'crc32-256mib',
    category: 'checksum',
    title: 'CRC-32 checksum (256 MiB)',
    unit: 'MB/s',
    better: 'higher',
    before: 593.7,
    after: 15667.6,
    beforeLabel: '593.7 MB/s',
    afterLabel: '15,667.6 MB/s',
    gain: '26.4x faster',
    baselineImplementation: 'Byte-at-a-time table loop',
    environment: 'Mac17,2 (arm64), macOS 27.2.1, zlib.crc32_z, swiftc -O',
  },
  {
    id: 'lister-go-to-line-2m',
    category: 'search',
    title: 'Lister Go-to-Line (2M lines)',
    unit: 'MB/s',
    better: 'higher',
    before: 364.2,
    after: 9419.5,
    beforeLabel: '364.2 MB/s',
    afterLabel: '9,419.5 MB/s',
    gain: '25.9x faster',
    baselineImplementation: 'Data.enumerated() byte loop',
    environment: 'Mac17,2 (arm64), macOS 27.2.1, memchr newline scan, swiftc -O',
  },
  {
    id: 'zip-deflate-create-200',
    category: 'archive',
    title: 'Parallel ZIP Deflate create (200 x 256 KiB entries)',
    unit: 'MB/s',
    better: 'higher',
    before: 302.8,
    after: 2675.5,
    beforeLabel: '302.8 MB/s',
    afterLabel: '2,675.5 MB/s',
    gain: '8.8x faster',
    baselineImplementation: 'Serial single-entry compression',
    environment: 'Mac17,2 (arm64), macOS 27.2.1, bounded worker pool, swiftc -O',
  },
  {
    id: 'lister-find-1gib-whole-word',
    category: 'search',
    title: '1 GiB Whole-Word Lister Find',
    unit: 'MB/s',
    better: 'higher',
    before: 487.6,
    after: 3231.2,
    beforeLabel: '487.6 MB/s',
    afterLabel: '3,231.2 MB/s',
    gain: '6.6x faster',
    baselineImplementation: 'ICU regex fallback',
    environment: 'Mac17,2 (arm64), macOS 27.2.1, BMH raw bytes + Unicode bounds',
  },
  {
    id: 'directory-listing-100k',
    category: 'listing',
    title: '100,000-entry directory listing',
    unit: 's',
    better: 'lower',
    before: 0.724,
    after: 0.136,
    beforeLabel: '0.724 s',
    afterLabel: '0.136 s',
    gain: '5.3x faster',
    baselineImplementation: 'lstat per entry',
    environment: 'Mac17,2 (arm64), macOS 27.2.1, getattrlistbulk 256 KiB buffer warm p50',
  },
  {
    id: 'streaming-copy-1gib',
    category: 'copy',
    title: '1 GiB streaming copy (logical bytes)',
    unit: 'MB/s',
    better: 'higher',
    before: null,
    after: 4145,
    beforeLabel: '—',
    afterLabel: '4,145 MB/s (0.259 s)',
    gain: 'Darwin fcopyfile',
    baselineImplementation: 'fcopyfile(COPYFILE_DATA) + callback',
    environment: 'Mac17,2 (arm64), macOS 27.2.1, warm local APFS p50',
  },
  {
    id: 'lister-find-1gib-ascii',
    category: 'search',
    title: '1 GiB Lister Find (ASCII case-sensitive / case-insensitive UTF-8)',
    unit: 'MB/s',
    better: 'higher',
    before: null,
    after: 4361,
    beforeLabel: '—',
    afterLabel: '4,361 MB/s (3,329.3 MB/s case-insensitive)',
    gain: 'Boyer-Moore-Horspool',
    baselineImplementation: 'Raw byte BMH scanner',
    environment: 'Mac17,2 (arm64), macOS 27.2.1, local APFS p50',
  },
  {
    id: 'binary-compare-256mib',
    category: 'compare',
    title: 'Binary Compare (256 MiB)',
    unit: 'MB/s',
    better: 'higher',
    before: 5451.5,
    after: 21133.7,
    beforeLabel: '5,451.5 MB/s',
    afterLabel: '21,133.7 MB/s',
    gain: '3.9x faster',
    baselineImplementation: 'Byte-wise loop',
    environment: 'Mac17,2 (arm64), macOS 27.2.1, memcmp fast path',
  },
  {
    id: 'duplicate-finder-75mib',
    category: 'checksum',
    title: 'Duplicate Finder (75 MiB hashed pool)',
    unit: 'MB/s',
    better: 'higher',
    before: 1233.0,
    after: 3804.7,
    beforeLabel: '1,233.0 MB/s',
    afterLabel: '3,804.7 MB/s',
    gain: '3.1x faster',
    baselineImplementation: 'Single-pass read + hash',
    environment: 'Mac17,2 (arm64), macOS 27.2.1, size + partial hash prefilter',
  },
  {
    id: 'blake3-256mib',
    category: 'checksum',
    title: 'BLAKE3 checksum (256 MiB)',
    unit: 'MB/s',
    better: 'higher',
    before: 1033.8,
    after: 1596.6,
    beforeLabel: '1,033.8 MB/s',
    afterLabel: '1,596.6 MB/s',
    gain: '1.54x faster',
    baselineImplementation: 'Unbatched Pure-Swift chunker',
    environment: 'Mac17,2 (arm64), macOS 27.2.1, swiftc -O',
  },
];

export interface LocalMcpTool {
  name: string;
  group: 'read' | 'view' | 'change';
  requiresPermissionSwitch: string;
  description: string;
}

export const LOCAL_MCP_TOOLS: LocalMcpTool[] = [
  { name: 'get_state', group: 'read', requiresPermissionSwitch: 'Enable local automation API', description: 'Inspect active/inactive pane paths, tabs, cursor items, and app state.' },
  { name: 'list_directory', group: 'read', requiresPermissionSwitch: 'Enable local automation API', description: 'List files and folders at a local, archive, or mounted path with metadata.' },
  { name: 'get_selection', group: 'read', requiresPermissionSwitch: 'Enable local automation API', description: 'Return the currently marked entries and cursor item in the target pane.' },
  { name: 'get_file_info', group: 'read', requiresPermissionSwitch: 'Enable local automation API', description: 'Read detailed stat, permissions, extended attributes, and bundle metadata for a path.' },
  { name: 'read_text_file', group: 'read', requiresPermissionSwitch: 'Enable local automation API', description: 'Read a bounded byte/line slice of a text file for inspection without loading entire logs.' },
  { name: 'search_start', group: 'read', requiresPermissionSwitch: 'Enable local automation API', description: 'Start an asynchronous Find Files job with glob, size, date, and content criteria.' },
  { name: 'search_results', group: 'read', requiresPermissionSwitch: 'Enable local automation API', description: 'Poll paginated matches from an active or finished search job.' },
  { name: 'search_stop', group: 'read', requiresPermissionSwitch: 'Enable local automation API', description: 'Cancel an active background file search job.' },
  { name: 'checksum', group: 'read', requiresPermissionSwitch: 'Enable local automation API', description: 'Compute file checksums (CRC-32, MD5, SHA-1, SHA-256, SHA-512, SHA3, BLAKE3).' },
  { name: 'compare_directories', group: 'read', requiresPermissionSwitch: 'Enable local automation API', description: 'Compare left and right directories to identify newer, identical, and unique files.' },
  { name: 'list_operations', group: 'read', requiresPermissionSwitch: 'Enable local automation API', description: 'List active, queued, and completed file operations in the parallel queue.' },
  { name: 'get_operation', group: 'read', requiresPermissionSwitch: 'Enable local automation API', description: 'Inspect progress, byte counters, conflicts, and state of a single operation.' },
  { name: 'list_commands', group: 'read', requiresPermissionSwitch: 'Enable local automation API', description: 'List available user command bar actions and built-in commands.' },
  { name: 'list_remote_profiles', group: 'read', requiresPermissionSwitch: 'Enable local automation API', description: 'List configured SFTP/FTP connection profile names (passwords/keychain secrets are never returned).' },

  { name: 'navigate_pane', group: 'view', requiresPermissionSwitch: 'Enable local automation API', description: 'Navigate left or right pane active tab to a target directory path.' },
  { name: 'activate_pane', group: 'view', requiresPermissionSwitch: 'Enable local automation API', description: 'Switch keyboard focus between left and right file panes.' },
  { name: 'select_entries', group: 'view', requiresPermissionSwitch: 'Enable local automation API', description: 'Mark or unmark specific entries or wildcard patterns in a pane.' },
  { name: 'open_tab', group: 'view', requiresPermissionSwitch: 'Enable local automation API', description: 'Open a new folder tab in either the left or right pane.' },
  { name: 'close_tab', group: 'view', requiresPermissionSwitch: 'Enable local automation API', description: 'Close a tab by index or ID without touching files on disk.' },
  { name: 'select_tab', group: 'view', requiresPermissionSwitch: 'Enable local automation API', description: 'Activate an existing tab in the left or right pane.' },
  { name: 'run_command', group: 'view', requiresPermissionSwitch: 'Enable local automation API', description: 'Invoke a safe non-mutating UI navigation or view command.' },

  { name: 'copy', group: 'change', requiresPermissionSwitch: 'Allow file changes', description: 'Copy selected files/folders between panes or paths using Darwin clonefile/fcopyfile and queue safety.' },
  { name: 'move', group: 'change', requiresPermissionSwitch: 'Allow file changes', description: 'Move files or folders safely, enforcing protected system/home path guards.' },
  { name: 'rename', group: 'change', requiresPermissionSwitch: 'Allow file changes', description: 'Rename an entry cleanly while blocking protected root/home targets.' },
  { name: 'create_directory', group: 'change', requiresPermissionSwitch: 'Allow file changes', description: 'Create a directory (equivalent to F7 MkDir) at the target path.' },
  { name: 'pack', group: 'change', requiresPermissionSwitch: 'Allow file changes', description: 'Create or append to a ZIP/TAR archive using parallel worker compression.' },
  { name: 'extract', group: 'change', requiresPermissionSwitch: 'Allow file changes', description: 'Extract ZIP, TAR, 7z, and bsdtar-supported archives with zip-slip protection.' },
  { name: 'trash', group: 'change', requiresPermissionSwitch: 'Allow file changes', description: 'Move files safely to macOS Trash with protected-path enforcement.' },
  { name: 'delete', group: 'change', requiresPermissionSwitch: 'Allow file changes (+ destructive switch or confirmation)', description: 'Permanently remove files outside protected system, volume, and home roots.' },
  { name: 'control_operation', group: 'change', requiresPermissionSwitch: 'Allow file changes', description: 'Pause, resume, prioritize (Run Now), or cancel an active transfer queue operation.' },
];

export interface SetupConfig {
  client: string;
  title: string;
  instructions: string;
  configFormat: 'shell' | 'json' | 'toml';
  snippet: string;
}

export const SETUP_CONFIGS: Record<string, SetupConfig> = {
  'claude-code': {
    client: 'claude-code',
    title: 'Claude Code (stdio MCP)',
    instructions:
      'Open WS Commander -> Settings -> Automation, enable the local automation API, then register the stdio MCP bridge for your macOS user:',
    configFormat: 'shell',
    snippet: `claude mcp add --transport stdio --scope user ws-commander -- "${RELEASE_INFO.wscBinaryPath}" mcp`,
  },
  'claude-desktop': {
    client: 'claude-desktop',
    title: 'Claude Desktop & JSON MCP Clients',
    instructions:
      'Enable the API in WS Commander -> Settings -> Automation and add ws-commander under mcpServers in claude_desktop_config.json:',
    configFormat: 'json',
    snippet: JSON.stringify(
      {
        mcpServers: {
          'ws-commander': {
            command: RELEASE_INFO.wscBinaryPath,
            args: ['mcp'],
          },
        },
      },
      null,
      2,
    ),
  },
  codex: {
    client: 'codex',
    title: 'OpenAI Codex CLI & config.toml',
    instructions:
      'Add ws-commander to ~/.codex/config.toml (or run codex mcp add) after enabling Settings -> Automation inside WS Commander:',
    configFormat: 'toml',
    snippet: `[mcp_servers.ws-commander]\ncommand = "${RELEASE_INFO.wscBinaryPath}"\nargs = ["mcp"]\n\n# Or CLI:\n# codex mcp add ws-commander -- "${RELEASE_INFO.wscBinaryPath}" mcp`,
  },
  cli: {
    client: 'cli',
    title: 'wsc Command Line Interface',
    instructions:
      'Symlink wsc from inside WS Commander.app onto your PATH to open dual panes, tabs, spawn wsc mcp, or install AI agent guardrails via wsc guard:',
    configFormat: 'shell',
    snippet: `ln -s "${RELEASE_INFO.wscBinaryPath}" /usr/local/bin/wsc\nwsc .                          # open current folder in active pane\nwsc ~/left ~/right             # left pane and right pane\nwsc -t ~/Downloads             # open folder in a new tab\nwsc --version                  # show version\nwsc mcp                        # run the local 30-tool MCP server\nwsc guard install claude-code  # install Claude Code PreToolUse hook & deny list\nwsc guard install codex        # install Codex execpolicy rules`,
  },
  'guard-claude': {
    client: 'guard-claude',
    title: 'AI Agent File Guard for Claude Code (wsc guard)',
    instructions:
      'Install ~/.claude/hooks/force-wscommander.js and merge permissions.deny + hooks.PreToolUse non-destructively (creates settings.json.bak; preview first with --dry-run):',
    configFormat: 'shell',
    snippet: `"${RELEASE_INFO.wscBinaryPath}" guard install claude-code --dry-run\n"${RELEASE_INFO.wscBinaryPath}" guard install claude-code`,
  },
  'guard-codex': {
    client: 'guard-codex',
    title: 'AI Agent File Guard for OpenAI Codex (wsc guard)',
    instructions:
      'Install Starlark prefix_rule rules into ~/.codex/rules/wscommander.rules to block rm/mv/cp/ditto/rsync/scp/sftp and direct agents to wsc mcp:',
    configFormat: 'shell',
    snippet: `"${RELEASE_INFO.wscBinaryPath}" guard install codex --dry-run\n"${RELEASE_INFO.wscBinaryPath}" guard install codex`,
  },
  socket: {
    client: 'socket',
    title: 'Owner-Only Unix Socket IPC (JSON-RPC 2.0)',
    instructions:
      'Local automation uses a mode-0600 Unix domain socket inside a mode-0700 directory (no network listener) and logs every call to automation-audit.jsonl:',
    configFormat: 'shell',
    snippet: `printf '%s\\n' '{"jsonrpc":"2.0","id":1,"method":"app.state"}' \\\n  | nc -U "$HOME/Library/Application Support/Wscommander/ipc/api.sock"`,
  },
};

export interface DocArticle {
  slug: string;
  title: string;
  url: string;
  markdownUrl: string;
  summary: string;
  tags: string[];
  body: string;
}

export const DOC_ARTICLES: DocArticle[] = [
  {
    slug: 'overview',
    title: 'WS Commander Architecture & Capabilities Overview',
    url: 'https://wscommander.com/',
    markdownUrl: 'https://wscommander.com/index.md',
    summary:
      'Free MIT-licensed macOS dual-pane file manager in pure Swift 5 + AppKit with Darwin syscalls, parallel queue, Direct SMB copy offload, Lister/Editor, Smart App Uninstaller, Safe Cleaner, and a 30-tool local MCP server.',
    tags: ['overview', 'swift', 'appkit', 'macos', 'total-commander', 'features'],
    body: `WS Commander ${RELEASE_INFO.versionLabel} (build ${RELEASE_INFO.build}) is a native macOS 13.0+ Universal dual-pane file manager written in pure Swift 5 and AppKit with zero Electron and zero third-party dependencies. Core features include F1-F12 IOKit automatic function-key switching, F3 random-access 6-mode Lister (Text, Hex, Image, Preview, Web, Markdown), F4 atomic Editor, parallel transfer queue with F2 background handoff and Run Now priority, APFS clonefile + fcopyfile engine, Direct Copy (SMB) cross-server SSH offload, 9 checksum algorithms (including BLAKE3 and SHA3-512), native ZIP/TAR editing + bsdtar formats, Smart App Uninstaller, and Safe Cleaner.`,
  },
  {
    slug: 'install-and-verify',
    title: 'Installation, Apple Notarization & SHA-256 Verification',
    url: 'https://wscommander.com/docs#install',
    markdownUrl: 'https://wscommander.com/docs.md',
    summary: `Download the Universal Apple-notarized ZIP (${RELEASE_INFO.downloadFile}), verify SHA-256 ${RELEASE_INFO.sha256}, inspect Gatekeeper status with spctl, and grant optional Full Disk Access.`,
    tags: ['install', 'download', 'sha256', 'notarized', 'gatekeeper', 'permissions', 'full-disk-access'],
    body: `Download ${RELEASE_INFO.downloadUrl}. Expected SHA-256: ${RELEASE_INFO.sha256}. Verify locally via \`shasum -a 256 ~/Downloads/${RELEASE_INFO.downloadFile}\` and check Gatekeeper with \`spctl -a -vv "/Applications/WS Commander.app"\` (Notarized Developer ID: ${RELEASE_INFO.developerId}). Full Disk Access is optional and checked live via App -> Welcome & Setup so Find Files, Space sizing, Branch View, Smart App Uninstaller, and Sync can inspect ~/Library and backup paths.`,
  },
  {
    slug: 'local-mcp-server',
    title: 'Local 30-Tool MCP Server (wsc mcp) & Security Model',
    url: 'https://wscommander.com/mcp',
    markdownUrl: 'https://wscommander.com/mcp.md',
    summary:
      'Bridge Claude Code, Claude Desktop, and OpenAI Codex to WS Commander via wsc mcp over owner-only Unix socket api.sock with three off-by-default permission switches and audit logging.',
    tags: ['mcp', 'wsc', 'claude', 'codex', 'security', 'socket', 'automation'],
    body: `WS Commander embeds 30 local MCP tools (14 read-only, 7 view-only, 9 file-changing) exposed by \`${RELEASE_INFO.wscBinaryPath} mcp\`. Communication goes over owner-only Unix socket \`${RELEASE_INFO.ipcSocketPath}\` (mode 0600 inside 0700 folder; no TCP network ports are opened). Protected paths (/, top-level system directories, volume roots, home directory — even through symlinks) are blocked from move, rename, Trash, or delete. Every request is logged to \`${RELEASE_INFO.auditLogPath}\`, and passwords/Keychain items are never exposed.`,
  },
  {
    slug: 'agent-file-guard',
    title: 'Enforcing WS Commander MCP for AI Agents (wsc guard)',
    url: 'https://wscommander.com/mcp#guard',
    markdownUrl: 'https://wscommander.com/mcp.md',
    summary:
      'Four-layer harness guardrail (permissions.deny, PreToolUse AST hook / Codex execpolicy, CLAUDE.md policy, and ProtectedLocations) blocking raw rm/mv/cp/scp/rsync in favor of wsc mcp.',
    tags: ['guard', 'wsc', 'claude-code', 'codex', 'hooks', 'execpolicy', 'security'],
    body: `Install deterministic harness guardrails directly from \`wsc\`: run \`${RELEASE_INFO.wscBinaryPath} guard install claude-code\` (writes \`~/.claude/hooks/force-wscommander.js\` and safely merges \`permissions.deny\` + \`hooks.PreToolUse\` into \`~/.claude/settings.json\` with a \`.bak\` backup) or \`${RELEASE_INFO.wscBinaryPath} guard install codex\` (writes \`~/.codex/rules/wscommander.rules\`). Pass \`--dry-run\` to preview, or \`wsc guard print <claude-hook|claude-settings|codex|prompt>\` to inspect templates.`,
  },
  {
    slug: 'public-api-and-docs-mcp',
    title: 'Public Read-Only REST API, OpenAPI 3.1, Docs MCP & NLWeb',
    url: 'https://wscommander.com/developers',
    markdownUrl: 'https://wscommander.com/developers.md',
    summary:
      'Zero-auth public developer API at /api/v1/*, OpenAPI 3.1 spec at /openapi.json, Streamable HTTP Docs MCP at /api/mcp, and NLWeb v0.55 search at /ask.',
    tags: ['api', 'openapi', 'rest', 'docs-mcp', 'nlweb', 'developers', 'sandbox'],
    body: 'Agents and developers can query live release metadata (/api/v1/release), paginated verified benchmarks (/api/v1/benchmarks), paginated local MCP tool definitions (/api/v1/tools), documentation search (/api/v1/docs), client setup configs (/api/v1/setup/{client}), NLWeb question answering (/ask, including SSE streaming), or connect directly to the public Streamable HTTP Docs MCP server at https://wscommander.com/api/mcp without any API key or registration.',
  },
  {
    slug: 'benchmarks',
    title: 'Verified Apple Silicon Performance Benchmarks',
    url: 'https://wscommander.com/#benchmarks',
    markdownUrl: 'https://wscommander.com/index.md',
    summary:
      'Reproducible swiftc -O benchmarks on Mac17,2 (arm64, macOS 27.2.1): 136 ms 100k listing, 4,145 MB/s 1 GiB copy, 15.7 GB/s CRC-32, 664.9 MB/s Find Files content, 3,231 MB/s whole-word Lister find.',
    tags: ['benchmarks', 'performance', 'speed', 'darwin', 'apfs', 'crc32', 'blake3'],
    body: 'All measurements come from Benchmarks/ in the repository on Mac17,2 (arm64, macOS 27.2.1, APFS): Find Files content scan 664.9 MB/s (30.9x), CRC-32 15,667.6 MB/s (26.4x), Lister Go-to-Line 9,419.5 MB/s (25.9x), Parallel ZIP Deflate create 2,675.5 MB/s (8.8x), 1 GiB Whole-Word Lister Find 3,231.2 MB/s (6.6x), 100,000-entry directory listing 0.136 s warm p50 (5.3x), Binary Compare 21,133.7 MB/s (3.9x), Duplicate Finder 3,804.7 MB/s (3.1x), BLAKE3 1,596.6 MB/s (1.54x), 1 GiB streaming copy 4,145 MB/s (0.259 s).',
  },
  {
    slug: 'pricing-and-license',
    title: 'Pricing ($0 USD Forever) & MIT Open Source License',
    url: 'https://wscommander.com/pricing',
    markdownUrl: 'https://wscommander.com/pricing.md',
    summary:
      'WS Commander is 100% free ($0 USD) and MIT-licensed open source with no subscriptions, no paid Pro tier, no trials, and no account required.',
    tags: ['pricing', 'free', 'license', 'mit', 'open-source'],
    body: 'WS Commander costs $0 USD and is distributed as free, open-source software under the MIT License. All features — including Direct SMB Copy, Parallel Queue, Smart App Uninstaller, Safe Cleaner, 9 checksum algorithms, and the 30-tool local MCP server — are included with zero feature gates, no telemetry, and no account signup.',
  },
  {
    slug: 'privacy-and-company',
    title: 'Privacy Policy & Publisher Information (WEB solutions Ltd / WS Agency)',
    url: 'https://wscommander.com/privacy',
    markdownUrl: 'https://wscommander.com/privacy.md',
    summary:
      'Zero app telemetry, zero ads or cookies on wscommander.com, maintained by Kristijan Lukačin and WEB solutions Ltd (WS Agency), Zagreb, Croatia.',
    tags: ['privacy', 'about', 'contact', 'company', 'security', 'telemetry'],
    body: 'WS Commander collects zero analytics, zero telemetry, and opens zero network listeners. wscommander.com sets no tracking cookies and serves public documentation and read-only APIs with no user accounts. Built by Kristijan Lukačin (@klukacin) and WEB solutions Ltd (WS Agency), Markuševečka cesta 115, HR-10000 Zagreb, Croatia. Contact: hello@ws.agency or https://github.com/wsagency/wscommander/issues.',
  },
  {
    slug: 'total-commander-alternatives-mac',
    title: 'Total Commander Alternatives for Mac (Free vs. Paid Comparison & F5/F6 Cheatsheet)',
    url: 'https://wscommander.com/compare/total-commander-alternatives-mac',
    markdownUrl: 'https://wscommander.com/compare/total-commander-alternatives-mac.md',
    summary:
      'Compare WS Commander ($0 MIT), Commander One, ForkLift 4, Nimble Commander, and Double Commander across price, Apple Silicon native stack, archives, SFTP/FTP, F5/F6 shortcuts, and MCP AI support.',
    tags: ['compare', 'total-commander', 'alternatives', 'forklift', 'commander-one', 'nimble', 'double-commander', 'shortcuts'],
    body: 'WS Commander is the free ($0), MIT-licensed, zero-dependency pure Swift 5 and AppKit Total Commander alternative for macOS, matching Commander One, ForkLift 4, Nimble Commander, and Double Commander on dual-pane F5/F6 workflows while uniquely providing Darwin syscalls, IOKit auto F1-F12 switching, Direct Copy (SMB), and a 30-tool local MCP server (wsc mcp) over an owner-only 0600 Unix socket.',
  },
  {
    slug: 'mcp-server-setup-reference',
    title: 'MCP Server Setup & 30-Tool Parameter Reference for Claude Code, Claude Desktop & Codex',
    url: 'https://wscommander.com/docs/mcp-server',
    markdownUrl: 'https://wscommander.com/docs/mcp-server.md',
    summary:
      'Step-by-step setup guide for wiring Claude Code, Claude Desktop, and OpenAI Codex to wsc mcp, complete 30-tool parameter table, typed path schemas, and owner-only 0600 Unix socket security details.',
    tags: ['mcp', 'docs', 'claude-code', 'claude-desktop', 'codex', 'parameters', 'setup', 'security'],
    body: `Configure Claude Code (claude mcp add --transport stdio --scope user ws-commander -- "${RELEASE_INFO.wscBinaryPath}" mcp), Claude Desktop (claude_desktop_config.json), or OpenAI Codex (~/.codex/config.toml) to communicate over ${RELEASE_INFO.ipcSocketPath} (mode 0600 inside 0700 dir) with zero API keys, three off-by-default switches, protected root enforcement, human confirmation sheets, and 30 typed MCP tools.`,
  },
  // User guide, one article per in-app Help topic. Generated: edit docs/guide/*.md, not this list.
  ...GUIDE_DOC_ARTICLES,
];

export const SERVER_CARD = {
  $schema: 'https://static.modelcontextprotocol.io/schemas/v1/server-card.schema.json',
  name: 'com.wscommander/docs',
  title: 'WS Commander Docs',
  version: '1.0.17',
  description: 'Search WS Commander docs, benchmarks, latest release SHA-256, and MCP setup guides.',
  websiteUrl: 'https://wscommander.com/mcp',
  icons: [
    {
      src: 'https://wscommander.com/icons/icon-metal.png',
    },
  ],
  remotes: [
    {
      type: 'streamable-http',
      url: 'https://wscommander.com/api/mcp',
      supportedProtocolVersions: ['2025-11-25', '2025-06-18'],
    },
  ],
  kind: 'docs',
  _meta: {
    'ai.ora/kind': 'docs',
  },
} as const;

export const RELEASE_CARD_MCP_APP_HTML = `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <meta name="color-scheme" content="light dark" />
  <title>WS Commander v${RELEASE_INFO.version} ${RELEASE_INFO.stage} — Release &amp; MCP Summary</title>
  <style>
    :root {
      color-scheme: light dark;
      --bg: #07090d;
      --card: #0f131b;
      --text: #eef1f7;
      --muted: #98a2b3;
      --accent: #f59e0b;
      --cobalt: #5c9eff;
      --border: rgba(255, 255, 255, 0.12);
    }
    @media (prefers-color-scheme: light) {
      :root {
        --bg: #f6f4ee;
        --card: #ffffff;
        --text: #141821;
        --muted: #525d70;
        --accent: #b45309;
        --cobalt: #1d4ed8;
        --border: rgba(20, 24, 33, 0.14);
      }
    }
    body {
      margin: 0;
      padding: 16px;
      font-family: -apple-system, BlinkMacSystemFont, "Inter", system-ui, sans-serif;
      background: var(--bg);
      color: var(--text);
      line-height: 1.5;
    }
    .panel {
      max-width: 680px;
      margin: 0 auto;
      padding: 20px;
      background: var(--card);
      border: 1px solid var(--border);
      border-radius: 14px;
    }
    .badge {
      display: inline-block;
      padding: 3px 10px;
      border-radius: 999px;
      border: 1px solid var(--border);
      color: var(--accent);
      font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
      font-size: 12px;
      font-weight: 600;
    }
    h1 {
      margin: 10px 0 6px;
      font-size: 20px;
      line-height: 1.25;
    }
    p {
      margin: 6px 0;
      color: var(--muted);
      font-size: 14px;
    }
    dl {
      display: grid;
      grid-template-columns: 140px minmax(0, 1fr);
      gap: 8px 12px;
      margin: 14px 0 0;
      font-size: 13px;
    }
    dt {
      color: var(--muted);
      font-weight: 600;
    }
    dd {
      margin: 0;
      word-break: break-all;
    }
    code {
      font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
      font-size: 12px;
    }
    .links {
      display: flex;
      flex-wrap: wrap;
      gap: 10px;
      margin-top: 16px;
    }
    a {
      color: var(--cobalt);
      font-weight: 600;
      font-size: 13px;
      text-decoration: none;
    }
    a:hover {
      text-decoration: underline;
    }
  </style>
</head>
<body>
  <main class="panel">
    <span class="badge">v${RELEASE_INFO.version} ${RELEASE_INFO.stage} · Build ${RELEASE_INFO.build} · MIT Free</span>
    <h1>WS Commander for macOS</h1>
    <p>Pure Swift 5 &amp; AppKit dual-pane file manager with Darwin syscalls, Direct SMB Copy, and a built-in 30-tool local MCP server.</p>
    <dl>
      <dt>Platform</dt>
      <dd>macOS ${RELEASE_INFO.minMacOS}+ (tested through ${RELEASE_INFO.testedThroughMacOS}) · Universal (arm64 + x86_64)</dd>
      <dt>Notarization</dt>
      <dd>${RELEASE_INFO.notaryStatus}</dd>
      <dt>SHA-256</dt>
      <dd><code>${RELEASE_INFO.sha256}</code></dd>
      <dt>MCP Bridge</dt>
      <dd><code>${RELEASE_INFO.wscBinaryPath} mcp</code></dd>
    </dl>
    <div class="links">
      <a href="${RELEASE_INFO.downloadUrl}" target="_blank" rel="noopener">Download Universal ZIP</a>
      <a href="${RELEASE_INFO.releaseNotesUrl}" target="_blank" rel="noopener">Release Notes</a>
      <a href="https://wscommander.com/docs" target="_blank" rel="noopener">Docs &amp; OpenAPI</a>
    </div>
  </main>
</body>
</html>`;
