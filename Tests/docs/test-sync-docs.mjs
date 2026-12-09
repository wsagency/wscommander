#!/usr/bin/env node
// Regression tests for Scripts/sync-docs.mjs using an isolated temporary sandbox.

import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { cpSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '../..');
const SYNC_SCRIPT = 'Scripts/sync-docs.mjs';
const REQUIRED_PATHS = [
  SYNC_SCRIPT,
  'docs/guide',
  'Sources/WscommanderCore/HelpCatalog.swift',
  'marketing-web/src/data/generatedDocs.ts',
  'marketing-web/src/data/mcpTools.ts',
  'marketing-web/src/pages/docs.astro',
  'marketing-web/src/pages/docs/mcp-server.astro',
  'marketing-web/public/docs.md',
  'marketing-web/public/docs',
  'marketing-web/public/docs-search.json',
  'marketing-web/worker/data.ts',
];
const SEARCH_INDEX = 'marketing-web/public/docs-search.json';
const DIATAXIS_KINDS = ['tutorials', 'how-to', 'reference', 'explanation'];

function createSandbox() {
  const sandbox = mkdtempSync(join(tmpdir(), 'wscommander-sync-docs-'));
  for (const relPath of REQUIRED_PATHS) {
    const target = join(sandbox, relPath);
    mkdirSync(dirname(target), { recursive: true });
    cpSync(join(ROOT, relPath), target, { recursive: true });
  }
  return sandbox;
}

function runSync(sandbox, args = []) {
  return spawnSync(process.execPath, [join(sandbox, SYNC_SCRIPT), ...args], {
    cwd: sandbox,
    encoding: 'utf8',
  });
}

function readSandbox(sandbox, relPath) {
  return readFileSync(join(sandbox, relPath), 'utf8');
}

function writeSandbox(sandbox, relPath, content) {
  writeFileSync(join(sandbox, relPath), content, 'utf8');
}

function appendToGuide(sandbox, id, markdown) {
  const path = `docs/guide/${id}.md`;
  writeSandbox(sandbox, path, `${readSandbox(sandbox, path).trimEnd()}\n\n${markdown}\n`);
}

function replaceInSandbox(sandbox, relPath, pattern, replacement) {
  const original = readSandbox(sandbox, relPath);
  const replaced = original.replace(pattern, replacement);
  assert.notEqual(replaced, original, `${relPath}: fixture should contain ${pattern}`);
  writeSandbox(sandbox, relPath, replaced);
}

function regenerate(sandbox) {
  const writeResult = runSync(sandbox, []);
  assert.equal(writeResult.status, 0, writeResult.stderr);
  const recheck = runSync(sandbox, ['--check']);
  assert.equal(recheck.status, 0, recheck.stderr);
  return writeResult.stdout;
}

function expectFailure(sandbox, label, expectedText) {
  const result = runSync(sandbox, ['--check']);
  assert.equal(result.status, 1, `${label}: expected exit 1, got ${result.status}\n${result.stdout}\n${result.stderr}`);
  const combined = `${result.stdout}\n${result.stderr}`;
  assert.ok(
    combined.includes(expectedText),
    `${label}: expected output to include ${JSON.stringify(expectedText)}, got:\n${combined}`,
  );
}

let passed = 0;
function test(name, fn) {
  const sandbox = createSandbox();
  try {
    fn(sandbox);
    passed += 1;
    console.log(`PASS: ${name}`);
  } finally {
    rmSync(sandbox, { recursive: true, force: true });
  }
}

test('1. --check passes on clean copy', (sandbox) => {
  const result = runSync(sandbox, ['--check']);
  assert.equal(result.status, 0, result.stderr);
  assert.ok(result.stdout.includes('are in sync'));
});

