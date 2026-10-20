#!/bin/bash
set -euo pipefail

if [[ $# -ne 1 || ! -x "$1" ]]; then
  echo "usage: $0 /path/to/WscommanderAppSmoke" >&2
  exit 2
fi
smoke_binary="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
ordinary_home="$(mktemp -d "${TMPDIR:-/tmp}/wscommander-home-safety.XXXXXX")"
output_file="$(mktemp "${TMPDIR:-/tmp}/wscommander-home-safety-output.XXXXXX")"
cleanup() {
  rm -rf -- "$ordinary_home"
  rm -f -- "$output_file"
}
trap cleanup EXIT HUP INT TERM

mkdir -p "$ordinary_home/Library/Application Support/Wscommander"
printf '%s\n' 'ordinary-home-marker' > "$ordinary_home/marker.txt"
printf '%s\n' 'preexisting-workspace-sentinel' > "$ordinary_home/Library/Application Support/Wscommander/workspace.json"

if ! HOME="$ordinary_home" CFFIXED_USER_HOME="$ordinary_home" "$smoke_binary" >"$output_file" 2>&1; then
  cat "$output_file"
  exit 1
fi
cat "$output_file"
grep -Fq 'SMOKE PASS:' "$output_file" || { echo 'SMOKE FAIL: expected normal smoke pass' >&2; exit 1; }

owned_home="$(awk -F= '$1 == "SMOKE_OWNED_HOME" { print substr($0, index($0, "=") + 1); exit }' "$output_file")"
[[ -n "$owned_home" ]] || { echo 'SMOKE FAIL: missing owned-home machine-readable line' >&2; exit 1; }
[[ "$owned_home" != "$ordinary_home" ]] || { echo 'SMOKE FAIL: smoke accepted ordinary HOME' >&2; exit 1; }
[[ ! -e "$owned_home" ]] || { echo "SMOKE FAIL: owned smoke home remains: $owned_home" >&2; exit 1; }
[[ "$(cat "$ordinary_home/marker.txt")" == 'ordinary-home-marker' ]] || { echo 'SMOKE FAIL: ordinary-home marker changed' >&2; exit 1; }
[[ "$(cat "$ordinary_home/Library/Application Support/Wscommander/workspace.json")" == 'preexisting-workspace-sentinel' ]] || { echo 'SMOKE FAIL: ordinary workspace sentinel changed' >&2; exit 1; }
[[ ! -e "$ordinary_home/Fixtures" ]] || { echo 'SMOKE FAIL: fixtures were written under ordinary HOME' >&2; exit 1; }
[[ "$(find "$ordinary_home" -mindepth 1 -print | LC_ALL=C sort | wc -l | tr -d ' ')" == 5 ]] || { echo 'SMOKE FAIL: ordinary HOME contents changed' >&2; exit 1; }
echo 'HOME SAFETY PASS: ordinary HOME preserved; owned smoke home removed.'
