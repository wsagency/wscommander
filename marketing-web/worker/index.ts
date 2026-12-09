import {
  BENCHMARKS,
  DOC_ARTICLES,
  LOCAL_MCP_TOOLS,
  RELEASE_CARD_MCP_APP_HTML,
  RELEASE_INFO,
  SERVER_CARD,
  SETUP_CONFIGS,
} from './data';
import { GUIDE_TOPICS } from '../src/data/generatedDocs';

interface AssetsBinding {
  fetch(input: RequestInfo | URL, init?: RequestInit): Promise<Response>;
}

interface Env {
  ASSETS: AssetsBinding;
}

const API_VERSION = '2026-12-04';
const SUPPORTED_MCP_PROTOCOLS = new Set(['2025-11-25', '2025-06-18', '2025-03-26']);

const PAGE_TO_MARKDOWN: Record<string, string> = {
  '/': '/index.md',
  '/index.html': '/index.md',
  '/compare/total-commander-alternatives-mac': '/compare/total-commander-alternatives-mac.md',
  '/docs': '/docs.md',
  '/docs/mcp-server': '/docs/mcp-server.md',
  ...Object.fromEntries(GUIDE_TOPICS.map((topic) => [topic.path, `${topic.path}.md`])),
  '/developers': '/developers.md',
  '/mcp': '/mcp.md',
  '/pricing': '/pricing.md',
  '/about': '/about.md',
  '/contact': '/contact.md',
  '/privacy': '/privacy.md',
};

const JSON_ASSET_PATHS = new Set([
  '/.well-known/ard.json',
  '/.well-known/ai-catalog.json',
  '/.well-known/agent-skills/index.json',
  '/.well-known/agent-card.json',
  '/.well-known/mcp.json',
  '/.well-known/mcp/server-card.json',
  '/openapi.json',
]);

const MARKDOWN_ASSET_PATHS = new Set([
  '/llms.txt',
  '/llms-full.txt',
  '/docs/llms.txt',
  '/developers/llms.txt',
  '/mcp/llms.txt',
  '/agents.md',
  '/.well-known/agent-skills/wscommander/SKILL.md',
]);

const API_HEADERS: Record<string, string> = {
  'API-Version': API_VERSION,
  'RateLimit-Limit': '600',
  'RateLimit-Remaining': '599',
  'RateLimit-Reset': '60',
  'RateLimit-Policy': '600;w=60',
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'GET, POST, DELETE, OPTIONS',
  'Access-Control-Allow-Headers': 'Content-Type, Accept, MCP-Protocol-Version, Mcp-Session-Id, Idempotency-Key',
  'X-Content-Type-Options': 'nosniff',
};

function buildLinkHeader(mdPath: string): string {
  return [
    '</sitemap.xml>; rel="sitemap"',
    `<${mdPath}>; rel="alternate"; type="text/markdown"`,
    '</openapi.json>; rel="service-desc"',
    '</.well-known/api-catalog>; rel="https://www.rfc-editor.org/info/rfc9727"',
    '</.well-known/ard.json>; rel="ard"',
    '</.well-known/ai-catalog.json>; rel="ai-catalog"',
    '</llms.txt>; rel="describedby"',
  ].join(', ');
}

function normalizePath(pathname: string): string {
  if (pathname.length > 1 && pathname.endsWith('/')) {
    return pathname.slice(0, -1);
  }
  return pathname;
}

function wantsMarkdown(request: Request): boolean {
  const accept = (request.headers.get('accept') ?? '').toLowerCase();
  if (accept.includes('text/markdown')) {
    return true;
  }
  const ua = request.headers.get('user-agent') ?? '';
  if (/(ChatGPT-User|Claude-User|Perplexity-User)/i.test(ua) && !accept.includes('text/html')) {
    return true;
  }
  return false;
}

function jsonResponse(body: unknown, status = 200, extraHeaders: Record<string, string> = {}): Response {
  return new Response(JSON.stringify(body, null, 2), {
    status,
    headers: {
      'Content-Type': 'application/json; charset=utf-8',
      ...API_HEADERS,
      ...extraHeaders,
    },
  });
}

function problemResponse(
  status: number,
  code: string,
  title: string,
  detail: string,
  hint: string,
  instance: string,
  extraHeaders: Record<string, string> = {},
): Response {
  return new Response(
    JSON.stringify(
      {
        type: 'https://wscommander.com/docs#errors',
        title,
        status,
        code,
        detail,
        hint,
        instance,
        error: { code, message: detail },
      },
      null,
      2,
    ),
    {
      status,
      headers: {
        'Content-Type': 'application/problem+json; charset=utf-8',
        ...API_HEADERS,
        ...extraHeaders,
      },
    },
  );
}

