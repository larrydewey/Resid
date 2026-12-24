#!/usr/bin/env bash
# The Hafen target (PLAN-hafen-target.md): programs built with
# `--target x86_64-hafen`, run under kernel.c, which answers their system
# calls as the Hafen microkernel would and lets none reach Linux; what their
# files must look like; and what the compiler refuses.
#
# Usage: tests/hafen/run.sh [-c COMPILER] [FILTER]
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
[ -x "$COMPILER" ] || { echo "compiler not found: $COMPILER (run ./boot.sh)"; exit 2; }
export RESID_HOME="${RESID_HOME:-$ROOT/build/boot}"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
if [ -z "${RESID_SIGNING_KEY:-}" ]; then
    "$COMPILER" keygen "$W/key" > /dev/null && export RESID_SIGNING_KEY="$W/key/resid-ed25519.key"
fi
HERE="$ROOT/tests/hafen"
clang -O1 -Wall -D_GNU_SOURCE "$HERE/kernel.c" -o "$W/kernel" || exit 1
pass=0; fail=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL $1"; [ -z "${2:-}" ] || sed 's/^/    /' <<< "$2" | head -20; }
want() { [ -z "$FILTER" ] || [[ "$1" == *"$FILTER"* ]]; }

build() { # build <name> [compiler arguments]: $W/<name>, its log beside it
    local n="$1"; shift
    "$COMPILER" "$HERE/$n.resid" --target x86_64-hafen -o "$W/$n" "$@" > "$W/$n.log" 2>&1
}

# Built side by side, then judged.
RUNS="hello edu device_limits words memory deep big spawn inplace generic"
for n in $RUNS; do want "$n" && build "$n" & done
want debug && { cp "$HERE/words.resid" "$W/words_debug.resid"
    "$COMPILER" "$W/words_debug.resid" --target x86_64-hafen --profile debug -o "$W/words_debug" > "$W/words_debug.log" 2>&1; } &
wait

for n in $RUNS; do
    want "$n" || continue
    if [ ! -x "$W/$n" ]; then bad "$n: does not build" "$(tail -5 "$W/$n.log")"; continue; fi
    got="$(timeout 60 "$W/kernel" "$W/$n" 2>&1)"
    if [ "$got" = "$(cat "$HERE/$n.out")" ]; then ok; else bad "$n: output" "$(diff <(echo "$got") "$HERE/$n.out")"; fi
    # What Hafen's loader and its own tests ask of a program's file.
    seg="$(readelf -lW "$W/$n")"
    if grep -q 'EXEC' <<< "$seg" && ! grep -qE 'LOAD.* RWE |TLS|INTERP|DYNAMIC' <<< "$seg"; then ok; else bad "$n: segments" "$seg"; fi
    dis="$(objdump -d --no-show-raw-insn "$W/$n")"
    # One system call instruction, in resid_hafen_sys (between its push and
    # pop of %rcx), and no other way into a kernel.
    k="$(grep -cE '\s(syscall|sysenter|int +\$)' <<< "$dis")"
    if [ "$k" = 1 ] && grep -B1 -A1 -E '\ssyscall' <<< "$dis" | grep -q 'pop *%rcx'; then ok; else bad "$n: $k system call instructions"; fi
    rz="$(grep -E -- '-0x[0-9a-f]+\(%rsp\)' <<< "$dis" | head -3)"
    if [ -z "$rz" ]; then ok; else bad "$n: keeps data below the stack pointer" "$rz"; fi
    fs="$(grep -E '%(fs|gs):' <<< "$dis" | head -3)"
    if [ -z "$fs" ]; then ok; else bad "$n: uses a thread pointer" "$fs"; fi
done
if want debug; then
    got="$(timeout 60 "$W/kernel" "$W/words_debug" 2>&1)"
    if [ "$got" = "$(cat "$HERE/words.out")" ]; then ok; else bad "words, debug build" "$(tail -3 "$W/words_debug.log"; echo "$got")"; fi
fi

refused() { # refused <what> <code> <file> [arguments]
    want "$1" || return 0
    local what="$1" code="$2" f="$3" log; shift 3
    rm -f "$W/no"
    log="$("$COMPILER" "$f" -o "$W/no" "$@" 2>&1)"
    if [ $? -ne 0 ] && grep -qF -- "$code" <<< "$log" && [ ! -e "$W/no" ]; then ok; else bad "$what: not refused with $code" "$(tail -3 <<< "$log")"; fi
}
H="--target x86_64-hafen"
if want heap; then
    small="$("$COMPILER" "$HERE/memory.resid" $H --heap-mb 8 -o "$W/small" 2>&1)"
    if [ "$(timeout 60 "$W/kernel" "$W/small" 2>&1)" = "$(cat "$HERE/memory.out")" ]; then ok; else bad "heap of 8 MB" "$(tail -3 <<< "$small")"; fi
    big="$("$COMPILER" "$HERE/memory.resid" $H --heap-mb 1024 -o "$W/large" 2>&1)"
    if [ "$(timeout 60 "$W/kernel" "$W/large" 2>&1)" = "$(cat "$HERE/memory.out")" ]; then ok; else bad "heap of 1 GB" "$(tail -3 <<< "$big")"; fi
fi
refused refuse-builtin 'error[E0323]' "$HERE/err_builtin.resid" $H
refused refuse-linux 'error[E0323]' "$HERE/hello.resid"
refused refuse-heap '--heap-mb takes' "$HERE/memory.resid" $H --heap-mb 7
refused refuse-heap-linux '--heap-mb takes' "$HERE/memory.resid" --heap-mb 32
refused refuse-files 'error[E0324]' "$HERE/err_files.resid" $H
refused refuse-grant 'hafen' "$HERE/err_grant.resid" $H
refused refuse-readonly 'hafen' "$HERE/err_readonly.resid" $H

echo "hafen: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
