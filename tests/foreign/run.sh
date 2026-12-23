#!/usr/bin/env bash
# Foreign calls (PLAN-gpu-host.md §6, spec §51.3): the engine in
# runtime/rt/foreign.resid against a C library that behaves and one that
# writes where it must not (tests/foreign/lib.c), the generated Vulkan
# bindings against a real driver, and tools/resid-vkgen.
#
# Usage: tests/foreign/run.sh [-c COMPILER] [FILTER...]
#
# A program may hold a foreign call only when its entry lies in the standard
# library's lib/host/ (E0314), so the programs of tests/foreign/host/ are
# compiled from a private RESID_HOME that has them there.
#
# The Vulkan run uses the software driver (Mesa's lavapipe) when it is
# installed, else the machine's own; without a loader or a driver it is
# skipped. RESID_VK_ANY=1 takes the machine's own first.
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
FILTERS=("$@")
[ -x "$COMPILER" ] || { echo "compiler not found: $COMPILER (run ./boot.sh)"; exit 2; }
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
if [ -z "${RESID_SIGNING_KEY:-}" ] && [ -f "$ROOT/keys/resid-ed25519.key" ]; then
    export RESID_SIGNING_KEY="$ROOT/keys/resid-ed25519.key"
elif [ -z "${RESID_SIGNING_KEY:-}" ]; then
    "$COMPILER" keygen "$WORK/key" >/dev/null && export RESID_SIGNING_KEY="$WORK/key/resid-ed25519.key"
