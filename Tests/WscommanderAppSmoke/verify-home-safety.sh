#!/bin/bash
set -euo pipefail

if [[ ( $# -ne 1 && $# -ne 3 ) || ! -x "$1" ]]; then
  echo "usage: $0 /path/to/WscommanderAppSmoke [--phase pane-sources|pane-status|pane-interactions|quick-filter|pane-view-modes|transfer-controls|transfer-destination|transfer-sheets|search|utility-dialogs|remote-sync|sync-schedule|help-system|app-intents|settings|lister-search|lister-formats|network-connect|delete-no-trash|context-menu|text-editor|file-open-routing|transfer-conflicts|api]" >&2
  exit 2
fi
phase_args=()
phase_requested=0
if [[ $# -eq 3 ]]; then
  if [[ "$2" != "--phase" ]]; then
    echo "usage: $0 /path/to/WscommanderAppSmoke [--phase pane-sources|pane-status|pane-interactions|quick-filter|pane-view-modes|transfer-controls|transfer-destination|transfer-sheets|search|utility-dialogs|remote-sync|sync-schedule|help-system|app-intents|settings|lister-search|lister-formats|network-connect|delete-no-trash|context-menu|text-editor|file-open-routing|transfer-conflicts|api]" >&2
    exit 2
  fi
  case "$3" in
    pane-sources|pane-status|pane-interactions|quick-filter|pane-view-modes|transfer-controls|transfer-destination|transfer-sheets|search|utility-dialogs|remote-sync|sync-schedule|help-system|app-intents|settings|lister-search|lister-formats|network-connect|delete-no-trash|context-menu|text-editor|file-open-routing|transfer-conflicts|api)
      phase_args=(--phase "$3")
      phase_requested=1
      ;;
    pane-columns)
      phase_args=(--phase "$3")
      phase_requested=1
      ;;
    interactive-rename|transfer-handoff)
      phase_args=(--phase "$3")
      phase_requested=1
      ;;
    *) echo "unknown smoke phase: $3" >&2; exit 2 ;;
  esac
fi
smoke_binary="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
ordinary_home="$(mktemp -d "${TMPDIR:-/tmp}/wscommander-home-safety.XXXXXX")"
output_file="$(mktemp "${TMPDIR:-/tmp}/wscommander-home-safety-output.XXXXXX")"
smoke_home=""
smoke_home_identity=""
smoke_pid=""
output_printed=0
cleanup() {
  local status=$?
  trap - EXIT HUP INT TERM
  if [[ -n "$smoke_pid" ]]; then
    kill -TERM "$smoke_pid" 2>/dev/null || true
    wait "$smoke_pid" 2>/dev/null || true
  fi
  if [[ -n "$smoke_home" && "$(dirname "$smoke_home")" == "/Users/Shared" &&
        -d "$smoke_home" && ! -L "$smoke_home" &&
        "$(stat -f %u "$smoke_home" 2>/dev/null || true)" == "$(id -u)" &&
        -n "$smoke_home_identity" &&
        "$(stat -f '%d:%i' "$smoke_home" 2>/dev/null || true)" == "$smoke_home_identity" ]]; then
    rm -rf -- "$smoke_home"
  fi
  if (( status != 0 && output_printed == 0 )) && [[ -s "$output_file" ]]; then
    cat "$output_file"
  fi
  rm -rf -- "$ordinary_home"
  rm -f -- "$output_file"
  return "$status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
smoke_home="$(mktemp -d /Users/Shared/wscommander-smoke.XXXXXX)"
smoke_home_identity="$(stat -f '%d:%i' "$smoke_home")"

mkdir -p "$ordinary_home/Library/Application Support/Wscommander"
printf '%s\n' 'ordinary-home-marker' > "$ordinary_home/marker.txt"
printf '%s\n' 'preexisting-workspace-sentinel' > "$ordinary_home/Library/Application Support/Wscommander/workspace.json"

if (( phase_requested )); then
  HOME="$ordinary_home" CFFIXED_USER_HOME="$ordinary_home" WSCOMMANDER_SMOKE_HOME="$smoke_home" "$smoke_binary" "${phase_args[@]}" >"$output_file" 2>&1 &
else
  HOME="$ordinary_home" CFFIXED_USER_HOME="$ordinary_home" WSCOMMANDER_SMOKE_HOME="$smoke_home" "$smoke_binary" >"$output_file" 2>&1 &
fi
smoke_pid=$!
if wait "$smoke_pid"; then
  smoke_status=0
else
  smoke_status=$?
fi
smoke_pid=""
if (( smoke_status != 0 )); then
  exit "$smoke_status"
fi
cat "$output_file"
output_printed=1
expected_pass_marker='SMOKE PASS:'
if (( phase_requested )); then expected_pass_marker='SMOKE PHASE PASS:'; fi
grep -Fq "$expected_pass_marker" "$output_file" || { echo 'SMOKE FAIL: expected pass marker for the requested run' >&2; exit 1; }

owned_home="$(awk -F= '$1 == "SMOKE_OWNED_HOME" { print substr($0, index($0, "=") + 1); exit }' "$output_file")"
[[ "$owned_home" == "$smoke_home" ]] || { echo 'SMOKE FAIL: smoke did not report the runner-owned home.' >&2; exit 1; }
[[ "$owned_home" != "$ordinary_home" ]] || { echo 'SMOKE FAIL: smoke accepted ordinary HOME' >&2; exit 1; }
[[ ! -e "$owned_home" ]] || { echo "SMOKE FAIL: owned smoke home remains: $owned_home" >&2; exit 1; }
[[ "$(cat "$ordinary_home/marker.txt")" == 'ordinary-home-marker' ]] || { echo 'SMOKE FAIL: ordinary-home marker changed' >&2; exit 1; }
[[ "$(cat "$ordinary_home/Library/Application Support/Wscommander/workspace.json")" == 'preexisting-workspace-sentinel' ]] || { echo 'SMOKE FAIL: ordinary workspace sentinel changed' >&2; exit 1; }
[[ ! -e "$ordinary_home/Fixtures" ]] || { echo 'SMOKE FAIL: fixtures were written under ordinary HOME' >&2; exit 1; }
[[ "$(find "$ordinary_home" -mindepth 1 -print | LC_ALL=C sort | wc -l | tr -d ' ')" == 5 ]] || { echo 'SMOKE FAIL: ordinary HOME contents changed' >&2; exit 1; }
echo 'HOME SAFETY PASS: ordinary HOME preserved; owned smoke home removed.'
