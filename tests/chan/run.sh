#!/usr/bin/env bash
# Channels (lib/chan.resid, PLAN-channels.md): what they do, random trees
# of regions that must never hang, and the memory rules for a thread asleep
# at one. The compile-time refusals are conformance cases (err_chan_*).
#
# Usage: tests/chan/run.sh [-c COMPILER] [FILTER]
#   CHAN_SEED=N CHAN_ROUNDS=N   the random trees (default: a fixed seed, 15000)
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
hang() {
    local name="$1" n="$2"; shift 2
    [ -n "$FILTER" ] && [[ "$name" != *"$FILTER"* ]] && return
    if env "$@" timeout 120 "$WORK/hang" "$SEED" "$n" >"$WORK/got" 2>"$WORK/err"; then pass=$((pass + 1)); echo "ok   $name ($(cat "$WORK/got"))"
    else fail=$((fail + 1)); echo "FAIL $name (seed $SEED): $(tail -1 "$WORK/got")"; tail -2 "$WORK/err"; fi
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
hang "random trees, threads refused" "$((ROUNDS / 5))" RESID_FAULT=5 RESID_FAULT_EVERY=3
printf 'room at once: true 1830 4456449\n5\n' > "$WORK/want"
check "a sleeper gives its caches back" "$WORK/want" env RESID_MEM_LIMIT=40 "$WORK/memory" caches
printf 'closed after no time\nclosed after no time\n2097153\n' > "$WORK/want"
check "nobody can free memory: no ten seconds' wait" "$WORK/want" env RESID_MEM_LIMIT=40 "$WORK/memory" jam
printf 'nothing after two seconds\n2097153\n' > "$WORK/want"
check "a short sleeper may free memory yet" "$WORK/want" env RESID_MEM_LIMIT=40 "$WORK/memory" short
printf '499999500000 300000\n' > "$WORK/want"
check "a million messages leave nothing" "$WORK/want" env RESID_MEM_LIMIT=40 "$WORK/memory" many 100000
echo
echo "chan: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