function parsePagination(url: URL, defaultLimit = 20, maxLimit = 50): { offset: number; limit: number } | Response {
  const limitParam = url.searchParams.get('limit');
  const cursorParam = url.searchParams.get('cursor');

  let limit = defaultLimit;
  if (limitParam !== null) {
    const parsed = Number(limitParam);
    if (!Number.isInteger(parsed) || parsed < 1 || parsed > maxLimit) {
      return problemResponse(
        400,
        'invalid_limit',
        'Invalid limit parameter',
        `Query parameter 'limit' must be an integer between 1 and ${maxLimit}.`,
        `Pass ?limit=${defaultLimit} or omit it to use the default page size.`,
        url.pathname,
      );
    }
    limit = parsed;
  }

  let offset = 0;
  if (cursorParam !== null && cursorParam !== '') {
    const parsed = Number(cursorParam);
    if (!Number.isInteger(parsed) || parsed < 0) {
      return problemResponse(
        400,
        'invalid_cursor',
        'Invalid cursor parameter',
        "Query parameter 'cursor' must be a non-negative integer offset returned in pagination.nextCursor.",
        'Pass the exact pagination.nextCursor from the previous response or omit cursor for page 1.',
        url.pathname,
      );
    }
    offset = parsed;
  }

  return { offset, limit };
}

function paginate<T>(items: T[], offset: number, limit: number) {
  const slice = items.slice(offset, offset + limit);
  const nextOffset = offset + slice.length;
  const hasMore = nextOffset < items.length;
  return {
    items: slice,
    pagination: {
      cursor: offset > 0 ? String(offset) : null,
      nextCursor: hasMore ? String(nextOffset) : null,
      hasMore,
      limit,
      total: items.length,
    },
  };
}

function scoreTextMatch(haystack: string, query: string): number {
  const h = haystack.toLowerCase();
  const q = query.trim().toLowerCase();
  if (!q) return 0;
  if (h.includes(q)) return 10 + q.length / 20;
  const terms = q.split(/\s+/).filter((t) => t.length >= 2);
  let hits = 0;
  for (const term of terms) {
    if (h.includes(term)) hits += 1;
  }
  return hits;
}

function searchDocs(query: string, limit = 5) {
  const scored = DOC_ARTICLES.map((doc) => ({
    doc,
    score: scoreTextMatch(`${doc.title} ${doc.tags.join(' ')} ${doc.summary} ${doc.body}`, query),
  }))
    .filter((entry) => entry.score > 0)
    .sort((a, b) => b.score - a.score);

  const selected = (scored.length > 0 ? scored : DOC_ARTICLES.slice(0, limit).map((doc) => ({ doc, score: 0.5 })))
    .slice(0, limit)
    .map(({ doc, score }) => ({
      slug: doc.slug,
      title: doc.title,
      url: doc.url,
      markdownUrl: doc.markdownUrl,
      summary: doc.summary,
      tags: doc.tags,
      relevance: Number(Math.min(1, score / 10).toFixed(2)),
      excerpt: doc.body,
    }));

  return selected;
}

