#!/bin/bash
# Builds only the libraries Orca's slicing engine needs (no wxWidgets, Python, FFmpeg, curl, WebRTC or CAD).
# One library at a time, each on all cores. Safe to run again: finished libraries are skipped.
set -euo pipefail
cd "$(dirname "$0")"
ORCA="$PWD/vendor/OrcaSlicer" BUILD="$ORCA/deps/build/arm64"
# GMP and MPFR come before Eigen and CGAL, which pull them in: only MPFR's own turn uses the shim below
LIBS=(ZLIB PNG JPEG EXPAT OpenSSL Boost TBB Cereal GMP MPFR Eigen NLopt Qhull Blosc OpenEXR OpenVDB CGAL libnoise Draco Assimp OpenCV OCCT)
export CMAKE_POLICY_VERSION_MINIMUM=3.10
mkdir -p "$BUILD" logs
cmake -S "$ORCA/deps" -B "$BUILD" -G "Unix Makefiles" -DCMAKE_BUILD_TYPE=Release -DSLIC3R_CAD=OFF \
  -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 -DCMAKE_POLICY_VERSION_MINIMUM=3.10 \
  -DCMAKE_IGNORE_PREFIX_PATH="/opt/homebrew;/usr/local;/opt/local" > logs/deps-configure.log 2>&1 || { tail -20 logs/deps-configure.log; exit 1; }
KNOWN=$(make -C "$BUILD" help)   # into a variable first: grep -q on a pipe would stop make early and look like "not found"
for lib in "${@:-${LIBS[@]}}"; do
  start=$SECONDS
  if ! grep -qE "dep_$lib\$" <<< "$KNOWN"; then
    if [[ $lib == ZLIB ]]; then echo "- ZLIB: from macOS"; continue; fi
    echo "✗ $lib: Orca has no such library"; FAILED=1; continue
  fi
  if PATH="$([[ $lib == MPFR ]] && echo "$PWD/shims:")$PATH" make -C "$BUILD" "dep_$lib" > "logs/dep-$lib.log" 2>&1; then echo "✓ $lib ($((SECONDS - start)) s)"
  else echo "✗ $lib, see engine/logs/dep-$lib.log"; grep -nE 'error|Error' "logs/dep-$lib.log" | head -8; FAILED=1; fi
done
exit "${FAILED:-0}"
