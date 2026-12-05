import { site, wscPath } from './site';

export interface FaqItem {
  q: string;
  a: string;
}

export const faqItems: FaqItem[] = [
  {
    q: 'Is WS Commander a free Total Commander alternative for macOS?',
    a: `Yes. WS Commander brings classic orthogonal dual-pane muscle memory (F3 Lister, F4 Editor, F5 Copy, F6 Move, F7 MkDir, F8 Delete, Insert/+/−/* marking, Tab pane switch) natively to macOS ${site.minMacOS}+ in pure Swift 5 and AppKit with an automatic IOKit F1–F12 switcher. It costs $0 USD and is open source under the MIT License.`,
  },
  {
    q: 'Is there any Pro tier, subscription, telemetry, or account required?',
    a: 'No. Every feature — parallel transfer queue, Direct Copy (SMB), 9 checksum algorithms including BLAKE3 and SHA3-512, archive editing, Smart App Uninstaller, Safe Cleaner, and the 30-tool local MCP server — is free under the MIT License. The app sends zero analytics or crash telemetry.',
  },
  {
    q: 'How is WS Commander signed and verified for macOS Gatekeeper?',
    a: `Every Universal Binary release (arm64 + x86_64) is signed with a Developer ID certificate (WEB rjesenja d.o.o.) and notarized by Apple. You can verify the v${site.version} ${site.stage} archive checksum (${site.sha256}) with shasum -a 256 and Gatekeeper status with spctl -a -vv.`,
  },
  {
    q: 'How do Claude Code, Claude Desktop, and Codex connect via wsc mcp?',
    a: `Enable the local automation API in WS Commander -> Settings -> Automation, then configure your client to spawn "${wscPath}" mcp over stdio. No network ports are opened; commands run through an owner-only Unix socket with three off-by-default permission switches and JSONL audit logging.`,
  },
  {
    q: 'What does WS Commander protect against when AI agents control it?',
    a: 'Read/navigate, file modifications, and unconfirmed destructive actions are separated by independent switches (all off by default). Protected roots (/, top-level system directories, volume roots, and your home folder — even through symlinks) are blocked from move, rename, Trash, or delete, and Keychain passwords are never exposed.',
  },
  {
    q: 'How does WS Commander compare to ForkLift, Commander One, Nimble Commander, and Double Commander for AI agent file access?',
    a: `WS Commander is the only native macOS dual-pane file manager with a built-in 30-tool MCP server (${wscPath} mcp) and wsc guard enforcement for Claude Code, Claude Desktop, and Codex. ForkLift 4, Commander One, Nimble Commander, Double Commander, and macOS Finder ship zero built-in MCP tooling.`,
  },
  {
    q: 'How do APFS clones and Direct Copy (SMB) speed up large transfers?',
    a: 'Local copies call Darwin clonefile and fcopyfile(COPYFILE_DATA) directly for instant APFS copy-on-write clones or kernel-level streaming (4,145 MB/s measured on 1 GiB). For mounted remote NAS/SMB shares where the source Mac mounts the target, Direct Copy offloads the transfer Source Mac -> NAS over SSH without routing bytes through your workstation.',
  },
];
