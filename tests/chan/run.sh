#!/usr/bin/env bash
# Channels (lib/chan.resid, PLAN-channels.md): what they do, random trees
# of regions that must never hang, and the memory rules for a thread asleep
# at one. The compile-time refusals are conformance cases (err_chan_*).
#
# Usage: tests/chan/run.sh [-c COMPILER] [FILTER]
#   CHAN_SEED=N CHAN_ROUNDS=N   the random trees (default: a fixed seed, 15000)
#   CHAN_CASES=N   the random messages (default 60)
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
T="$ROOT/tests/chan"
SEED="${CHAN_SEED:-1}"; ROUNDS="${CHAN_ROUNDS:-15000}"
pass=0; fail=0
build() { "$COMPILER" "$T/$1.resid" -o "$WORK/$2" "${@:3}" >"$WORK/$2.log" 2>&1 || { echo "FAIL build $2"; grep -m1 -A3 rror "$WORK/$2.log"; }; }
build basic basic & build hang hang & build memory memory & wait

# check NAME WANT-FILE COMMAND...: the command's output (stdout), whole.
check() {
    local name="$1" want="$2"; shift 2
    [ -n "$FILTER" ] && [[ "$name" != *"$FILTER"* ]] && return
    if timeout 120 "$@" >"$WORK/got" 2>"$WORK/err" && cmp -s "$WORK/got" "$want"; then pass=$((pass + 1)); echo "ok   $name"
    else fail=$((fail + 1)); echo "FAIL $name"; diff "$want" "$WORK/got" | head -5; head -3 "$WORK/err"; fi
}
# hang NAME ROUNDS ENV...: no wait ran out, no message was lost or repeated.
# The first runs its rounds in main, the others each in a region of its own.
# They run beside each other, three at once (hangs waits for them).
runs=0
hang() {
    local name="$1" n="$2" own=own at="$WORK/run$runs"; shift 2
    [ "$name" = "random trees" ] && own=
    [ -n "$FILTER" ] && [[ "$name" != *"$FILTER"* ]] && return
    runs=$((runs + 1)); echo "$name" >"$at.name"
    while [ "$(jobs -rp | wc -l)" -ge 3 ]; do wait -n; done
    { env "$@" timeout 120 "$WORK/hang" "$SEED" "$n" $own >"$at.got" 2>"$at.err"; echo $? >"$at.rc"; } &
}
hangs() {
    local i at
    wait
    for ((i = 0; i < runs; i++)); do
        at="$WORK/run$i"
        if [ "$(cat "$at.rc")" = 0 ]; then pass=$((pass + 1)); echo "ok   $(cat "$at.name") ($(cat "$at.got"))"
        else fail=$((fail + 1)); echo "FAIL $(cat "$at.name") (seed $SEED): $(tail -1 "$at.got")"; tail -2 "$at.err"; fi
    done
}
check "what a channel does" "$T/basic.out" "$WORK/basic"
check "with 48 MB" "$T/basic.out" env RESID_MEM_LIMIT=48 "$WORK/basic"
check "freed memory unmapped" "$T/basic.out" env RESID_UNMAP_FREED=1 "$WORK/basic"
check "a pause before each sleep" "$T/basic.out" env RESID_FAULT=8 RESID_FAULT_EVERY=1 "$WORK/basic"
hang "random trees" "$ROUNDS"
hang "random trees, 64 MB" "$((ROUNDS / 2))" RESID_MEM_LIMIT=64
hang "random trees, a pause before each sleep" "$((ROUNDS / 20))" RESID_FAULT=8 RESID_FAULT_EVERY=1
hang "random trees, freed memory unmapped" "$((ROUNDS / 10))" RESID_UNMAP_FREED=1
hang "random trees, starts refused" "$((ROUNDS / 5))" RESID_FAULT=1 RESID_FAULT_EVERY=5
hang "random trees, jobs refused" "$((ROUNDS / 5))" RESID_FAULT=3 RESID_FAULT_EVERY=5
hang "random trees, messages refused" "$((ROUNDS / 5))" RESID_FAULT=9 RESID_FAULT_EVERY=20 RESID_MEM_LIMIT=64
hang "random trees, threads refused" "$((ROUNDS / 5))" RESID_FAULT=5 RESID_FAULT_EVERY=3
hangs
printf 'room at once: true 1830 4456449\n5\n' > "$WORK/want"
check "a sleeper gives its caches back" "$WORK/want" env RESID_MEM_LIMIT=40 "$WORK/memory" caches
printf 'closed after no time\nclosed after no time\n2097153\n' > "$WORK/want"
check "nobody can free memory: no ten seconds' wait" "$WORK/want" env RESID_MEM_LIMIT=40 "$WORK/memory" jam
printf 'nothing after two seconds\n2097153\n' > "$WORK/want"
check "a short sleeper may free memory yet" "$WORK/want" env RESID_MEM_LIMIT=40 "$WORK/memory" short
printf '11000000\n' > "$WORK/want"
check "a million messages of mixed sizes in 40 MB" "$WORK/want" env RESID_MEM_LIMIT=40 "$WORK/memory" mixed
printf '263145\n' > "$WORK/want"
check "a value shared inside a message is copied once" "$WORK/want" env RESID_MEM_LIMIT=40 "$WORK/memory" shared
printf '499999500000 300000\n' > "$WORK/want"
check "a million messages leave nothing" "$WORK/want" env RESID_MEM_LIMIT=40 "$WORK/memory" many 100000
# What comes out is External.
( cd "$WORK" && cp "$T/label.resid" . && "$COMPILER" label.resid --profile check -o label && "$COMPILER" "$ROOT/tools/resid-why.resid" --profile debug -o why && ./why label --label seen | head -1 >label.out ) >"$WORK/label.log" 2>&1
printf 'bind seen @ label.resid:9:5: External\n' > "$WORK/want"
check "what comes out is External" "$WORK/want" cat "$WORK/label.out"
# Random types (fuzz.py): what arrives is what was sent, and neither side
# sees the other's later changes.
if [ -z "$FILTER" ] || [[ "random messages" == *"$FILTER"* ]]; then
    if python3 -I "$T/fuzz.py" "$COMPILER" "$WORK/fz" "$SEED" "${CHAN_CASES:-60}" >"$WORK/got" 2>&1; then pass=$((pass + 1)); echo "ok   random messages ($(tail -1 "$WORK/got"))"
    else fail=$((fail + 1)); echo "FAIL random messages"; tail -12 "$WORK/got"; fi
fi
echo
echo "chan: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