function handleRestApi(request: Request, url: URL): Response | null {
  const path = normalizePath(url.pathname);
  if (path !== '/api' && !path.startsWith('/api/v1')) {
    return null;
  }

  if (request.method === 'OPTIONS') {
    return new Response(null, { status: 204, headers: API_HEADERS });
  }

  if (request.method !== 'GET' && request.method !== 'HEAD') {
    return problemResponse(
      405,
      'method_not_allowed',
      'Method Not Allowed',
      `Method ${request.method} is not supported on ${path}. The WS Commander public API is read-only.`,
      'Retry using HTTP GET.',
      path,
      { Allow: 'GET, HEAD, OPTIONS' },
    );
  }

  if (path === '/api' || path === '/api/v1') {
    return jsonResponse({
      name: 'WS Commander Public Read-Only API',
      version: RELEASE_INFO.version,
      apiVersion: API_VERSION,
      auth: 'none',
      openapi: 'https://wscommander.com/openapi.json',
      mcp: 'https://wscommander.com/api/mcp',
      nlweb: 'https://wscommander.com/ask',
      endpoints: [
        '/api/v1/release',
        '/api/v1/benchmarks',
        '/api/v1/tools',
        '/api/v1/docs',
        '/api/v1/docs/{slug}',
        '/api/v1/setup/{client}',
      ],
    });
  }

  if (path === '/api/v1/release') {
    return jsonResponse(RELEASE_INFO);
  }

  if (path === '/api/v1/benchmarks') {
    const category = (url.searchParams.get('category') ?? 'all').toLowerCase();
    const validCategories = new Set(['all', 'listing', 'copy', 'search', 'checksum', 'archive', 'compare']);
    if (!validCategories.has(category)) {
      return problemResponse(
        400,
        'invalid_category',
        'Invalid benchmark category',
        `Unsupported benchmark category '${category}'.`,
        'Use one of: all, listing, copy, search, checksum, archive, compare.',
        path,
      );
    }
    const page = parsePagination(url);
    if (page instanceof Response) return page;
    const filtered = category === 'all' ? BENCHMARKS : BENCHMARKS.filter((b) => b.category === category);
    return jsonResponse({
      ...paginate(filtered, page.offset, page.limit),
      category,
      methodology:
        'Measured on Mac17,2 (arm64, macOS 27.2.1), local APFS, compiled with swiftc -O via Benchmarks/ scripts in github.com/wsagency/wscommander.',
    });
  }

  if (path === '/api/v1/tools') {
    const group = (url.searchParams.get('group') ?? 'all').toLowerCase();
    const validGroups = new Set(['all', 'read', 'view', 'change']);
    if (!validGroups.has(group)) {
      return problemResponse(
        400,
        'invalid_group',
        'Invalid MCP tool group',
        `Unsupported tool group '${group}'.`,
        'Use one of: all, read, view, change.',
        path,
      );
    }
    const q = (url.searchParams.get('q') ?? '').trim().toLowerCase();
    const page = parsePagination(url, 30, 50);
    if (page instanceof Response) return page;
    const filtered = LOCAL_MCP_TOOLS.filter((tool) => {
      if (group !== 'all' && tool.group !== group) return false;
      if (q && !`${tool.name} ${tool.description}`.toLowerCase().includes(q)) return false;
      return true;
    });
    return jsonResponse({
      ...paginate(filtered, page.offset, page.limit),
      group,
      query: q || null,
      bridgeCommand: `${RELEASE_INFO.wscBinaryPath} mcp`,
      ipcSocketPath: RELEASE_INFO.ipcSocketPath,
    });
  }

  if (path === '/api/v1/docs') {
    const q = (url.searchParams.get('q') ?? '').trim();
    const page = parsePagination(url, 10, 20);
    if (page instanceof Response) return page;
    const matched = q
      ? DOC_ARTICLES.filter((doc) => scoreTextMatch(`${doc.title} ${doc.tags.join(' ')} ${doc.summary} ${doc.body}`, q) > 0)
      : DOC_ARTICLES;
    return jsonResponse({
      ...paginate(matched, page.offset, page.limit),
      query: q || null,
    });
  }

  if (path.startsWith('/api/v1/docs/')) {
    const slug = path.slice('/api/v1/docs/'.length);
    const article = DOC_ARTICLES.find((d) => d.slug === slug);
    if (!article) {
      return problemResponse(
        404,
        'doc_not_found',
        'Documentation topic not found',
        `No documentation topic exists for slug '${slug}'.`,
        `Available slugs: ${DOC_ARTICLES.map((d) => d.slug).join(', ')}.`,
        path,
      );
    }
    return jsonResponse(article);
  }

  if (path.startsWith('/api/v1/setup/')) {
    const client = path.slice('/api/v1/setup/'.length).toLowerCase();
    const cfg = SETUP_CONFIGS[client];
    if (!cfg) {
      return problemResponse(
        404,
        'client_not_found',
        'Client setup guide not found',
        `No setup configuration template exists for '${client}'.`,
        `Use one of: ${Object.keys(SETUP_CONFIGS).join(', ')}.`,
        path,
      );
    }
    return jsonResponse(cfg);
  }

  return problemResponse(
    404,
    'endpoint_not_found',
    'API endpoint not found',
    `Route '${path}' is not part of the WS Commander v1 API.`,
    'Inspect https://wscommander.com/openapi.json or GET /api/v1 for valid endpoints.',
    path,
  );
}

/* ---------- NLWeb v0.55 (/ask) ---------- */

function formatNlwebResults(queryText: string) {
  const docs = searchDocs(queryText, 5);
  return docs.map((item) => ({
    '@type': 'WebPage',
    url: item.url,
    name: item.title,
    site: 'wscommander.com',
    score: Math.round(item.relevance * 100),
    description: `${item.summary} ${item.excerpt}`,
    schema_object: {
      '@type': 'TechArticle',
      headline: item.title,
      url: item.url,
      encodingFormat: 'text/markdown',
      associatedMedia: {
        '@type': 'MediaObject',
        contentUrl: item.markdownUrl,
        encodingFormat: 'text/markdown',
      },
    },
  }));
}

