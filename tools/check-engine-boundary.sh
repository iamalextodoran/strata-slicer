#!/bin/bash
# Only engine/ may know which slicing engine Strata uses. Everything else goes through EngineKit, so the engine can be swapped.
cd "$(dirname "$0")/.."
places=()
for p in app packages tests; do [[ -d $p ]] && places+=("$p"); done
if grep -rniE 'orca|slic3r|prusa|bambu' "${places[@]}" --include='*.swift' --include='*.h' --include='*.c' --include='*.metal' --include='*.json' --include='*.md' --exclude-dir=.build --exclude-dir=build \
    --exclude-dir=printers |            # printer makers' names, like Original Prusa, are fine there
    sed 's/[Pp]rusaLink//g; s/orca_published[a-z_]*//g' | grep -iE 'orca|slic3r|prusa|bambu'; then        # PrusaLink runs printers, and orca_published is a name inside 3MF files
  echo "✗ The lines above mention the engine outside engine/."
  exit 1
fi
echo "✓ Nothing outside engine/ knows the engine."