fi
CC="$(command -v clang || command -v clang-22 || command -v cc)"
mkdir -p "$WORK/home"
cp -r "$ROOT/lib" "$WORK/home/lib"
cp "$ROOT"/tests/foreign/host/*.resid "$WORK/home/lib/host/"
for f in "$ROOT"/build/boot/rt*.ll; do ln -s "$f" "$WORK/home/"; done
export RESID_HOME="$WORK/home"
HOST="$RESID_HOME/lib/host"

pass=0; fail=0; skip=0
selected() {
    [ "${#FILTERS[@]}" -eq 0 ] && return 0
    for pat in "${FILTERS[@]}"; do [[ "$1" == *"$pat"* ]] && return 0; done
    return 1
}
ok() { pass=$((pass + 1)); echo "ok   $1"; }
no() { fail=$((fail + 1)); echo "FAIL $1: $2"; }
skipped() { skip=$((skip + 1)); echo "skip $1: $2"; }
# check NAME WANTED-STATUS WANTED-FILE CMD...: stdout and stderr together.
check() {
    local n="$1" want="$2" file="$3" rc=0; shift 3
    selected "$n" || return 0
    timeout 120 "$@" > "$WORK/$n.out" 2>&1 || rc=$?
    if [ "$rc" != "$want" ]; then no "$n" "exit $rc, not $want: $(tail -n 2 "$WORK/$n.out")"
    elif ! diff "$file" "$WORK/$n.out" > "$WORK/$n.diff"; then no "$n" "output differs"; sed -n 1,10p "$WORK/$n.diff"
    else ok "$n"; fi
}

# ── Builds, side by side ────────────────────────────────────────────────
build() { "$COMPILER" "$HOST/$1.resid" --target x86_64-linux-hosted -o "$WORK/$2" "${@:3}" > "$WORK/$2.log" 2>&1; }
"$CC" -shared -fPIC -O1 -o "$WORK/libt.so" "$ROOT/tests/foreign/lib.c" || { echo "cannot build lib.c"; exit 2; }
build engine engine & build engine engine_debug --profile debug & build vulkan vulkan & build fuzz fuzz & wait
for b in engine engine_debug vulkan fuzz; do
    [ -x "$WORK/$b" ] || no "build_$b" "$(grep -m1 -A2 error "$WORK/$b.log")"
done

# ── The engine ──────────────────────────────────────────────────────────
echo "resid: abort: t_poke wrote outside its buffers" > "$WORK/overrun"
for b in engine engine_debug; do
    [ -x "$WORK/$b" ] || continue
    check "$b" 0 "$ROOT/tests/foreign/engine.out" "$WORK/$b" "$WORK/libt.so"
    # A byte past a buffer and one before it hit a canary; one far off, the
    # page that faults (SIGSEGV).
    check "${b}_past" 122 "$WORK/overrun" "$WORK/$b" "$WORK/libt.so" past
    check "${b}_before" 122 "$WORK/overrun" "$WORK/$b" "$WORK/libt.so" before
    check "${b}_far" 139 /dev/null "$WORK/$b" "$WORK/libt.so" far
    echo "cannot open the library" > "$WORK/noopen"
    check "${b}_no_library" 3 "$WORK/noopen" "$WORK/$b" "$WORK/absent.so"
done

# Damaged requests, under four seeds: refused, or made safely.
printf '%s\n' "with words alone the same true" "both ways taken true, still answers true" > "$WORK/fuzzed"
for s in a aa aaa aaaa; do
    [ -x "$WORK/fuzz" ] && check "fuzz_${#s}" 0 "$WORK/fuzzed" "$WORK/fuzz" "$WORK/libt.so" "$s"
done

# ── Who may call ────────────────────────────────────────────────────────
# refused NAME CODE CMD...: the compiler fails with this error.
refused() {
    local n="$1" code="$2"; shift 2
    selected "$n" || return 0
    if "$@" > "$WORK/$n.log" 2>&1; then no "$n" "compiled"
    elif grep -q "error\[$code\]" "$WORK/$n.log"; then ok "$n"
    else no "$n" "not $code: $(grep -m1 error "$WORK/$n.log")"; fi
}
T="--target x86_64-linux-hosted"
refused static_target E0314 "$COMPILER" "$HOST/engine.resid" -o "$WORK/x1"
# The same text elsewhere, a directory that only looks like lib/host/ included.
mkdir -p "$WORK/other/lib/host"
cp "$HOST/engine.resid" "$HOST/foreign.resid" "$WORK/other/lib/host/"
refused lookalike E0313 "$COMPILER" "$WORK/other/lib/host/engine.resid" $T -o "$WORK/x2"
cat > "$HOST/names.resid" <<'R'
@requires(foreign, args)
Int main() { return resid_foreign_sym(1, args.get(1), "void()"); }
R
refused name_at_run_time E0313 "$COMPILER" "$HOST/names.resid" $T -o "$WORK/x3"
cat > "$HOST/types.resid" <<'R'
@requires(foreign)
Int main() { return resid_foreign_sym(1, "f", "void(struct)"); }
R
refused type_unknown E0313 "$COMPILER" "$HOST/types.resid" $T -o "$WORK/x4"
cat > "$HOST/grant.resid" <<'R'
Int main() { return resid_foreign_open("libc.so.6"); }
R
refused no_grant E0219 "$COMPILER" "$HOST/grant.resid" $T -o "$WORK/x5"

# ── Vulkan ──────────────────────────────────────────────────────────────
if selected vulkan && [ -x "$WORK/vulkan" ]; then
    lvp="$(ls /usr/share/vulkan/icd.d/lvp_icd*.json 2>/dev/null | sed -n 1p)"
    if [ -n "$lvp" ] && [ "${RESID_VK_ANY:-}" != 1 ]; then export VK_DRIVER_FILES="$lvp"; fi
    "$WORK/vulkan" libvulkan.so.1 > "$WORK/vk" 2>&1
    if grep -q "cannot be opened" "$WORK/vk"; then skipped vulkan "no Vulkan loader"
    elif grep -q "INCOMPATIBLE_DRIVER" "$WORK/vk"; then skipped vulkan "no Vulkan driver"
    else
        check vulkan 0 "$ROOT/tests/foreign/vulkan.out" "$WORK/vulkan" libvulkan.so.1
        # Again under Khronos's validation layer, whose messages would be
        # lines the expected output does not have.
        if ls /usr/share/vulkan/explicit_layer.d/*khronos_validation* > /dev/null 2>&1; then
            printf 'khronos_validation.%s\n' "debug_action = VK_DBG_LAYER_ACTION_LOG_MSG" "log_filename = stdout" "report_flags = error,warn" "validate_sync = true" > "$WORK/layer.txt"
            VK_LAYER_SETTINGS_PATH="$WORK/layer.txt" VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation \
                check vulkan_validated 0 "$ROOT/tests/foreign/vulkan.out" "$WORK/vulkan" libvulkan.so.1
        else skipped vulkan_validated "no validation layer"; fi
    fi
fi

# ── The generator ───────────────────────────────────────────────────────
GEN="$ROOT/tools/resid-vkgen"
if selected vkgen_check; then
    if "$GEN" --check > "$WORK/gen" 2>&1; then ok vkgen_check; else no vkgen_check "$(tail -n 1 "$WORK/gen")"; fi
fi
if selected vkgen_headers; then
    ver="$(sed -n 's/^#define VK_HEADER_VERSION \([0-9]*\).*/\1/p' /usr/include/vulkan/vulkan_core.h 2>/dev/null)"
    if [ "${ver:-0}" -lt 275 ]; then skipped vkgen_headers "no Vulkan headers of 1.3.275 or later"
    elif "$GEN" --headers /usr/include > "$WORK/hdr" 2>&1; then ok vkgen_headers
    else no vkgen_headers "$(tail -n 3 "$WORK/hdr")"; fi