test('2. Editing guide fails --check and regenerating fixes it', (sandbox) => {
  const path = 'docs/guide/getting-started.md';
  writeSandbox(
    sandbox,
    path,
    `${readSandbox(sandbox, path).trimEnd()}\n\n## Test Section\n\nTemporary verification paragraph.\n`,
  );
  expectFailure(sandbox, 'stale edit', 'out of sync');
  const writeResult = runSync(sandbox, []);
  assert.equal(writeResult.status, 0, writeResult.stderr);
  const recheck = runSync(sandbox, ['--check']);
  assert.equal(recheck.status, 0, recheck.stderr);
});

test('3. Frontmatter control character in double quotes is rejected', (sandbox) => {
  const path = 'docs/guide/getting-started.md';
  const original = readSandbox(sandbox, path);
  writeSandbox(sandbox, path, original.replace(/^title: .+$/m, 'title: "Getting\\nStarted"'));
  expectFailure(sandbox, 'control character', 'control characters');
});

test('4. Nested or indented triple backticks inside a code block are rejected', (sandbox) => {
  const path = 'docs/guide/viewer-editor.md';
  const updated = `${readSandbox(sandbox, path).trimEnd()}\n\n## Nested Fence Test\n\nBody text.\n\n\`\`\`sh\necho ok\n  \`\`\`\n\`\`\`\n`;
  writeSandbox(sandbox, path, updated);
  expectFailure(sandbox, 'nested fence', 'nested or indented triple backticks');
});

test('5. Code block before section body paragraph is rejected', (sandbox) => {
  const path = 'docs/guide/getting-started.md';
  const updated = `${readSandbox(sandbox, path).trimEnd()}\n\n## Early Code Test\n\n\`\`\`sh\necho first\n\`\`\`\n\nBody came too late.\n`;
  writeSandbox(sandbox, path, updated);
  expectFailure(sandbox, 'early code block', 'code block must come after the section body paragraph');
});

test('6. Empty bullet item is rejected', (sandbox) => {
  const path = 'docs/guide/getting-started.md';
  const updated = `${readSandbox(sandbox, path).trimEnd()}\n\n## Empty Bullet Test\n\nParagraph text.\n\n- Valid bullet\n-   \n`;
  writeSandbox(sandbox, path, updated);
  expectFailure(sandbox, 'empty bullet', 'bullet item cannot be empty');
});

test('7. Punctuation-only section heading producing empty anchor is rejected', (sandbox) => {
  const path = 'docs/guide/getting-started.md';
  const updated = `${readSandbox(sandbox, path).trimEnd()}\n\n## ???\n\nParagraph under punctuation heading.\n`;
  writeSandbox(sandbox, path, updated);
  expectFailure(sandbox, 'empty heading slug', 'empty URL anchor');
});

test('8. Two sections with the same heading in one topic are rejected', (sandbox) => {
  // Each topic is its own page (/docs/<slug>), so anchors only have to be unique within a topic.
  const firstHeading = /^## (.+)$/m.exec(readSandbox(sandbox, 'docs/guide/maintenance.md'))[1];
  appendToGuide(sandbox, 'maintenance', `## ${firstHeading}\n\nSection body.`);
  expectFailure(sandbox, 'duplicate heading in one topic', 'two sections share the same heading');
});

test('8b. The same section heading in two topics is accepted', (sandbox) => {
  appendToGuide(sandbox, 'maintenance', '## Anchor Check\n\nSection body.');
  appendToGuide(sandbox, 'troubleshooting', '## Anchor Check\n\nSection body.');
  regenerate(sandbox);
  const urls = JSON.parse(readSandbox(sandbox, SEARCH_INDEX)).entries.map((entry) => entry.url);
  assert.ok(urls.includes('/docs/maintenance#anchor-check') && urls.includes('/docs/troubleshooting#anchor-check'));
});

test('8c. A heading whose anchor the website layout reserves is rejected', (sandbox) => {
  appendToGuide(sandbox, 'maintenance', '## Main\n\nSection body.');
  expectFailure(sandbox, 'reserved anchor', 'which the website layout reserves');
  replaceInSandbox(sandbox, 'docs/guide/maintenance.md', '## Main', '## Docs Search');
  expectFailure(sandbox, 'reserved anchor prefix', 'produces the anchor "docs-search"');
});

