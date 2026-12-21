#!/bin/bash
# Packages "Strata Slicer.app" and a link to Applications into Strata-Slicer-<version>.dmg.
#   tools/dmg.sh                   build the app, then package it into build/
#   tools/dmg.sh --no-build        package what's already in build/
#   tools/dmg.sh --app APP --to DIR   package another copy (the update checks use this)
set -euo pipefail
cd "$(dirname "$0")/.."
APP="build/Strata Slicer.app" OUT=build BUILD=1
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    --no-build) BUILD=0 ;;
    --app) APP="$2"; BUILD=0; shift ;;
    --to) OUT="$2"; shift ;;
    *) echo "Unknown option: $1 (see --help)" >&2; exit 2 ;;
  esac
  shift
done
[[ $BUILD == 1 ]] && tools/build-app.sh
[[ -d $APP ]] || { echo "There's no $APP. Run tools/build-app.sh first." >&2; exit 1; }
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
DMG="$OUT/Strata-Slicer-$VERSION.dmg"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
mkdir "$STAGE/Strata Slicer"
ditto "$APP" "$STAGE/Strata Slicer/Strata Slicer.app"
ln -s /Applications "$STAGE/Strata Slicer/Applications"
mkdir -p "$OUT"
rm -f "$DMG"
hdiutil create -quiet -volname "Strata Slicer $VERSION" -srcfolder "$STAGE/Strata Slicer" -fs HFS+ -format UDZO -imagekey zlib-level=9 -ov "$DMG"
echo "$DMG  $(du -h "$DMG" | cut -f1)  sha256 $(shasum -a 256 "$DMG" | cut -d' ' -f1)"
