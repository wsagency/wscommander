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

counter_file="${WSCOMMANDER_RELEASE_COUNTER_FILE:-}"
if [[ -z "$counter_file" ]]; then
    git_common_dir="$(git rev-parse --git-common-dir)"
    counter_file="$git_common_dir/wscommander-release-build-number"
fi

# Keep the lock on a separate file whose inode survives updates to the counter.
exec 9>>"$counter_file.lock"
/usr/bin/lockf 9

# The existing 1.0.0 shipped with CFBundleVersion 1.
last_build_number=1
if [[ -e "$counter_file" || -L "$counter_file" ]]; then
    if [[ ! -f "$counter_file" ]]; then
        printf 'Release counter is not a regular file: %s\n' "$counter_file" >&2
        exit 1
    fi
    last_build_number="$(<"$counter_file")"
fi
if [[ ! "$last_build_number" =~ ^[1-9][0-9]{0,17}$ ]]; then
    printf 'Invalid release build number in %s\n' "$counter_file" >&2
    exit 1
fi
version="1.0.$last_build_number"
build_number=$((last_build_number + 1))
build_settings+=("MARKETING_VERSION=$version" "CURRENT_PROJECT_VERSION=$build_number")

counter_update="$(mktemp "$counter_file.XXXXXX")"
trap 'rm -f -- "$counter_update"' EXIT
printf '%s\n' "$build_number" >"$counter_update"

log_file="$repo_root/build/release-build.log"
app_path="$repo_root/build/DerivedData/Build/Products/Release/WS Commander.app"
mkdir -p "$repo_root/build"
printf 'Building Release %s (build %s)\n' "$version" "$build_number"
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

# Bump the outer .app bundle mtime so incremental DerivedData builds invalidate LaunchServices/IconServices caches.
/usr/bin/touch "$app_path"
if [[ -n "$identity" ]]; then
    /usr/bin/codesign --verify --deep --strict "$app_path"
fi

info_plist="$app_path/Contents/Info.plist"
if [[ "$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$info_plist")" != "$version" ||
      "$(/usr/bin/plutil -extract CFBundleVersion raw "$info_plist")" != "$build_number" ||
      "$("$app_path/Contents/Resources/bin/wsc" --version)" != "wsc $version" ]]; then
    printf 'Release version verification failed for %s (expected %s, build %s)\n' "$app_path" "$version" "$build_number" >&2
    exit 1
fi
mv -f -- "$counter_update" "$counter_file"

printf 'Built app: %s\n' "$app_path"
printf 'Designated requirement:\n'
codesign -d -r- "$app_path" 2>&1 || true
