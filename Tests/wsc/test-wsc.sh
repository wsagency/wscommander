#!/bin/sh
# Runs the wsc launcher against a stubbed `open` and checks the exact wscommander:// URLs it hands over.
# Usage: Tests/wsc/test-wsc.sh [path/to/wsc]
# Defaults to the source script; pass "WS Commander.app/Contents/Resources/bin/wsc" to check a built copy.

set -u

repo=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
wsc=${1:-$repo/Sources/wsc/wsc}
case $wsc in /*) ;; *) wsc=$PWD/$wsc ;; esac
root=$(mktemp -d /tmp/wsc-test.XXXXXX) || exit 1
trap 'rm -rf "$root"' EXIT HUP INT TERM
root=$(CDPATH='' cd -- "$root" && pwd -P)
case $root in
    *[!A-Za-z0-9._/-]*) echo "fixture root needs URL-safe characters: $root" >&2; exit 1 ;;
esac

failures=0
passes=0
fail() { failures=$((failures + 1)); printf 'FAIL: %s\n' "$1" >&2; }
pass() { passes=$((passes + 1)); }

# Stub `open`: records its arguments, one per line.
mkdir "$root/bin"
cat >"$root/bin/open" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" >"$WSC_OPEN_LOG"
EOF
chmod 755 "$root/bin/open"

R=$root/fixtures
mkdir -p "$R/plain" "$R/a b" "$R/100% #1?&+=x~" "$R/home/sub" "$R/-dash" "$R/nfc" "$R/nfd"
: >"$R/plain/file.txt"
: >"$R/a b/odd name #1.txt"
ln -s "$R/plain" "$R/link"
mkdir -p "$R/real/sub" "$R/decoy"
: >"$R/real/item.txt"
: >"$R/decoy/item.txt"
ln -s "$R/real/sub" "$R/decoy/sublink"
nfc=$(printf '\304\215\304\207\305\276\305\241\304\221')     # čćžšđ, precomposed
nfd=$(printf 'c\314\214c\314\201z\314\214s\314\214\304\221') # čćžšđ, decomposed
mkdir "$R/nfc/$nfc" "$R/nfd/$nfd"
newline_dir="$R/nl
"
mkdir "$newline_dir"

log=$root/open.log
id=io.wsagency.Wscommander
E=$R # fixture root is URL-safe, so it encodes to itself

# expect NAME DIRECTORY EXPECTED_URL... -- ARGS...
expect() {
    name=$1 directory=$2
    shift 2
    expected="-b
$id"
    while [ "$1" != -- ]; do expected="$expected
$1"; shift; done
    shift
    rm -f "$log"
    output=$(cd "$directory" && HOME="$R/home" PATH="$root/bin:$PATH" WSC_OPEN_LOG="$log" "$wsc" "$@" 2>&1)
    status=$?
    if [ "$status" -ne 0 ]; then fail "$name: exit $status: $output"; return; fi
    actual=$(cat "$log" 2>/dev/null)
    if [ "$actual" = "$expected" ]; then pass; else fail "$name: expected
$expected
got
$actual"; fi
}

# expect_error NAME STATUS ARGS...
expect_error() {
    name=$1 want=$2
    shift 2
    rm -f "$log"
    output=$(cd "$R" && HOME="$R/home" PATH="$root/bin:$PATH" WSC_OPEN_LOG="$log" "$wsc" "$@" 2>&1 >/dev/null)
    status=$?
    if [ "$status" -ne "$want" ]; then fail "$name: expected exit $want, got $status"; return; fi
    if [ -e "$log" ]; then fail "$name: opened something: $(cat "$log")"; return; fi
    if [ -z "$output" ]; then fail "$name: no error on stderr"; return; fi
    pass
}

[ -x "$wsc" ] && pass || fail "wsc is not executable: $wsc"

expect "no arguments opens the current folder" "$R/plain" "wscommander://open?path=$E/plain" --
expect "relative folder" "$R" "wscommander://open?path=$E/plain" -- plain
expect "dot and dot-dot are resolved" "$R/plain" "wscommander://open?path=$E/plain" -- ../plain/./
expect "absolute folder" / "wscommander://open?path=$E/plain" -- "$R/plain"
expect "root folder" "$R" "wscommander://open?path=/" -- /
expect "two folders go left and right" "$R" \
    "wscommander://open?path=$E/plain&pane=left" "wscommander://open?path=$E/a%20b&pane=right" -- plain "a b"
expect "-t opens a new tab in the active pane" "$R" "wscommander://open?path=$E/plain&tab=new" -- -t plain
expect "-t with no folder opens the current folder in a new tab" "$R/plain" \
    "wscommander://open?path=$E/plain&tab=new" -- -t
expect "-t with two folders opens a tab in each pane" "$R" \
    "wscommander://open?path=$E/plain&pane=left&tab=new" \
    "wscommander://open?path=$E/a%20b&pane=right&tab=new" -- -t plain "a b"
expect "file opens its folder with the file selected" "$R/plain" \
    "wscommander://open?path=$E/plain/file.txt" -- file.txt
expect "file and folder in two panes" "$R" \
    "wscommander://open?path=$E/a%20b/odd%20name%20%231.txt&pane=left" \
    "wscommander://open?path=$E/plain&pane=right" -- "a b/odd name #1.txt" plain
expect "quoted tilde is the home folder" "$R" "wscommander://open?path=$E/home" -- "~"
expect "quoted tilde path" "$R" "wscommander://open?path=$E/home/sub" -- "~/sub"
expect "reserved URL characters" "$R" \
    "wscommander://open?path=$E/100%25%20%231%3F%26%2B%3Dx~" -- "100% #1?&+=x~"
expect "precomposed Croatian letters stay precomposed" "$R/nfc" \
    "wscommander://open?path=$E/nfc/%C4%8D%C4%87%C5%BE%C5%A1%C4%91" -- "$nfc"
expect "decomposed Croatian letters stay decomposed" "$R/nfd" \
    "wscommander://open?path=$E/nfd/c%CC%8Cc%CC%81z%CC%8Cs%CC%8C%C4%91" -- "$nfd"
expect "folder name ending in a newline" "$R" "wscommander://open?path=$E/nl%0A" -- "$newline_dir"
expect "-- allows a name starting with a dash" "$R" "wscommander://open?path=$E/-dash" -- -- -dash
expect "symlinked folder keeps its logical path" "$R" "wscommander://open?path=$E/link" -- link
expect ".. after a symlink names the checked file" "$R" \
    "wscommander://open?path=$E/real/item.txt" -- decoy/sublink/../item.txt
expect ".. after a symlink names the checked folder" "$R" "wscommander://open?path=$E/real" -- decoy/sublink/..

expect_error "missing path" 1 nope
expect_error "empty path" 1 ""
expect_error "empty second path opens nothing" 1 plain ""
expect_error "missing second path opens nothing" 1 plain nope
expect_error "missing file in an existing folder" 1 plain/nope.txt
expect_error "unknown option" 2 -x plain
expect_error "three paths" 2 plain plain plain

help=$("$wsc" -h) && case $help in Usage:*) pass ;; *) fail "-h output: $help" ;; esac || fail "-h exit status"
help=$("$wsc" --help) && case $help in Usage:*) pass ;; *) fail "--help output: $help" ;; esac || fail "--help exit status"
version=$("$wsc" --version) || fail "--version exit status"
case $version in
    "wsc "*[!\ ]*) pass ;;
    *) fail "--version output: $version" ;;
esac
if [ $# -gt 0 ]; then
    case $version in *@*) fail "built wsc has an unsubstituted version: $version" ;; *) pass ;; esac
fi

printf '%d passed, %d failed\n' "$passes" "$failures"
[ "$failures" -eq 0 ]