test('8d. A slug that collides with another page under /docs is rejected', (sandbox) => {
  replaceInSandbox(sandbox, 'docs/guide/troubleshooting.md', /^slug: .+$/m, 'slug: mcp-server');
  expectFailure(sandbox, 'reserved slug', '`slug` "mcp-server" is reserved by another page under /docs');
});

test('9. Double-quoted worker slug collision is rejected', (sandbox) => {
  const workerPath = 'marketing-web/worker/data.ts';
  const worker = readSandbox(sandbox, workerPath);
  const replaced = worker.replace(/slug:\s*'[^']+'/, 'slug: "getting-started"');
  assert.notEqual(replaced, worker, 'fixture worker/data.ts should contain a slug property');
  writeSandbox(sandbox, workerPath, replaced);
  expectFailure(sandbox, 'double-quoted worker slug collision', 'collides with an article in marketing-web/worker/data.ts');
});

test('10. CRLF line endings in docs.md fail --check and normalize to LF on regenerate', (sandbox) => {
  const docsPath = 'marketing-web/public/docs.md';
  writeSandbox(sandbox, docsPath, readSandbox(sandbox, docsPath).replace(/\n/g, '\r\n'));
  expectFailure(sandbox, 'CRLF docs.md', 'out of sync');
  const writeResult = runSync(sandbox, []);
  assert.equal(writeResult.status, 0, writeResult.stderr);
  assert.ok(!readSandbox(sandbox, docsPath).includes('\r'), 'regenerated docs.md should have LF line endings only');
  const recheck = runSync(sandbox, ['--check']);
  assert.equal(recheck.status, 0, recheck.stderr);
});

test('11. diataxis frontmatter is required and validated', (sandbox) => {
  const path = 'docs/guide/getting-started.md';
  for (const fileName of readdirSync(join(sandbox, 'docs/guide'))) {
    const kind = /^diataxis: (.+)$/m.exec(readSandbox(sandbox, `docs/guide/${fileName}`))?.[1];
    assert.ok(DIATAXIS_KINDS.includes(kind), `${fileName}: diataxis is ${kind}`);
  }
  const original = readSandbox(sandbox, path);
  writeSandbox(sandbox, path, original.replace(/^diataxis: .+\n/m, ''));
  expectFailure(sandbox, 'missing diataxis', 'missing frontmatter key(s): diataxis');
  writeSandbox(sandbox, path, original.replace(/^diataxis: .+$/m, 'diataxis: guide'));
  expectFailure(sandbox, 'invalid diataxis', '`diataxis` must be one of: tutorials, how-to, reference, explanation');
  writeSandbox(sandbox, path, original.replace(/^diataxis: .+$/m, 'diataxis: reference'));
  expectFailure(sandbox, 'changed diataxis', 'out of sync');
  regenerate(sandbox);
  assert.ok(readSandbox(sandbox, 'marketing-web/public/docs/getting-started.md').includes('\ndiataxis: reference\n'));
  assert.ok(readSandbox(sandbox, 'Sources/WscommanderCore/HelpCatalog.swift').includes('id: .gettingStarted,\n            diataxis: .reference,'));
});

