export type McpToolGroup = 'read' | 'view' | 'change';

export interface McpToolReferenceItem {
  name: string;
  apiMethod: string;
  group: McpToolGroup;
  permissionSwitch: string;
  defaultState: string;
  parameters: string;
  description: string;
}

export const MCP_TOOL_REFERENCE: McpToolReferenceItem[] = [
  // 14 Read-only tools
  {
    name: 'get_state',
    apiMethod: 'app.state',
    group: 'read',
    permissionSwitch: 'Enable local automation API',
    defaultState: 'Off (Switch 1)',
    parameters: 'None',
    description: 'Return both panes (location, tabs, cursor, selection count, view mode, sort) and active permissions.',
  },
  {
    name: 'list_directory',
    apiMethod: 'pane.list',
    group: 'read',
    permissionSwitch: 'Enable local automation API',
    defaultState: 'Off (Switch 1)',
    parameters: 'pane?, location?, offset?, limit?, includeHidden?',
    description: 'List paged entries of a pane or any local, archive, or connected remote folder without navigating.',
  },
  {
    name: 'get_selection',
    apiMethod: 'pane.selection',
    group: 'read',
    permissionSwitch: 'Enable local automation API',
    defaultState: 'Off (Switch 1)',
    parameters: 'pane*, offset?, limit?',
    description: 'Return marked entries and the focused cursor entry of left, right, active, or inactive pane.',
  },
  {
    name: 'get_file_info',
    apiMethod: 'file.info',
    group: 'read',
    permissionSwitch: 'Enable local automation API',
    defaultState: 'Off (Switch 1)',
    parameters: 'path*',
    description: 'Return entry kind, size, timestamps, POSIX permissions, owner/group, hidden flag, and symlink target.',
  },
  {
    name: 'read_text_file',
    apiMethod: 'file.readText',
    group: 'read',
    permissionSwitch: 'Enable local automation API',
    defaultState: 'Off (Switch 1)',
    parameters: 'path*, offset?, maxBytes?, encoding?',
    description: 'Read a bounded byte slice (up to 1 MiB/call) through the Lister decoder; binary files are refused.',
  },
  {
    name: 'search_start',
    apiMethod: 'search.start',
    group: 'read',
    permissionSwitch: 'Enable local automation API',
    defaultState: 'Off (Switch 1)',
    parameters: 'roots?, pane?, name?, nameRegex?, content?, contentRegex?, caseSensitive?, maxDepth?, maxResults?',
    description: 'Start an asynchronous file/content search below local roots or active pane folder and return searchId.',
  },
  {
    name: 'search_results',
    apiMethod: 'search.results',
    group: 'read',
    permissionSwitch: 'Enable local automation API',
    defaultState: 'Off (Switch 1)',
    parameters: 'searchId*, offset?, limit?',
    description: 'Poll search job state (running, finished, cancelled, failed) and paged matches.',
  },
  {
    name: 'search_stop',
    apiMethod: 'search.stop',
    group: 'read',
    permissionSwitch: 'Enable local automation API',
    defaultState: 'Off (Switch 1)',
    parameters: 'searchId*',
    description: 'Cancel a running background search job while keeping matches collected so far readable.',
  },
  {
    name: 'checksum',
    apiMethod: 'checksum.compute',
    group: 'read',
    permissionSwitch: 'Enable local automation API',
    defaultState: 'Off (Switch 1)',
    parameters: 'path*, algorithm?',
    description: 'Compute lowercase hex digest (sha256, crc32, md5, sha1, sha384, sha512, sha3-256, sha3-512, blake3).',
  },
  {
    name: 'compare_directories',
    apiMethod: 'compare.directories',
    group: 'read',
    permissionSwitch: 'Enable local automation API',
    defaultState: 'Off (Switch 1)',
    parameters: 'left*, right*, recursive?, compareContents?, dateToleranceSeconds?, include?, includeIdentical?, direction?, limit?',
    description: 'Diff two local folders and optionally preview sync actions without changing any files.',
  },
  {
    name: 'list_operations',
    apiMethod: 'operation.list',
    group: 'read',
    permissionSwitch: 'Enable local automation API',
    defaultState: 'Off (Switch 1)',
    parameters: 'None',
    description: 'List queued, running, paused, awaiting-confirmation, and recently finished queue operations.',
  },
  {
    name: 'get_operation',
    apiMethod: 'operation.status',
    group: 'read',
    permissionSwitch: 'Enable local automation API',
    defaultState: 'Off (Switch 1)',
    parameters: 'operationId*',
    description: 'Inspect live progress, transferred bytes, conflicts, and per-item outcomes of one queued operation.',
  },
  {
    name: 'list_commands',
    apiMethod: 'command.list',
    group: 'read',
    permissionSwitch: 'Enable local automation API',
    defaultState: 'Off (Switch 1)',
    parameters: 'None',
    description: 'List built-in command IDs, live availability, and whether each is allowed via run_command.',
  },
  {
    name: 'list_remote_profiles',
    apiMethod: 'remote.profiles',
    group: 'read',
    permissionSwitch: 'Enable local automation API',
    defaultState: 'Off (Switch 1)',
    parameters: 'None',
    description: 'List saved FTP/SFTP profiles (id, protocol, host, port, username, state); passwords are never returned.',
  },

  // 7 View-only tools
  {
    name: 'navigate_pane',
    apiMethod: 'pane.navigate',
    group: 'view',
    permissionSwitch: 'Enable local automation API',
    defaultState: 'Off (Switch 1)',
    parameters: 'pane*, location?, action?, select?, timeoutMs?',
    description: 'Navigate a pane to a typed location or relative action (up, home, back, forward, refresh).',
  },
  {
    name: 'activate_pane',
    apiMethod: 'pane.activate',
    group: 'view',
    permissionSwitch: 'Enable local automation API',
    defaultState: 'Off (Switch 1)',
    parameters: 'pane*',
    description: 'Focus either the left, right, active, or inactive pane.',
  },
  {
    name: 'select_entries',
    apiMethod: 'pane.select',
    group: 'view',
    permissionSwitch: 'Enable local automation API',
    defaultState: 'Off (Switch 1)',
    parameters: 'pane*, mode*, names?, pattern?',
    description: 'Mark or unmark pane entries (replace, add, remove, all, none, invert) via exact names or wildcards.',
  },
  {
    name: 'open_tab',
    apiMethod: 'tab.open',
    group: 'view',
    permissionSwitch: 'Enable local automation API',
    defaultState: 'Off (Switch 1)',
    parameters: 'pane*, location?, timeoutMs?',
    description: 'Open and focus a new folder tab in the specified pane.',
  },
  {
    name: 'close_tab',
    apiMethod: 'tab.close',
    group: 'view',
    permissionSwitch: 'Enable local automation API',
    defaultState: 'Off (Switch 1)',
    parameters: 'pane*, index?',
    description: 'Close a tab by zero-based index (or the active tab when index is omitted; never closes the last tab).',
  },
  {
    name: 'select_tab',
    apiMethod: 'tab.select',
    group: 'view',
    permissionSwitch: 'Enable local automation API',
    defaultState: 'Off (Switch 1)',
    parameters: 'pane*, index*, timeoutMs?',
    description: 'Switch focus to an existing tab in the left or right pane.',
  },
  {
    name: 'run_command',
    apiMethod: 'command.run',
    group: 'view',
    permissionSwitch: 'Enable local automation API',
    defaultState: 'Off (Switch 1)',
    parameters: 'id*',
    description: 'Run allow-listed non-mutating UI/navigation/sort commands; file-changing commands are always denied.',
  },

  // 9 File-changing tools
  {
    name: 'copy',
    apiMethod: 'operation.copy',
    group: 'change',
    permissionSwitch: 'Allow file changes',
    defaultState: 'Off (Switch 2)',
    parameters: 'sources*, destination*, name?, onConflict?',
    description: 'Queue a copy/extract/upload/download using APFS clonefile, fcopyfile, and live conflict sheets.',
  },
  {
    name: 'move',
    apiMethod: 'operation.move',
    group: 'change',
    permissionSwitch: 'Allow file changes',
    defaultState: 'Off (Switch 2)',
    parameters: 'sources*, destination*, name?, onConflict?',
    description: 'Queue a move within or across volumes/remotes; deletes sources only after verified transfer completion.',
  },
  {
    name: 'rename',
    apiMethod: 'operation.rename',
    group: 'change',
    permissionSwitch: 'Allow file changes',
    defaultState: 'Off (Switch 2)',
    parameters: 'path*, newName*, onConflict?',
    description: 'Queue a rename within the parent folder with conflict protection and protected-root refusal.',
  },
  {
    name: 'create_directory',
    apiMethod: 'operation.mkdir',
    group: 'change',
    permissionSwitch: 'Allow file changes',
    defaultState: 'Off (Switch 2)',
    parameters: 'parent*, name*',
    description: 'Create a folder (local, writable archive, or remote) without overwriting any existing entry.',
  },
  {
    name: 'pack',
    apiMethod: 'operation.pack',
    group: 'change',
    permissionSwitch: 'Allow file changes',
    defaultState: 'Off (Switch 2)',
    parameters: 'sources*, destination*, name*, format?, compression?, onConflict?',
    description: 'Compress local files/folders into zip, tar, tar.gz, tar.xz, tar.bz2, or 7z via parallel workers.',
  },
  {
    name: 'extract',
    apiMethod: 'operation.extract',
    group: 'change',
    permissionSwitch: 'Allow file changes',
    defaultState: 'Off (Switch 2)',
    parameters: 'archives*, destination*, separateSubdirectories?, fileMask?, onConflict?',
    description: 'Extract ZIP/TAR/7z/bsdtar archives into a local folder with path-traversal protection.',
  },
  {
    name: 'trash',
    apiMethod: 'operation.trash',
    group: 'change',
    permissionSwitch: 'Allow file changes (+ confirmation or Switch 3)',
    defaultState: 'Off (Switch 2 + sheet)',
    parameters: 'paths*',
    description: 'Move local files/folders to macOS Trash after protected-root checks; shows a sheet unless Switch 3 is on.',
  },
  {
    name: 'delete',
    apiMethod: 'operation.delete',
    group: 'change',
    permissionSwitch: 'Allow file changes (+ confirmation or Switch 3)',
    defaultState: 'Off (Switch 2 + sheet)',
    parameters: 'paths*',
    description: 'Permanently delete local, archive, or remote entries outside protected roots with confirmation sheet by default.',
  },
  {
    name: 'control_operation',
    apiMethod: 'operation.control',
    group: 'change',
    permissionSwitch: 'Allow file changes',
    defaultState: 'Off (Switch 2)',
    parameters: 'operationId*, action*',
    description: 'Pause, resume, cancel, or remove a queued or active file operation in the shared queue.',
  },
];

