#!/usr/bin/env bash
# Differential suite for ownership (PLAN-ownership-ir.md), on by default
# and turned off by --no-ownership.
#
# Usage: tests/own/run.sh [-c COMPILER] [-q]
#
#   1. conformance: every case compiled with --no-ownership must match its
#      expected output, as it does with the default;
#   2. AWFY: the harness must verify every benchmark (it aborts on a wrong
#      result);
#   3. cases/: each regression program must print the same with
#      ownership off and on, and with every update a copy; and the lists
#      job_handover gives its spawn regions must stay unshared;
#   4. self-compile: a compiler built with --no-ownership must compile the
#      compiler to the same IR as the default compiler does.
#
# -q skips step 4 (two self-compiles, about two minutes).
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
COMPILER="$ROOT/build/boot/stage2.bin"
QUICK=0
while getopts "c:q" opt; do
    case "$opt" in
        c) COMPILER="$(realpath "$OPTARG")" ;;
        q) QUICK=1 ;;
        *) exit 2 ;;
    esac
done
export RESID_HOME="${RESID_HOME:-$ROOT/build/boot}"
if [ -z "${RESID_SIGNING_KEY:-}" ] && [ -f "$HOME/.resid/keys/resid-ed25519.key" ]; then
    export RESID_SIGNING_KEY="$HOME/.resid/keys/resid-ed25519.key"
fi
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
pass=0
fail=0
ok()  { echo "PASS $1"; pass=$((pass + 1)); }
bad() { echo "FAIL $1"; fail=$((fail + 1)); }

# 1. Conformance through a wrapper that adds the flag.
printf '#!/usr/bin/env bash\nexec "%s" "$@" --no-ownership\n' "$COMPILER" > "$TMP/off.sh"
chmod +x "$TMP/off.sh"
if "$ROOT/tests/conformance/run.sh" -c "$TMP/off.sh" > "$TMP/conf.log" 2>&1; then
    ok "conformance with --no-ownership ($(tail -1 "$TMP/conf.log"))"
else
    bad "conformance with --no-ownership"
    grep '^FAIL' "$TMP/conf.log" | head -20
fi

# 2. AWFY, every benchmark at its ReBench size (several verify only there).
AW="$ROOT/bench/v2/t1-awfy/resid"
if (cd "$ROOT" && "$COMPILER" "$AW/harness.resid" -o "$TMP/harness" -O2 > "$TMP/aw.log" 2>&1); then
    for bn in Bounce:1500 CD:250 DeltaBlue:12000 Havlak:1500 Json:100 List:1500 Mandelbrot:500 NBody:250000 Permute:1000 Queens:1000 Richards:100 Sieve:3000 Storage:1000 Towers:600; do
        b="${bn%%:*}"
        if "$TMP/harness" "$b" 1 "${bn##*:}" > "$TMP/run.log" 2>&1 && grep -q 'Total Runtime' "$TMP/run.log"; then
            ok "awfy $b"
        else
            bad "awfy $b"
        fi
    done
else
    bad "awfy harness build"
fi

# 2b. No invented locations: a coarse alias entry (folded to three steps,
# or by ow_coarse) is never extended by a deeper read, which named
# locations no value has, as DeltaBlue's d.cs.cs (Db.cs is a List(Con)).
# Every location in the report under a Db list field is the field itself
# or an element step below it.
if (cd "$ROOT" && "$COMPILER" "$AW/harness.resid" -o "$TMP/harness_rep" --own-report "$TMP/own.txt" > /dev/null 2>&1) \
    && ! grep -qE '\bd[0-9]*\.(cs|vs)\.(cs|vs|mark|r)\b' "$TMP/own.txt"; then
    ok "no invented locations in the AWFY report"
else
    bad "no invented locations in the AWFY report"
    grep -oE '\bd[0-9]*\.(cs|vs)\.(cs|vs|mark|r)\b' "$TMP/own.txt" | sort | uniq -c | head -5
fi

# 3. Regression programs (cases/): ownership off and on must print what a
# build that copies every update prints (--no-reuse: the linear reuse, on in
# both others, can be wrong too).
for c in "$ROOT"/tests/own/cases/*.resid; do
    n="$(basename "$c" .resid)"
    if (cd "$ROOT" && "$COMPILER" "$c" -o "$TMP/c_ref_$n" --no-ownership --no-reuse > /dev/null 2>&1 \
        && "$COMPILER" "$c" -o "$TMP/c_off_$n" --no-ownership > /dev/null 2>&1 && "$COMPILER" "$c" -o "$TMP/c_on_$n" > /dev/null 2>&1) \
        && [ "$("$TMP/c_ref_$n")" = "$("$TMP/c_off_$n")" ] && [ "$("$TMP/c_ref_$n")" = "$("$TMP/c_on_$n")" ]; then
        ok "case $n"
    else
        bad "case $n"
    fi
done

# 3b. Jobs: what is handed to a spawn region and back, or lent to it, is not
# frozen (a frozen list is copied by its next update), and what the function
# goes on using is.
fnir() { awk -v n="^define .*@$1[(]" '$0 ~ n, /^}/' "$JI"; }
for n in job_handover job_handover_packed; do
    JI="$TMP/c_on_$n.ll"
    if [ -f "$JI" ] && [ "$(grep -c 'call ptr @resid_list_take' "$JI")" -ge 1 ] \
        && ! fnir there | grep -q 'resid_list_freeze' && ! fnir lend | grep -q 'resid_list_freeze' && fnir both | grep -q 'resid_list_freeze'; then
        ok "lists handed to a region, back and lent stay unshared ($n)"
    else
        bad "lists handed to a region, back and lent stay unshared ($n)"
    fi
done

# 4. The compiler itself.
if [ "$QUICK" = 0 ]; then
    if (cd "$ROOT" && "$COMPILER" "$ROOT/compiler/driver.resid" -o "$TMP/c_off" --runtime-internals --no-ownership > "$TMP/c1.log" 2>&1) \
        && (cd "$ROOT" && "$TMP/c_off" "$ROOT/compiler/driver.resid" -o "$TMP/c_off2" --runtime-internals > "$TMP/c2.log" 2>&1) \
        && (cd "$ROOT" && "$COMPILER" "$ROOT/compiler/driver.resid" -o "$TMP/c_on" --runtime-internals > "$TMP/c3.log" 2>&1) \
        && cmp -s "$TMP/c_off2.ll" "$TMP/c_on.ll"; then
        ok "self-compile by a compiler built with --no-ownership"
    else
        bad "self-compile by a compiler built with --no-ownership"
    fi
fi

echo "---"
echo "own: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
