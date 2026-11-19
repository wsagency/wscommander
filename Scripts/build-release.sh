#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

identity_override=""
while (($#)); do
    case "$1" in
        --identity)
            if (($# < 2)) || [[ -z "$2" ]]; then
                printf 'Usage: %s [--identity "full signing identity name"]\n' "$0" >&2
                exit 2
            fi
            identity_override="$2"
            shift 2
            ;;
        *)
            printf 'Unknown argument: %s\nUsage: %s [--identity "full signing identity name"]\n' "$1" "$0" >&2
            exit 2
            ;;
    esac
done

identity_output="$(security find-identity -v -p codesigning)"
identities=()
while IFS= read -r line; do
    if [[ "$line" =~ ^[[:space:]]*[0-9]+\)[[:space:]]+[[:xdigit:]]+[[:space:]]+\"(.*)\"$ ]]; then
        identities+=("${BASH_REMATCH[1]}")
    fi
done <<< "$identity_output"

identity=""
if [[ -n "$identity_override" ]]; then
    for candidate in ${identities[@]+"${identities[@]}"}; do
        if [[ "$candidate" == "$identity_override" ]]; then
            identity="$candidate"
            break
        fi
    done
    if [[ -z "$identity" ]]; then
        printf 'The requested signing identity is not available: %s\n' "$identity_override" >&2
        exit 2
    fi
else
    for prefix in 'Apple Development: ' 'Developer ID Application: '; do
        for candidate in ${identities[@]+"${identities[@]}"}; do
            if [[ "$candidate" == "$prefix"* ]]; then
                identity="$candidate"
                break 2
            fi
        done
    done
fi

build_settings=(CODE_SIGNING_ALLOWED=NO)
if [[ -n "$identity" ]]; then
    if [[ ! "$identity" =~ \(([[:alnum:]]+)\)$ ]]; then
        printf 'Cannot determine the team ID from signing identity: %s\n' "$identity" >&2
        exit 2
    fi
    team_id="${BASH_REMATCH[1]}"
    printf 'Signing Release with: %s\n' "$identity"
    build_settings=(
        CODE_SIGNING_ALLOWED=YES
        CODE_SIGN_STYLE=Manual
        "CODE_SIGN_IDENTITY=$identity"
        "DEVELOPMENT_TEAM=$team_id"
    )
    if [[ "$identity" == 'Developer ID Application: '* ]]; then
        build_settings+=(OTHER_CODE_SIGN_FLAGS=--timestamp)
    fi
else
    printf 'WARNING: No Apple Development or Developer ID Application signing identity is available. This ad-hoc build will make macOS re-ask for folder access after every rebuild.\n' >&2
fi

log_file="$repo_root/build/release-build.log"
app_path="$repo_root/build/DerivedData/Build/Products/Release/WS Commander.app"
mkdir -p "$repo_root/build"
if xcodebuild build \
    -project Wscommander.xcodeproj \
    -scheme Wscommander \
    -configuration Release \
    -destination 'platform=macOS' \
    -derivedDataPath build/DerivedData \
    "${build_settings[@]}" >"$log_file" 2>&1; then
    :
else
    build_status=$?
    printf 'Release build failed (exit %s). Last 80 lines of %s:\n' "$build_status" "$log_file" >&2
    tail -n 80 "$log_file" >&2
    exit "$build_status"
fi

printf 'Built app: %s\n' "$app_path"
printf 'Designated requirement:\n'
codesign -d -r- "$app_path" 2>&1 || true
