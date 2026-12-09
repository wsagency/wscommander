#!/usr/bin/env node
// Single-source documentation pipeline for WS Commander.
//
// Source of truth:  docs/guide/*.md  (one file per in-app Help topic)
//
// Generated from it:
//   Sources/WscommanderCore/HelpCatalog.swift      the offline Help window in the app
//   marketing-web/src/data/generatedDocs.ts        wscommander.com/docs/<slug> and the Worker dataset
//                                                  (/api/v1/docs, /api/mcp, /ask)
//   marketing-web/public/docs/<slug>.md            one Markdown twin per topic
//   marketing-web/public/docs-search.json          the search index of the docs portal: guide topics
//                                                  and sections, the hand-written reference sections
//                                                  of docs.md and docs/mcp-server.md, and every tool
//                                                  in marketing-web/src/data/mcpTools.ts
//   marketing-web/public/docs.md                   only the block between the GENERATED markers
//
// Usage:
//   node Scripts/sync-docs.mjs           rewrite the generated outputs
//   node Scripts/sync-docs.mjs --check   change nothing; exit 1 if a committed output is stale
//
// Guide file format (docs/guide/<id>.md), parsed strictly so the output is deterministic:
//
//   ---
//   id: getting-started            HelpTopicID raw value; also the file name
//   slug: getting-started          /docs/{slug}, /docs/{slug}.md, and /api/v1/docs/{slug}
//   helpTopicID: gettingStarted    Swift enum case; must be the camelCase form of `id`
//   order: 1                       position in the Help sidebar and on the website
//   diataxis: tutorials            tutorials | how-to | reference | explanation (docs/STYLE_GUIDE.md)
//   category: Basics
//   title: ...
//   subtitle: ...
//   symbolName: sparkles           SF Symbol shown in the Help sidebar
//   keywords:                      search terms, one per line
//     - welcome
//   summary: ...                   one sentence for search results
//   ---
//
//   ## Section heading
//
//   Exactly one body paragraph.
//
//   - Optional bullets, one line each.
//
//   > **Note:** Optional callouts (Note, Tip, or Warning), one line each, after the bullets.
//
//   ```bash
//   optional code block, at most one per section, last
//   ```
//
// Frontmatter values are plain one-line scalars; wrap a value in double quotes when it contains
// `: `, ` #`, or starts with a YAML indicator. Body, bullets, and callouts allow two inline marks:
// `code` spans and **bold** UI labels. The website renders them; the Help window shows plain text.
// A section heading becomes its URL anchor: /docs/{slug}#{heading-in-kebab-case}.
//
// Node standard library only: this script must not gain npm dependencies.

import { readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { runInNewContext } from 'node:vm';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..');
const GUIDE_DIR = 'docs/guide';
const SWIFT_PATH = 'Sources/WscommanderCore/HelpCatalog.swift';
const TS_PATH = 'marketing-web/src/data/generatedDocs.ts';
const DOCS_MD_PATH = 'marketing-web/public/docs.md';
const TOPIC_MD_DIR = 'marketing-web/public/docs';
const SEARCH_INDEX_PATH = 'marketing-web/public/docs-search.json';
const WORKER_DATA_PATH = 'marketing-web/worker/data.ts';
const MCP_TOOLS_PATH = 'marketing-web/src/data/mcpTools.ts';
const MCP_SERVER_MD_PATH = 'marketing-web/public/docs/mcp-server.md';

const DOCS_URL = 'https://wscommander.com/docs';
const EDIT_URL = 'https://github.com/wsagency/wscommander/edit/main';
const SYNC_COMMAND = 'node Scripts/sync-docs.mjs';
const GENERATED_NOTICE = `GENERATED FILE — DO NOT EDIT DIRECTLY. Edit ${GUIDE_DIR}/*.md and run ${SYNC_COMMAND}`;
const GUIDE_BEGIN = `<!-- BEGIN GENERATED USER GUIDE: edit ${GUIDE_DIR}/*.md and run ${SYNC_COMMAND} -->`;
const GUIDE_END = '<!-- END GENERATED USER GUIDE -->';

// Settings tab IDs (SettingsWindowController) and the Help topic each tab's "?" button opens.
const SETTINGS_TAB_TOPICS = [
  [['general', 'advanced'], 'getting-started'],
  [['panels', 'theme'], 'navigation-selection'],
  [['operations'], 'transfers-queue'],
  [['viewer-editor-terminal'], 'viewer-editor'],
  [['keyboard'], 'keyboard-shortcuts'],
  [['remote'], 'archives-network'],
  [['automation'], 'automation-mcp'],
];
const DEFAULT_TOPIC = 'getting-started';

// Sections that a contextual "?" button opens directly: [Swift name, topic id, section anchor].
const HELP_SECTION_LINKS = [
  ['findFiles', 'search-utilities', 'find-files'],
  ['batchRename', 'search-utilities', 'rename-many-files-at-once'],
];

// The four Diátaxis kinds (docs/STYLE_GUIDE.md), in sidebar order.
const DIATAXIS = [
  { id: 'tutorials', label: 'Tutorials', description: 'Learn WS Commander step by step, starting from the first launch.' },
  { id: 'how-to', label: 'How-To Guides', description: 'Finish a specific task: navigate, transfer, search, connect, and clean up.' },
  { id: 'reference', label: 'Reference', description: 'Look up shortcuts, CLI commands, REST endpoints, and MCP tools.' },
  { id: 'explanation', label: 'Explanation', description: 'Understand how WS Commander behaves and how to resolve problems.' },
];
const CALLOUT_KINDS = { Note: 'note', Tip: 'tip', Warning: 'warning' };

// Hand-written reference pages covered by the search index. Each section pairs an element id on
// the HTML page with the numbered `## N.` heading of the same section in the page's Markdown twin.
const REFERENCE_PAGES = [
  {
    url: '/docs',
    title: 'CLI, REST API & OpenAPI',
    markdownPath: DOCS_MD_PATH,
    pagePath: 'marketing-web/src/pages/docs.astro',
    sections: [['install', 1], ['cli', 2], ['rest-api', 3], ['errors', 4]],
  },
  {
    url: '/docs/mcp-server',
    title: 'Local MCP Server',
    markdownPath: MCP_SERVER_MD_PATH,
    pagePath: 'marketing-web/src/pages/docs/mcp-server.astro',
    sections: [['setup', 1], ['security', 2], ['typed-paths', 3], ['tools', 4]],
  },
];
const MCP_TOOLS_PAGE = REFERENCE_PAGES[1];
const MCP_TOOL_GROUPS = { read: 'Read-only', view: 'View-only', change: 'File change' };

// Routes under /docs that are not guide topics, and element ids the docs layout uses itself.
const RESERVED_SLUGS = ['mcp-server', 'llms'];
const RESERVED_ANCHORS = ['main', 'live-region', 'mobile-menu', 'footer-title'];
const RESERVED_ANCHOR_PREFIX = 'docs-';

const FRONTMATTER = {
  id: 'string',
  slug: 'string',
  helpTopicID: 'string',
  order: 'integer',
  diataxis: 'string',
  category: 'string',
  title: 'string',
  subtitle: 'string',
  symbolName: 'string',
  keywords: 'list',
  summary: 'string',
};

const KEBAB = /^[a-z][a-z0-9]*(-[a-z0-9]+)*$/;
const CONTROL_CHAR = /[\x00-\x1f\x7f]/;
const DIFF_LINES = 12;
const DIFF_WIDTH = 160;

class GuideError extends Error {}

// ---------------------------------------------------------------------------------------------
// Parsing docs/guide/*.md
// ---------------------------------------------------------------------------------------------

// True when a one-line YAML scalar must be double-quoted to keep its meaning as a string.
function needsQuotes(raw) {
  return (
    raw !== raw.trim() ||
    /^['"[\]{}>|*&!%@`#,]/.test(raw) ||
    /^[-?:]( |$)/.test(raw) ||
    raw.includes(': ') ||
    raw.includes(' #') ||
    raw.endsWith(':') ||
    /^(true|false|null|yes|no|on|off|~)$/i.test(raw) ||
    !Number.isNaN(Number(raw))
  );
}

function yamlScalar(value) {
  return needsQuotes(value) ? JSON.stringify(value) : value;
}

function parseScalar(raw, fail) {
  let value;
  if (raw.startsWith('"')) {
    try {
      const parsed = JSON.parse(raw);
      if (typeof parsed === 'string' && parsed.trim() !== '') value = parsed;
    } catch {
      // Reported below.
    }
    if (value === undefined) fail('invalid double-quoted value (use JSON-style escapes)');
  } else {
    if (needsQuotes(raw)) fail(`wrap this value in double quotes: ${raw}`);
    value = raw;
  }
  if (CONTROL_CHAR.test(value)) {
    fail('frontmatter values must be single-line without control characters');
  }
  return value;
}

function parseFrontmatter(lines, fail) {
  if (lines[0] !== '---') fail(1, 'the file must start with a `---` frontmatter line');
  const end = lines.indexOf('---', 1);
  if (end === -1) fail(1, 'the frontmatter has no closing `---` line');

  const data = {};
  let index = 1;
  while (index < end) {
    const lineNumber = index + 1;
    const match = /^([A-Za-z][A-Za-z0-9]*):(?: (.+))?$/.exec(lines[index]);
    if (!match) fail(lineNumber, 'expected `key: value`');
    const [, key, raw] = match;
    const kind = FRONTMATTER[key];
    if (!kind) fail(lineNumber, `unknown frontmatter key \`${key}\``);
    if (key in data) fail(lineNumber, `duplicate frontmatter key \`${key}\``);
    index += 1;

    if (kind === 'list') {
      if (raw !== undefined) fail(lineNumber, `\`${key}\` must be a block list with one \`  - item\` per line`);
      const items = [];
      let item;
      while (index < end && (item = /^  - (.+)$/.exec(lines[index]))) {
        const itemLine = index + 1;
        items.push(parseScalar(item[1], (message) => fail(itemLine, message)));
        index += 1;
      }
      if (items.length === 0) fail(lineNumber, `\`${key}\` needs at least one \`  - item\` line`);
      if (new Set(items).size !== items.length) fail(lineNumber, `\`${key}\` contains a duplicate entry`);
      data[key] = items;
    } else if (raw === undefined) {
      fail(lineNumber, `\`${key}\` has no value`);
    } else if (kind === 'integer') {
      if (!/^[1-9][0-9]*$/.test(raw)) fail(lineNumber, `\`${key}\` must be a positive integer`);
      data[key] = Number(raw);
    } else {
      data[key] = parseScalar(raw, (message) => fail(lineNumber, message));
    }
  }

  const missing = Object.keys(FRONTMATTER).filter((key) => !(key in data));
  if (missing.length > 0) fail(1, `missing frontmatter key(s): ${missing.join(', ')}`);
  return { data, bodyStart: end + 1 };
}

function parseSections(lines, bodyStart, fail) {
  const sections = [];
  let section = null;
  let index = bodyStart;

  while (index < lines.length) {
    const lineNumber = index + 1;
    const line = lines[index].trimEnd();
    if (line === '') {
      index += 1;
      continue;
    }
    if (/^\s/.test(line)) fail(lineNumber, 'indented content is not supported');

    const heading = /^## (\S.*)$/.exec(line);
    if (heading) {
      section = { heading: heading[1], line: lineNumber, body: null, bullets: null, callouts: [], code: null, codeLanguage: null };
      sections.push(section);
      index += 1;
      continue;
    }
    if (line.startsWith('#')) fail(lineNumber, 'only `## ` section headings are supported');
    if (!section) fail(lineNumber, 'content must come after a `## ` section heading');

    if (line.startsWith('```')) {
      if (section.body === null) fail(lineNumber, 'code block must come after the section body paragraph');
      if (section.code !== null) fail(lineNumber, 'a section can have only one code block');
      const language = line.slice(3);
      if (!/^[a-z0-9]*$/.test(language)) fail(lineNumber, 'invalid code fence language');
      const code = [];
      index += 1;
      while (index < lines.length && lines[index].trimEnd() !== '```') {
        if (lines[index].includes('```')) {
          fail(index + 1, 'nested or indented triple backticks are not allowed inside a code block');
        }
        code.push(lines[index].trimEnd());
        index += 1;
      }
      if (index >= lines.length) fail(lineNumber, 'unbalanced code fence: no closing ``` line');
      if (code.join('').trim() === '') fail(lineNumber, 'empty code block');
      section.code = code.join('\n');
      section.codeLanguage = language || null;
      index += 1;
      continue;
    }

    if (line.startsWith('- ')) {
      if (section.body === null) fail(lineNumber, 'bullets must come after the section body paragraph');
      if (section.bullets !== null) fail(lineNumber, 'a section can have only one bullet list');
      if (section.callouts.length > 0) fail(lineNumber, 'bullets must come before the callouts');
      if (section.code !== null) fail(lineNumber, 'bullets must come before the code block');
      section.bullets = [];
      while (index < lines.length && lines[index].startsWith('- ')) {
        const text = lines[index].slice(2).trim();
        if (text === '') fail(index + 1, 'bullet item cannot be empty');
        section.bullets.push(text);
        index += 1;
      }
      continue;
    }

    if (line.startsWith('>')) {
      if (section.body === null) fail(lineNumber, 'callouts must come after the section body paragraph');
      if (section.code !== null) fail(lineNumber, 'callouts must come before the code block');
      const callout = /^> \*\*(Note|Tip|Warning):\*\* (\S.*)$/.exec(line);
      if (!callout) {
        fail(lineNumber, 'a callout is one line: `> **Note:** text`, `> **Tip:** text`, or `> **Warning:** text`');
      }
      section.callouts.push({ kind: CALLOUT_KINDS[callout[1]], text: callout[2] });
      index += 1;
      continue;
    }

    if (section.body !== null) {
      fail(lineNumber, 'a section has exactly one body paragraph, then optional bullets, callouts, and a code block');
    }
    const paragraph = [];
    while (index < lines.length && lines[index].trim() !== '' && !/^(#|- |>|```)/.test(lines[index])) {
      paragraph.push(lines[index].trim());
      index += 1;
    }
    section.body = paragraph.join(' ');
  }

  if (sections.length === 0) fail(lines.length, 'the guide needs at least one `## ` section');
  for (const candidate of sections) {
    if (candidate.body === null) fail(candidate.line, `section "${candidate.heading}" has no body paragraph`);
    candidate.bullets ??= [];
    for (const text of [candidate.body, ...candidate.bullets, ...candidate.callouts.map((callout) => callout.text)]) {
      const codeSplit = text.split('`');
      if ((codeSplit.length - 1) % 2 !== 0) {
        fail(candidate.line, `section "${candidate.heading}" has an unbalanced inline \` code span`);
      }
      // Even-numbered parts are outside code spans; each must open and close its own **bold** marks.
      if (codeSplit.some((part, position) => position % 2 === 0 && (part.split('**').length - 1) % 2 !== 0)) {
        fail(candidate.line, `section "${candidate.heading}" has an unbalanced inline ** bold mark`);
      }
    }
  }
  return sections;
}

// Splits guide text into plain, `code`, and **bold** runs. parseSections has validated the marks.
function inlineParts(text) {
  return text.split('`').flatMap((codeOrText, codePosition) => {
    if (codePosition % 2 === 1) return [{ kind: 'code', value: codeOrText }];
    return codeOrText.split('**').map((value, boldPosition) => ({ kind: boldPosition % 2 === 1 ? 'bold' : 'text', value }));
  }).filter((part) => part.value !== '');
}

function plainText(text) {
  return inlineParts(text).map((part) => part.value).join('');
}

function escapeHtml(value) {
  return value.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
}

function inlineHtml(text) {
  return inlineParts(text)
    .map((part) => {
      const value = escapeHtml(part.value);
      if (part.kind === 'code') return `<code>${value}</code>`;
      return part.kind === 'bold' ? `<strong>${value}</strong>` : value;
    })
    .join('');
}

function slugify(text) {
  return text
    .normalize('NFKD')
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '');
}

function camelCase(id) {
  return id.replace(/-([a-z0-9])/g, (_, letter) => letter.toUpperCase());
}

const CALLOUT_LABELS = Object.fromEntries(Object.entries(CALLOUT_KINDS).map(([label, kind]) => [kind, label]));

// A section in the Markdown it was written in, under a heading of the given level.
function sectionMarkdown(section, level) {
  const blocks = [`${'#'.repeat(level)} ${section.heading}`, section.source.body];
  if (section.bullets.length > 0) blocks.push(section.source.bullets.map((bullet) => `- ${bullet}`).join('\n'));
  for (const callout of section.source.callouts) blocks.push(`> **${CALLOUT_LABELS[callout.kind]}:** ${callout.text}`);
  if (section.code !== null) blocks.push(`\`\`\`${section.codeLanguage ?? ''}\n${section.code}\n\`\`\``);
  return blocks.join('\n\n');
}

function sectionPlainText(section) {
  const lines = [
    section.heading,
    section.body,
    ...section.bullets.map((bullet) => `- ${bullet}`),
    ...section.callouts.map((callout) => `${CALLOUT_LABELS[callout.kind]}: ${callout.text}`),
  ];
  if (section.code !== null) lines.push(section.code);
  return lines.join('\n');
}

function parseGuideFile(fileName) {
  const path = `${GUIDE_DIR}/${fileName}`;
  const fail = (lineNumber, message) => {
    throw new GuideError(`${path}:${lineNumber}: ${message}`);
  };
  const lines = readFileSync(join(ROOT, path), 'utf8').replace(/\r\n/g, '\n').split('\n');
  const { data, bodyStart } = parseFrontmatter(lines, fail);

  if (!KEBAB.test(data.id)) fail(1, '`id` must be lowercase kebab-case');
  if (!KEBAB.test(data.slug)) fail(1, '`slug` must be lowercase kebab-case');
  if (fileName !== `${data.id}.md`) fail(1, `the file must be named ${data.id}.md to match its \`id\``);
  if (data.helpTopicID !== camelCase(data.id)) {
    fail(1, `\`helpTopicID\` must be the camelCase form of \`id\` (${camelCase(data.id)})`);
  }
  if (!/^[a-z0-9.]+$/.test(data.symbolName)) fail(1, '`symbolName` must be an SF Symbol name');
  if (!DIATAXIS.some((kind) => kind.id === data.diataxis)) {
    fail(1, `\`diataxis\` must be one of: ${DIATAXIS.map((kind) => kind.id).join(', ')}`);
  }
  if (RESERVED_SLUGS.includes(data.slug)) fail(1, `\`slug\` "${data.slug}" is reserved by another page under /docs`);

  // `source` keeps the text as written (with inline marks) for the Markdown outputs; the other
  // fields are plain text for the Help window and search, plus HTML for the website.
  const sections = parseSections(lines, bodyStart, fail).map((section) => {
    const anchor = slugify(section.heading);
    if (anchor === '') fail(section.line, `heading "${section.heading}" produces an empty URL anchor`);
    if (RESERVED_ANCHORS.includes(anchor) || anchor.startsWith(RESERVED_ANCHOR_PREFIX)) {
      fail(section.line, `heading "${section.heading}" produces the anchor "${anchor}", which the website layout reserves`);
    }
    return {
      heading: section.heading,
      anchor,
      body: plainText(section.body),
      bodyHtml: inlineHtml(section.body),
      bullets: section.bullets.map(plainText),
      bulletsHtml: section.bullets.map(inlineHtml),
      callouts: section.callouts.map((callout) => ({ kind: callout.kind, text: plainText(callout.text), html: inlineHtml(callout.text) })),
      code: section.code,
      codeLanguage: section.codeLanguage,
      source: { body: section.body, bullets: section.bullets, callouts: section.callouts },
    };
  });
  const anchors = sections.map((section) => section.anchor);
  if (new Set(anchors).size !== anchors.length) fail(bodyStart, 'two sections share the same heading');

  return {
    id: data.id,
    slug: data.slug,
    helpTopicID: data.helpTopicID,
    order: data.order,
    diataxis: data.diataxis,
    category: data.category,
    title: data.title,
    subtitle: data.subtitle,
    symbolName: data.symbolName,
    keywords: data.keywords,
    summary: data.summary,
    anchor: `guide-${data.slug}`,
    path: `/docs/${data.slug}`,
    url: `${DOCS_URL}/${data.slug}`,
    markdownUrl: `${DOCS_URL}/${data.slug}.md`,
    editUrl: `${EDIT_URL}/${path}`,
    sections,
    plainText: sections.map(sectionPlainText).join('\n\n'),
  };
}

function loadTopics() {
  const fileNames = readdirSync(join(ROOT, GUIDE_DIR))
    .filter((name) => name.endsWith('.md'))
    .sort();
  if (fileNames.length === 0) throw new GuideError(`${GUIDE_DIR}: no guide files found`);

  const errors = [];
  const topics = [];
  for (const fileName of fileNames) {
    try {
      topics.push(parseGuideFile(fileName));
    } catch (error) {
      if (!(error instanceof GuideError)) throw error;
      errors.push(error.message);
    }
  }

  if (errors.length === 0) {
    for (const field of ['id', 'slug', 'helpTopicID', 'order', 'title']) {
      const seen = new Map();
      for (const topic of topics) {
        const other = seen.get(topic[field]);
        if (other) {
          errors.push(`${GUIDE_DIR}/${topic.id}.md:1: \`${field}\` ${JSON.stringify(topic[field])} is already used by ${other}.md`);
        }
        seen.set(topic[field], topic.id);
      }
    }

    const byID = new Map(topics.map((topic) => [topic.id, topic]));
    for (const id of [DEFAULT_TOPIC, ...SETTINGS_TAB_TOPICS.map(([, topicID]) => topicID)]) {
      if (!byID.has(id)) {
        errors.push(`${GUIDE_DIR}/${id}.md: missing; Settings contextual help in Scripts/sync-docs.mjs maps to this HelpTopicID`);
      }
    }
    for (const [name, id, sectionAnchor] of HELP_SECTION_LINKS) {
      if (!byID.get(id)?.sections.some((section) => section.anchor === sectionAnchor)) {
        errors.push(`${GUIDE_DIR}/${id}.md: no section with the anchor "${sectionAnchor}"; HELP_SECTION_LINKS.${name} in Scripts/sync-docs.mjs opens it`);
      }
    }

    const workerSlugs = new Set(
      [...readFileSync(join(ROOT, WORKER_DATA_PATH), 'utf8').matchAll(/\bslug:\s*(['"`])([^'"`]+)\1/g)].map((match) => match[2]),
    );
    for (const topic of topics) {
      if (workerSlugs.has(topic.slug)) {
        errors.push(`${GUIDE_DIR}/${topic.id}.md:1: \`slug\` "${topic.slug}" collides with an article in ${WORKER_DATA_PATH}`);
      }
    }
  }

  if (errors.length > 0) throw new GuideError([...new Set(errors)].join('\n'));
  return topics.sort((left, right) => left.order - right.order);
}

// ---------------------------------------------------------------------------------------------
// Generating Sources/WscommanderCore/HelpCatalog.swift
// ---------------------------------------------------------------------------------------------

function swiftEscape(value) {
  return value
    .replace(/\\/g, '\\\\')
    .replace(/"/g, '\\"')
    .replace(/\n/g, '\\n')
    .replace(/\r/g, '\\r')
    .replace(/\t/g, '\\t');
}

function swiftString(value) {
  return `"${swiftEscape(value)}"`;
}

function wrapSwiftList(values, indent, width = 100) {
  const lines = [];
  let current = '';
  for (const [position, value] of values.entries()) {
    const token = swiftString(value) + (position < values.length - 1 ? ',' : '');
    if (current !== '' && indent.length + current.length + 1 + token.length > width) {
      lines.push(indent + current);
      current = token;
    } else {
      current = current === '' ? token : `${current} ${token}`;
    }
  }
  lines.push(indent + current);
  return lines.join('\n');
}

function swiftSection(section) {
  const indent = ' '.repeat(20);
  const fields = [
    `${indent}heading: ${swiftString(section.heading)}`,
    `${indent}anchor: ${swiftString(section.anchor)}`,
    `${indent}body: ${swiftString(section.body)}`,
  ];
  if (section.bullets.length > 0) {
    const bullets = section.bullets.map((bullet) => `${indent}    ${swiftString(bullet)}`).join(',\n');
    fields.push(`${indent}bullets: [\n${bullets}\n${indent}]`);
  }
  if (section.callouts.length > 0) {
    const callouts = section.callouts
      .map((callout) => `${indent}    HelpCallout(kind: .${callout.kind}, text: ${swiftString(callout.text)})`)
      .join(',\n');
    fields.push(`${indent}callouts: [\n${callouts}\n${indent}]`);
  }
  if (section.code !== null) {
    // Inside a multi-line literal only backslashes and a literal """ need escaping.
    const code = section.code
      .split('\n')
      .map((line) => (line === '' ? '' : indent + line.replace(/\\/g, '\\\\').replace(/"""/g, '\\"\\"\\"')))
      .join('\n');
    fields.push(`${indent}codeSnippet: """\n${code}\n${indent}"""`);
  }
  return `                HelpSection(\n${fields.join(',\n')}\n                )`;
}

function swiftTopic(topic) {
  return `        HelpTopic(
            id: .${topic.helpTopicID},
            diataxis: .${camelCase(topic.diataxis)},
            title: ${swiftString(topic.title)},
            subtitle: ${swiftString(topic.subtitle)},
            symbolName: ${swiftString(topic.symbolName)},
            keywords: [
${wrapSwiftList(topic.keywords, ' '.repeat(16))}
            ],
            sections: [
${topic.sections.map(swiftSection).join(',\n')}
            ]
        )`;
}

function renderSwift(topics) {
  const caseName = new Map(topics.map((topic) => [topic.id, topic.helpTopicID]));
  const cases = topics.map((topic) => `    case ${topic.helpTopicID} = ${swiftString(topic.id)}`).join('\n');
  const settingsCases = SETTINGS_TAB_TOPICS.map(
    ([tabs, id]) => `        case ${tabs.map(swiftString).join(', ')}: .${caseName.get(id)}`,
  ).join('\n');
  const diataxisCases = DIATAXIS.map((kind) => {
    const name = camelCase(kind.id);
    return `    case ${name}${name === kind.id ? '' : ` = ${swiftString(kind.id)}`}`;
  }).join('\n');
  const diataxisTitles = DIATAXIS.map((kind) => `        case .${camelCase(kind.id)}: ${swiftString(kind.label)}`).join('\n');
  const sectionLinks = HELP_SECTION_LINKS.map(
    ([name, id, sectionAnchor]) =>
      `    public static let ${name} = HelpSectionLink(topic: .${caseName.get(id)}, sectionAnchor: ${swiftString(sectionAnchor)})`,
  ).join('\n');

  return String.raw`// ${GENERATED_NOTICE}

import Foundation

public enum HelpTopicID: String, CaseIterable, Codable, Hashable, Sendable {
${cases}
}

/// The Diátaxis kind of a topic (docs/STYLE_GUIDE.md); it groups topics on wscommander.com/docs.
public enum HelpDiataxis: String, CaseIterable, Codable, Hashable, Sendable {
${diataxisCases}

    public var title: String {
        switch self {
${diataxisTitles}
        }
    }
}

public struct HelpCallout: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Hashable, Sendable {
        case note
        case tip
        case warning

        /// English, like the rest of the guide text.
        public var label: String {
            switch self {
            case .note: "Note"
            case .tip: "Tip"
            case .warning: "Warning"
            }
        }
    }

    public let kind: Kind
    public let text: String

    public init(kind: Kind, text: String) {
        self.kind = kind
        self.text = text
    }
}

public struct HelpSection: Equatable, Sendable {
    public let heading: String
    /// Unique within its topic; also the fragment of the section on ${DOCS_URL}/<slug>.
    public let anchor: String
    public let body: String
    public let bullets: [String]
    public let callouts: [HelpCallout]
    public let codeSnippet: String?

    public init(
        heading: String,
        anchor: String,
        body: String,
        bullets: [String] = [],
        callouts: [HelpCallout] = [],
        codeSnippet: String? = nil
    ) {
        self.heading = heading
        self.anchor = anchor
        self.body = body
        self.bullets = bullets
        self.callouts = callouts
        self.codeSnippet = codeSnippet
    }
}

public struct HelpTopic: Equatable, Identifiable, Sendable {
    public let id: HelpTopicID
    public let diataxis: HelpDiataxis
    public let title: String
    public let subtitle: String
    public let symbolName: String
    public let keywords: [String]
    public let sections: [HelpSection]

    public init(
        id: HelpTopicID,
        diataxis: HelpDiataxis,
        title: String,
        subtitle: String,
        symbolName: String,
        keywords: [String],
        sections: [HelpSection]
    ) {
        self.id = id
        self.diataxis = diataxis
        self.title = title
        self.subtitle = subtitle
        self.symbolName = symbolName
        self.keywords = keywords
        self.sections = sections
    }
}

public struct HelpSearchResult: Equatable, Sendable {
    public let topic: HelpTopic
    public let score: Int
    /// Heading of the section that matches the query best, if any section matches.
    public let matchedSnippet: String?
    /// Anchor of that section (HelpSection.anchor).
    public let matchedSectionAnchor: String?

    public init(topic: HelpTopic, score: Int, matchedSnippet: String?, matchedSectionAnchor: String? = nil) {
        self.topic = topic
        self.score = score
        self.matchedSnippet = matchedSnippet
        self.matchedSectionAnchor = matchedSectionAnchor
    }
}

/// One section of a topic, for contextual help that opens Help at a specific heading.
public struct HelpSectionLink: Equatable, Sendable {
    public let topic: HelpTopicID
    public let sectionAnchor: String

    public init(topic: HelpTopicID, sectionAnchor: String) {
        self.topic = topic
        self.sectionAnchor = sectionAnchor
    }

${sectionLinks}
}

public enum HelpLinks {
    public static let documentationURL = URL(string: "${DOCS_URL}")!
    public static let mcpGuideURL = URL(string: "https://wscommander.com/mcp")!
    public static let reportIssueURL = URL(string: "https://github.com/wsagency/wscommander/issues/new/choose")!
    public static let releasesURL = URL(string: "https://github.com/wsagency/wscommander/releases")!
}

public enum HelpCatalog {
    public static let topics: [HelpTopic] = [
${topics.map(swiftTopic).join(',\n')}
    ]

    public static func topic(for id: HelpTopicID) -> HelpTopic {
        topics.first { $0.id == id } ?? topics[0]
    }

    public static func topicForSettingsTab(_ tabID: String?) -> HelpTopicID {
        switch tabID {
${settingsCases}
        default: .${caseName.get(DEFAULT_TOPIC)}
        }
    }

    /// The case- and diacritic-folded words of a search query. Every word must match.
    public static func queryTokens(_ query: String) -> [String] {
        normalize(query).split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    /// Where the words of the query occur in the text, ignoring case and diacritics: sorted, with
    /// overlapping occurrences merged. Help search and match highlighting share this matcher.
    public static func matchRanges(in text: String, query: String) -> [NSRange] {
        let source = text as NSString
        var found: [NSRange] = []
        for token in Set(queryTokens(query)) {
            var remaining = NSRange(location: 0, length: source.length)
            while remaining.length > 0 {
                let match = source.range(of: token, options: [.caseInsensitive, .diacriticInsensitive], range: remaining)
                guard match.location != NSNotFound, match.length > 0 else { break }
                found.append(match)
                remaining = NSRange(location: NSMaxRange(match), length: source.length - NSMaxRange(match))
            }
        }
        found.sort { ($0.location, $1.length) < ($1.location, $0.length) }

        var merged: [NSRange] = []
        for range in found {
            if let last = merged.last, range.location < NSMaxRange(last) {
                merged[merged.count - 1] = NSUnionRange(last, range)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    public static func search(query: String) -> [HelpSearchResult] {
        let tokens = queryTokens(query)
        guard !tokens.isEmpty else {
            return topics.map { HelpSearchResult(topic: $0, score: 0, matchedSnippet: nil) }
        }

        var results: [HelpSearchResult] = []
        for topic in topics {
            let titleNorm = normalize(topic.title)
            let subtitleNorm = normalize(topic.subtitle)
            let keywordNorm = topic.keywords.map(normalize).joined(separator: " ")

            var corpusParts = [titleNorm, subtitleNorm, keywordNorm]
            for section in topic.sections {
                corpusParts.append(normalize(section.heading))
                corpusParts.append(normalize(section.body))
                corpusParts.append(section.bullets.map(normalize).joined(separator: " "))
                corpusParts.append(section.callouts.map { normalize($0.text) }.joined(separator: " "))
                if let code = section.codeSnippet {
                    corpusParts.append(normalize(code))
                }
            }
            let fullCorpus = corpusParts.joined(separator: "\n")
            guard tokens.allSatisfy({ fullCorpus.contains($0) }) else { continue }

            var score = 0
            var sectionScores = [Int](repeating: 0, count: topic.sections.count)
            for token in tokens {
                if titleNorm.contains(token) { score += 40 }
                if subtitleNorm.contains(token) { score += 20 }
                if keywordNorm.contains(token) { score += 15 }
                for (index, section) in topic.sections.enumerated() {
                    if normalize(section.heading).contains(token) {
                        sectionScores[index] += 12
                    } else if normalize(section.body).contains(token) {
                        sectionScores[index] += 6
                    } else if section.bullets.contains(where: { normalize($0).contains(token) })
                        || section.callouts.contains(where: { normalize($0.text).contains(token) }) {
                        sectionScores[index] += 5
                    } else if let code = section.codeSnippet, normalize(code).contains(token) {
                        sectionScores[index] += 4
                    }
                }
            }
            score += sectionScores.reduce(0, +)
            // The best-matching section; the earliest one wins a tie.
            var best: Int?
            for (index, sectionScore) in sectionScores.enumerated() where sectionScore > (best.map { sectionScores[$0] } ?? 0) {
                best = index
            }
            let matched = best.map { topic.sections[$0] }
            results.append(HelpSearchResult(
                topic: topic,
                score: score,
                matchedSnippet: matched?.heading,
                matchedSectionAnchor: matched?.anchor
            ))
        }

        return results.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            let leftIndex = topics.firstIndex(where: { $0.id == lhs.topic.id }) ?? Int.max
            let rightIndex = topics.firstIndex(where: { $0.id == rhs.topic.id }) ?? Int.max
            return leftIndex < rightIndex
        }
    }

    private static func normalize(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
`;
}

// ---------------------------------------------------------------------------------------------
// Generating marketing-web/src/data/generatedDocs.ts
// ---------------------------------------------------------------------------------------------

function renderTypeScript(topics) {
  const data = topics.map((topic) => ({
    ...topic,
    sections: topic.sections.map(({ source, ...section }) => section),
  }));
  return `// ${GENERATED_NOTICE}
//
// User-guide topics shared by wscommander.com/docs (src/layouts/DocsLayout.astro and
// src/pages/docs/[slug].astro) and the Cloudflare Worker (worker/data.ts: /api/v1/docs, /api/mcp,
// /ask; worker/index.ts: Markdown content negotiation). The same source generates the in-app Help
// catalog (${SWIFT_PATH}).

export type DiataxisKind = ${DIATAXIS.map((kind) => `'${kind.id}'`).join(' | ')};

export interface DiataxisMeta {
  id: DiataxisKind;
  /** Sidebar group title. */
  label: string;
  description: string;
}

export interface GuideCallout {
  kind: ${Object.values(CALLOUT_KINDS).map((kind) => `'${kind}'`).join(' | ')};
  text: string;
  html: string;
}

/** Text fields are plain text; the \`*Html\` twins are escaped HTML with <code> and <strong> marks. */
export interface GuideSection {
  heading: string;
  /** Element id of this section on its topic page: /docs/{slug}#{anchor}. */
  anchor: string;
  body: string;
  bodyHtml: string;
  bullets: string[];
  bulletsHtml: string[];
  callouts: GuideCallout[];
  code: string | null;
  codeLanguage: string | null;
}

export interface GuideTopic {
  /** HelpTopicID raw value in the macOS app. */
  id: string;
  /** Slug for /docs/{slug}, /docs/{slug}.md, and GET /api/v1/docs/{slug}. */
  slug: string;
  /** HelpTopicID Swift case name. */
  helpTopicID: string;
  order: number;
  diataxis: DiataxisKind;
  category: string;
  title: string;
  subtitle: string;
  symbolName: string;
  keywords: string[];
  summary: string;
  /** Element id of this topic's card on ${DOCS_URL}. */
  anchor: string;
  /** Site-relative path of the topic page. */
  path: string;
  url: string;
  markdownUrl: string;
  /** GitHub edit page of the topic's source file. */
  editUrl: string;
  sections: GuideSection[];
  /** All sections as plain text, for search and excerpts. */
  plainText: string;
}

export interface GuideDocArticle {
  slug: string;
  title: string;
  url: string;
  markdownUrl: string;
  summary: string;
  tags: string[];
  body: string;
}

export const DIATAXIS_META: DiataxisMeta[] = ${JSON.stringify(DIATAXIS, null, 2)};

export const GUIDE_TOPICS: GuideTopic[] = ${JSON.stringify(data, null, 2)};

/** GUIDE_TOPICS in the article shape served by the Worker (see DOC_ARTICLES in worker/data.ts). */
export const GUIDE_DOC_ARTICLES: GuideDocArticle[] = GUIDE_TOPICS.map((topic) => ({
  slug: topic.slug,
  title: topic.title,
  url: topic.url,
  markdownUrl: topic.markdownUrl,
  summary: topic.summary,
  tags: topic.keywords,
  body: topic.plainText,
}));
`;
}

// ---------------------------------------------------------------------------------------------
// Generating the Markdown outputs: public/docs/<slug>.md and the guide block of public/docs.md
// ---------------------------------------------------------------------------------------------

function diataxisLabel(topic) {
  return DIATAXIS.find((kind) => kind.id === topic.diataxis).label;
}

function topicLinks(topic) {
  return `[Web page](${topic.path}) · [Edit on GitHub](${topic.editUrl})`;
}

function renderTopicMarkdown(topic, topics) {
  const position = topics.indexOf(topic);
  const neighbours = [
    ['Previous', topics[position - 1]],
    ['Next', topics[position + 1]],
  ]
    .filter(([, neighbour]) => neighbour !== undefined)
    .map(([label, neighbour]) => `${label}: [${neighbour.title}](${neighbour.path}.md)`);
  return [
    [
      '---',
      `title: ${yamlScalar(`${topic.title} — WS Commander Docs`)}`,
      `description: ${yamlScalar(topic.summary)}`,
      `canonical: ${topic.url}`,
      `diataxis: ${topic.diataxis}`,
      '---',
    ].join('\n'),
    `<!-- ${GENERATED_NOTICE} -->`,
    `# ${topic.title}`,
    topic.subtitle,
    `${diataxisLabel(topic)} · [Full Docs](/docs.md) · ${topicLinks(topic)}`,
    ...topic.sections.map((section) => sectionMarkdown(section, 2)),
    '---',
    [...neighbours, '[All topics](/docs/llms.txt)'].join(' · '),
  ].join('\n\n') + '\n';
}

function renderDocsMarkdown(topics) {
  const committed = readFileSync(join(ROOT, DOCS_MD_PATH), 'utf8').replace(/\r\n/g, '\n');
  const begin = committed.indexOf(GUIDE_BEGIN);
  const end = committed.indexOf(GUIDE_END);
  const single = begin !== -1 && end > begin && committed.indexOf(GUIDE_BEGIN, begin + 1) === -1 && committed.indexOf(GUIDE_END, end + 1) === -1;
  if (!single) {
    throw new GuideError(`${DOCS_MD_PATH}: expected exactly one generated block between these lines:\n  ${GUIDE_BEGIN}\n  ${GUIDE_END}`);
  }
  const slugs = topics.map((topic) => `\`${topic.slug}\``).join(', ');
  const block = [
    '## User Guide',
    `The same ${topics.length} topics ship offline in the app's Help window (\`F1\` or \`⌘?\`), where the keyboard shortcuts topic also lists your live key bindings. Each topic has its own page at \`/docs/{slug}\`, a Markdown twin at \`/docs/{slug}.md\`, and a JSON form at \`GET /api/v1/docs/{slug}\`, with these slugs: ${slugs}.`,
    ...topics.flatMap((topic) => [
      `### ${topic.title}`,
      topic.subtitle,
      `${diataxisLabel(topic)} · [Markdown](${topic.path}.md) · ${topicLinks(topic)}`,
      ...topic.sections.map((section) => sectionMarkdown(section, 4)),
    ]),
  ].join('\n\n');
  return `${committed.slice(0, begin)}${GUIDE_BEGIN}\n${block}\n${GUIDE_END}${committed.slice(end + GUIDE_END.length)}`;
}

// ---------------------------------------------------------------------------------------------
// Generating marketing-web/public/docs-search.json
// ---------------------------------------------------------------------------------------------

function readSource(path) {
  try {
    return readFileSync(join(ROOT, path), 'utf8').replace(/\r\n/g, '\n');
  } catch (error) {
    if (error.code === 'ENOENT') throw new GuideError(`${path}: missing; the docs search index is built from it`);
    throw error;
  }
}

// Markdown reduced to the words a reader searches for: marks, link targets, and fences removed.
function searchText(markdown) {
  return markdown
    .replace(/^```.*$/gm, '')
    .replace(/\[([^\]]*)\]\([^)]*\)/g, '$1')
    .replace(/`|\*\*/g, '')
    .replace(/\||-{3,}/g, ' ')
    .replace(/^\s*(?:[-#>]|\d+\.)\s+/gm, '')
    .replace(/\s+/g, ' ')
    .trim();
}

// The numbered `## N. Heading` sections of a hand-written Markdown page, by number.
function numberedSections(path) {
  const sections = new Map();
  for (const part of readSource(path).split(GUIDE_BEGIN)[0].split(/^(?=## )/m)) {
    const heading = /^## (\d+)\. (.+)\n/.exec(part);
    if (heading) sections.set(Number(heading[1]), { heading: searchText(heading[2]), text: searchText(part.slice(heading[0].length)) });
  }
  return sections;
}

// MCP_TOOL_REFERENCE is the one definition of the local MCP tools; its array literal is plain
// JavaScript, so it is evaluated here instead of being copied.
function loadMcpTools() {
  const source = readSource(MCP_TOOLS_PATH);
  const literal = /export const MCP_TOOL_REFERENCE: McpToolReferenceItem\[\] = (\[\n[\s\S]*?\n\]);/.exec(source);
  let tools;
  let parseError = '';
  try {
    tools = literal && runInNewContext(`(${literal[1]})`, Object.create(null), { timeout: 1000 });
  } catch (error) {
    parseError = error instanceof Error ? ` (${error.message})` : ` (${String(error)})`;
  }
  const fields = ['name', 'apiMethod', 'group', 'permissionSwitch', 'parameters', 'description'];
  const valid =
    Array.isArray(tools) &&
    tools.length > 0 &&
    tools.every((tool) => fields.every((field) => typeof tool?.[field] === 'string' && tool[field] !== '') && tool.group in MCP_TOOL_GROUPS) &&
    new Set(tools.map((tool) => tool.name)).size === tools.length;
  if (!valid) {
    throw new GuideError(`${MCP_TOOLS_PATH}: could not read MCP_TOOL_REFERENCE as an array of tools with unique names and the string fields ${fields.join(', ')}${parseError}`);
  }
  return tools;
}

function renderSearchIndex(topics) {
  const entries = [];
  for (const topic of topics) {
    const page = { page: topic.title, group: topic.diataxis, kind: 'guide' };
    entries.push({ url: topic.path, ...page, section: null, text: `${topic.subtitle} ${topic.summary}`, keywords: topic.keywords });
    for (const section of topic.sections) {
      const text = [section.body, ...section.bullets, ...section.callouts.map((callout) => callout.text), section.code ?? '']
        .join(' ')
        .replace(/\s+/g, ' ')
        .trim();
      entries.push({ url: `${topic.path}#${section.anchor}`, ...page, section: section.heading, text });
    }
  }

  const tools = loadMcpTools();
  for (const reference of REFERENCE_PAGES) {
    const pageSource = readSource(reference.pagePath);
    const sections = numberedSections(reference.markdownPath);
    const page = { page: reference === MCP_TOOLS_PAGE ? `${reference.title} (${tools.length} Tools)` : reference.title, group: 'reference', kind: 'reference' };
    for (const [anchor, number] of reference.sections) {
      const section = sections.get(number);
      if (!section) throw new GuideError(`${reference.markdownPath}: no \`## ${number}. \` section; the docs search index maps it to ${reference.url}#${anchor}`);
      if (!pageSource.includes(`id="${anchor}"`)) {
        throw new GuideError(`${reference.pagePath}: no element with id="${anchor}"; the docs search index links to ${reference.url}#${anchor}`);
      }
      entries.push({ url: `${reference.url}#${anchor}`, ...page, section: section.heading, text: section.text });
    }
  }

  // Each tool row on /docs/mcp-server carries the id `tool-<name>`.
  if (!readSource(MCP_TOOLS_PAGE.pagePath).includes('id={`tool-${tool.name}`}')) {
    throw new GuideError(`${MCP_TOOLS_PAGE.pagePath}: tool rows need id={\`tool-\${tool.name}\`}; the docs search index links to them`);
  }
  for (const tool of tools) {
    entries.push({
      url: `${MCP_TOOLS_PAGE.url}#tool-${tool.name}`,
      page: `${MCP_TOOLS_PAGE.title} (${tools.length} Tools)`,
      group: 'reference',
      kind: 'tool',
      section: tool.name,
      text: `${tool.description} RPC method ${tool.apiMethod}. ${MCP_TOOL_GROUPS[tool.group]}; requires ${tool.permissionSwitch}. Parameters: ${tool.parameters}.`,
    });
  }

  const groups = Object.fromEntries(DIATAXIS.map((kind) => [kind.id, kind.label]));
  // One entry per line keeps diffs of this file reviewable.
  return `{\n"generated": ${JSON.stringify(`Do not edit. Edit ${GUIDE_DIR}/*.md and run ${SYNC_COMMAND}`)},\n"groups": ${JSON.stringify(groups)},\n"entries": [\n${entries.map((entry) => JSON.stringify(entry)).join(',\n')}\n]\n}\n`;
}

// ---------------------------------------------------------------------------------------------
// Writing and checking
// ---------------------------------------------------------------------------------------------

function readCommitted(path) {
  try {
    return readFileSync(join(ROOT, path), 'utf8');
  } catch (error) {
    if (error.code === 'ENOENT') return null;
    throw error;
  }
}

// One line of a difference, cut to DIFF_WIDTH characters around the first column where it differs
// from `other` (the same line of the other text), so a change deep inside a long line stays visible.
function excerpt(line, other) {
  if (line.length <= DIFF_WIDTH) return line;
  let column = 0;
  if (other !== undefined) {
    while (column < line.length && line[column] === other[column]) column += 1;
  }
  const from = Math.max(0, Math.min(column - 40, line.length - DIFF_WIDTH));
  return `${from > 0 ? '...' : ''}${line.slice(from, from + DIFF_WIDTH)}${from + DIFF_WIDTH < line.length ? '...' : ''}`;
}

// The lines that differ between two texts. Common leading and trailing lines are dropped; when the
// remaining regions have the same length (an in-place edit) only the changed lines are listed.
function describeDifference(committed, generated) {
  const before = committed.split('\n');
  const after = generated.split('\n');
  let start = 0;
  while (start < before.length && start < after.length && before[start] === after[start]) start += 1;
  let beforeEnd = before.length;
  let afterEnd = after.length;
  while (beforeEnd > start && afterEnd > start && before[beforeEnd - 1] === after[afterEnd - 1]) {
    beforeEnd -= 1;
    afterEnd -= 1;
  }
  const removed = before.slice(start, beforeEnd);
  const added = after.slice(start, afterEnd);
  const inPlace = removed.length === added.length;

  const out = [`  (- committed, + generated from ${GUIDE_DIR}/*.md)`];
  for (const [prefix, lines, others] of [['-', removed, added], ['+', added, removed]]) {
    const shown = lines
      .map((line, offset) => ({ line, offset }))
      .filter(({ line, offset }) => !inPlace || line !== others[offset]);
    for (const { line, offset } of shown.slice(0, DIFF_LINES)) {
      out.push(`  ${prefix} line ${start + offset + 1}: ${excerpt(line, inPlace ? others[offset] : undefined)}`);
    }
    if (shown.length > DIFF_LINES) out.push(`  ${prefix} ... ${shown.length - DIFF_LINES} more line(s)`);
  }
  return out.join('\n');
}

function main() {
  const args = process.argv.slice(2);
  if (args.some((arg) => arg !== '--check')) {
    console.error(`usage: ${SYNC_COMMAND} [--check]`);
    return 2;
  }
  const check = args.includes('--check');

  let outputs;
  try {
    const topics = loadTopics();
    outputs = [
      [SWIFT_PATH, renderSwift(topics)],
      [TS_PATH, renderTypeScript(topics)],
      ...topics.map((topic) => [`${TOPIC_MD_DIR}/${topic.slug}.md`, renderTopicMarkdown(topic, topics)]),
      [SEARCH_INDEX_PATH, renderSearchIndex(topics)],
      [DOCS_MD_PATH, renderDocsMarkdown(topics)],
    ];
  } catch (error) {
    if (!(error instanceof GuideError)) throw error;
    console.error(`sync-docs: invalid guide source\n${error.message}`);
    return 1;
  }

  // A topic Markdown file whose topic was renamed or removed would stay published; drop it.
  const generatedComment = `<!-- ${GENERATED_NOTICE} -->`;
  const current = new Set(outputs.map(([path]) => path));
  const orphans = readdirSync(join(ROOT, TOPIC_MD_DIR))
    .filter((name) => name.endsWith('.md'))
    .map((name) => `${TOPIC_MD_DIR}/${name}`)
    .filter((path) => !current.has(path) && (readCommitted(path)?.includes(generatedComment) ?? false))
    .sort();

  let stale = orphans.length;
  for (const path of orphans) {
    if (check) {
      console.error(`sync-docs: ${path} is generated but no longer matches a topic in ${GUIDE_DIR}/*.md`);
    } else {
      rmSync(join(ROOT, path));
      console.log(`sync-docs: removed ${path}`);
    }
  }
  for (const [path, generated] of outputs) {
    const committed = readCommitted(path);
    if (committed === generated) continue;
    stale += 1;
    if (check) {
      console.error(`sync-docs: ${path} is out of sync with ${GUIDE_DIR}/*.md`);
      console.error(committed === null ? '  the file does not exist' : describeDifference(committed, generated));
    } else {
      writeFileSync(join(ROOT, path), generated);
      console.log(`sync-docs: wrote ${path}`);
    }
  }

  if (check && stale > 0) {
    console.error(`sync-docs: ${stale} generated file(s) out of sync. Edit ${GUIDE_DIR}/*.md (never the generated files), run \`${SYNC_COMMAND}\`, and commit the result.`);
    return 1;
  }
  console.log(`sync-docs: ${outputs.length} generated file(s) ${check || stale === 0 ? 'are in sync' : 'updated'} with ${GUIDE_DIR}/*.md`);
  return 0;
}

process.exitCode = main();
