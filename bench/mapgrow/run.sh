#!/usr/bin/env bash
# Map-grow loops (mapgrow.resid), time and peak RSS per value kind, for one
# or two compilers: bench/mapgrow/run.sh [-n STEPS] COMPILER [COMPILER2]
# (RESID_HOME and a signing key as for any build).
set -euo pipefail
N=1000000
if [ "${1:-}" = "-n" ]; then N="$2"; shift 2; fi
HERE="$(cd "$(dirname "$0")" && pwd)"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
i=0
for c in "$@"; do
    i=$((i + 1))
    "$c" "$HERE/mapgrow.resid" -o "$W/mg$i" > "$W/mg$i.log" 2>&1 || { echo "build failed: $c"; tail -3 "$W/mg$i.log"; exit 1; }
done
printf "%-6s" kind; for j in $(seq 1 $i); do printf "  %22s" "compiler $j (s, peak KB)"; done; echo
for k in s b l r w ws wl; do
    printf "%-6s" "$k"
    for j in $(seq 1 $i); do
        /usr/bin/time -f "%e %M" -o "$W/t" "$W/mg$j" "$k" "$N" > /dev/null
        printf "  %22s" "$(cat "$W/t")"
    done
    echo
done
