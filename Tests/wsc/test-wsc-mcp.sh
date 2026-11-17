#!/bin/sh
# Checks `wsc mcp`: the launcher must find the MCP helper in its own app bundle, also through
# symbolic links, and hand it its arguments. Uses a stub helper in a throwaway bundle layout.
# Usage: Tests/wsc/test-wsc-mcp.sh [path/to/wsc]

set -u

repo=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
wsc=${1:-$repo/Sources/wsc/wsc}
case $wsc in /*) ;; *) wsc=$PWD/$wsc ;; esac
root=$(mktemp -d /tmp/wsc-mcp-test.XXXXXX) || exit 1
case $root in /tmp/wsc-mcp-test.??????) ;; *) echo "unexpected scratch folder: $root" >&2; exit 1 ;; esac
trap 'rm -rf "$root"' EXIT HUP INT TERM

failures=0
passes=0
fail() { failures=$((failures + 1)); printf 'FAIL: %s\n' "$1" >&2; }
pass() { passes=$((passes + 1)); }

bundle="$root/WS Commander.app/Contents"
mkdir -p "$bundle/Resources/bin" "$bundle/Helpers" "$root/links/deep" "$root/mcp"
cp "$wsc" "$bundle/Resources/bin/wsc"
chmod 755 "$bundle/Resources/bin/wsc"
cat >"$bundle/Helpers/wsc-mcp" <<'STUB'
#!/bin/sh
printf 'helper:%s\n' "$#"
for argument do printf 'arg:%s\n' "$argument"; done
STUB
chmod 755 "$bundle/Helpers/wsc-mcp"

# Stub `open` so a mistaken fall-through into the folder-opening path is visible.
mkdir "$root/bin"
printf '#!/bin/sh\nprintf "opened:%%s\\n" "$@"\n' >"$root/bin/open"
chmod 755 "$root/bin/open"

expect() {
    name=$1 expected=$2
    shift 2
    actual=$("$@" 2>&1)
    status=$?
    if [ "$status" -eq 0 ] && [ "$actual" = "$expected" ]; then pass
    else fail "$name: exit $status, got: $actual"; fi
}

expect "direct path" "helper:0" "$bundle/Resources/bin/wsc" mcp
expect "arguments are passed on" "helper:2
arg:--version
arg:a b" "$bundle/Resources/bin/wsc" mcp --version "a b"

ln -s "$bundle/Resources/bin/wsc" "$root/links/wsc"
expect "absolute symbolic link" "helper:0" "$root/links/wsc" mcp
(cd "$root/links/deep" && ln -s ../wsc wsc)
expect "relative link to a link" "helper:0" "$root/links/deep/wsc" mcp
expect "found on PATH" "helper:0" env PATH="$root/links:/usr/bin:/bin" wsc mcp
expect "relative invocation" "helper:0" sh -c "cd '$root/links' && ./wsc mcp"

expect "a folder named mcp is ./mcp" "opened:-b
opened:io.wsagency.Wscommander
opened:wscommander://open?path=$root/mcp" env PATH="$root/bin:$PATH" sh -c "cd '$root' && '$bundle/Resources/bin/wsc' ./mcp"

rm "$bundle/Helpers/wsc-mcp"
output=$("$bundle/Resources/bin/wsc" mcp 2>&1)
status=$?
case $output in
    *"MCP helper is missing"*) [ "$status" -eq 1 ] && pass || fail "missing helper: exit $status" ;;
    *) fail "missing helper: $output" ;;
esac

help=$("$bundle/Resources/bin/wsc" --help)
case $help in *"wsc mcp"*) pass ;; *) fail "--help does not mention wsc mcp" ;; esac

printf '%d passed, %d failed\n' "$passes" "$failures"
[ "$failures" -eq 0 ]
