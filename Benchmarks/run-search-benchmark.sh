#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/wscommander-search.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
BIN="$TMP/SearchBenchmark"
FIXTURE="$TMP/fixture.bin"
printf 'Load average at start: '; sysctl -n vm.loadavg
printf 'Build command: swiftc -O %s/Sources/WscommanderCore/*.swift %s/Benchmarks/SearchBenchmark.swift -o %s\n' "$ROOT" "$ROOT" "$BIN"
swiftc -O "$ROOT"/Sources/WscommanderCore/*.swift "$ROOT"/Benchmarks/SearchBenchmark.swift -o "$BIN"
printf 'Creating 1 GiB ASCII fixture: %s\n' "$FIXTURE"
dd if=/dev/zero bs=8388608 count=128 status=none | tr '\000' 'a' > "$FIXTURE"
printf 'Host: '; sw_vers -productName; printf 'macOS version: '; sw_vers -productVersion
printf 'Hardware model: '; sysctl -n hw.model
printf 'Architecture: '; uname -m
for scenario in case-sensitive case-insensitive slow; do
  printf '\nScenario: %s\n' "$scenario"
  "$BIN" "$FIXTURE" "$scenario"
done
