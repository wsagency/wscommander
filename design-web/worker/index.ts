interface AssetsBinding {
  fetch(input: RequestInfo | URL, init?: RequestInit): Promise<Response>;
}

interface Env {
  ASSETS: AssetsBinding;
}

const LINK_HEADER =
  '</sitemap.xml>; rel="sitemap", </index.md>; rel="alternate"; type="text/markdown", </llms.txt>; rel="describedby"';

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

function markdown404(pathname: string): Response {
  const body = `---
title: 404 · Page Not Found — WS Commander Design System
description: The requested path was not found on design.wscommander.com.
canonical: https://design.wscommander.com/
last-updated: 2026-12-04
---

# 404 — Page Not Found

The requested URL \`${pathname}\` does not exist on \`https://design.wscommander.com\`.

- [Design System Markdown Overview](/index.md)
- [Design System llms.txt](/llms.txt)
- [Design Tokens CSS](/tokens.css)
- [XML Sitemap](/sitemap.xml)
- [Main WS Commander Docs](https://wscommander.com/docs)
`;
  return new Response(body, {
    status: 404,
    headers: {
      'Content-Type': 'text/markdown; charset=utf-8',
      Vary: 'Accept',
      Link: LINK_HEADER,
      'Access-Control-Allow-Origin': '*',
    },
  });
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);
    const path = normalizePath(url.pathname);

    if (
      path.startsWith('/_astro/') ||
      path.startsWith('/icons/') ||
      path.startsWith('/brand/') ||
      path === '/tokens.css' ||
      path === '/version.json' ||
      path === '/sitemap.xml' ||
      path === '/robots.txt'
    ) {
      return env.ASSETS.fetch(request);
    }

    if (path === '/llms.txt' || path.endsWith('.md')) {
      const asset = await env.ASSETS.fetch(new Request(new URL(path, url.origin), request));
      if (asset.status === 404) {
        return markdown404(url.pathname);
      }
      return cloneWithHeaders(asset, {
        'Content-Type': 'text/markdown; charset=utf-8',
        Vary: 'Accept',
        Link: LINK_HEADER,
        'Access-Control-Allow-Origin': '*',
      });
    }

    const preferMd = wantsMarkdown(request);
    if ((path === '/' || path === '/index.html') && preferMd) {
      const mdRes = await env.ASSETS.fetch(
        new Request(new URL('/index.md', url.origin), { method: request.method === 'HEAD' ? 'HEAD' : 'GET' }),
      );
      if (mdRes.ok) {
        return cloneWithHeaders(mdRes, {
          'Content-Type': 'text/markdown; charset=utf-8',
          Vary: 'Accept',
          Link: LINK_HEADER,
          'Access-Control-Allow-Origin': '*',
        });
      }
    }

    const asset = await env.ASSETS.fetch(request);
    if (asset.status === 404 && preferMd) {
      return markdown404(url.pathname);
    }

    return cloneWithHeaders(asset, {
      Vary: 'Accept',
      Link: LINK_HEADER,
    });
  },
};
