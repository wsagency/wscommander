#!/usr/bin/env node
// Single-source documentation pipeline for WS Commander.
//
// Source of truth:  docs/guide/*.md  (one file per in-app Help topic)
//
// Generated from it:
//   Sources/WscommanderCore/HelpCatalog.swift      the offline Help window in the app
//   marketing-web/src/data/generatedDocs.ts        wscommander.com/docs and the Worker dataset
//                                                  (/api/v1/docs, /api/mcp, /ask)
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
//   slug: getting-started          /api/v1/docs/{slug} and the #guide-<slug> anchor on /docs
//   helpTopicID: gettingStarted    Swift enum case; must be the camelCase form of `id`
//   order: 1                       position in the Help sidebar and on the website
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
//   ```bash
//   optional code block, at most one per section, after the bullets
//   ```
//
// Frontmatter values are plain one-line scalars; wrap a value in double quotes when it contains
// `: `, ` #`, or starts with a YAML indicator. Inline `code` spans are allowed in body and bullets.
//
// Node standard library only: this script must not gain npm dependencies.

import { readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..');
const GUIDE_DIR = 'docs/guide';
const SWIFT_PATH = 'Sources/WscommanderCore/HelpCatalog.swift';
const TS_PATH = 'marketing-web/src/data/generatedDocs.ts';
const DOCS_MD_PATH = 'marketing-web/public/docs.md';
const WORKER_DATA_PATH = 'marketing-web/worker/data.ts';

const DOCS_URL = 'https://wscommander.com/docs';
const DOCS_MARKDOWN_URL = 'https://wscommander.com/docs.md';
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

const FRONTMATTER = {
  id: 'string',
  slug: 'string',
  helpTopicID: 'string',
  order: 'integer',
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
    const needsQuotes =
      raw !== raw.trim() ||
      /^['[\]{}>|*&!%@`#,]/.test(raw) ||
      /^[-?:]( |$)/.test(raw) ||
      raw.includes(': ') ||
      raw.includes(' #') ||
      raw.endsWith(':') ||
      /^(true|false|null|yes|no|on|off|~)$/i.test(raw) ||
      !Number.isNaN(Number(raw));
    if (needsQuotes) fail(`wrap this value in double quotes: ${raw}`);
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
      section = { heading: heading[1], line: lineNumber, body: null, bullets: null, code: null, codeLanguage: null };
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

    if (section.body !== null) {
      fail(lineNumber, 'a section has exactly one body paragraph, then optional bullets, then an optional code block');
    }
    const paragraph = [];
    while (index < lines.length && lines[index].trim() !== '' && !/^(#|- |```)/.test(lines[index])) {
      paragraph.push(lines[index].trim());
      index += 1;
    }
    section.body = paragraph.join(' ');
  }

  if (sections.length === 0) fail(lines.length, 'the guide needs at least one `## ` section');
  for (const candidate of sections) {
    if (candidate.body === null) fail(candidate.line, `section "${candidate.heading}" has no body paragraph`);
    candidate.bullets ??= [];
    for (const text of [candidate.body, ...candidate.bullets]) {
      if ((text.split('`').length - 1) % 2 !== 0) {
        fail(candidate.line, `section "${candidate.heading}" has an unbalanced inline \` code span`);
      }
    }
  }
  return sections;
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

function sectionMarkdown(section) {
  const blocks = [`#### ${section.heading}`, section.body];
  if (section.bullets.length > 0) blocks.push(section.bullets.map((bullet) => `- ${bullet}`).join('\n'));
  if (section.code !== null) blocks.push(`\`\`\`${section.codeLanguage ?? ''}\n${section.code}\n\`\`\``);
  return blocks.join('\n\n');
}

function sectionPlainText(section) {
  const lines = [section.heading, section.body, ...section.bullets.map((bullet) => `- ${bullet}`)];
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

  const anchor = `guide-${data.slug}`;
  const sections = parseSections(lines, bodyStart, fail).map((section) => {
    const headingSlug = slugify(section.heading);
    if (headingSlug === '') fail(section.line, `heading "${section.heading}" produces an empty URL anchor`);
    return {
      heading: section.heading,
      anchor: `${anchor}-${headingSlug}`,
      body: section.body,
      bullets: section.bullets,
      code: section.code,
      codeLanguage: section.codeLanguage,
    };
  });
  const anchors = sections.map((section) => section.anchor);
  if (new Set(anchors).size !== anchors.length) fail(bodyStart, 'two sections share the same heading');

  return {
    id: data.id,
    slug: data.slug,
    helpTopicID: data.helpTopicID,
    order: data.order,
    category: data.category,
    title: data.title,
    subtitle: data.subtitle,
    symbolName: data.symbolName,
    keywords: data.keywords,
    summary: data.summary,
    anchor,
    url: `${DOCS_URL}#${anchor}`,
    markdownUrl: DOCS_MARKDOWN_URL,
    sections,
    plainText: sections.map(sectionPlainText).join('\n\n'),
    markdown: [`### ${data.title}`, data.subtitle, ...sections.map(sectionMarkdown)].join('\n\n'),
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

    const seenAnchors = new Map();
    for (const topic of topics) {
      for (const candidateAnchor of [topic.anchor, ...topic.sections.map((section) => section.anchor)]) {
        const other = seenAnchors.get(candidateAnchor);
        if (other) {
          errors.push(`${GUIDE_DIR}/${topic.id}.md:1: anchor "${candidateAnchor}" collides with ${other}.md`);
        } else {
          seenAnchors.set(candidateAnchor, topic.id);
        }
      }
    }

    const ids = new Set(topics.map((topic) => topic.id));
    for (const id of [DEFAULT_TOPIC, ...SETTINGS_TAB_TOPICS.map(([, topicID]) => topicID)]) {
      if (!ids.has(id)) {
        errors.push(`${GUIDE_DIR}/${id}.md: missing; Settings contextual help in Scripts/sync-docs.mjs maps to this HelpTopicID`);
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
  const fields = [`${indent}heading: ${swiftString(section.heading)}`, `${indent}body: ${swiftString(section.body)}`];
  if (section.bullets.length > 0) {
    const bullets = section.bullets.map((bullet) => `${indent}    ${swiftString(bullet)}`).join(',\n');
    fields.push(`${indent}bullets: [\n${bullets}\n${indent}]`);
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

  return String.raw`// ${GENERATED_NOTICE}

import Foundation

public enum HelpTopicID: String, CaseIterable, Codable, Hashable, Sendable {
${cases}
}

public struct HelpSection: Equatable, Sendable {
    public let heading: String
    public let body: String
    public let bullets: [String]
    public let codeSnippet: String?

    public init(
        heading: String,
        body: String,
        bullets: [String] = [],
        codeSnippet: String? = nil
    ) {
        self.heading = heading
        self.body = body
        self.bullets = bullets
        self.codeSnippet = codeSnippet
    }
}

public struct HelpTopic: Equatable, Identifiable, Sendable {
    public let id: HelpTopicID
    public let title: String
    public let subtitle: String
    public let symbolName: String
    public let keywords: [String]
    public let sections: [HelpSection]

    public init(
        id: HelpTopicID,
        title: String,
        subtitle: String,
        symbolName: String,
        keywords: [String],
        sections: [HelpSection]
    ) {
        self.id = id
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
    public let matchedSnippet: String?

    public init(topic: HelpTopic, score: Int, matchedSnippet: String?) {
        self.topic = topic
        self.score = score
        self.matchedSnippet = matchedSnippet
    }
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

    public static func search(query: String) -> [HelpSearchResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return topics.map { HelpSearchResult(topic: $0, score: 0, matchedSnippet: nil) }
        }
        let tokens = trimmed
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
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
                if let code = section.codeSnippet {
                    corpusParts.append(normalize(code))
                }
            }
            let fullCorpus = corpusParts.joined(separator: "\n")
            guard tokens.allSatisfy({ fullCorpus.contains($0) }) else { continue }

            var score = 0
            var snippet: String?
            for token in tokens {
                if titleNorm.contains(token) { score += 40 }
                if subtitleNorm.contains(token) { score += 20 }
                if keywordNorm.contains(token) { score += 15 }
                for section in topic.sections {
                    if normalize(section.heading).contains(token) {
                        score += 12
                        snippet = snippet ?? section.heading
                    } else if normalize(section.body).contains(token) {
                        score += 6
                        snippet = snippet ?? section.heading
                    } else if section.bullets.contains(where: { normalize($0).contains(token) }) {
                        score += 5
                        snippet = snippet ?? section.heading
                    } else if let code = section.codeSnippet, normalize(code).contains(token) {
                        score += 4
                        snippet = snippet ?? section.heading
                    }
                }
            }
            results.append(HelpSearchResult(topic: topic, score: score, matchedSnippet: snippet))
        }

        return results.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            let leftIndex = topics.firstIndex(where: { $0.id == lhs.topic.id }) ?? Int.max
            let rightIndex = topics.firstIndex(where: { $0.id == rhs.topic.id }) ?? Int.max
            return leftIndex < rightIndex
        }
    }

    private static func normalize(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }
}
`;
}

// ---------------------------------------------------------------------------------------------
// Generating marketing-web/src/data/generatedDocs.ts and the docs.md guide block
// ---------------------------------------------------------------------------------------------

function renderTypeScript(topics) {
  return `// ${GENERATED_NOTICE}
//
// User-guide topics shared by wscommander.com/docs (src/pages/docs.astro) and the Cloudflare
// Worker dataset (worker/data.ts: /api/v1/docs, /api/mcp, /ask). The same source generates the
// in-app Help catalog (${SWIFT_PATH}).

export interface GuideSection {
  heading: string;
  /** Element id of this section on ${DOCS_URL}. */
  anchor: string;
  body: string;
  bullets: string[];
  code: string | null;
  codeLanguage: string | null;
}

export interface GuideTopic {
  /** HelpTopicID raw value in the macOS app. */
  id: string;
  /** Slug for GET /api/v1/docs/{slug}. */
  slug: string;
  /** HelpTopicID Swift case name. */
  helpTopicID: string;
  order: number;
  category: string;
  title: string;
  subtitle: string;
  symbolName: string;
  keywords: string[];
  summary: string;
  /** Element id of this topic on ${DOCS_URL}. */
  anchor: string;
  url: string;
  markdownUrl: string;
  sections: GuideSection[];
  /** All sections as plain text, for search and excerpts. */
  plainText: string;
  /** The topic as a Markdown fragment (### title, #### sections). */
  markdown: string;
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

export const GUIDE_TOPICS: GuideTopic[] = ${JSON.stringify(topics, null, 2)};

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
    `The same ${topics.length} topics ship offline in the app's Help window (\`F1\` or \`⌘?\`), where the keyboard shortcuts topic also lists your live key bindings. Each topic is available as JSON from \`GET /api/v1/docs/{slug}\` with these slugs: ${slugs}.`,
    ...topics.map((topic) => topic.markdown),
  ].join('\n\n');
  return `${committed.slice(0, begin)}${GUIDE_BEGIN}\n${block}\n${GUIDE_END}${committed.slice(end + GUIDE_END.length)}`;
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
      [DOCS_MD_PATH, renderDocsMarkdown(topics)],
    ];
  } catch (error) {
    if (!(error instanceof GuideError)) throw error;
    console.error(`sync-docs: invalid guide source\n${error.message}`);
    return 1;
  }

  let stale = 0;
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