export const TYPED_PATH_EXAMPLES = {
  local: '{ "type": "local", "path": "/Users/alice/Documents/Report.pdf" }',
  archive: '{ "type": "archive", "archive": "/Users/alice/Downloads/bundle.zip", "path": "docs/notes.md" }',
  remote: '{ "type": "remote", "profile": "prod-sftp", "path": "/var/www/releases/app.tar.gz" }',
} as const;

export interface SecurityContrastRow {
  control: string;
  wsCommander: string;
  rawShell: string;
  cloudOrTcpMcp: string;
}

export const SECURITY_COMPARISON_ROWS: SecurityContrastRow[] = [
  {
    control: 'Transport boundary',
    wsCommander: 'Owner-only 0600 Unix domain socket inside 0700 dir + local stdio (0 TCP listeners)',
    rawShell: 'Unrestricted child shell processes',
    cloudOrTcpMcp: 'Often HTTP/SSE localhost or cloud-relayed endpoints exposed to LAN/origin risks',
  },
  {
    control: 'Default capability state',
    wsCommander: 'All 3 switches off by default (read/navigate, file changes, unconfirmed delete)',
    rawShell: 'Full user POSIX write & delete permissions immediately',
    cloudOrTcpMcp: 'Often ships enabled with full read/write tools on allowed directories',
  },
  {
    control: 'Destructive confirmation & Trash',
    wsCommander: 'Trash & delete stop at awaitingConfirmation UI sheet unless Switch 3 is enabled',
    rawShell: 'rm -rf deletes permanently with zero Trash recovery or prompt',
    cloudOrTcpMcp: 'Direct unlink/rmdir on tool call with no GUI confirmation gate',
  },
  {
    control: 'Protected roots & symlinks',
    wsCommander: 'Refuses /, system dirs, volume roots, and $HOME (resolved through symlinks)',
    rawShell: 'Only macOS SIP stops accidental rm -rf ~ or external volume wipes',
    cloudOrTcpMcp: 'Directory prefix check varies by implementation; symlink escape risks exist',
  },
  {
    control: 'Bypass prevention',
    wsCommander: 'wsc guard blocks raw rm/mv/cp/scp/sftp/rsync & inline script deletes in Claude/Codex',
    rawShell: 'None — agent can run arbitrary rm, find -delete, or Python os.remove()',
    cloudOrTcpMcp: 'No harness guardrails stopping agent fallback to Bash rm/mv',
  },
  {
    control: 'Audit & credentials',
    wsCommander: 'JSONL audit log (automation-audit.jsonl); zero API keys; Keychain secrets hidden',
    rawShell: 'Limited command history; shell env/SSH keys accessible to subprocesses',
    cloudOrTcpMcp: 'Token/API-key management or cloud request logging outside local control',
  },
];
