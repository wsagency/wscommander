#!/bin/bash
set -euo pipefail

if [[ $# -ne 2 || ! -x "$1" || ! -d "$2/Contents/Resources/hr.lproj" ]]; then
  echo "usage: $0 /path/to/WscommanderAppSmoke '/path/to/WS Commander.app'" >&2
  exit 2
fi

smoke_binary="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
app_resources="$(cd "$2/Contents/Resources" && pwd)"
script_dir="$(cd "$(dirname "$0")" && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/wscommander-transfer-sheets.XXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

# The smoke target is a command-line tool. Make one disposable bundle per language to load the
# app's compiled strings in the real controls, without writing language preferences.
for language in en hr; do
  contents="$scratch/$language.app/Contents"
  mkdir -p "$contents/MacOS" "$contents/Resources"
  cp "$smoke_binary" "$contents/MacOS/WscommanderAppSmoke"
  for framework in WscommanderCore WscommanderViewerUI WscommanderLister WscommanderEditor; do
    ln -s "$(dirname "$smoke_binary")/$framework.framework" "$contents/MacOS/"
  done
  if [[ -d "$app_resources/$language.lproj" ]]; then
    ln -s "$app_resources/$language.lproj" "$contents/Resources/"
  fi
  cat > "$contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>io.wsagency.WscommanderTransferSheetsSmoke</string>
<key>CFBundleExecutable</key><string>WscommanderAppSmoke</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleDevelopmentRegion</key><string>$language</string>
</dict></plist>
PLIST
  env -i PATH=/usr/bin:/bin WSCOMMANDER_SMOKE_LANGUAGE="$language" \
    "$script_dir/verify-home-safety.sh" "$contents/MacOS/WscommanderAppSmoke" --phase transfer-sheets
done
