#!/usr/bin/env bash
# Knowledge graph (PLAN-graph-ir G1): every in-repo program parses into the
# graph and prints back to the same token stream, and none mixes operators
# whose grouping the pre-v3.5 precedence table got wrong.
#
# Usage: tests/graph/run.sh [-c compiler]
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
COMPILER="$ROOT/build/boot/stage2.bin"
while getopts "c:" opt; do
    case "$opt" in
        c) COMPILER="$(realpath "$OPTARG")" ;;
        *) exit 2 ;;
    esac
done
[ -x "$COMPILER" ] || { echo "compiler not found: $COMPILER (run ./boot.sh)"; exit 2; }
export RESID_HOME="${RESID_HOME:-$ROOT/build/boot}"
cd "$ROOT"

pass=0
fail=0
for f in compiler/*.resid lib/*.resid tools/*.resid examples/*.resid tests/conformance/cases/*.resid tests/reduce/cases/*.resid bench/suite/src/*/*/resid/*.resid; do
    [ -f "$f" ] || continue
    # Cases that must fail to compile may be unparseable; the precedence
    # case mixes operators on purpose.
    case "$f" in
        tests/conformance/cases/err_assignment.resid|tests/conformance/cases/err_list_missing_comma.resid|tests/conformance/cases/err_fmt_stray_brace.resid|tests/conformance/cases/err_escape_*.resid|tests/conformance/cases/err_layout_*.resid) continue ;;
        # These resolve imports only with their -depmap (or not at all).
        tests/conformance/cases/err_import_missing.resid|tests/conformance/cases/err_device_import_alias.resid|tests/conformance/cases/*manifest_ceiling*.resid|tests/conformance/cases/behavior_replace_library.resid|tests/conformance/cases/err_instance_orphan.resid) continue ;;
        # Names `git`, which no scope binds, on purpose.
        tests/conformance/cases/err_git_provider_unreachable.resid) continue ;;
        # Refused before the graph checks run, as err_layout_* (word,
        # register and device-declaration rules: E0260, E0295, E0296, E0298).
        tests/conformance/cases/err_device_driver_name.resid|tests/conformance/cases/err_device_member.resid|tests/conformance/cases/err_device_messages.resid|tests/conformance/cases/err_regs_bounds.resid|tests/conformance/cases/err_regs_overlap.resid|tests/conformance/cases/err_regs_two_kinds.resid|tests/conformance/cases/err_session_scope_mark.resid|tests/conformance/cases/err_word_device_owned.resid|tests/conformance/cases/err_word_field.resid|tests/conformance/cases/err_word_width.resid) continue ;;
    esac
    want_lint="graph-lint: 0 mixed-precedence expression(s)"
    case "$f" in *operator_precedence_*|*logical_short_circuit*) want_lint="$("$COMPILER" "$f" --graph-lint 2>&1 | grep '^graph-lint' | tail -1)" ;; esac
    rt="$("$COMPILER" "$f" --graph-check 2>&1 | grep '^graph' | tail -1)"
    lint="$("$COMPILER" "$f" --graph-lint 2>&1 | grep '^graph-lint' | tail -1)"
    res="$("$COMPILER" "$f" --graph-resolve 2>&1 | grep '^graph-resolve' | tail -1)"
    # Every checked expression gets a type (programs that type-check).
    tys="$("$COMPILER" "$f" --graph-types 2>&1 | grep '^graph-types' | tail -1)"
    tys_ok=1
    case "$tys" in "graph-types: "*" untyped"*) [[ "$tys" == "graph-types: 0 untyped"* ]] || tys_ok=0 ;; esac
    if [ "$rt" = "graph: ok" ] && [ "$lint" = "$want_lint" ] && [ "${res##*, }" = "0 unresolved" ] && [ "$tys_ok" = 1 ]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1))
        echo "FAIL $f: $rt / $lint / $res / $tys"
    fi
done
# Resolution must reject every out-of-scope use in the scopes case.
got="$("$COMPILER" tests/graph/cases/resolve_scopes.resid --graph-resolve 2>&1 | grep -E ':11: |^graph-resolve' | sed 's/.*:11: //' | tr '\n' ' ')"
# (The use count includes the prelude's; the unresolved names are the case.)
if [[ "$got" == "q v i z inner nope graph-resolve: "*" uses, 6 unresolved " ]]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1))
    echo "FAIL resolve_scopes: $got"
fi
# Golden type column: node types and def edges of a sample program.
TT="$(mktemp)"
"$COMPILER" tests/graph/cases/types_sample.resid --graph-types "$TT" >/dev/null 2>&1
if grep -v " SourceLoc\| RegionError\|message\| line \| col \| file " "$TT" | cmp -s - tests/graph/cases/types_sample.types; then
    pass=$((pass + 1))
else
    fail=$((fail + 1))
    echo "FAIL types_sample: type column differs"
fi
rm -f "$TT"

# Type-checker cases: each program's first diagnostic must contain the
# expected text.
CK="$(mktemp -d)"
trap 'rm -rf "$CK"' EXIT
awk -v d="$CK" '/^#/ && !name { next } /^=== / { name = $2; getline want; print want > (d "/" name ".want"); next } name { print > (d "/" name ".resid") }' tests/graph/check_cases.txt
for w in "$CK"/*.want; do
    c="${w%.want}.resid"
    want="$(cat "$w")"
    got="$("$COMPILER" "$c" --profile check 2>&1 | grep -E 'error|check: ok' | head -1)"
    if [[ "$got" == *"$want"* ]]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1))
        echo "FAIL check case $(basename "$c" .resid): want '$want', got '$got'"
    fi
done
# Debug builds describe functions, parameters and bindings in DWARF; with
# gdb present, a breakpoint shows them.
DB="$CK/dbg"
if "$COMPILER" tests/graph/cases/debug_locals.resid -o "$DB" --profile debug >/dev/null 2>&1 \
    && grep -q 'DILocalVariable(name: "msg"' "$DB.ll" && grep -q 'DILocalVariable(name: "acc", arg: 1' "$DB.ll"; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL debug_locals: no DILocalVariable for a binding or parameter"
fi
if command -v gdb >/dev/null 2>&1 && [ -x "$DB" ]; then
    got="$(gdb -batch -ex 'break debug_locals.resid:5' -ex run -ex 'info locals' -ex 'info args' "$DB" 2>&1)"
    if [[ "$got" == *"m = 16"* && "$got" == *'msg = '*'"hi!"'* && "$got" == *'tag = '*'"hi"'* ]]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL debug_locals under gdb"
    fi
fi
# Residual notes are projected from the graph: the rt value and the
# provider call, not the comment or string mentioning them.
got="$("$COMPILER" tests/graph/cases/notes_sample.resid -o "$CK/notes" 2>&1 | grep 'residual note')"
if [[ "$got" == *"notes: 2 residual"* ]]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL notes_sample: $got"
fi
# resid-why answers from the graph artifact: a provider call's line.
if "$COMPILER" tools/resid-why.resid -o "$CK/why" >/dev/null 2>&1 \
    && "$COMPILER" tests/graph/cases/notes_sample.resid -o "$CK/ns" --profile debug >/dev/null 2>&1; then
    got="$("$CK/why" "$CK/ns" --at notes_sample.resid:4 2>&1)"
    if [[ "$got" == *"mcall count: Int effect, effect(args.count)"* ]]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL resid-why --at: $got"
    fi
else
    fail=$((fail + 1)); echo "FAIL resid-why build"
fi
# resid-why by symbol: a declaration and how its uses fared.
if [ -x "$CK/why" ] && [ -x "$DB" ]; then
    got="$("$CK/why" "$DB" sum 2>&1)"
    if [[ "$got" == *"fn sum residual"* && "$got" == *"2 use(s): 0 known"* ]]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL resid-why symbol: $got"
    fi
fi
# resid-debug: the artifact matches the binary, every line-table row maps
# to a node, and under gdb a stop shows its node and the variables' nodes.
if "$COMPILER" tools/resid-debug.resid -o "$CK/rdbg" >/dev/null 2>&1 && [ -x "$DB" ]; then
    got="$("$CK/rdbg" "$DB" -ex info -ex check -ex "pc 0" -ex "sym sq" 2>&1)"
    if [[ "$got" == *"hash matches the binary"* && "$got" == *", 0 without a node"* && "$got" == *"fn sq residual"* ]]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL resid-debug static: $got"
    fi
    # Live, natively (ptrace): breakpoints, variables from their DWARF
    # locations, node stepping over calls, and an abort traced to its node.
    got="$(timeout 60 "$CK/rdbg" "$DB" -ex "break sq" -ex "step 60" -ex run 2>&1)"
    if [[ "$got" == *"stop 1 at sq+"* && "$got" == *'msg = "hi!"   #'*"bind msg: Str"* && "$got" == *"b = 136   #"*"bind b: Int"* ]]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL resid-debug native step: $got"
    fi
    got="$(timeout 60 "$CK/rdbg" "$DB" -ex "break debug_locals.resid:11" -ex "stops 2" -ex run 2>&1)"
    if [[ "$got" == *"acc = 16   #"*"param acc: Int"* && "$got" == *"i = 15   #"* ]]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL resid-debug native stops: $got"
    fi
    if "$COMPILER" tests/graph/cases/debug_abort.resid -o "$CK/dab" --profile debug >/dev/null 2>&1; then
        got="$(timeout 60 "$CK/rdbg" "$CK/dab" -ex "break debug_abort.resid:5" -ex run 2>&1)"
        if [[ "$got" == *"z = true   #"* && "$got" == *"w = true   #"* && "$got" == *"program received signal 6"* && "$got" == *"called from f+"*"bind big: Int"* && "$got" == *"exited with code 134"* ]]; then
            pass=$((pass + 1))
        else
            fail=$((fail + 1)); echo "FAIL resid-debug native abort: $got"
        fi
    else
        fail=$((fail + 1)); echo "FAIL debug_abort build"
    fi
    # A program holding a secret is not dumpable from the start of main
    # (secret mode, spec §48), so the kernel refuses the tracer's memory
    # access: resid-debug says so and stops instead of running on.
    if "$COMPILER" tests/runtime/nodump/secret_abort.resid -o "$CK/sab" --profile debug >/dev/null 2>&1; then
        got="$(timeout 60 "$CK/rdbg" "$CK/sab" -ex "break secret_abort.resid:7" -ex run 2>&1)"
        if [[ "$got" == *"runs in secret mode, which makes it not dumpable"* ]]; then
            pass=$((pass + 1))
        else
            fail=$((fail + 1)); echo "FAIL resid-debug secret mode: $got"
        fi
    else
        fail=$((fail + 1)); echo "FAIL secret_abort build"
    fi
    # The gdb backend, when gdb is installed, sees the same.
    if command -v gdb >/dev/null 2>&1; then
        got="$("$CK/rdbg" "$DB" -ex "backend gdb" -ex "break sq" -ex "step 40" -ex run 2>&1)"
        if [[ "$got" == *"stop 1 at sq+"* && "$got" == *'msg = "hi!"   #'*"bind msg: Str"* && "$got" == *"bind b: Int"* ]]; then
            pass=$((pass + 1))
        else
            fail=$((fail + 1)); echo "FAIL resid-debug gdb: $got"
        fi
    fi
else
    fail=$((fail + 1)); echo "FAIL resid-debug build"
fi
# The artifact carries nonzero, length, tag and fields facts, and every
# runtime check lowering discharged or kept.
if [ -x "$CK/why" ] && "$COMPILER" tests/graph/cases/facts_sample.resid -o "$CK/facts" --profile debug >/dev/null 2>&1; then
    got="$(for l in 6 12 35; do "$CK/why" "$CK/facts" --at facts_sample.resid:$l; done 2>&1)"
    if [[ "$got" == *"nonzero"* && "$got" == *"discharged division using #"* && "$got" == *"discharged bounds using #"* && "$got" == *"tag Circle"* && "$got" == *"check overflow lacking #"* ]]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL facts_sample: $got"
    fi
    got="$("$CK/why" "$CK/facts" p 2>&1)"
    if [[ "$got" == *"bind p: Pt"* ]]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL facts_sample p: $got"; fi
else
    fail=$((fail + 1)); echo "FAIL facts_sample build"
fi
# resid-graph draws a node's neighbourhood as DOT from the artifact.
if "$COMPILER" tools/resid-graph.resid -o "$CK/rg" >/dev/null 2>&1; then
    got="$("$CK/rg" "$CK/ns" --node 0 --depth 1 2>&1)"
    if [[ "$got" == "digraph kg {"* && "$got" == *"n0 [label="* ]]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL resid-graph --node: $got"
    fi
else
    fail=$((fail + 1)); echo "FAIL resid-graph build"
fi
# The tools read source with the compiler's lexer (compiler/lex.resid): an
# escaped char and a lone `{{` end where they do for the compiler, and the
# formatter's output is its own fixed point.
if "$COMPILER" tools/resid-fmt.resid -o "$CK/fmt" >/dev/null 2>&1; then
    printf '%s\n' '/// Kept.' 'Int f(Int c) {   return c; }' '' 'Int main() {' "    Int nl = f('\\n');" '    println(f"a {{ {nl} b");' '    println(f"}} c");' '    for (Int i in 1..=2) { println(f"{i << 1}"); }' '    return 0;' '}' > "$CK/lexed.resid"
    cp "$CK/lexed.resid" "$CK/lexed_fmt.resid"
    if "$CK/fmt" "$CK/lexed_fmt.resid" -w >/dev/null 2>&1 && "$CK/fmt" "$CK/lexed_fmt.resid" --check >/dev/null 2>&1 \
        && grep -qx '/// Kept.' "$CK/lexed_fmt.resid" && "$COMPILER" "$CK/lexed_fmt.resid" -o "$CK/lexed" >/dev/null 2>&1 \
        && [ "$("$CK/lexed")" = "$(printf 'a { 10 b\n} c\n2\n4')" ]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL resid-fmt: $("$CK/fmt" "$CK/lexed.resid" 2>&1 | head -5)"
    fi
else
    fail=$((fail + 1)); echo "FAIL resid-fmt build"
fi
# The §3.4 invariants hold on debug builds' graphs.
for c in tests/graph/cases/debug_locals.resid tests/graph/cases/notes_sample.resid tests/graph/cases/sandbox_graph.resid tests/conformance/cases/range_facts_discharge.resid tests/reduce/cases/*.resid; do
    b="$CK/inv_$(basename "$c" .resid)"
    "$COMPILER" "$c" -o "$b" --profile debug >/dev/null 2>&1 || continue
    [ -f "$b.resid-graph.cbor" ] || continue
    got="$("$CK/rg" "$b" --check 2>&1 | tail -1)"
    if [[ "$got" == *" 0 violation(s)"* ]]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL graph check $c: $got"
    fi
    [ -x "$b" ] && [ -x "$CK/rdbg" ] || continue
    got="$("$CK/rdbg" "$b" -ex check 2>&1 | tail -1)"
    if [[ "$got" == *", 0 without a node"* ]]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL lowered check $c: $got"
    fi
done
# resid-why shows a generic function instantiated as its copy.
if [ -x "$CK/why" ] && "$COMPILER" tests/graph/cases/generic_why.resid -o "$CK/gw" --profile debug >/dev/null 2>&1; then
    got="$("$CK/why" "$CK/gw" first 2>&1)"
    if [[ "$got" == *"instantiated as"*"fn first__g_Int"*"<- instantiate"* ]]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL resid-why generic: $got"
    fi
fi
echo "graph: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
