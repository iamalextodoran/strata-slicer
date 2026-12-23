#!/bin/bash
# Runs every check, about a minute. STRATA_SKIP_ENGINE=1 leaves out the real engine, --app adds the app itself (a window shows up).
cd "$(dirname "$0")/.."
logs=$(mktemp -d) failed=0
trap 'rm -rf "$logs"' EXIT
tools/check-engine-boundary.sh || failed=1
packages=(EngineKit Core Render)
alone=CutTests/quick        # has a stopwatch, so it runs by itself once the others are done
for p in "${packages[@]}"; do (cd packages/$p && swift test --skip "$alone" > "$logs/$p" 2>&1; echo $? > "$logs/$p.result") & done
wait
(cd packages/Core && swift test --skip-build --filter "$alone" > "$logs/Timing" 2>&1; echo $? > "$logs/Timing.result")
grep -q "with 1 test" "$logs/Timing" || echo 1 > "$logs/Timing.result"
for p in "${packages[@]}" Timing; do
  if [[ $(cat "$logs/$p.result") == 0 ]]; then echo "✓ $p: $(grep -o 'Test run with .*' "$logs/$p" | tail -1)"
  else echo "✗ $p"; grep -E 'error:|✘|↳|Fatal' "$logs/$p" | head -40; failed=1; fi
done
if [[ "${1:-}" == --app ]]; then tools/build-app.sh --checks && { tools/check-update.py; u=$?; tools/check-app.py && [[ $u == 0 ]]; } || failed=1; fi
exit $failed