test('12. Callouts and inline marks are validated', (sandbox) => {
  const cases = [
    ['## Callout Test\n\nBody.\n\n> Note: plain quote', 'a callout is one line'],
    ['## Callout Test\n\nBody.\n\n> **Danger:** unknown kind', 'a callout is one line'],
    ['## Callout Test\n\n> **Note:** before the body\n\nBody.', 'callouts must come after the section body paragraph'],
    ['## Callout Test\n\nBody.\n\n> **Tip:** first\n\n- A bullet', 'bullets must come before the callouts'],
    ['## Callout Test\n\nBody.\n\n```sh\necho ok\n```\n\n> **Tip:** late', 'callouts must come before the code block'],
    ['## Bold Test\n\nOpen **Settings and stop.', 'unbalanced inline ** bold mark'],
    ['## Bold Test\n\nBody.\n\n> **Warning:** Do not **delete.', 'unbalanced inline ** bold mark'],
  ];
  const original = readSandbox(sandbox, 'docs/guide/maintenance.md');
  for (const [markdown, expected] of cases) {
    writeSandbox(sandbox, 'docs/guide/maintenance.md', original);
    appendToGuide(sandbox, 'maintenance', markdown);
    expectFailure(sandbox, markdown.split('\n').pop(), expected);
  }

  writeSandbox(sandbox, 'docs/guide/maintenance.md', original);
  appendToGuide(sandbox, 'maintenance', '## Marks <Test>\n\nOpen **Settings > A & B** and run `rm -rf "**"`.\n\n> **Warning:** This **cannot** be undone.');
  regenerate(sandbox);
  const swift = readSandbox(sandbox, 'Sources/WscommanderCore/HelpCatalog.swift');
  assert.ok(swift.includes('body: "Open Settings > A & B and run rm -rf \\"**\\"."'), 'Help text is plain, with code content kept verbatim');
  assert.ok(swift.includes('HelpCallout(kind: .warning, text: "This cannot be undone.")'));
  const ts = readSandbox(sandbox, 'marketing-web/src/data/generatedDocs.ts');
  assert.ok(ts.includes(String.raw`"bodyHtml": "Open <strong>Settings &gt; A &amp; B</strong> and run <code>rm -rf &quot;**&quot;</code>."`));
  assert.ok(ts.includes('"heading": "Marks <Test>"') && ts.includes('"anchor": "marks-test"'));
  const markdown = readSandbox(sandbox, 'marketing-web/public/docs/maintenance.md');
  assert.ok(markdown.includes('Open **Settings > A & B** and run `rm -rf "**"`.\n\n> **Warning:** This **cannot** be undone.\n'));
});

test('13. Every topic has an in-sync Markdown file with frontmatter, links, and balanced fences', (sandbox) => {
  const ids = readdirSync(join(sandbox, 'docs/guide')).map((name) => name.replace(/\.md$/, ''));
  assert.equal(ids.length, 10);
  for (const id of ids) {
    const markdown = readSandbox(sandbox, `marketing-web/public/docs/${id}.md`);
    const frontmatter = /^---\n([\s\S]*?)\n---\n/.exec(markdown);
    assert.ok(frontmatter, `${id}.md: starts with YAML frontmatter`);
    for (const key of ['title', 'description', 'canonical', 'diataxis']) {
      assert.match(frontmatter[1], new RegExp(`^${key}: \\S`, 'm'), `${id}.md: frontmatter has ${key}`);
    }
    assert.ok(frontmatter[1].includes(`canonical: https://wscommander.com/docs/${id}`));
    assert.equal(markdown.split('\n').filter((line) => line.startsWith('```')).length % 2, 0, `${id}.md: balanced code fences`);
    assert.ok(markdown.includes('[Full Docs](/docs.md)'));
    assert.ok(markdown.includes(`[Web page](/docs/${id})`));
    assert.ok(markdown.includes(`[Edit on GitHub](https://github.com/wsagency/wscommander/edit/main/docs/guide/${id}.md)`));
    assert.ok(!markdown.includes('\r'));
  }
  const docs = readSandbox(sandbox, 'marketing-web/public/docs.md');
  assert.ok(docs.includes('[Markdown](/docs/getting-started.md) · [Web page](/docs/getting-started)'));

  const path = 'marketing-web/public/docs/getting-started.md';
  writeSandbox(sandbox, path, readSandbox(sandbox, path).replace('# Getting Started', '# Hand Edited'));
  expectFailure(sandbox, 'hand-edited topic Markdown', `${path} is out of sync`);
  rmSync(join(sandbox, path));
  expectFailure(sandbox, 'deleted topic Markdown', 'the file does not exist');
  regenerate(sandbox);
});

