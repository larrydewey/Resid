#!/usr/bin/env bash
# Spec-conformance suite for the self-hosted compiler.
#
# Usage: tests/conformance/run.sh [-c COMPILER] [-j JOBS] [FILTER...]
#
#   COMPILER defaults to build/boot/stage2.bin (built by ./boot.sh).
#   FILTER is a substring match on case names; no filter runs everything.
#
# Case layout (tests/conformance/cases/):
#   NAME.resid     the program (files starting with `_` are helper modules,
#                  not cases)
#   NAME.out       expected stdout of the built binary (exact match, after
#                  @TMP@ substitution)
#   NAME.exit      expected exit code of the binary (default 0)
#   NAME.fail      marker: compilation must FAIL
#   NAME.compile   lines that must each appear (substring) in the compiler's
#                  combined stdout/stderr
#   NAME.args      extra compiler arguments
#   NAME.nobin     marker: compilation must succeed without producing a binary
#   NAME.test      marker: a test file, built with `residc test` (which runs
#                  it too) and run again with RESID_TEST_FORMAT=tap, so
#                  NAME.out holds TAP (no durations)
#
# Each case is compiled in a fresh temp dir holding lib/*.resid and the helper
# modules, so `import "crypto.resid"` and `import "_mod_a.resid"` resolve. The
# token @TMP@ in a case source is replaced with that temp dir, and
# @TMP@/in.txt is pre-created containing "hi". NAME.args and helper
# `_*.depmap` files get the same @TMP@ substitution.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CASES="$ROOT/tests/conformance/cases"
COMPILER="$ROOT/build/boot/stage2.bin"
COMPILER_SUBCMD="${COMPILER_SUBCMD:-}"
JOBS="$(nproc 2>/dev/null || echo 4)"
while getopts "c:j:" opt; do
    case "$opt" in
        c) COMPILER="$(realpath "$OPTARG")" ;;
        j) JOBS="$OPTARG" ;;
        *) exit 2 ;;
    esac
done
shift $((OPTIND - 1))
# Release builds need a signing key (spec §33.1); use a throwaway one.
if [ -z "${RESID_SIGNING_KEY:-}" ] && [ ! -f "$ROOT/keys/resid-ed25519.key" ]; then
    KEYDIR="$(mktemp -d)"
    "$COMPILER" keygen "$KEYDIR" >/dev/null && export RESID_SIGNING_KEY="$KEYDIR/resid-ed25519.key"
fi
[ -x "$COMPILER" ] || { echo "compiler not found: $COMPILER (run ./boot.sh)"; exit 2; }
export RESID_HOME="${RESID_HOME:-$ROOT/build/boot}"
# RESID_TARGET=aarch64 cross-compiles every case (the binaries run through
# binfmt_misc, e.g. qemu-user). RESID_TARGET=x86_64-linux-hosted builds each
# case against the system C library and runs it here.
TARGET_ARGS=""
RESID_TARGET="${RESID_TARGET:-}"
[ -n "$RESID_TARGET" ] && TARGET_ARGS="--target $RESID_TARGET"
# A cross target's binaries run under qemu-user, which has no seccomp: the
# native-module sandbox cannot be installed, so those cases are skipped
# (they compile; they run on real hardware of the target).
EMULATED=0
[ -n "$RESID_TARGET" ] && [ "$(uname -m)" != "${RESID_TARGET%%-*}" ] && EMULATED=1

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