async function handleAsk(request: Request, url: URL): Promise<Response> {
  if (request.method === 'OPTIONS') {
    return new Response(null, { status: 204, headers: API_HEADERS });
  }

  let queryText = '';
  let streaming = false;

  if (request.method === 'GET') {
    queryText = (url.searchParams.get('query') ?? url.searchParams.get('q') ?? '').trim();
    const streamFlag = url.searchParams.get('streaming');
    const accept = (request.headers.get('accept') ?? '').toLowerCase();
    streaming = streamFlag === 'true' || streamFlag === '1' || accept.includes('text/event-stream');
  } else if (request.method === 'POST') {
    let payload: Record<string, unknown>;
    try {
      payload = (await request.json()) as Record<string, unknown>;
    } catch {
      return problemResponse(
        400,
        'invalid_json',
        'Invalid JSON body',
        'Request body for POST /ask must be valid JSON containing {"query": {"text": "..."}}.',
        'Send Content-Type: application/json with {"query":{"text":"your question"}}.',
        '/ask',
      );
    }
    if (typeof payload.query === 'string') {
      queryText = payload.query.trim();
    } else if (payload.query && typeof payload.query === 'object') {
      const qObj = payload.query as Record<string, unknown>;
      if (typeof qObj.text === 'string') queryText = qObj.text.trim();
    } else if (typeof payload.text === 'string') {
      queryText = payload.text.trim();
    }
    if (payload.prefer && typeof payload.prefer === 'object') {
      const prefer = payload.prefer as Record<string, unknown>;
      streaming = prefer.streaming === true;
    }
  } else {
    return problemResponse(
      405,
      'method_not_allowed',
      'Method Not Allowed',
      `Method ${request.method} is not allowed on /ask.`,
      'Use GET /ask?query=... or POST /ask with JSON {"query":{"text":"..."}}.',
      '/ask',
      { Allow: 'GET, POST, OPTIONS' },
    );
  }

  if (!queryText) {
    return problemResponse(
      400,
      'missing_query',
      'Missing NLWeb query text',
      'NLWeb /ask requires a non-empty query string in query.text (POST) or ?query= (GET).',
      'Provide a question such as {"query":{"text":"How do I verify SHA-256 and install wsc mcp?"}}.',
      '/ask',
    );
  }

  const results = formatNlwebResults(queryText);

  if (streaming) {
    const encoder = new TextEncoder();
    const stream = new ReadableStream({
      start(controller) {
        const sendEvent = (event: string, data: unknown) => {
          controller.enqueue(encoder.encode(`event: ${event}\ndata: ${JSON.stringify(data)}\n\n`));
        };
        sendEvent('start', {
          message_type: 'start',
          _meta: { response_type: 'answer', version: '0.55' },
          query: queryText,
        });
        for (const result of results) {
          sendEvent('result', {
            message_type: 'result',
            content: [result],
          });
        }
        sendEvent('complete', {
          message_type: 'complete',
          _meta: { response_type: 'answer', version: '0.55', result_count: results.length },
        });
        controller.close();
      },
    });

    return new Response(stream, {
      status: 200,
      headers: {
        'Content-Type': 'text/event-stream; charset=utf-8',
        'Cache-Control': 'no-cache',
        ...API_HEADERS,
      },
    });
  }

  return jsonResponse({
    _meta: {
      response_type: 'answer',
      version: '0.55',
      query: queryText,
      site: 'wscommander.com',
    },
    results,
  });
}

/* ---------- Streamable HTTP Docs MCP Server (/api/mcp) ---------- */

const MCP_TOOLS = [
  {
    name: 'search_wscommander_docs',
    description:
      'Search WS Commander documentation articles covering macOS installation, SHA-256 checksums, the wsc CLI, local socket security, and pricing.',
    annotations: {
      title: 'Search WS Commander Documentation',
      readOnlyHint: true,
      destructiveHint: false,
      idempotentHint: true,
      openWorldHint: false,
    },
    inputSchema: {
      type: 'object',
      properties: {
        query: {
          type: 'string',
          description: 'Search keywords or question (for example: "sha256", "wsc mcp", "benchmarks", "privacy").',
        },
        limit: {
          type: 'integer',
          minimum: 1,
          maximum: 10,
          description: 'Maximum number of matching documentation sections to return (default 5).',
        },
      },
      required: ['query'],
      additionalProperties: false,
    },
    outputSchema: {
      type: 'object',
      properties: {
        query: { type: 'string' },
        count: { type: 'integer' },
        results: {
          type: 'array',
          items: {
            type: 'object',
            properties: {
              slug: { type: 'string' },
              title: { type: 'string' },
              url: { type: 'string' },
              markdownUrl: { type: 'string' },
              summary: { type: 'string' },
              excerpt: { type: 'string' },
              relevance: { type: 'number' },
            },
            required: ['slug', 'title', 'url', 'summary', 'excerpt'],
          },
        },
      },
      required: ['query', 'count', 'results'],
    },
  },
  {
    name: 'get_release_manifest',
    description:
      'Retrieve the current WS Commander macOS release metadata (version, build, notarized ZIP download URL, SHA-256 checksum, license) and optional Apple Silicon benchmarks.',
    _meta: {
      ui: {
        resourceUri: 'ui://wscommander/release-card',
      },
    },
    annotations: {
      title: 'Get Latest Release & Checksum Manifest',
      readOnlyHint: true,
      destructiveHint: false,
      idempotentHint: true,
      openWorldHint: false,
    },
    inputSchema: {
      type: 'object',
      properties: {
        include_benchmarks: {
          type: 'boolean',
          description: 'Set true to include the top Apple Silicon benchmark measurements alongside release metadata.',
        },
      },
      additionalProperties: false,
    },
    outputSchema: {
      type: 'object',
      properties: {
        product: { type: 'string' },
        version: { type: 'string' },
        stage: { type: 'string' },
        build: { type: 'string' },
        minMacOS: { type: 'string' },
        license: { type: 'string' },
        priceUsd: { type: 'number' },
        downloadUrl: { type: 'string' },
        sha256: { type: 'string' },
        notaryStatus: { type: 'string' },
        wscBinaryPath: { type: 'string' },
        benchmarks: {
          type: 'array',
          items: {
            type: 'object',
            properties: {
              id: { type: 'string' },
              title: { type: 'string' },
              afterLabel: { type: 'string' },
              gain: { type: 'string' },
            },
            required: ['id', 'title', 'afterLabel', 'gain'],
          },
        },
      },
      required: ['product', 'version', 'stage', 'downloadUrl', 'sha256', 'license'],
    },
  },
  {
    name: 'get_mcp_setup_guide',
    description:
      'Return copy-paste configuration and security checklist to connect a local macOS AI client or install wsc guard rules (claude-code, claude-desktop, codex, cli, guard-claude, guard-codex, or socket).',
    annotations: {
      title: 'Get Local wsc mcp Client Configuration',
      readOnlyHint: true,
      destructiveHint: false,
      idempotentHint: true,
      openWorldHint: false,
    },
    inputSchema: {
      type: 'object',
      properties: {
        client: {
          type: 'string',
          enum: ['claude-code', 'claude-desktop', 'codex', 'cli', 'guard-claude', 'guard-codex', 'socket'],
          description: 'Target MCP client, guard target, or interface ("claude-code", "claude-desktop", "codex", "cli", "guard-claude", "guard-codex", or "socket").',
        },
      },
      required: ['client'],
      additionalProperties: false,
    },
    outputSchema: {
      type: 'object',
      properties: {
        client: { type: 'string' },
        title: { type: 'string' },
        instructions: { type: 'string' },
        configFormat: { type: 'string' },
        snippet: { type: 'string' },
        localToolCount: { type: 'integer' },
        ipcSocketPath: { type: 'string' },
      },
      required: ['client', 'title', 'instructions', 'snippet'],
    },
  },
];

