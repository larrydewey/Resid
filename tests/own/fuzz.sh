#!/usr/bin/env bash
# Ownership differential fuzzing: tests/own/fuzz.sh [-c COMPILER] [-j | -J | -r | -l] [-p] FROM TO
# Each seed's program (tests/own/gen.py; -j: tests/own/genjobs.py, which mixes
# spawn regions with in-place updates; -J: the same without the spawns) is built three ways: with
# --no-ownership --no-reuse (every update copies: the reference), with
# --no-ownership (the linear reuse alone) and with the default (ownership
# on), the last as a debug build too, whose graph differs (it can show a
# wrong update a release build's reduction hides); all outputs must agree.
# -p (with -j or -J): every list holds Int(32) or Float(32), four bytes an
# element, and the reference is the same program with lists of Int.
# -r (tests/own/genpar.py): records of columns through par_rows; the
# reference runs on one thread, the others on 1 to 4 by the seed.
# -l (tests/own/genrows.py): loops over the rows of records of columns.
# Prints each disagreeing seed and a summary.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
COMPILER="$ROOT/build/boot/stage2.bin"
GEN="gen.py"
GENARG=""
PACKED=""
while getopts "c:jJrlp" opt; do
    case "$opt" in
        j) GEN="genjobs.py" ;;
        J) GEN="genjobs.py"; GENARG="--no-spawn" ;;
        r) GEN="genpar.py" ;;
        l) GEN="genrows.py" ;;
        p) PACKED="--packed" ;;
        c) COMPILER="$(realpath "$OPTARG")" ;;
        *) exit 2 ;;
    esac
done
shift $((OPTIND - 1))
if [ -n "$PACKED" ] && [ "$GEN" != "genjobs.py" ]; then echo "fuzz.sh: -p goes with -j or -J" >&2; exit 2; fi
FROM="${1:-0}"
TO="${2:-99}"
export RESID_HOME="${RESID_HOME:-$ROOT/build/boot}"
if [ -z "${RESID_SIGNING_KEY:-}" ] && [ -f "$HOME/.resid/keys/resid-ed25519.key" ]; then
    export RESID_SIGNING_KEY="$HOME/.resid/keys/resid-ed25519.key"
fi
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
one() {
    local s="$1" d="$TMP/$1"
    mkdir -p "$d"
    python3 -I "$ROOT/tests/own/$GEN" "$s" $GENARG $PACKED > "$d/p.resid"
    python3 -I "$ROOT/tests/own/$GEN" "$s" $GENARG > "$d/r.resid"
    if ! "$COMPILER" "$d/r.resid" -o "$d/ref" --no-ownership --no-reuse > "$d/ref.log" 2>&1; then echo "SKIP $s (does not compile)"; return; fi
    if ! "$COMPILER" "$d/p.resid" -o "$d/off" --no-ownership > "$d/off.log" 2>&1; then echo "FAIL $s (reuse build fails)"; return; fi
    if ! "$COMPILER" "$d/p.resid" -o "$d/on" > "$d/on.log" 2>&1; then echo "FAIL $s (ownership build fails)"; return; fi
    if ! "$COMPILER" "$d/p.resid" -o "$d/dbg" --profile debug > "$d/dbg.log" 2>&1; then echo "FAIL $s (debug build fails)"; return; fi
    RESID_PAR_THREADS=1 "$d/ref" > "$d/ref.out" 2>&1
    export RESID_PAR_THREADS=$((s % 4 + 1))
    "$d/dbg" > "$d/dbg.out" 2>&1
    "$d/off" > "$d/off.out" 2>&1
    "$d/on" > "$d/on.out" 2>&1
    local bad=""
    cmp -s "$d/ref.out" "$d/off.out" || bad="$bad reuse"
    cmp -s "$d/ref.out" "$d/on.out" || bad="$bad ownership"
    cmp -s "$d/ref.out" "$d/dbg.out" || bad="$bad debug"
    if [ -z "$bad" ]; then echo "PASS $s"; else echo "FAIL $s ($bad )"; cp "$d/p.resid" "/tmp/own-fuzz-fail-$s.resid" 2>/dev/null; fi
}
export -f one
export ROOT COMPILER TMP GEN GENARG PACKED
seq "$FROM" "$TO" | xargs -P "$(nproc)" -I{} bash -c 'one {}' > "$TMP/res.txt"
grep -v '^PASS' "$TMP/res.txt" | sort -V
echo "fuzz: $(grep -c '^PASS' "$TMP/res.txt") passed, $(grep -c '^FAIL' "$TMP/res.txt") failed, $(grep -c '^SKIP' "$TMP/res.txt") skipped"