run_case() {
    local name="$1" dir="$WORK/$1" src
    mkdir -p "$dir"
    # A case with a `.nolib` file imports the standard library from
    # RESID_HOME, as a program outside the checkout does.
    [ -f "$CASES/$name.nolib" ] || cp "$ROOT"/lib/*.resid "$dir"/ 2>/dev/null
    # Challenge records belong to the standard library's own file (E0277).
    rm -f "$dir/challenge.resid" "$dir/challenge_export.resid"
    cp "$CASES"/_*.resid "$dir"/ 2>/dev/null
    for m in "$CASES"/_*.depmap; do [ -f "$m" ] && sed "s#@TMP@#$dir#g" "$m" > "$dir/$(basename "$m")"; done
    echo hi > "$dir/in.txt"
    sed "s#@TMP@#$dir#g" "$CASES/$name.resid" > "$dir/$name.resid"
    local args=""
    [ -f "$CASES/$name.args" ] && args="$(sed "s#@TMP@#$dir#g" "$CASES/$name.args")"
    # A cross build links the native fixtures built for its target.
    [ "$RESID_TARGET" = aarch64 ] && args="$(sed "s#native/\([a-z_]*\)\.ll#native/$RESID_TARGET/\1.ll#g" <<< "$args")"
    local tmode=""
    [ -f "$CASES/$name.test" ] && tmode="test"
    # Run from the repo root, as a user of the checkout would.
    (cd "$ROOT" && timeout 600 "$COMPILER" $tmode "$dir/$name.resid" ${COMPILER_SUBCMD:-} -o "$dir/bin" $args $TARGET_ARGS) \
        > "$dir/compile.log" 2>&1
    local crc=$?
    local why=""
    if [ -f "$CASES/$name.compile" ]; then
        while IFS= read -r line; do
            [ -z "$line" ] && continue
            grep -qF -- "$line" "$dir/compile.log" || why="compiler output lacks '$line'"
        done < "$CASES/$name.compile"
    fi
    if [ -f "$CASES/$name.fail" ]; then
        [ "$crc" -ne 0 ] || why="expected compile failure, got success"
    elif [ "$crc" -ne 0 ]; then
        why="compile failed: $(grep -m1 -i error "$dir/compile.log" | cut -c1-160)"
    elif [ "$EMULATED" -eq 1 ] && grep -q -- "-native " <<< "$args"; then
        echo "SKIP $name (native module under emulation: no seccomp)"
        rm -rf "$dir"
        return
    elif [ -f "$CASES/$name.nobin" ]; then
        [ -e "$dir/bin" ] && why="expected no binary"
    else
        (cd "$dir" && env ${tmode:+RESID_TEST_FORMAT=tap} timeout 60 ./bin > "$dir/stdout" 2> "$dir/stderr")
        local rrc=$?
        local want_rc=0
        [ -f "$CASES/$name.exit" ] && want_rc="$(cat "$CASES/$name.exit")"
        if [ "$rrc" -ne "$want_rc" ]; then
            why="${why:+$why; }exit $rrc, want $want_rc"
        fi
        # NAME.<target>.out overrides NAME.out where the target differs.
        local out="$CASES/$name.out"
        [ -n "$RESID_TARGET" ] && [ -f "$CASES/$name.$RESID_TARGET.out" ] && out="$CASES/$name.$RESID_TARGET.out"
        [ -f "$out" ] && sed "s#@TMP@#$dir#g" "$out" > "$dir/want"
        if [ -f "$out" ] && ! cmp -s "$dir/stdout" "$dir/want"; then
            why="${why:+$why; }stdout differs: got '$(head -c 120 "$dir/stdout" | tr '\n' '|')'"
        fi
    fi
    if [ -z "$why" ]; then
        echo "PASS $name"
        # A passing case's directory goes now: all of them at once fill /tmp.
        rm -rf "$dir"
    else
        echo "FAIL $name: $why"
    fi
}
export -f run_case
export ROOT CASES COMPILER WORK COMPILER_SUBCMD TARGET_ARGS RESID_TARGET EMULATED

names=()
for f in "$CASES"/*.resid; do
    n="$(basename "$f" .resid)"
    case "$n" in _*) continue ;; esac
    if [ "$#" -gt 0 ]; then
        hit=0
        for pat in "$@"; do [[ "$n" == *"$pat"* ]] && hit=1; done
        [ "$hit" -eq 1 ] || continue
    fi
    names+=("$n")
done

results="$(printf '%s\n' "${names[@]}" | xargs -P "$JOBS" -I{} bash -c 'run_case {}' | sort)"
echo "$results"
pass=$(grep -c '^PASS' <<< "$results")
fail=$(grep -c '^FAIL' <<< "$results")
skip=$(grep -c '^SKIP' <<< "$results")
echo "---"
echo "$pass passed, $fail failed$([ "$skip" -gt 0 ] && echo ", $skip skipped")"
[ "$fail" -eq 0 ]
