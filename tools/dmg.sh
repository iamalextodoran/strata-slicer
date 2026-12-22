#!/bin/bash
# Packages "Strata Slicer.app" and a link to Applications into Strata-Slicer-<version>.dmg, with a window that shows how to install it.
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
NAME="Strata Slicer $VERSION"
STAGE=$(mktemp -d) DISK=""
trap '[[ -n $DISK ]] && hdiutil detach -quiet -force "$DISK"; rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/files/.background" "$OUT"
ditto "$APP" "$STAGE/files/Strata Slicer.app"
ln -s /Applications "$STAGE/files/Applications"
cp "$APP/Contents/Resources/AppIcon.icns" "$STAGE/files/.VolumeIcon.icns"
# A notarized app needs no help to open the first time, so its picture leaves that out.
SIGNED=(); codesign -dv "$APP" 2>&1 | grep -q '^TeamIdentifier=not set' || SIGNED=(--signed)
"$APP/Contents/MacOS/Strata" --make-installer "$STAGE/files/.background/installer.tiff" ${SIGNED[@]+"${SIGNED[@]}"}

# Writable first, to set up the window, then compressed.
MB=$(($(du -sm "$STAGE/files" | cut -f1) + 20))
hdiutil create -quiet -volname "$NAME" -srcfolder "$STAGE/files" -fs HFS+ -format UDRW -size "${MB}m" "$STAGE/open.dmg"
hdiutil attach "$STAGE/open.dmg" -nobrowse -noautoopen -noverify -plist > "$STAGE/disk.plist"
# not always /Volumes/$NAME: a disk image of the same version may be open
for i in 0 1 2 3 4; do
  M=$(/usr/libexec/PlistBuddy -c "Print :system-entities:$i:mount-point" "$STAGE/disk.plist" 2>/dev/null) && DISK="$M" && break
done
[[ -n $DISK ]] || { echo "The new disk image didn't open." >&2; exit 1; }
tools/dmg-window.py "$DISK"
# "has its own icon", for .VolumeIcon.icns
xattr -wx com.apple.FinderInfo "0000000000000000040000000000000000000000000000000000000000000000" "$DISK"
sync
for _ in 1 2 3 4 5; do hdiutil detach -quiet "$DISK" && DISK="" && break; sleep 1; done
[[ -z $DISK ]] || { echo "The new disk image is still in use." >&2; exit 1; }
rm -f "$DMG"
hdiutil convert -quiet "$STAGE/open.dmg" -format UDZO -imagekey zlib-level=9 -o "$DMG"
echo "$DMG  $(du -h "$DMG" | cut -f1)  sha256 $(shasum -a 256 "$DMG" | cut -d' ' -f1)"