const MCP_RESOURCES = [
  {
    uri: 'wsc://docs/overview',
    name: 'WS Commander Docs Overview',
    title: 'WS Commander Documentation & MCP Guide',
    description: 'Markdown summary of WS Commander v1.0.15 Beta, benchmarks, SHA-256 verification, and 30 local MCP tools.',
    mimeType: 'text/markdown',
  },
  {
    uri: 'wsc://docs/benchmarks',
    name: 'WS Commander Apple Silicon Benchmarks',
    title: 'Verified Apple Silicon Performance Benchmarks (JSON)',
    description: 'Structured benchmark metrics from Benchmarks/ on Mac17,2 (arm64, macOS 27.2.1).',
    mimeType: 'application/json',
  },
  {
    uri: 'ui://wscommander/release-card',
    name: 'WS Commander Release Card',
    title: 'WS Commander Release & SHA-256 Summary Card',
    description: 'Interactive MCP App view displaying release version, Apple notarization status, SHA-256 checksum, and links.',
    mimeType: 'text/html;profile=mcp-app',
    _meta: {
      ui: {
        prefersBorder: true,
      },
    },
  },
];

interface JsonRpcRequest {
  jsonrpc?: string;
  id?: string | number | null;
  method?: string;
  params?: Record<string, unknown>;
}

function rpcResult(id: string | number | null, result: unknown): Record<string, unknown> {
  return { jsonrpc: '2.0', id, result };
}

function rpcError(id: string | number | null, code: number, message: string, data?: unknown): Record<string, unknown> {
  const err: Record<string, unknown> = { code, message };
  if (data !== undefined) err.data = data;
  return { jsonrpc: '2.0', id, error: err };
}

function toolSuccess(structuredContent: Record<string, unknown>) {
  return {
    content: [
      {
        type: 'text',
        text: JSON.stringify(structuredContent, null, 2),
      },
    ],
    structuredContent,
  };
}

function toolValidationError(message: string) {
  return {
    isError: true,
    content: [
      {
        type: 'text',
        text: message,
      },
    ],
  };
}

