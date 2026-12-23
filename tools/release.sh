#!/bin/bash
# Publishes the version in app/Resources/Info.plist as a GitHub release, which is where the app looks for updates
# (packages/Core/.../Files/Updates.swift reads the latest release of UpdateFeed.repository).
#   tools/release.sh               check everything, build the disk image, tag the source, create the release
#   tools/release.sh --notes FILE  what's new, in Markdown (default: the commit subjects since the last tag)
#   tools/release.sh -n            only check, and show what it would do
# The source has to be public too (the AGPL): the tag v<version> is pushed to UpdateFeed.source, and the release links to it.
# Signed and notarized when STRATA_DEVELOPER_ID ("Developer ID Application: Name (TEAMID)") and STRATA_NOTARY_PROFILE
# (an `xcrun notarytool store-credentials` profile) are set, here or in ~/.strata-release.env. Without them the app is signed
# ad hoc, and the notes say how to open it the first time. Needs the GitHub CLI (gh), signed in.
set -euo pipefail
for ((i = 1; i <= $#; i++)); do
  if [[ ${!i} == --notes ]]; then j=$((i + 1)); f=${!j:-}; [[ -f $f ]] || { echo "There's no notes file at $f." >&2; exit 1; }
    set -- "${@:1:i}" "$(cd "$(dirname "$f")" && pwd)/$(basename "$f")" "${@:j+1}"; fi
done
cd "$(dirname "$0")/.."
[[ -f ~/.strata-release.env ]] && source ~/.strata-release.env
DRY=0 NOTES="" problems=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -n|--dry-run) DRY=1 ;;
    --notes) NOTES="$2"; shift ;;
    *) echo "Unknown option: $1 (see --help)" >&2; exit 2 ;;
  esac
  shift
done
UPDATES=packages/Core/Sources/StrataCore/Files/Updates.swift
REPO=$(sed -n 's/.*static let repository = "\(.*\)".*/\1/p' $UPDATES)
SOURCE=$(sed -n 's/.*static let source = "\(.*\)".*/\1/p' $UPDATES)
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" app/Resources/Info.plist)
TAG="v$VERSION" DMG="build/Strata-Slicer-$VERSION.dmg"

SIGNED=0
if [[ -n ${STRATA_DEVELOPER_ID:-} || -n ${STRATA_NOTARY_PROFILE:-} ]]; then
  [[ -n ${STRATA_DEVELOPER_ID:-} && -n ${STRATA_NOTARY_PROFILE:-} ]] || problems+=("Set both STRATA_DEVELOPER_ID and STRATA_NOTARY_PROFILE, or neither.")
  security find-identity -v -p codesigning | grep -qF "${STRATA_DEVELOPER_ID:-none}" || problems+=("\"${STRATA_DEVELOPER_ID:-}\" isn't in the keychain.")
  SIGNED=1
fi

# The source: a clean git checkout whose origin is the public source repository, with this version not tagged yet.
if ! git rev-parse --git-dir >/dev/null 2>&1; then
  problems+=("The source isn't a git repository yet. The AGPL needs the exact source of each release public: push it to github.com/$SOURCE first.")
else
  [[ -z $(git status --porcelain) ]] || problems+=("There are uncommitted changes: commit them, so the tag matches the build.")
  git remote get-url origin 2>/dev/null | grep -q "github.com[:/]$SOURCE\(\.git\)\{0,1\}$" || problems+=("origin isn't github.com/$SOURCE.")
  git rev-parse -q --verify "refs/tags/$TAG" >/dev/null && problems+=("$TAG is already tagged: raise the version in app/Resources/Info.plist.")
fi
command -v gh >/dev/null || problems+=("Needs the GitHub CLI (gh).")
if command -v gh >/dev/null; then
  [[ $(gh api "repos/$SOURCE" --jq .visibility 2>/dev/null) == public ]] || problems+=("github.com/$SOURCE isn't there or isn't public.")
  [[ $(gh api "repos/$REPO" --jq .visibility 2>/dev/null) == public ]] || problems+=("github.com/$REPO isn't there or isn't public: create it, public, with tools/releases-readme.md as its README.")
