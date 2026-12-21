#!/bin/bash
# Runs every check, about a minute. STRATA_SKIP_ENGINE=1 leaves out the real engine, --app adds the app itself (a window shows up).
cd "$(dirname "$0")/.."
logs=$(mktemp -d) failed=0
trap 'rm -rf "$logs"' EXIT
tools/check-engine-boundary.sh || failed=1
packages=(EngineKit Core Render)
for p in "${packages[@]}"; do (cd packages/$p && swift test > "$logs/$p" 2>&1; echo $? > "$logs/$p.result") & done
wait
for p in "${packages[@]}"; do
  if [[ $(cat "$logs/$p.result") == 0 ]]; then echo "✓ $p: $(grep -o 'Test run with .*' "$logs/$p" | tail -1)"
  else echo "✗ $p"; grep -E 'error:|✘|↳|Fatal' "$logs/$p" | head -40; failed=1; fi
done
if [[ "${1:-}" == --app ]]; then tools/build-app.sh --checks && { tools/check-update.py; u=$?; tools/check-app.py && [[ $u == 0 ]]; } || failed=1; fi
exit $failed
