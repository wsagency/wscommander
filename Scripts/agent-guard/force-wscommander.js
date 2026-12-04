#!/usr/bin/env node
'use strict';

// Claude Code PreToolUse hook that enforces WS Commander MCP for file operations.
// Installed via: wsc guard install claude-code

const fs = require('fs');

const BLOCKED_COMMANDS = new Set([
  'rm',
  'rmdir',
  'unlink',
  'srm',
  'shred',
  'trash',
  'mv',
  'cp',
  'ditto',
  'rsync',
  'scp',
  'sftp',
  'ftp',
  'ncftp',
  'lftp',
]);

const WRAPPER_COMMANDS = new Set([
  'sudo',
  'env',
  'command',
  'builtin',
  'exec',
  'nohup',
  'time',
]);

const SUDO_ARG_FLAGS = new Set(['-C', '-D', '-R', '-T', '-U', '-a', '-c', '-g', '-h', '-p', '-r', '-t', '-u']);
const ENV_ARG_FLAGS = new Set(['-u', '-C', '-S', '-P']);
const INLINE_DESTRUCTIVE_RE =
  /(?:\b(?:shutil\.rmtree|os\.remove|os\.unlink|os\.rmdir|unlinkSync|rmSync|rmdirSync|FileUtils\.rm_rf|FileUtils\.rm_r|File\.delete|unlink\s*\()|\.unlink\s*\()/;
const FIND_DESTRUCTIVE_RE = /(?:^|\s)(?:-delete|-exec(?:dir)?\s+(?:\/\S*\/)?(?:rm|mv|cp|unlink|rmdir)\b)/;
const XARGS_DESTRUCTIVE_RE = /(?:^|\s|\/)(?:rm|rmdir|unlink|mv|cp|ditto|rsync|scp)\b/;
const ENV_ASSIGN_RE = /^[A-Za-z_][A-Za-z0-9_]*=/;

function deny(ruleName) {
  const output = {
    hookSpecificOutput: {
      hookEventName: 'PreToolUse',
      permissionDecision: 'deny',
      permissionDecisionReason:
        `Blocked by WS Commander Guard (${ruleName}). Use WS Commander MCP tools ` +
        '(mcp__ws-commander__*: trash, delete, copy, move, rename, pack, extract) ' +
        'so protected paths, confirmation sheets, and audit logging are enforced.',
    },
  };
  process.stdout.write(JSON.stringify(output) + '\n');
  process.exit(0);
}

// Split shell input into execution segments at unquoted ;, &&, ||, |, newline, backticks, and $(.
// Quoted strings (like git commit -m "fix rm -rf" or grep "rm -rf" README.md) stay inside their segment.
function splitCommandSegments(input) {
  const segments = [];
  let current = '';
  let quote = null;
  let i = 0;

  const pushCurrent = () => {
    const trimmed = current.trim();
    if (trimmed) {
      segments.push(trimmed);
    }
    current = '';
  };

  while (i < input.length) {
    const ch = input[i];
    const next = i + 1 < input.length ? input[i + 1] : '';

    if (quote === "'") {
      current += ch;
      if (ch === "'") {
        quote = null;
      }
      i += 1;
      continue;
    }

    if (quote === '"') {
      if (ch === '\\' && i + 1 < input.length) {
        current += ch + next;
        i += 2;
        continue;
      }
      if (ch === '`') {
        pushCurrent();
        i += 1;
        continue;
      }
      if (ch === '$' && next === '(') {
        pushCurrent();
        i += 2;
        continue;
      }
      current += ch;
      if (ch === '"') {
        quote = null;
      }
      i += 1;
      continue;
    }

    // Outside quotes
    if (ch === '\\' && i + 1 < input.length) {
      current += ch + next;
      i += 2;
      continue;
    }
    if (ch === "'" || ch === '"') {
      quote = ch;
      current += ch;
      i += 1;
      continue;
    }
    if (ch === ';' || ch === '\n' || ch === '\r' || ch === '`') {
      pushCurrent();
      i += 1;
      continue;
    }
    if ((ch === '&' && next === '&') || (ch === '|' && next === '|')) {
      pushCurrent();
      i += 2;
      continue;
    }
    if (ch === '|' || ch === '&') {
      pushCurrent();
      i += 1;
      continue;
    }
    if (ch === '$' && next === '(') {
      pushCurrent();
      i += 2;
      continue;
    }

    current += ch;
    i += 1;
  }

  pushCurrent();
  return segments;
}

function tokenizeSegment(segment) {
  const tokens = [];
  let current = '';
  let quote = null;
  let hasToken = false;
  let i = 0;

  // Strip leading subshell parens such as `(rm -rf /tmp/x)` or remaining `)` from `$(...)`.
  let cleaned = segment.trim().replace(/^\(+/, '').trim();

  while (i < cleaned.length) {
    const ch = cleaned[i];
    if (quote === "'") {
      if (ch === "'") {
        quote = null;
      } else {
        current += ch;
      }
      hasToken = true;
      i += 1;
      continue;
    }
    if (quote === '"') {
      if (ch === '\\' && i + 1 < cleaned.length) {
        current += cleaned[i + 1];
        i += 2;
      } else if (ch === '"') {
        quote = null;
        i += 1;
      } else {
        current += ch;
        i += 1;
      }
      hasToken = true;
      continue;
    }
    if (/\s/.test(ch)) {
      if (hasToken) {
        tokens.push(current);
        current = '';
        hasToken = false;
      }
      i += 1;
      continue;
    }
    if (ch === "'" || ch === '"') {
      quote = ch;
      hasToken = true;
      i += 1;
      continue;
    }
    if (ch === '\\' && i + 1 < cleaned.length) {
      current += cleaned[i + 1];
      hasToken = true;
      i += 2;
      continue;
    }
    if (ch === ')' && !hasToken) {
      i += 1;
      continue;
    }
    current += ch;
    hasToken = true;
    i += 1;
  }

  if (hasToken) {
    if (current.endsWith(')') && !current.includes('(')) {
      current = current.replace(/\)+$/, '');
    }
    if (current) {
      tokens.push(current);
    }
  }
  return tokens;
}

function stripKnownPrefix(token) {
  return token.replace(/^(?:\/bin\/|\/usr\/bin\/|\/usr\/local\/bin\/|\/opt\/homebrew\/bin\/)/, '').replace(/^.*\//, '');
}

function inspectSegment(segment) {
  const tokens = tokenizeSegment(segment);
  if (tokens.length === 0) {
    return null;
  }

  let idx = 0;
  while (idx < tokens.length) {
    const tok = tokens[idx];
    if (ENV_ASSIGN_RE.test(tok)) {
      idx += 1;
      continue;
    }
    const base = stripKnownPrefix(tok);
    if (!WRAPPER_COMMANDS.has(base)) {
      break;
    }
    idx += 1;
    while (idx < tokens.length && tokens[idx].startsWith('-') && tokens[idx] !== '--') {
      const flag = tokens[idx];
      idx += 1;
      if ((base === 'sudo' && SUDO_ARG_FLAGS.has(flag)) || (base === 'env' && ENV_ARG_FLAGS.has(flag))) {
        if (idx < tokens.length) {
          idx += 1;
        }
      }
    }
    if (idx < tokens.length && tokens[idx] === '--') {
      idx += 1;
    }
  }

  if (idx >= tokens.length) {
    return null;
  }

  const rawExe = tokens[idx];
  const exe = stripKnownPrefix(rawExe);
  const restTokens = tokens.slice(idx + 1);
  const restJoined = restTokens.join(' ');

  if (exe === 'wsc' || exe === 'git') {
    return null;
  }

  if (BLOCKED_COMMANDS.has(exe)) {
    return `command '${exe}'`;
  }

  if (exe === 'find' && FIND_DESTRUCTIVE_RE.test(restJoined)) {
    return 'find destructive action';
  }

  if (exe === 'xargs' && XARGS_DESTRUCTIVE_RE.test(restJoined)) {
    return 'xargs file command';
  }

  if (/^python(?:\d+(?:\.\d+)*)?$/.test(exe) || exe === 'node' || exe === 'ruby' || exe === 'perl' || exe === 'osascript') {
    if (INLINE_DESTRUCTIVE_RE.test(segment)) {
      return `inline ${exe} filesystem removal`;
    }
  }

  return null;
}

function main() {
  let rawInput = '';
  try {
    rawInput = fs.readFileSync(0, 'utf8');
  } catch {
    process.exit(0);
  }
  if (!rawInput || !rawInput.trim()) {
    process.exit(0);
  }

  let payload;
  try {
    payload = JSON.parse(rawInput);
  } catch {
    process.exit(0);
  }

  if (!payload || typeof payload.tool_name !== 'string' || payload.tool_name.toLowerCase() !== 'bash') {
    process.exit(0);
  }

  const command = payload.tool_input && payload.tool_input.command;
  if (typeof command !== 'string' || !command.trim()) {
    process.exit(0);
  }

  const segments = splitCommandSegments(command);
  for (const segment of segments) {
    const matched = inspectSegment(segment);
    if (matched) {
      deny(matched);
    }
  }

  process.exit(0);
}

main();
