#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/wscommander-listing.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
BIN="$TMP/ListingBenchmark"
FIXTURES="$TMP/fixtures"
mkdir -p "$FIXTURES"
printf 'Build command: swiftc -O %s/Sources/WscommanderCore/Core.swift %s/Benchmarks/ListingBenchmark.swift -o %s\n' "$ROOT" "$ROOT" "$BIN"
swiftc -O "$ROOT/Sources/WscommanderCore/Core.swift" "$ROOT/Benchmarks/ListingBenchmark.swift" -o "$BIN"
for count in 1000 10000 100000; do
  directory="$FIXTURES/entries-$count"
  mkdir "$directory"
  # Empty files keep fixture size bounded; mixed files/directories exercise metadata classification.
  for ((i=0; i<count; i++)); do
    name=$(printf 'entry-%06d' "$i")
    if (( i % 10 == 0 )); then mkdir "$directory/$name.dir"; else : > "$directory/$name.dat"; fi
  done
done
printf 'Host: '; sw_vers -productName; printf 'macOS version: '; sw_vers -productVersion
printf 'Hardware model: '; sysctl -n hw.model
printf 'Architecture: '; uname -m
volume=$(df -P "$FIXTURES" | awk 'NR==2 {print $1}')
mount_entry=$(mount | awk -v volume="$volume" '$1 == volume {print; exit}')
printf 'Mount entry: %s\n' "${mount_entry:-Unknown}"
disk_info=$(diskutil info "$volume" 2>/dev/null || true)
filesystem=$(printf '%s\n' "$disk_info" | awk -F: '/Type \(Bundle\)|File System Personality/ {sub(/^[[:space:]]+/, "", $2); if ($2 != "") {print $2; exit}}')
if [[ -n "$filesystem" ]]; then printf 'Filesystem type: %s\n' "$filesystem"; else printf 'Filesystem type: Unknown\n'; fi
printf 'Fixture root: %s (temporary local; removed at exit)\n' "$FIXTURES"
"$BIN" "$FIXTURES"