test('14. Renaming a slug moves its Markdown file and leaves hand-written pages alone', (sandbox) => {
  replaceInSandbox(sandbox, 'docs/guide/getting-started.md', /^slug: .+$/m, 'slug: first-steps');
  const result = runSync(sandbox, ['--check']);
  assert.equal(result.status, 1);
  assert.ok(result.stderr.includes('marketing-web/public/docs/getting-started.md is generated but no longer matches a topic'));
  assert.ok(result.stderr.includes('marketing-web/public/docs/first-steps.md is out of sync'));
  assert.ok(existsSync(join(sandbox, 'marketing-web/public/docs/getting-started.md')), '--check must not delete files');
  const output = regenerate(sandbox);
  assert.ok(output.includes('removed marketing-web/public/docs/getting-started.md'));
  assert.ok(!existsSync(join(sandbox, 'marketing-web/public/docs/getting-started.md')));
  assert.ok(readSandbox(sandbox, 'marketing-web/public/docs/first-steps.md').includes('canonical: https://wscommander.com/docs/first-steps'));
  assert.ok(existsSync(join(sandbox, 'marketing-web/public/docs/mcp-server.md')));
  assert.ok(existsSync(join(sandbox, 'marketing-web/public/docs/llms.txt')));
  const ts = readSandbox(sandbox, 'marketing-web/src/data/generatedDocs.ts');
  assert.ok(ts.includes('"url": "https://wscommander.com/docs/first-steps"'));
  assert.ok(ts.includes('"markdownUrl": "https://wscommander.com/docs/first-steps.md"'));
});

