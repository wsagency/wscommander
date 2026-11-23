#!/bin/bash
set -euo pipefail
stage="$1"
archive_sha="$2"
previous_sha="$3"
expected_sha="$4"
target='/Applications/WS Commander.app'
executable="$target/Contents/MacOS/Wscommander"
stage_dir="$stage/install"
candidate="$stage_dir/WS Commander.app"
endpoint="$HOME/Library/Application Support/Wscommander/ipc/api.sock"
backup=''
placed=0
restart_previous=0
had_api=0

sha256() { /usr/bin/shasum -a 256 -- "$1" | /usr/bin/cut -d ' ' -f 1; }
bundle_id() { /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist"; }
requirement() { /usr/bin/codesign -d -r- "$1" 2>&1 | /usr/bin/sed -n '/^designated => /p'; }
verify_new_bundle() {
    local app="$1"
    [[ -d "$app" && ! -L "$app" ]]
    [[ "$(bundle_id "$app")" == io.wsagency.Wscommander ]]
    [[ "$(sha256 "$app/Contents/MacOS/Wscommander")" == "$expected_sha" ]]
    /usr/bin/codesign --verify --deep --strict "$app"
    /usr/bin/xcrun stapler validate "$app"
    /usr/bin/syspolicy_check distribution "$app"
}
process_at_target() {
    local pid command
    for pid in $(/usr/bin/pgrep -x Wscommander || true); do
        command="$(/bin/ps -ww -p "$pid" -o command= 2>/dev/null || true)"
        case "$command" in "$executable"|"$executable "*) printf '%s\n' "$pid"; return 0 ;; esac
    done
    return 1
}
request_quit() {
    /usr/bin/osascript -l JavaScript - "$1" "$executable" <<'JXA'
ObjC.import('AppKit')
function run(args) {
    const app = $.NSRunningApplication.runningApplicationWithProcessIdentifier(Number(args[0]))
    if (app.isNil()) return
    if (ObjC.unwrap(app.bundleIdentifier) !== 'io.wsagency.Wscommander' ||
        ObjC.unwrap(app.executableURL.path) !== args[1]) throw Error('The running app changed.')
    if (!app.terminate) throw Error('The app did not accept the normal Quit request.')
}
JXA
}
wait_for_close() {
    for ((attempt=0; attempt<20; attempt++)); do
        if ! process_at_target >/dev/null; then return 0; fi
        /bin/sleep 1
    done
    return 1
}
check_api() {
    /usr/bin/python3 - "$endpoint" "$1" <<'PY'
import json
import socket
import sys

with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
    client.settimeout(4)
    client.connect(sys.argv[1])
    client.sendall((json.dumps({'jsonrpc': '2.0', 'id': 1, 'method': 'operation.list'})+'\n').encode())
    response = json.loads(client.makefile('rb').readline())
operations = response['result']['operations']
if sys.argv[2] == 'idle':
    unfinished = {'awaitingConfirmation', 'queued', 'running', 'paused'}
    sys.exit(0 if all(op['state'] not in unfinished for op in operations) else 75)
print('The local automation socket responded after launch.')
PY
}
verify_mcp() {
    /usr/bin/python3 - "$target/Contents/Resources/bin/wsc" <<'PY'
import json
import subprocess
import sys

messages = [
    {'jsonrpc': '2.0', 'id': 1, 'method': 'initialize', 'params': {
        'protocolVersion': '2025-11-25', 'capabilities': {},
        'clientInfo': {'name': 'deployment verification', 'version': '1'}
    }},
    {'jsonrpc': '2.0', 'method': 'notifications/initialized'},
    {'jsonrpc': '2.0', 'id': 2, 'method': 'tools/list'}
]
completed = subprocess.run([sys.argv[1], 'mcp'],
                           input=''.join(json.dumps(m) + '\n' for m in messages),
                           capture_output=True, text=True, check=True, timeout=15)
responses = {m['id']: m['result'] for m in map(json.loads, completed.stdout.splitlines())}
assert responses[1]['protocolVersion'] == '2025-11-25'
assert len(responses[2]['tools']) == 30
print('Bundled MCP handshake passed (30 tools).')
PY
}
restore_on_error() {
    local status=$?
    trap - EXIT HUP INT TERM
    if (( status != 0 )); then
        if (( placed )); then
            if pid="$(process_at_target)"; then
                if ! request_quit "$pid" || ! wait_for_close; then
                    printf '%s\n' 'The running replacement must close before it can be rolled back.' >&2
                    exit "$status"
                fi
            fi
            if [[ -d "$target" && ! -L "$target" && ! -e "$candidate" ]]; then
                /bin/mv "$target" "$candidate"
            fi
        fi
        if [[ -n "$backup" && -d "$backup" && ! -e "$target" && ! -L "$target" ]]; then
            /bin/mv "$backup" "$target"
            printf 'Restored previous installation at %s\n' "$target" >&2
        fi
        if (( restart_previous )) && [[ -d "$target" ]] && ! process_at_target >/dev/null; then
            /usr/bin/open -g "$target" || true
        fi
    fi
    exit "$status"
}