function executeMcpToolCall(name: unknown, argsInput: unknown): { ok: true; value: Record<string, unknown> } | { ok: false; code: number; message: string } {
  if (typeof name !== 'string' || !name) {
    return { ok: false, code: -32602, message: 'Tool name must be a non-empty string.' };
  }

  const args = argsInput && typeof argsInput === 'object' && !Array.isArray(argsInput) ? (argsInput as Record<string, unknown>) : {};

  if (name === 'search_wscommander_docs') {
    if (typeof args.query !== 'string' || args.query.trim().length === 0) {
      return {
        ok: true,
        value: toolValidationError(
          'Invalid arguments for search_wscommander_docs: "query" must be a non-empty string (e.g. {"query": "sha256"}).',
        ),
      };
    }
    let limit = 5;
    if (args.limit !== undefined) {
      if (typeof args.limit !== 'number' || !Number.isInteger(args.limit) || args.limit < 1 || args.limit > 10) {
        return {
          ok: true,
          value: toolValidationError('Invalid arguments for search_wscommander_docs: "limit" must be an integer between 1 and 10.'),
        };
      }
      limit = args.limit;
    }
    const results = searchDocs(args.query, limit);
    return {
      ok: true,
      value: toolSuccess({
        query: args.query.trim(),
        count: results.length,
        results,
      }),
    };
  }

  if (name === 'get_release_manifest') {
    if (args.include_benchmarks !== undefined && typeof args.include_benchmarks !== 'boolean') {
      return {
        ok: true,
        value: toolValidationError('Invalid arguments for get_release_manifest: "include_benchmarks" must be a boolean.'),
      };
    }
    const payload: Record<string, unknown> = {
      ...RELEASE_INFO,
    };
    if (args.include_benchmarks === true) {
      payload.benchmarks = BENCHMARKS.map((b) => ({
        id: b.id,
        title: b.title,
        afterLabel: b.afterLabel,
        gain: b.gain,
      }));
    }
    return {
      ok: true,
      value: toolSuccess(payload),
    };
  }

  if (name === 'get_mcp_setup_guide') {
    const client = typeof args.client === 'string' ? args.client.toLowerCase() : '';
    const cfg = SETUP_CONFIGS[client];
    if (!cfg) {
      return {
        ok: true,
        value: toolValidationError(
          `Invalid arguments for get_mcp_setup_guide: "client" must be one of ${Object.keys(SETUP_CONFIGS).join(', ')}.`,
        ),
      };
    }
    return {
      ok: true,
      value: toolSuccess({
        ...cfg,
        localToolCount: LOCAL_MCP_TOOLS.length,
        ipcSocketPath: RELEASE_INFO.ipcSocketPath,
      }),
    };
  }

  return { ok: false, code: -32602, message: `Unknown tool: ${name}` };
}

function handleMcpRpcMessage(msg: JsonRpcRequest): Record<string, unknown> | null {
  const hasId = msg.id !== undefined && msg.id !== null;
  const id = hasId ? (msg.id as string | number) : null;
  const method = msg.method;

  if (!method || typeof method !== 'string') {
    return rpcError(id, -32600, 'Invalid JSON-RPC request: missing method.');
  }

  if (!hasId) {
    // Notification (e.g. notifications/initialized, notifications/cancelled)
    return null;
  }

  if (method === 'initialize') {
    const requestedVersion = typeof msg.params?.protocolVersion === 'string' ? msg.params.protocolVersion : '2025-11-25';
    const negotiatedVersion = SUPPORTED_MCP_PROTOCOLS.has(requestedVersion) ? requestedVersion : '2025-11-25';
    return rpcResult(id, {
      protocolVersion: negotiatedVersion,
      capabilities: {
        tools: { listChanged: false },
        resources: { listChanged: false },
      },
      serverInfo: {
        name: 'com.wscommander/docs',
        title: 'WS Commander Docs',
        version: RELEASE_INFO.version,
      },
      instructions:
        'Read-only WS Commander documentation and release MCP server. Start with get_release_manifest for download URL and SHA-256 verification, search_wscommander_docs for feature/CLI/security questions, or get_mcp_setup_guide to configure the 30-tool local macOS wsc mcp bridge.',
    });
  }

  if (method === 'ping') {
    return rpcResult(id, {});
  }

  if (method === 'tools/list') {
    return rpcResult(id, { tools: MCP_TOOLS });
  }

  if (method === 'tools/call') {
    const toolName = msg.params?.name;
    const toolArgs = msg.params?.arguments;
    const outcome = executeMcpToolCall(toolName, toolArgs);
    if (!outcome.ok) {
      return rpcError(id, outcome.code, outcome.message);
    }
    return rpcResult(id, outcome.value);
  }

  if (method === 'resources/list') {
    return rpcResult(id, { resources: MCP_RESOURCES });
  }

  if (method === 'resources/read') {
    const uri = msg.params?.uri;
    if (uri === 'wsc://docs/overview') {
      return rpcResult(id, {
        contents: [
          {
            uri,
            mimeType: 'text/markdown',
            text: DOC_ARTICLES.map((d) => `## ${d.title}\n\nSource: ${d.url}\n\n${d.body}`).join('\n\n'),
          },
        ],
      });
    }
    if (uri === 'wsc://docs/benchmarks') {
      return rpcResult(id, {
        contents: [
          {
            uri,
            mimeType: 'application/json',
            text: JSON.stringify({ environment: 'Mac17,2 (arm64, macOS 27.2.1, APFS)', benchmarks: BENCHMARKS }, null, 2),
          },
        ],
      });
    }
    if (uri === 'ui://wscommander/release-card') {
      return rpcResult(id, {
        contents: [
          {
            uri,
            mimeType: 'text/html;profile=mcp-app',
            text: RELEASE_CARD_MCP_APP_HTML,
            _meta: {
              ui: {
                prefersBorder: true,
              },
            },
          },
        ],
      });
    }
    return rpcError(id, -32602, `Unknown resource URI: ${String(uri)}`);
  }

  return rpcError(id, -32601, `Method not found: ${method}`);
}

