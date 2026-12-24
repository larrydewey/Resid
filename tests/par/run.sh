#!/usr/bin/env bash
# par_rows (lib/par.resid, PLAN-parallel-lists.md): the same answers with
# any number of threads, built with and without ownership, with threads
# refused, freed memory unmapped and little memory; failures, refusals,
# and columns written in place. The compile-time refusals are conformance
# cases (err_par_*).
#
# Usage: tests/par/run.sh [-c COMPILER] [FILTER]
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
COMPILER="$ROOT/build/boot/stage2.bin"
while getopts "c:" opt; do
    case "$opt" in
        c) COMPILER="$(realpath "$OPTARG")" ;;
        *) exit 2 ;;
    esac
done
shift $((OPTIND - 1))
FILTER="${1:-}"
export RESID_HOME="${RESID_HOME:-$ROOT/build/boot}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
if [ -z "${RESID_SIGNING_KEY:-}" ] && [ ! -f "$ROOT/keys/resid-ed25519.key" ]; then
    "$COMPILER" keygen "$WORK/keys" >/dev/null && export RESID_SIGNING_KEY="$WORK/keys/resid-ed25519.key"
fi
T="$ROOT/tests/par"
pass=0; fail=0
build() { "$COMPILER" "$T/$1.resid" -o "$WORK/$2" "${@:3}" >"$WORK/$2.log" 2>&1 || { echo "FAIL build $2"; grep -m1 -A3 rror "$WORK/$2.log"; }; }
build basic basic & build fuzz fuzz & build refused refused & wait
build records records & build records records.plain --no-ownership --no-reuse & build inplace_rec inplace_rec & wait
build leaks leaks & build inplace inplace & build basic basic.plain --no-ownership --no-reuse & build fuzz fuzz.plain --no-ownership --no-reuse & wait

# check NAME WANT-FILE COMMAND...: the command's output (stdout), whole.
check() {
    local name="$1" want="$2"; shift 2
    [ -n "$FILTER" ] && [[ "$name" != *"$FILTER"* ]] && return
    if timeout 120 "$@" >"$WORK/got" 2>"$WORK/err" && cmp -s "$WORK/got" "$want"; then pass=$((pass + 1)); echo "ok   $name"
    else fail=$((fail + 1)); echo "FAIL $name"; diff "$want" "$WORK/got" | head -5; head -3 "$WORK/err"; fi
}
printf '0 wrong\n' > "$WORK/zero"
for b in basic basic.plain; do
    for n in 1 2 3 4 8 64; do check "$b, $n threads" "$T/basic.out" env RESID_PAR_THREADS=$n "$WORK/$b"; done
    check "$b, threads by the clock" "$T/basic.out" "$WORK/$b"
done
for b in records records.plain; do for n in 1 2 4; do check "$b, $n threads" "$T/records.out" env RESID_PAR_THREADS=$n "$WORK/$b"; done; done
check "records, freed memory unmapped" "$T/records.out" env RESID_UNMAP_FREED=1 RESID_PAR_THREADS=4 "$WORK/records"
for b in fuzz fuzz.plain; do for n in 1 2 4 16; do check "$b, $n threads" "$WORK/zero" env RESID_PAR_THREADS=$n "$WORK/$b"; done; done
for e in 1 2 3; do check "threads refused, every $e" "$T/basic.out" env RESID_FAULT=5 RESID_FAULT_EVERY=$e RESID_PAR_THREADS=4 "$WORK/basic"; done
for n in 1 4; do
    check "freed memory unmapped, $n threads" "$T/basic.out" env RESID_UNMAP_FREED=1 RESID_PAR_THREADS=$n "$WORK/basic"
    check "24 MB, $n threads" "$T/basic.out" env RESID_MEM_LIMIT=24 RESID_PAR_THREADS=$n "$WORK/basic"
    printf 'refused: capability not granted: filesystem\n' > "$WORK/want"
    check "a piece has no capability, $n threads" "$WORK/want" env RESID_PAR_THREADS=$n "$WORK/refused"
    printf '2000\n' > "$WORK/want"
    check "aborted runs are given back, $n threads" "$WORK/want" env RESID_MEM_LIMIT=48 RESID_PAR_THREADS=$n "$WORK/leaks"
    printf 'done 21 4000021\n' > "$WORK/want"
    check "a loop's column is written in place, $n threads" "$WORK/want" env RESID_MEM_LIMIT=180 RESID_PAR_THREADS=$n "$WORK/inplace"
    printf 'done 21 4000021 1.5\n' > "$WORK/want"
    check "a loop's record is written in place, $n threads" "$WORK/want" env RESID_MEM_LIMIT=220 RESID_PAR_THREADS=$n "$WORK/inplace_rec"
done
# Outside data written into the rows reaches the finished columns' label.
( cd "$WORK" && cp "$T/label.resid" . && "$COMPILER" label.resid --profile check -o label >label.log 2>&1 && "$COMPILER" "$ROOT/tools/resid-why.resid" --profile debug -o why >/dev/null 2>&1 && ./why label --label seen >label.out 2>&1 )
printf 'bind seen @ label.resid:17:5: External\n' > "$WORK/want"
check "what a piece writes keeps its label" "$WORK/want" head -1 "$WORK/label.out"
# The caller's view would be right by the pieces' results alone (one record
# holds both), so look at the library's own finished columns too: this is
# what pr_sealed carries.
( cd "$WORK" && ./why label --label out 2>&1 | grep '^bind out .*lib/par.resid.*External' | sed 's/ @.*: / /' >label.own )
echo 'bind out External' > "$WORK/want"
check "the finished columns carry it themselves" "$WORK/want" cat "$WORK/label.own"
# A loop over the rows of a record of columns has its copy without checks,
# and nothing in the copy asks for a compaction (about ten times slower
# without; compiler/lower.resid, Lists in a record).
( cd "$WORK" && "$COMPILER" "$ROOT/bench/forkjoin/move.resid" -o move >move.log 2>&1 )
awk '/^define/{n=$0; sub(/.*@/,"",n); sub(/\(.*/,"",n); c=0} /^tco.head.ol:/{c=1; print n} c&&/resid_loop_due/{print n, "due"}' "$WORK/move.ll" | sort > "$WORK/copies"
printf 'heavy__o\nlight__o\n' > "$WORK/want"
check "loops over a record's rows are copied without checks" "$WORK/want" cat "$WORK/copies"
echo "par: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
