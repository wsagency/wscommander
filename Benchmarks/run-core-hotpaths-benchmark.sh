#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/wscommander-hotpaths.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
BIN="$TMP/CoreHotPathsBenchmark"
WORK="$TMP/work"
mkdir -p "$WORK"
printf 'Load average at start: '; sysctl -n vm.loadavg
printf 'Build command: swiftc -O -lz %s/Sources/WscommanderCore/*.swift %s/Benchmarks/CoreHotPathsBenchmark.swift -o %s\n' "$ROOT" "$ROOT" "$BIN"
swiftc -O -lz "$ROOT"/Sources/WscommanderCore/*.swift "$ROOT/Benchmarks/CoreHotPathsBenchmark.swift" -o "$BIN"
printf 'Host: '; sw_vers -productName; printf 'macOS version: '; sw_vers -productVersion
printf 'Hardware model: '; sysctl -n hw.model
printf 'Architecture: '; uname -m
"$BIN" "$WORK"