async function handleMcpEndpoint(request: Request, url: URL): Promise<Response | null> {
  const path = normalizePath(url.pathname);

  if (path === '/api/mcp/server-card' || path === '/.well-known/mcp/server-card.json') {
    if (request.method === 'OPTIONS') {
      return new Response(null, { status: 204, headers: API_HEADERS });
    }
    return jsonResponse(SERVER_CARD);
  }

  if (path !== '/api/mcp') {
    return null;
  }

  if (request.method === 'OPTIONS') {
    return new Response(null, { status: 204, headers: API_HEADERS });
  }

  if (request.method === 'GET' || request.method === 'DELETE') {
    return problemResponse(
      405,
      'method_not_allowed',
      'Method Not Allowed',
      'This stateless Streamable HTTP MCP server handles JSON-RPC messages via POST /api/mcp.',
      'Send JSON-RPC requests with POST /api/mcp, Content-Type: application/json, and Accept: application/json, text/event-stream.',
      path,
      { Allow: 'POST, OPTIONS' },
    );
  }

  if (request.method !== 'POST') {
    return problemResponse(
      405,
      'method_not_allowed',
      'Method Not Allowed',
      `Method ${request.method} is not allowed on /api/mcp.`,
      'Use POST /api/mcp.',
      path,
      { Allow: 'POST, OPTIONS' },
    );
  }

  let parsed: unknown;
  try {
    parsed = await request.json();
  } catch {
    return jsonResponse(rpcError(null, -32700, 'Parse error: invalid JSON payload.'), 400);
  }

  if (Array.isArray(parsed)) {
    const responses = parsed
      .map((item) => handleMcpRpcMessage((item ?? {}) as JsonRpcRequest))
      .filter((r): r is Record<string, unknown> => r !== null);
    if (responses.length === 0) {
      return new Response(null, { status: 202, headers: API_HEADERS });
    }
    return jsonResponse(responses, 200);
  }

  if (!parsed || typeof parsed !== 'object') {
    return jsonResponse(rpcError(null, -32600, 'Invalid Request: expected JSON-RPC object or array.'), 400);
  }

  const rpcResp = handleMcpRpcMessage(parsed as JsonRpcRequest);
  if (rpcResp === null) {
    return new Response(null, { status: 202, headers: API_HEADERS });
  }

  return jsonResponse(rpcResp, 200);
}

function cloneWithHeaders(response: Response, extra: Record<string, string>): Response {
  const headers = new Headers(response.headers);
  for (const [k, v] of Object.entries(extra)) {
    headers.set(k, v);
  }
  return new Response(response.body, {
    status: response.status,
    statusText: response.statusText,
    headers,
  });
}

