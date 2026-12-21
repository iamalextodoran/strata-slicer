#!/bin/bash
# Interrupts and kills Strata and its engine in the middle of a slice. Nothing may stay behind.
#   tools/check-kill.sh model-that-takes-over-2-seconds.stl
cd "$(dirname "$0")/.."
strata=packages/Core/.build/release/strata model=$1 out=$(mktemp -d) failed=0
export TMPDIR="$out/tmp/"; mkdir "$TMPDIR"
check() {  # name, expected exit code, exit code, files that may stay
  sleep 0.5
  local files; files=$(ls "$TMPDIR" | wc -l | tr -d ' ')
  if [[ $3 == "$2" && $files -le $4 && ! -e $out/x.gcode ]] && ! pgrep -P $$ >/dev/null && ! kill -0 "$engine" 2>/dev/null; then echo "✓ $1"
  else echo "✗ $1: exit code $3, $files temporary files, output: $(ls "$out" | grep gcode)"; failed=1; fi
}
start() { "$strata" slice "$model" --set supports=on --quiet -o "$out/x.gcode" 2>"$out/message" & pid=$!; sleep 1; engine=$(pgrep -P $pid -x strata-engine); [[ -n $engine ]] || { echo "✗ the engine isn't running"; exit 1; }; }
start; kill -INT $pid; wait $pid; check "Ctrl-C" 130 $? 0
start; kill -9 $engine; wait $pid; check "engine killed" 1 $? 0
start; kill -9 $pid; wait $pid 2>/dev/null; check "Strata killed" 137 $? 2
"$strata" slice "$model" --quiet -o "$out/y.gcode" > /dev/null; code=$?; engine=none; check "next run works and cleans up" 0 $code 0
rm -rf "$out"
exit $failed
