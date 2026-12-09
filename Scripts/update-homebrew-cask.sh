#!/bin/sh
# Points the Homebrew cask at a new release.
# Usage: Scripts/update-homebrew-cask.sh --version <X.Y.Z> --sha256 <64-hex> [--dry-run]
#
# Rewrites only the `version` and `sha256` lines of
# packaging/homebrew/Casks/ws-commander.rb; the download URL follows the version.
# The same arguments always give the same file, and a second run changes nothing.

set -eu

usage='Usage: update-homebrew-cask.sh --version <X.Y.Z> --sha256 <64-hex> [--dry-run]'
usage_error() { printf '%s\n%s\n' "$1" "$usage" >&2; exit 2; }
fail() { printf '%s\n' "$1" >&2; exit 1; }

repo=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
cask=$repo/packaging/homebrew/Casks/ws-commander.rb

version=
sha256=
dry_run=0
while [ $# -gt 0 ]; do
    case $1 in
        --version)
            [ $# -ge 2 ] || usage_error '--version needs a value.'
            version=$2
            shift 2
            ;;
        --sha256)
            [ $# -ge 2 ] || usage_error '--sha256 needs a value.'
            sha256=$2
            shift 2
            ;;
        --dry-run)
            dry_run=1
            shift
            ;;
        -h|--help)
            printf '%s\n' "$usage"
            exit 0
            ;;
        *)
            usage_error "Unknown argument: $1"
            ;;
    esac
done

[ -n "$version" ] || usage_error '--version is required.'
[ -n "$sha256" ] || usage_error '--sha256 is required.'

# The character checks come first so that a value with a line break cannot pass the pattern below.
case $version in
    *[!0-9.]*) usage_error "Not an X.Y.Z version: $version" ;;
esac
printf '%s\n' "$version" | grep -Eqx '[0-9]+\.[0-9]+\.[0-9]+' \
    || usage_error "Not an X.Y.Z version: $version"

case $sha256 in
    *[!0-9a-fA-F]*) usage_error "Not a SHA-256 (64 hexadecimal digits): $sha256" ;;
esac
[ "${#sha256}" -eq 64 ] || usage_error "Not a SHA-256 (64 hexadecimal digits): $sha256"
sha256=$(printf '%s' "$sha256" | tr 'A-F' 'a-f')

[ -f "$cask" ] || fail "Cask not found: $cask"

old_version=$(sed -n 's/^  version "\([^"]*\)"$/\1/p' "$cask")
old_sha256=$(sed -n 's/^  sha256 "\([^"]*\)"$/\1/p' "$cask")
[ "$(printf '%s\n' "$old_version" | grep -c .)" -eq 1 ] \
    || fail "Expected exactly one version line in $cask; nothing was changed."
[ "$(printf '%s\n' "$old_sha256" | grep -c .)" -eq 1 ] \
    || fail "Expected exactly one sha256 line in $cask; nothing was changed."

if [ "$old_version" = "$version" ] && [ "$old_sha256" = "$sha256" ]; then
    printf 'Cask is already at %s with that SHA-256; nothing to change.\n' "$version"
    exit 0
fi

printf 'version: %s -> %s\n' "$old_version" "$version"
printf 'sha256:  %s -> %s\n' "$old_sha256" "$sha256"

if [ "$dry_run" -eq 1 ]; then
    printf 'Dry run: %s was not changed.\n' "$cask"
    exit 0
fi

# Write a sibling file and rename it into place, so the cask is never left half-written.
tmp=$(mktemp "$cask.XXXXXX")
trap 'rm -f "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
cp -p "$cask" "$tmp"
sed -e "s/^  version \"[^\"]*\"\$/  version \"$version\"/" \
    -e "s/^  sha256 \"[^\"]*\"\$/  sha256 \"$sha256\"/" "$cask" >"$tmp"
mv -f "$tmp" "$cask"
printf 'Updated %s\n' "$cask"