[[ -d "$stage" && -O "$stage" && ! -L "$stage" ]]
[[ "$(/usr/bin/stat -f '%Su' /dev/console)" == "$(/usr/bin/id -un)" ]]
[[ "$(sha256 "$stage/notarized.zip")" == "$archive_sha" ]]
/bin/mkdir "$stage_dir"
/usr/bin/ditto -x -k "$stage/notarized.zip" "$stage_dir"
verify_new_bundle "$candidate"
[[ "$(/usr/bin/stat -f %d "$stage_dir")" == "$(/usr/bin/stat -f %d /Applications)" ]]

if [[ "$previous_sha" == none ]]; then
    [[ ! -e "$target" && ! -L "$target" ]]
else
    [[ -d "$target" && ! -L "$target" && "$(bundle_id "$target")" == io.wsagency.Wscommander ]]
    [[ "$(sha256 "$executable")" == "$previous_sha" ]]
    /usr/bin/codesign --verify --deep --strict "$target"
    old_requirement="$(requirement "$target")"
    [[ -n "$old_requirement" && "$old_requirement" == "$(requirement "$candidate")" ]]
fi

trap restore_on_error EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
if pid="$(process_at_target)"; then
    if [[ -S "$endpoint" ]]; then
        had_api=1
        if ! check_api idle; then
            printf '%s\n' 'Could not confirm that the operation queue is idle.' >&2
            exit 75
        fi
    else
        printf '%s\n' 'WS Commander started during deployment and the API is unavailable to check for transfers.' >&2
        exit 75
    fi
    restart_previous=1
    request_quit "$pid"
    if ! wait_for_close; then
        printf '%s\n' 'WS Commander is waiting for its normal Quit to finish.' >&2
        exit 75
    fi
fi

if /usr/bin/pgrep -x Wscommander >/dev/null; then
    printf '%s\n' 'Another WS Commander instance is running.' >&2
    exit 75
fi
if [[ "$previous_sha" != none ]]; then
    backup_dir="$(/usr/bin/mktemp -d /Applications/.wscommander-rollback.XXXXXX)"
    backup="$backup_dir/WS Commander.app"
    /bin/mv "$target" "$backup"
fi
/bin/mv "$candidate" "$target"
placed=1

# Bump target mtime and force-register with LaunchServices so Finder/Dock drop stale cached icons.
/usr/bin/touch "$target"
lsregister='/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister'
if [[ -x "$lsregister" ]]; then
    "$lsregister" -f "$target" >/dev/null 2>&1 || true
fi

verify_new_bundle "$target"
assessment="$(/usr/sbin/spctl --assess --type execute --verbose=2 "$target" 2>&1)"
printf '%s\n' "$assessment"
[[ "$assessment" == *'source=Notarized Developer ID'* ]]
verify_mcp
if [[ -n "$backup" ]]; then
    [[ "$(sha256 "$backup/Contents/MacOS/Wscommander")" == "$previous_sha" ]]
    /usr/bin/codesign --verify --deep --strict "$backup"
    printf 'Previous installation: %s\n' "$backup"
fi

/usr/bin/open -g "$target"
pid=''
for ((attempt=0; attempt<20; attempt++)); do
    if pid="$(process_at_target)"; then break; fi
    /bin/sleep 1
done
[[ -n "$pid" ]]
/bin/sleep 2
[[ "$(process_at_target)" == "$pid" ]]
if (( had_api )); then
    check_api verify
fi
printf 'Installed and running (PID %s): %s\n' "$pid" "$target"
printf 'Executable SHA-256: %s\n' "$expected_sha"
trap - EXIT HUP INT TERM
/bin/rm -f -- "$stage/notarized.zip" "$stage/submission.zip"
/bin/rmdir -- "$stage_dir" "$stage"
