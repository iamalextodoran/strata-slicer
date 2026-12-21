#!/bin/bash
# Prints the license of the engine and of everything built into it, for the app's Licenses.txt.
set -euo pipefail
cd "$(dirname "$0")/vendor/OrcaSlicer"
add() { printf '\n━━━ %s\n\n' "$1"; cat "$2"; printf '\n'; }
add "OrcaSlicer, https://github.com/OrcaSlicer/OrcaSlicer (the slicing engine)" LICENSE.txt
D=deps/build/arm64
for l in Boost/LICENSE_1_0.txt TBB/LICENSE.txt Cereal/LICENSE EXPAT/COPYING PNG/LICENSE JPEG/LICENSE.md OpenSSL/LICENSE GMP/COPYING.LESSERv3 MPFR/COPYING.LESSER Eigen/COPYING.MPL2 \
         NLopt/COPYING Qhull/COPYING.txt OpenEXR/LICENSE.md OpenVDB/LICENSE CGAL/LICENSE CGAL/LICENSE.LGPL Draco/LICENSE Assimp/LICENSE OpenCV/LICENSE OCCT/LICENSE_LGPL_21.txt; do
  f="$D/dep_${l%%/*}-prefix/src/dep_${l%%/*}/${l#*/}"
  if [[ -f $f ]]; then add "${l%%/*}" "$f"; else echo "No license found: $l" >&2; fi
done
for f in "$D"/dep_Blosc-prefix/src/dep_Blosc/LICENSES/*.txt; do add "Blosc, $(basename "$f" .txt)" "$f"; done
for f in deps_src/{miniz,libnest2d,mcut,earcut}/LICENSE* deps_src/agg/copying; do [[ -f $f ]] && add "$(basename "$(dirname "$f")")" "$f"; done
# these carry theirs at the top of their source
for f in deps_src/clipper2 deps_src/fast_float deps_src/nlohmann deps_src/glu-libtess deps_src/libigl deps_src/nanosvg deps_src/qoi deps_src/ankerl deps_src/semver deps_src/admesh deps_src/Shiny; do
  h=$(grep -rlE "Copyright|SPDX" "$f" --include='*.h' --include='*.hpp' --include='*.c' --include='*.cpp' | sort | head -1 || true)
  [[ -n $h ]] && { printf '\n━━━ %s\n\n' "$(basename "$f")"; head -45 "$h" | grep -E '^ *(/?\*+|//)|^[A-Za-z *]' | grep -vE '^ *#' | head -32; }
done
exit 0
