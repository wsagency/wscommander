#!/usr/bin/env node
// Regression tests for Scripts/sync-docs.mjs using an isolated temporary sandbox.

import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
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
  'marketing-web/public/docs.md',
  'marketing-web/worker/data.ts',
];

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

test('8. Cross-topic HTML anchor collision is rejected', (sandbox) => {
  const maintenancePath = 'docs/guide/maintenance.md';
  const troubleshootingPath = 'docs/guide/troubleshooting.md';
  writeSandbox(
    sandbox,
    maintenancePath,
    `${readSandbox(sandbox, maintenancePath).trimEnd()}\n\n## Anchor Check\n\nSection body.\n`,
  );
  writeSandbox(
    sandbox,
    troubleshootingPath,
    readSandbox(sandbox, troubleshootingPath).replace(/^slug: .+$/m, 'slug: maintenance-anchor-check'),
  );
  expectFailure(sandbox, 'cross-topic anchor collision', 'collides with maintenance.md');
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

console.log(`test-sync-docs: ${passed} passed, 0 failed`);