fi
[[ -x engine/build/strata-engine ]] || problems+=("There's no engine. See engine/README.md.")

if [[ -z $NOTES ]]; then
  NOTES=$(mktemp)
  last=$(git describe --tags --abbrev=0 2>/dev/null || true)
  { git log --format='- %s' ${last:+$last..HEAD} 2>/dev/null || true; } > "$NOTES"
fi
ALL=$(mktemp)
{
  cat "$NOTES"
  printf '\nSource code of this version: https://github.com/%s/tree/%s\n\n## Installing\n\n' "$SOURCE" "$TAG"
  echo "Needs a Mac with Apple silicon and macOS 26. Open the disk image and drag Strata Slicer to Applications."
  if [[ $SIGNED == 0 ]]; then
    printf "Strata isn't notarized by Apple yet, so the first time, paste this in Terminal, then open it:\n\n\`\`\`\nxattr -dr com.apple.quarantine \"/Applications/Strata Slicer.app\"\n\`\`\`\n"
  fi
  printf '\n## Before you print\n\n%s\n' "$(sed -n '/^## Before you print/,/^Strata updates/p' tools/releases-readme.md | sed '1,2d;$d')"
  printf '\nAlready have Strata? It updates itself: Strata Slicer > Check for Updates, or within a day.\n'
} > "$ALL"

if [[ $DRY == 1 ]]; then
  echo "Version $VERSION, tag $TAG."
  [[ $SIGNED == 1 ]] && echo "Signed as $STRATA_DEVELOPER_ID and notarized." || echo "Signed ad hoc (no Developer ID set)."
  echo "Would run the checks, build $DMG, push $TAG to github.com/$SOURCE and create the release on github.com/$REPO with:"
  sed 's/^/  | /' "$ALL"
  if [[ ${#problems[@]} -gt 0 ]]; then echo; echo "Not ready yet:"; printf '  - %s\n' "${problems[@]}"; exit 1; fi
  exit 0
fi
if [[ ${#problems[@]} -gt 0 ]]; then printf '%s\n' "${problems[@]}" >&2; exit 1; fi

# the engine that goes out is always built from this source
PATH="$PATH:/opt/homebrew/bin" cmake -S engine -B engine/build > /dev/null
PATH="$PATH:/opt/homebrew/bin" cmake --build engine/build --target strata-engine | tail -1
tools/test.sh
tools/build-app.sh
APP="build/Strata Slicer.app"
if [[ $SIGNED == 1 ]]; then
  for f in strata-mcp strata-engine Strata; do codesign --force --options runtime --timestamp --sign "$STRATA_DEVELOPER_ID" "$APP/Contents/MacOS/$f"; done
  codesign --force --options runtime --timestamp --sign "$STRATA_DEVELOPER_ID" "$APP"
  ZIP=$(mktemp -d)/Strata.zip
  ditto -c -k --keepParent "$APP" "$ZIP"
  xcrun notarytool submit "$ZIP" --keychain-profile "$STRATA_NOTARY_PROFILE" --wait
  xcrun stapler staple "$APP"
  tools/dmg.sh --no-build
  codesign --force --timestamp --sign "$STRATA_DEVELOPER_ID" "$DMG"
  xcrun notarytool submit "$DMG" --keychain-profile "$STRATA_NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
else
  tools/dmg.sh --no-build
fi
SHA=$(shasum -a 256 "$DMG" | cut -d' ' -f1)
git tag -a "$TAG" -m "Strata Slicer $VERSION"
git push origin "$TAG"
gh release create "$TAG" "$DMG" --repo "$REPO" --title "Strata Slicer $VERSION" --notes-file "$ALL"
# The app only installs a disk image whose checksum GitHub lists, and only if it's this one.
LISTED=$(gh api "repos/$REPO/releases/tags/$TAG" --jq ".assets[] | select(.name == \"$(basename "$DMG")\") | .digest")
if [[ $LISTED != "sha256:$SHA" ]]; then
  echo "GitHub lists $LISTED for the disk image, not sha256:$SHA. Installed copies won't take this release: look at it before anything else." >&2
  exit 1
fi
echo "Released $TAG. Installed copies offer it within a day, or right away from Check for Updates."
