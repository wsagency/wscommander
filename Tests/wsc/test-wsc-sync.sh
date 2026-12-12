#!/bin/sh
# A private mock bundle. Never launch the installed application or launchctl.
set -eu
repo=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
wsc=${1:-$repo/Sources/wsc/wsc}
root=$(mktemp -d "${TMPDIR:-/tmp}/wsc-sync.XXXXXX")
trap 'rm -rf "$root"' EXIT HUP INT TERM
bundle="$root/WS Commander.app/Contents"
mkdir -p "$bundle/Resources/bin" "$bundle/MacOS" "$root/bin" "$root/sync"
cat "$wsc" > "$bundle/Resources/bin/wsc"
chmod 755 "$bundle/Resources/bin/wsc"
ln -s "$bundle/Resources/bin/wsc" "$root/bin/wsc"
cat > "$bundle/MacOS/Wscommander" <<'STUB'
#!/bin/sh
printf '<%s>\n' "$@"
STUB
printf '#!/bin/sh\necho opened\n' > "$root/bin/open"
chmod 755 "$bundle/MacOS/Wscommander" "$root/bin/open"
export PATH="$root/bin:/usr/bin:/bin"
name='Ž test $HOME & * / projects'
[ "$(wsc sync --profile "$name")" = "<--wsc-sync>
<--profile>
<$name>" ]
[ "$(wsc sync --profile "$name" --scheduled token)" = "<--wsc-sync>
<--profile>
<$name>
<--scheduled>
<token>" ]
wsc --help | grep -q 'wsc sync --profile'
[ "$(cd "$root" && wsc ./sync)" = opened ]
invalid() {
    result=0
    wsc sync "$@" >/dev/null 2>&1 || result=$?
    [ "$result" = 2 ]
}
invalid
invalid --profile
invalid --profile ""
invalid --profile test --delete
invalid --profile test --scheduled ""
invalid --profile test --profile again
invalid --profile test --scheduled token extra
echo '11 passed, 0 failed'
