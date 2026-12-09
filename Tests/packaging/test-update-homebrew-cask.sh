#!/bin/sh
# Checks the Homebrew cask and Scripts/update-homebrew-cask.sh.
# The script is run against a copy in a scratch folder; the repository cask is only read.
# Usage: Tests/packaging/test-update-homebrew-cask.sh

set -u

repo=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
script=$repo/Scripts/update-homebrew-cask.sh
cask=$repo/packaging/homebrew/Casks/ws-commander.rb
site=$repo/marketing-web/src/data/site.ts
root=$(mktemp -d /tmp/wsc-cask-test.XXXXXX) || exit 1
case $root in /tmp/wsc-cask-test.??????) ;; *) echo "unexpected scratch folder: $root" >&2; exit 1 ;; esac
trap 'rm -rf "$root"' EXIT HUP INT TERM

failures=0
passes=0
fail() { failures=$((failures + 1)); printf 'FAIL: %s\n' "$1" >&2; }
pass() { passes=$((passes + 1)); }

# 1. Syntax
[ -x "$script" ] && pass || fail "not executable: $script"
if sh -n "$script"; then pass; else fail "sh -n rejects $script"; fi
if command -v ruby >/dev/null 2>&1; then
    if ruby -c "$cask" >/dev/null; then pass; else fail "ruby -c rejects $cask"; fi
fi

# 2. The cask carries the release facts published in marketing-web/src/data/site.ts.
cask_version=$(sed -n 's/^  version "\([^"]*\)"$/\1/p' "$cask")
cask_sha256=$(sed -n 's/^  sha256 "\([^"]*\)"$/\1/p' "$cask")
cask_url=$(sed -n 's/^  url "\([^"]*\)"$/\1/p' "$cask" | sed "s/#{version}/$cask_version/g")
site_version=$(sed -n "s/^  version: '\([^']*\)',\$/\1/p" "$site")
site_sha256=$(sed -n "s/^  sha256: '\([^']*\)',\$/\1/p" "$site")
site_url=$(sed -n "s/^ *'\(https:[^']*\/releases\/download\/[^']*\)',\$/\1/p" "$site")
[ -n "$site_version" ] && [ "$cask_version" = "$site_version" ] && pass \
    || fail "cask version '$cask_version' differs from site.ts '$site_version'"
[ -n "$site_sha256" ] && [ "$cask_sha256" = "$site_sha256" ] && pass \
    || fail "cask sha256 '$cask_sha256' differs from site.ts '$site_sha256'"
[ -n "$site_url" ] && [ "$cask_url" = "$site_url" ] && pass \
    || fail "cask url '$cask_url' differs from site.ts '$site_url'"

# 3. Fixture: the script finds the cask relative to its own location.
mkdir -p "$root/Scripts" "$root/packaging/homebrew/Casks"
cp "$script" "$root/Scripts/"
update=$root/Scripts/update-homebrew-cask.sh
copy=$root/packaging/homebrew/Casks/ws-commander.rb
cp "$cask" "$copy"
chmod 644 "$copy"
new_version=9.8.7
new_sha256=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
upper_sha256=0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF

# 4. Invalid input exits 2 and leaves the cask alone.
check_rejected() {
    label=$1
    shift
    output=$(sh "$update" "$@" 2>&1)
    status=$?
    if [ "$status" -eq 2 ] && cmp -s "$cask" "$copy" && printf '%s' "$output" | grep -q '^Usage: '; then pass
    else fail "$label: expected exit 2 and an unchanged cask (exit $status): $output"; fi
}
check_rejected 'no arguments'
check_rejected 'missing --sha256' --version "$new_version"
check_rejected 'missing --version' --sha256 "$new_sha256"
check_rejected '--version without a value' --sha256 "$new_sha256" --version
check_rejected 'two-part version' --version 9.8 --sha256 "$new_sha256"
check_rejected 'four-part version' --version 9.8.7.6 --sha256 "$new_sha256"
check_rejected 'v-prefixed version' --version v9.8.7 --sha256 "$new_sha256"
check_rejected 'version with suffix' --version 9.8.7-beta --sha256 "$new_sha256"
check_rejected 'version with sed syntax' --version '9.8.7/;d' --sha256 "$new_sha256"
check_rejected 'version with a line break' --version "9.8.7
1.2.3" --sha256 "$new_sha256"
check_rejected 'short sha256' --version "$new_version" --sha256 "${new_sha256%?}"
check_rejected 'long sha256' --version "$new_version" --sha256 "${new_sha256}0"
check_rejected 'non-hex sha256' --version "$new_version" --sha256 "${new_sha256%?}g"
check_rejected 'unknown option' --version "$new_version" --sha256 "$new_sha256" --force

