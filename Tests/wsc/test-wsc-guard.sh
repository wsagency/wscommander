#!/bin/sh
# Checks `wsc guard` and Scripts/agent-guard/force-wscommander.js against isolated HOME
# fixtures and PreToolUse JSON payloads.
# Usage: Tests/wsc/test-wsc-guard.sh [path/to/wsc]

set -u

repo=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
wsc=${1:-$repo/Sources/wsc/wsc}
case $wsc in /*) ;; *) wsc=$PWD/$wsc ;; esac
root=$(mktemp -d /tmp/wsc-guard-test.XXXXXX) || exit 1
case $root in /tmp/wsc-guard-test.??????) ;; *) echo "unexpected scratch folder: $root" >&2; exit 1 ;; esac
root=$(CDPATH='' cd -- "$root" && pwd -P)
trap 'rm -rf "$root"' EXIT HUP INT TERM

failures=0
passes=0
fail() { failures=$((failures + 1)); printf 'FAIL: %s\n' "$1" >&2; }
pass() { passes=$((passes + 1)); }

[ -x "$wsc" ] && pass || fail "wsc is not executable: $wsc"

# 1. Help & subcommand routing
help=$("$wsc" --help 2>&1)
status=$?
if [ "$status" -eq 0 ] && printf '%s' "$help" | grep -q 'wsc guard'; then pass
else fail "wsc --help missing wsc guard (exit $status)"; fi

for harg in "" "-h" "--help" "help"; do
    if [ -n "$harg" ]; then
        ghelp=$("$wsc" guard "$harg" 2>&1)
    else
        ghelp=$("$wsc" guard 2>&1)
    fi
    gstatus=$?
    if [ "$gstatus" -eq 0 ] && printf '%s' "$ghelp" | grep -q 'Usage: wsc guard'; then pass
    else fail "wsc guard $harg failed (exit $gstatus)"; fi
done

for bad in "nope" "print" "print nope" "print claude-hook extra" "install" "install nope" "install claude-code --unknown" "install codex --dry-run --dry-run"; do
    # shellcheck disable=SC2086
    out=$("$wsc" guard $bad 2>&1 >/dev/null)
    st=$?
    if [ "$st" -eq 2 ] && [ -n "$out" ]; then pass
    else fail "expected exit 2 for 'wsc guard $bad', got $st"; fi
done

# 2. A directory named guard opens via `wsc ./guard`
mkdir -p "$root/bin" "$root/work/guard"
cat >"$root/bin/open" <<'EOF'
#!/bin/sh
printf 'opened:%s\n' "$@"
EOF
chmod 755 "$root/bin/open"

guard_open=$(cd "$root/work" && PATH="$root/bin:/usr/bin:/bin" "$wsc" ./guard 2>&1)
if [ "$?" -eq 0 ] && [ "$guard_open" = "opened:-b
opened:io.wsagency.Wscommander
opened:wscommander://open?path=$root/work/guard" ]; then
    pass
else
    fail "wsc ./guard failed: $guard_open"
fi

# 3. Byte-for-byte parity between `wsc guard print` and Scripts/agent-guard/*
check_parity() {
    target=$1
    file=$2
    out_file=$root/print-$target.out
    if "$wsc" guard print "$target" >"$out_file" 2>"$root/print-$target.err" && cmp -s "$out_file" "$file"; then
        pass
    else
        fail "parity mismatch for wsc guard print $target vs $file"
    fi
}

check_parity claude-hook "$repo/Scripts/agent-guard/force-wscommander.js"
check_parity claude-settings "$repo/Scripts/agent-guard/claude-settings.json"
check_parity codex "$repo/Scripts/agent-guard/codex-wscommander.rules"
check_parity prompt "$repo/Scripts/agent-guard/agent-policy-snippet.md"

if python3 -m json.tool "$repo/Scripts/agent-guard/claude-settings.json" >/dev/null 2>&1; then
    pass
else
    fail "claude-settings.json is invalid JSON"
fi

# 4. `wsc guard install claude-code --dry-run` creates no files
DRY_HOME=$root/home-dry-claude
mkdir -p "$DRY_HOME"
dry_out=$(HOME="$DRY_HOME" "$wsc" guard install claude-code --dry-run 2>&1)
if [ "$?" -eq 0 ] && [ ! -e "$DRY_HOME/.claude" ] && printf '%s' "$dry_out" | grep -q 'dry-run'; then
    pass
else
    fail "claude-code --dry-run wrote files or failed: $dry_out"
fi

# 5. `wsc guard install claude-code` preserves existing JSON, creates backup, and is idempotent
CLAUDE_HOME=$root/home-claude
mkdir -p "$CLAUDE_HOME/.claude"
cat >"$CLAUDE_HOME/.claude/settings.json" <<'EOF'
{
  "theme": "dark",
  "permissions": {
    "allow": [
      "Bash(git status)"
    ]
  }
}
EOF

if HOME="$CLAUDE_HOME" "$wsc" guard install claude-code >/dev/null 2>&1; then
    pass
else
    fail "first wsc guard install claude-code failed"
fi

if [ -x "$CLAUDE_HOME/.claude/hooks/force-wscommander.js" ] &&
   [ -f "$CLAUDE_HOME/.claude/settings.json.bak" ] &&
   cmp -s "$CLAUDE_HOME/.claude/hooks/force-wscommander.js" "$repo/Scripts/agent-guard/force-wscommander.js"; then
    pass
else
    fail "hook binary or backup missing after install claude-code"
fi

if HOME="$CLAUDE_HOME" "$wsc" guard install claude-code >/dev/null 2>&1; then
    pass
else
    fail "second (idempotent) wsc guard install claude-code failed"
fi

if python3 - "$CLAUDE_HOME/.claude/settings.json" <<'PY'
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as fh:
    data = json.load(fh)
assert data.get("theme") == "dark", data
assert data["permissions"]["allow"] == ["Bash(git status)"], data
deny = data["permissions"]["deny"]
assert "Bash(rm *)" in deny and len(deny) == len(set(deny)), deny
pre = data["hooks"]["PreToolUse"]
cmds = [h.get("command") for e in pre if e.get("matcher") == "Bash" for h in e.get("hooks", [])]
assert cmds.count("~/.claude/hooks/force-wscommander.js") == 1, pre
PY
then
    pass
else
    fail "merged ~/.claude/settings.json check failed"
fi

# 6. Malformed ~/.claude/settings.json refuses with exit 1 without overwriting
BAD_HOME=$root/home-bad-claude
mkdir -p "$BAD_HOME/.claude"
printf '{ invalid json\n' >"$BAD_HOME/.claude/settings.json"
bad_err=$(HOME="$BAD_HOME" "$wsc" guard install claude-code 2>&1 >/dev/null)
bad_st=$?
if [ "$bad_st" -eq 1 ] && [ "$(cat "$BAD_HOME/.claude/settings.json")" = "{ invalid json" ] && [ -n "$bad_err" ]; then
    pass
else
    fail "malformed settings.json was overwritten or did not exit 1 (exit=$bad_st)"
fi

# 7. `wsc guard install codex --dry-run` & live install
CODEX_DRY_HOME=$root/home-dry-codex
mkdir -p "$CODEX_DRY_HOME"
cdry_out=$(HOME="$CODEX_DRY_HOME" "$wsc" guard install codex --dry-run 2>&1)
if [ "$?" -eq 0 ] && [ ! -e "$CODEX_DRY_HOME/.codex" ] && printf '%s' "$cdry_out" | grep -q 'dry-run'; then
    pass
else
    fail "codex --dry-run wrote files or failed: $cdry_out"
fi

CODEX_HOME=$root/home-codex
mkdir -p "$CODEX_HOME/.codex/rules"
printf '# preserve me\n' >"$CODEX_HOME/.codex/rules/other.rules"
if HOME="$CODEX_HOME" "$wsc" guard install codex >/dev/null 2>&1 &&
   cmp -s "$CODEX_HOME/.codex/rules/wscommander.rules" "$repo/Scripts/agent-guard/codex-wscommander.rules" &&
   [ "$(cat "$CODEX_HOME/.codex/rules/other.rules")" = "# preserve me" ]; then
    pass
else
    fail "codex install failed or clobbered other.rules"
fi

# 8. Hook runtime tests against node
if node - "$CLAUDE_HOME/.claude/hooks/force-wscommander.js" <<'NODE'
const assert = require('assert');
const { execFileSync } = require('child_process');

const hookPath = process.argv[2];

function runHook(payload) {
  const input = typeof payload === 'string' ? payload : JSON.stringify(payload);
  return execFileSync(process.execPath, [hookPath], {
    input,
    encoding: 'utf8',
  });
}

function runBash(command) {
  return runHook({
    tool_name: 'Bash',
    tool_input: { command },
  });
}

const blocked = [
  'rm -rf /tmp/x',
  '/bin/rm foo',
  'sudo rm -f bar',
  'rmdir dir',
  'unlink file',
  'mv a b',
  'cp -R a b',
  'ditto a b',
  'rsync -av a b',
  'scp file host:/tmp',
  'sftp user@host',
  'ftp host',
  "find . -name '*.log' -delete",
  'ls | xargs rm -f',
  'FOO=1 rm a',
  'echo hi && rm -rf /tmp/x',
  'python3 -c "import shutil; shutil.rmtree(\'/tmp/x\')"',
  'node -e "require(\'fs\').rmSync(\'/tmp/x\', {recursive:true})"',
];

for (const cmd of blocked) {
  const out = runBash(cmd);
  assert(out.trim().length > 0, `Expected deny JSON for blocked command: ${cmd}`);
  const parsed = JSON.parse(out);
  assert.strictEqual(parsed.hookSpecificOutput.hookEventName, 'PreToolUse', cmd);
  assert.strictEqual(parsed.hookSpecificOutput.permissionDecision, 'deny', cmd);
  assert(parsed.hookSpecificOutput.permissionDecisionReason.includes('WS Commander'), cmd);
}

const allowed = [
  'git status',
  'git mv a.swift b.swift',
  'git rm old.txt',
  'git commit -m "avoid rm -rf in shell"',
  'swift test',
  'xcodebuild -version',
  'npm run build',
  'ls -la',
  'grep "rm -rf" README.md',
  'wsc .',
  'wsc guard install claude-code --dry-run',
];

for (const cmd of allowed) {
  const out = runBash(cmd);
  assert.strictEqual(out, '', `Expected allow (empty output) for safe command: ${cmd}, got: ${out}`);
}

assert.strictEqual(runHook({ tool_name: 'Read', tool_input: { file_path: '/tmp/rm' } }), '');
assert.strictEqual(runHook('{bad json'), '');
assert.strictEqual(runHook(''), '');
NODE
then
    pass
else
    fail "force-wscommander.js runtime verification failed"
fi

printf '%d passed, %d failed\n' "$passes" "$failures"
[ "$failures" -eq 0 ]
