#!/bin/bash
# Builds "build/Strata Slicer.app", with strata-mcp and the engine inside. Build the engine first (engine/README.md).
#   tools/build-app.sh --checks     the test build in build/test/, which tools/check-app.py can control
set -euo pipefail
cd "$(dirname "$0")/.."
FLAGS=() OUT=build
if [[ "${1:-}" == --checks ]]; then FLAGS=(-Xswiftc -DCHECKS --build-path .build/checks); OUT=build/test; elif [[ -n "${1:-}" ]]; then echo "Unknown option: $1" >&2; exit 2; fi
APP="$OUT/Strata Slicer.app"
mkdir -p build/logs
[[ -x engine/build/strata-engine ]] || { echo "There's no engine yet. See engine/README.md." >&2; exit 1; }
(cd packages/MCP && swift build -c release --product strata-mcp) > build/logs/mcp.log 2>&1 || { grep -E "error" build/logs/mcp.log >&2; exit 1; }
(cd app && swift build -c release ${FLAGS[@]+"${FLAGS[@]}"}) > build/logs/app.log 2>&1 || { grep -E "error" build/logs/app.log >&2; exit 1; }
BIN="app/$(cd app && swift build -c release ${FLAGS[@]+"${FLAGS[@]}"} --show-bin-path | sed "s|$PWD/app/||;s|.*/app/||")"
# The old app is moved away in one go, so a half-built one is never left behind.
NEW=$(mktemp -d build/new.XXXX)
trap 'rm -rf "$NEW"' EXIT
C="$NEW/app/Contents"
mkdir -p "$C/MacOS" "$C/Resources"
cp "$BIN/Strata" "$C/MacOS/Strata"
cp packages/MCP/.build/release/strata-mcp "$C/MacOS/strata-mcp"
cp engine/build/strata-engine "$C/MacOS/strata-engine"
strip -x "$C/MacOS/Strata" "$C/MacOS/strata-mcp" "$C/MacOS/strata-engine" 2>/dev/null
# The engine looks next to itself, but macOS wants everything that isn't a program in Resources.
cp -R engine/build/strata-engine-resources "$C/Resources/"
ln -s ../Resources/strata-engine-resources "$C/MacOS/strata-engine-resources"
cp -R "$BIN/Core_StrataCore.bundle" "$C/Resources/"
cp app/Resources/Info.plist "$C/"
cp app/Resources/Licenses.txt "$C/Resources/"
for d in packages/MCP/.build/checkouts/*/; do
  for f in "$d"LICENSE* "$d"NOTICE*; do [[ -f $f ]] && printf '\n━━━ %s\n\n%s\n' "$(basename "$d")" "$(cat "$f")"; done
done >> "$C/Resources/Licenses.txt"
engine/licenses.sh >> "$C/Resources/Licenses.txt"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(date +%y%m%d.%H%M)" "$C/Info.plist"
if [[ $OUT == build/test ]]; then
  # The test build is never the one macOS opens for a model file, and never mixes with the real app.
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.iamalextodoran.strata-slicer.checks" -c "Set :CFBundleDisplayName Strata Slicer (checks)" -c "Delete :CFBundleDocumentTypes" "$C/Info.plist"
fi
"$C/MacOS/Strata" --make-icon "$NEW/AppIcon.iconset" && iconutil -c icns "$NEW/AppIcon.iconset" -o "$C/Resources/AppIcon.icns"
codesign --force --sign - "$C/MacOS/strata-mcp"
codesign --force --sign - "$C/MacOS/strata-engine"
codesign --force --sign - "$NEW/app"
codesign --verify --strict "$NEW/app"
mkdir -p "$OUT"
rm -rf "$APP"
mv "$NEW/app" "$APP"
echo "$APP  $(du -sh "$APP" | cut -f1)"