fi
# gen NAME SED WHAT: with the registry (or the list) edited so, the
# generator says WHAT and writes nothing.
gen() {
    local n="$1" d="$WORK/gen_$1"
    selected "$n" || return 0
    cp -r "$ROOT/tools/vkgen" "$d"; mkdir "$d/out"
    sed -i "$3" "$d/$2"
    if cmp -s "$d/$2" "$ROOT/tools/vkgen/$2"; then no "$n" "the edit changed nothing"; return; fi
    if RESID_VKGEN_INPUT="$d" "$GEN" --write --out "$d/out" > "$d/log" 2>&1; then no "$n" "generated"
    elif ! grep -qF "$4" "$d/log"; then no "$n" "$(tail -n 1 "$d/log")"
    elif [ -n "$(ls "$d/out")" ]; then no "$n" "wrote files"
    else ok "$n"; fi
}
gen vkgen_function_pointer registry.xml 's|<type>VkBufferUsageFlags</type>|<type>PFN_vkVoidFunction</type>|' "no model for the type"
gen vkgen_unsized_pointer registry.xml 's|len="codeSize / 4"|len="codeSize / 3"|; s|altlen="codeSize / 4"|altlen="codeSize / 3"|' "no model for the length"
gen vkgen_bitfield registry.xml 's|\(<type>VkSharingMode</type> *<name>sharingMode</name>\)|\1:8|' "no model for"
gen vkgen_unknown_command commands.toml 's|^vkCreateBuffer = |vkCreateBufer = |' "not a command of the registry"
gen vkgen_destroy_unsaid commands.toml 's|{ ends = "buffer" }|{}|' "it ends handles"
gen vkgen_wrong_chain commands.toml 's|\["VkSemaphoreTypeCreateInfo"\]|["VkPhysicalDeviceFeatures2"]|' "does not let"
# A registry that says something else changes what is generated.
if selected vkgen_notices; then
    d="$WORK/notices"; cp -r "$ROOT/tools/vkgen" "$d"
    sed -i 's|name="VK_SHARING_MODE_CONCURRENT"|name="VK_SHARING_MODE_CONCURRENTLY"|' "$d/registry.xml"
    if RESID_VKGEN_INPUT="$d" "$GEN" --check > "$WORK/notices.log" 2>&1; then no vkgen_notices "no difference seen"; else ok vkgen_notices; fi
fi

echo "foreign: $pass passed, $fail failed, $skip skipped"
[ "$fail" -eq 0 ]
