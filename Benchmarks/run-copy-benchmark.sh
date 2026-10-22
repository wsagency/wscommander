#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
printf 'Start 1-minute load: %s\n' "$(sysctl -n vm.loadavg | tr -d '{}' | awk '{print $1}')"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/wscommander-copy.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
BIN="$TMP/CopyBenchmark"
FIXTURES="$TMP/fixtures"
mkdir -p "$FIXTURES"
printf 'Build command: swiftc -O %s/Sources/WscommanderCore/*.swift %s/Benchmarks/CopyBenchmark.swift -o %s\n' "$ROOT" "$ROOT" "$BIN"
swiftc -O "$ROOT"/Sources/WscommanderCore/*.swift "$ROOT/Benchmarks/CopyBenchmark.swift" -o "$BIN"
if [[ "$*" != *"tree-"* ]]; then
  printf 'Creating 1 GiB random fixture...\n'
  head -c 1073741824 /dev/urandom > "$FIXTURES/large-source.bin"
fi
printf 'Host: '; sw_vers -productName
printf 'macOS version: '; sw_vers -productVersion
printf 'Hardware model: '; sysctl -n hw.model
printf 'Architecture: '; uname -m
volume=$(df -P "$FIXTURES" | awk 'NR==2 {print $1}')
mount_entry=$(mount | awk -v volume="$volume" '$1 == volume {print; exit}')
printf 'Mount entry: %s\n' "${mount_entry:-Unknown}"
disk_info=$(diskutil info "$volume" 2>/dev/null || true)
filesystem=$(printf '%s\n' "$disk_info" | awk -F: '/Type \(Bundle\)|File System Personality/ {sub(/^[[:space:]]+/, "", $2); if ($2 != "") {print $2; exit}}')
if [[ -n "$filesystem" ]]; then printf 'Filesystem type: %s\n' "$filesystem"; else printf 'Filesystem type: Unknown\n'; fi
printf 'Fixture root: %s (temporary local; removed at exit)\n' "$FIXTURES"
if [[ $# -gt 0 ]]; then "$BIN" "$FIXTURES" "$@"; else "$BIN" "$FIXTURES"; fi