# 5. --dry-run reports the change and writes nothing.
output=$(sh "$update" --version "$new_version" --sha256 "$new_sha256" --dry-run 2>&1)
status=$?
if [ "$status" -eq 0 ] && cmp -s "$cask" "$copy" \
    && printf '%s' "$output" | grep -q "^version: $cask_version -> $new_version\$" \
    && printf '%s' "$output" | grep -q "^sha256:  $cask_sha256 -> $new_sha256\$"; then pass
else fail "--dry-run changed the cask or reported wrongly (exit $status): $output"; fi

# 6. A real run changes exactly the version and sha256 lines.
output=$(sh "$update" --version "$new_version" --sha256 "$upper_sha256" 2>&1)
status=$?
[ "$status" -eq 0 ] && pass || fail "update failed (exit $status): $output"
[ "$(grep -c "^  version \"$new_version\"\$" "$copy")" -eq 1 ] && pass || fail 'version line was not updated'
[ "$(grep -c "^  sha256 \"$new_sha256\"\$" "$copy")" -eq 1 ] && pass || fail 'sha256 line was not updated (or not lowercased)'
grep -v -E '^  (version|sha256) "' "$cask" >"$root/before"
grep -v -E '^  (version|sha256) "' "$copy" >"$root/after"
cmp -s "$root/before" "$root/after" && pass || fail 'lines other than version and sha256 changed'
[ "$(wc -l <"$cask")" -eq "$(wc -l <"$copy")" ] && pass || fail 'line count changed'
[ "$(ls -A "$root/packaging/homebrew/Casks")" = ws-commander.rb ] && pass || fail 'a temporary file was left next to the cask'
case $(ls -l "$copy") in -rw-r--r--*) pass ;; *) fail "file mode changed: $(ls -l "$copy")" ;; esac
if command -v ruby >/dev/null 2>&1; then
    if ruby -c "$copy" >/dev/null; then pass; else fail 'updated cask is not valid Ruby'; fi
fi

# 7. The same arguments again change nothing.
cp "$copy" "$root/updated"
output=$(sh "$update" --version "$new_version" --sha256 "$new_sha256" 2>&1)
status=$?
if [ "$status" -eq 0 ] && cmp -s "$root/updated" "$copy" && printf '%s' "$output" | grep -q 'nothing to change'; then pass
else fail "second run was not a no-op (exit $status): $output"; fi

# 8. A cask without exactly one version and one sha256 line is refused untouched.
for broken in duplicate-version missing-sha256; do
    case $broken in
        duplicate-version) { cat "$cask"; printf '  version "1.2.3"\n'; } >"$copy" ;;
        missing-sha256) grep -v '^  sha256 "' "$cask" >"$copy" ;;
    esac
    cp "$copy" "$root/broken"
    output=$(sh "$update" --version "$new_version" --sha256 "$new_sha256" 2>&1)
    status=$?
    if [ "$status" -eq 1 ] && cmp -s "$root/broken" "$copy"; then pass
    else fail "$broken: expected exit 1 and an unchanged cask (exit $status): $output"; fi
done

printf '%d passed, %d failed\n' "$passes" "$failures"
[ "$failures" -eq 0 ]