test('15. docs-search.json is valid and covers guide sections, reference sections, and every MCP tool', (sandbox) => {
  const index = JSON.parse(readSandbox(sandbox, SEARCH_INDEX));
  assert.deepEqual(Object.keys(index.groups), DIATAXIS_KINDS);
  const urls = index.entries.map((entry) => entry.url);
  assert.equal(new Set(urls).size, urls.length, 'search index URLs are unique');
  for (const entry of index.entries) {
    assert.ok(typeof entry.page === 'string' && entry.page !== '', `${entry.url}: page`);
    assert.ok(typeof entry.text === 'string' && entry.text.trim() !== '', `${entry.url}: text`);
    assert.ok(DIATAXIS_KINDS.includes(entry.group), `${entry.url}: group`);
    assert.ok(['guide', 'reference', 'tool'].includes(entry.kind), `${entry.url}: kind`);
    assert.ok(entry.section === null || (typeof entry.section === 'string' && entry.section !== ''), `${entry.url}: section`);
    assert.ok(!/[\`]|\*\*/.test(`${entry.section ?? ''}${entry.kind === 'guide' ? entry.text : ''}`), `${entry.url}: plain text`);
  }

  for (const fileName of readdirSync(join(sandbox, 'docs/guide'))) {
    const source = readSandbox(sandbox, `docs/guide/${fileName}`);
    const slug = /^slug: (.+)$/m.exec(source)[1];
    const kind = /^diataxis: (.+)$/m.exec(source)[1];
    const topic = index.entries.find((entry) => entry.url === `/docs/${slug}`);
    assert.ok(topic && topic.section === null && topic.group === kind && topic.keywords.length > 0, `${slug}: topic entry`);
    const sections = index.entries.filter((entry) => entry.url.startsWith(`/docs/${slug}#`));
    assert.deepEqual(sections.map((entry) => entry.section), [...source.matchAll(/^## (.+)$/gm)].map((match) => match[1]), `${slug}: sections`);
    for (const section of sections) assert.match(section.url, /#[a-z0-9]+(-[a-z0-9]+)*$/);
  }

  for (const url of ['/docs#install', '/docs#cli', '/docs#rest-api', '/docs#errors', '/docs/mcp-server#setup', '/docs/mcp-server#security', '/docs/mcp-server#tools']) {
    const entry = index.entries.find((candidate) => candidate.url === url);
    assert.ok(entry && entry.kind === 'reference' && entry.group === 'reference', `${url}: reference entry`);
  }

  // The tools come from MCP_TOOL_REFERENCE itself: same names, same order, same descriptions.
  const toolSource = readSandbox(sandbox, 'marketing-web/src/data/mcpTools.ts').split('export const TYPED_PATH_EXAMPLES')[0];
  const names = [...toolSource.matchAll(/^    name: '([^']+)',$/gm)].map((match) => match[1]);
  const tools = index.entries.filter((entry) => entry.kind === 'tool');
  assert.equal(names.length, 30);
  assert.deepEqual(tools.map((entry) => entry.section), names);
  assert.deepEqual(tools.map((entry) => entry.url), names.map((name) => `/docs/mcp-server#tool-${name}`));
  assert.ok(tools.every((entry) => entry.page === 'Local MCP Server (30 Tools)'));
  assert.ok(tools[0].text.includes('RPC method app.state') && tools[0].text.includes('Read-only'));

  writeSandbox(sandbox, SEARCH_INDEX, readSandbox(sandbox, SEARCH_INDEX).replace('"section":"get_state"', '"section":"get_status"'));
  expectFailure(sandbox, 'hand-edited search index', `${SEARCH_INDEX} is out of sync`);
  regenerate(sandbox);

  // A tool or reference change makes the index stale, like a guide change does.
  replaceInSandbox(sandbox, 'marketing-web/src/data/mcpTools.ts', "name: 'get_state'", "name: 'get_app_state'");
  expectFailure(sandbox, 'renamed MCP tool', `${SEARCH_INDEX} is out of sync`);
  regenerate(sandbox);
  assert.ok(readSandbox(sandbox, SEARCH_INDEX).includes('"/docs/mcp-server#tool-get_app_state"'));
  replaceInSandbox(sandbox, 'marketing-web/public/docs/mcp-server.md', /^## 2\. Security$/m, '## 2. Security Model');
  expectFailure(sandbox, 'edited reference section', `${SEARCH_INDEX} is out of sync`);
});

test('16. Search index sources that no longer line up are rejected', (sandbox) => {
  const cases = [
    ['marketing-web/src/pages/docs.astro', 'id="install"', 'id="installation"', 'no element with id="install"'],
    ['marketing-web/public/docs.md', /^## 3\. /m, '## Three. ', 'no `## 3. ` section'],
    ['marketing-web/src/pages/docs/mcp-server.astro', 'id={`tool-${tool.name}`}', '', 'tool rows need id='],
    ['marketing-web/src/data/mcpTools.ts', "name: 'list_directory'", "name: 'get_state'", 'could not read MCP_TOOL_REFERENCE'],
    ['marketing-web/src/data/mcpTools.ts', "group: 'read',", "group: 'admin',", 'could not read MCP_TOOL_REFERENCE'],
  ];
  for (const [path, pattern, replacement, expected] of cases) {
    const original = readSandbox(sandbox, path);
    replaceInSandbox(sandbox, path, pattern, replacement);
    expectFailure(sandbox, `${path} ${pattern}`, expected);
    writeSandbox(sandbox, path, original);
  }
  rmSync(join(sandbox, 'marketing-web/src/data/mcpTools.ts'));
  expectFailure(sandbox, 'missing mcpTools.ts', 'marketing-web/src/data/mcpTools.ts: missing');
});

test('17. Renaming a section that contextual help opens is rejected', (sandbox) => {
  replaceInSandbox(sandbox, 'docs/guide/search-utilities.md', /^## Find files$/m, '## Search for files');
  expectFailure(sandbox, 'renamed deep-linked section', 'no section with the anchor "find-files"; HELP_SECTION_LINKS.findFiles');
});

console.log(`test-sync-docs: ${passed} passed, 0 failed`);