function buildMarkdown404(pathname: string): string {
  return `---
title: 404 — Page Not Found | WS Commander
description: Requested URL could not be found on wscommander.com.
canonical: https://wscommander.com/
last-updated: ${API_VERSION}
---

# 404 — Page Not Found

The requested path \`${pathname}\` does not exist on \`https://wscommander.com\`.

## Where to go next

- [WS Commander llms.txt](/llms.txt) — Structured index of all site pages and machine-readable interfaces
- [Full Markdown Overview](/index.md) — Homepage summary, benchmarks, and installation checksum
- [Documentation Portal](/docs.md) — CLI, SHA-256 verification, REST API, and local MCP setup
- [Developer Portal & API Sandbox](/developers.md) — Public zero-auth endpoints and examples
- [OpenAPI 3.1 Specification](/openapi.json) — Machine-readable REST API schema
- [Public Docs MCP Server Card](/api/mcp/server-card) — Streamable HTTP MCP server at \`https://wscommander.com/api/mcp\`
- [XML Sitemap](/sitemap.xml) — Complete list of canonical HTML pages
`;
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);

    // 1. Canonical www -> apex 301 redirect preserving path and query string.
    if (url.hostname === 'www.wscommander.com') {
      const target = `https://wscommander.com${url.pathname}${url.search}`;
      return Response.redirect(target, 301);
    }

    const path = normalizePath(url.pathname);

    // 2. Static pass-throughs (preserving CI /version.json commit check & immutable assets).
    if (
      path.startsWith('/_astro/') ||
      path.startsWith('/icons/') ||
      path.startsWith('/brand/') ||
      path === '/tokens.css' ||
      path === '/version.json' ||
      path === '/sitemap.xml' ||
      path === '/robots.txt' ||
      path === '/schemamap.xml'
    ) {
      return env.ASSETS.fetch(request);
    }

    // 3. Streamable HTTP Docs MCP server & server-card endpoints.
    const mcpResponse = await handleMcpEndpoint(request, url);
    if (mcpResponse) {
      return mcpResponse;
    }

    // 4. NLWeb v0.55 /ask endpoint.
    if (path === '/ask') {
      return handleAsk(request, url);
    }

    // 5. Public read-only REST API (/api/v1/*) & structured 404s under /api/*.
    const apiResponse = handleRestApi(request, url);
    if (apiResponse) {
      return apiResponse;
    }
    if (path.startsWith('/api/')) {
      return problemResponse(
        404,
        'api_route_not_found',
        'API Route Not Found',
        `Unknown API route '${path}'.`,
        'Check /openapi.json for REST endpoints or use POST /api/mcp for MCP JSON-RPC.',
        path,
      );
    }

    // 6. Explicit discovery & schema asset MIME types.
    if (
      path === '/.well-known/mcp-registry-auth' ||
      path === '/.well-known/mcptry-verify.txt' ||
      path === '/e2031defa47ae7eb25642986c3c555dc.txt'
    ) {
      const asset = await env.ASSETS.fetch(new Request(new URL(path, url.origin), request));
      return cloneWithHeaders(asset, {
        'Content-Type': 'text/plain; charset=utf-8',
        'Access-Control-Allow-Origin': '*',
        'Cache-Control': 'public, max-age=300',
        'X-Content-Type-Options': 'nosniff',
      });
    }

    if (path === '/.well-known/api-catalog') {
      const asset = await env.ASSETS.fetch(new Request(new URL(path, url.origin), request));
      return cloneWithHeaders(asset, {
        'Content-Type': 'application/linkset+json; profile="https://www.rfc-editor.org/info/rfc9727"',
        'Access-Control-Allow-Origin': '*',
        'Cache-Control': 'public, max-age=300',
      });
    }

    if (JSON_ASSET_PATHS.has(path)) {
      const asset = await env.ASSETS.fetch(new Request(new URL(path, url.origin), request));
      return cloneWithHeaders(asset, {
        'Content-Type': 'application/json; charset=utf-8',
        'Access-Control-Allow-Origin': '*',
        'Cache-Control': 'public, max-age=300',
      });
    }

    if (path === '/feeds/schema.jsonl') {
      const asset = await env.ASSETS.fetch(new Request(new URL(path, url.origin), request));
      return cloneWithHeaders(asset, {
        'Content-Type': 'application/x-ndjson; charset=utf-8',
        'Access-Control-Allow-Origin': '*',
        'Cache-Control': 'public, max-age=300',
      });
    }

    if (MARKDOWN_ASSET_PATHS.has(path) || path.endsWith('.md')) {
      const asset = await env.ASSETS.fetch(new Request(new URL(path, url.origin), request));
      if (asset.status === 404) {
        return new Response(buildMarkdown404(url.pathname), {
          status: 404,
          headers: {
            'Content-Type': 'text/markdown; charset=utf-8',
            Vary: 'Accept',
            Link: buildLinkHeader('/index.md'),
            'Access-Control-Allow-Origin': '*',
          },
        });
      }
      const mdTarget = path.endsWith('.md') ? path : '/index.md';
      return cloneWithHeaders(asset, {
        'Content-Type': 'text/markdown; charset=utf-8',
        Vary: 'Accept',
        Link: buildLinkHeader(mdTarget),
        'Access-Control-Allow-Origin': '*',
        'X-Content-Type-Options': 'nosniff',
      });
    }

    // 7. Page content negotiation (Accept: text/markdown OR AI-user UAs accepting */*) & 404 handling.
    const mdTwin = PAGE_TO_MARKDOWN[path];
    const preferMd = wantsMarkdown(request);

    if (mdTwin && preferMd) {
      const mdUrl = new URL(mdTwin, url.origin);
      const mdRes = await env.ASSETS.fetch(new Request(mdUrl, { method: request.method === 'HEAD' ? 'HEAD' : 'GET' }));
      if (mdRes.ok) {
        return cloneWithHeaders(mdRes, {
          'Content-Type': 'text/markdown; charset=utf-8',
          Vary: 'Accept',
          Link: buildLinkHeader(mdTwin),
          'Access-Control-Allow-Origin': '*',
          'X-Content-Type-Options': 'nosniff',
        });
      }
    }

    const htmlRes = await env.ASSETS.fetch(request);

    if (htmlRes.status === 404) {
      if (preferMd) {
        return new Response(buildMarkdown404(url.pathname), {
          status: 404,
          headers: {
            'Content-Type': 'text/markdown; charset=utf-8',
            Vary: 'Accept',
            Link: buildLinkHeader('/index.md'),
            'Access-Control-Allow-Origin': '*',
          },
        });
      }
      return cloneWithHeaders(htmlRes, {
        Vary: 'Accept',
        Link: buildLinkHeader('/index.md'),
      });
    }

    return cloneWithHeaders(htmlRes, {
      Vary: 'Accept',
      Link: buildLinkHeader(mdTwin ?? '/index.md'),
    });
  },
};
