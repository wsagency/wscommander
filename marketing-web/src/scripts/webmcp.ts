// Progressive WebMCP registration for browser agents (document.modelContext primary, navigator.modelContext trailing fallback).
import { site, wscPath } from '../data/site';

interface WebMcpToolDefinition {
  name: string;
  description: string;
  inputSchema: {
    type: 'object';
    properties: Record<string, unknown>;
    required?: string[];
    additionalProperties?: boolean;
  };
  annotations: {
    readOnlyHint: boolean;
  };
  execute: (input: Record<string, unknown>) => Promise<Record<string, unknown>>;
}

interface ModelContextLike {
  registerTool?: (tool: WebMcpToolDefinition) => void;
}

type DocumentWithModelContext = Document & { modelContext?: ModelContextLike };
type NavigatorWithModelContext = Navigator & { modelContext?: ModelContextLike };

async function fetchJsonOrFallback(path: string, fallback: Record<string, unknown>): Promise<Record<string, unknown>> {
  try {
    const res = await fetch(path, { headers: { Accept: 'application/json' } });
    if (!res.ok) return fallback;
    return (await res.json()) as Record<string, unknown>;
  } catch {
    return fallback;
  }
}

export function registerWebMcpTools(): void {
  const docMc = (document as DocumentWithModelContext).modelContext;
  const navMc = docMc ? undefined : (navigator as NavigatorWithModelContext).modelContext;
  const mc = docMc ?? navMc;
  if (!mc || typeof mc.registerTool !== 'function') {
    return;
  }

  const tools: WebMcpToolDefinition[] = [
    {
      name: 'get_latest_release',
      description:
        'Returns WS Commander current macOS version, build number, notarized ZIP URL, SHA-256 checksum, and MIT license details.',
      inputSchema: {
        type: 'object',
        properties: {
          include_notes: {
            type: 'boolean',
            description: 'Include Apple Gatekeeper verification command and minimum macOS requirement.',
          },
        },
        additionalProperties: false,
      },
      annotations: { readOnlyHint: true },
      execute: async (input) => {
        const data = await fetchJsonOrFallback('/api/v1/release', {
          product: site.name,
          version: site.version,
          stage: site.stage,
          build: site.build,
          minMacOS: site.minMacOS,
          license: 'MIT',
          priceUsd: 0,
          downloadUrl: site.download,
          sha256: site.sha256,
        });
        if (input?.include_notes === true) {
          return {
            ...data,
            verifyCommand: `shasum -a 256 ~/Downloads/${site.downloadFile}`,
            gatekeeperCommand: 'spctl -a -vv "/Applications/WS Commander.app"',
          };
        }
        return data;
      },
    },
    {
      name: 'search_wscommander_docs',
      description:
        'Searches WS Commander documentation topics by keyword and returns matching guides, summaries, and canonical URLs.',
      inputSchema: {
        type: 'object',
        properties: {
          query: {
            type: 'string',
            description: 'Search query such as sha256, wsc mcp, Direct Copy, or privacy.',
          },
          limit: {
            type: 'integer',
            minimum: 1,
            maximum: 10,
            description: 'Maximum number of matching documentation sections to return (1 to 10).',
          },
        },
        required: ['query'],
        additionalProperties: false,
      },
      annotations: { readOnlyHint: true },
      execute: async (input) => {
        const query = typeof input?.query === 'string' ? input.query.trim() : '';
        const limit = typeof input?.limit === 'number' && Number.isInteger(input.limit) ? input.limit : 5;
        const params = new URLSearchParams({ q: query, limit: String(Math.min(10, Math.max(1, limit))) });
        return fetchJsonOrFallback(`/api/v1/docs?${params.toString()}`, {
          query,
          items: [
            {
              slug: 'overview',
              title: 'WS Commander Documentation',
              url: `${site.url}/docs`,
            },
          ],
        });
      },
    },
    {
      name: 'get_benchmarks',
      description:
        'Returns verified Apple Silicon benchmark measurements for listing, copy, search, checksum, archive, and compare paths.',
      inputSchema: {
        type: 'object',
        properties: {
          category: {
            type: 'string',
            enum: ['all', 'listing', 'copy', 'search', 'checksum', 'archive', 'compare'],
            description: 'Benchmark category filter (all, listing, copy, search, checksum, archive, or compare).',
          },
        },
        additionalProperties: false,
      },
      annotations: { readOnlyHint: true },
      execute: async (input) => {
        const category = typeof input?.category === 'string' ? input.category : 'all';
        const params = new URLSearchParams({ category });
        return fetchJsonOrFallback(`/api/v1/benchmarks?${params.toString()}`, {
          category,
          environment: 'Mac17,2 (arm64, macOS 27.2.1), swiftc -O',
          resultsUrl: site.perfResults,
        });
      },
    },
    {
      name: 'get_mcp_setup_config',
      description:
        'Returns exact installation snippet and security instructions to connect Claude Code, Claude Desktop, Codex, or CLI to wsc mcp.',
      inputSchema: {
        type: 'object',
        properties: {
          client: {
            type: 'string',
            enum: ['claude-code', 'claude-desktop', 'codex', 'cli', 'socket'],
            description: 'Target client configuration to retrieve (claude-code, claude-desktop, codex, cli, or socket).',
          },
        },
        required: ['client'],
        additionalProperties: false,
      },
      annotations: { readOnlyHint: true },
      execute: async (input) => {
        const client = typeof input?.client === 'string' ? input.client.toLowerCase() : 'claude-code';
        return fetchJsonOrFallback(`/api/v1/setup/${encodeURIComponent(client)}`, {
          client,
          command: `${wscPath} mcp`,
          docsUrl: `${site.url}/mcp`,
        });
      },
    },
    {
      name: 'list_local_mcp_tools',
      description:
        'Lists the 30 local WS Commander desktop MCP tools grouped by read, view, or change permissions.',
      inputSchema: {
        type: 'object',
        properties: {
          group: {
            type: 'string',
            enum: ['all', 'read', 'view', 'change'],
            description: 'Tool permission group to filter by (all, read, view, or change).',
          },
          query: {
            type: 'string',
            description: 'Optional substring filter applied to tool names and descriptions.',
          },
        },
        additionalProperties: false,
      },
      annotations: { readOnlyHint: true },
      execute: async (input) => {
        const group = typeof input?.group === 'string' ? input.group : 'all';
        const query = typeof input?.query === 'string' ? input.query.trim() : '';
        const params = new URLSearchParams({ group });
        if (query) params.set('q', query);
        return fetchJsonOrFallback(`/api/v1/tools?${params.toString()}`, {
          group,
          totalLocalTools: 30,
          bridgeCommand: `${wscPath} mcp`,
        });
      },
    },
  ];

  for (const tool of tools) {
    try {
      mc.registerTool(tool);
    } catch {
      /* ignore duplicate or partial browser WebMCP implementations */
    }
  }
}
