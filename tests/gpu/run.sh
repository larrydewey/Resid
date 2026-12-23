#!/usr/bin/env bash
# The GPU host's launcher and confinement (PLAN-gpu-host.md §8,
# runtime/rt/gpu_launch.resid and gpu_host.resid): tests/gpu/launch.c plays
# the program, against the real host (lib/host/gpu_host.resid) on this
# machine's Vulkan driver, and against one with no driver that makes the
# system calls a test asks for (host/selftest.resid).
#
# Then programs of their own (tests/gpu/prog, through lib/gpu.resid): against
# the real host, one that lies (host/forger.c), and the host's half of the
# wire against a program that breaks the protocol.
#
# Usage: tests/gpu/run.sh [-c COMPILER] [FILTER...]
#
# The real host's cases are skipped without a Vulkan driver, the
# validation layer's without the layer, the unprivileged one without root.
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
CC="$(command -v clang-22 || command -v clang)"
HERE="$ROOT/tests/gpu"
"$ROOT/tools/resid-gpugen" --check || exit 1
RT="${RESID_RT:-$ROOT/build/boot}"
mkdir -p "$WORK/home" "$WORK/real" "$WORK/self" "$WORK/bare" "$WORK/serve" "$WORK/forged" "$WORK/upload"
cp -r "$ROOT/lib" "$WORK/home/lib"
cp "$HERE"/host/*.resid "$WORK/home/lib/host/"
sed '/if (!resid_foreign_lockdown(/d' "$ROOT/lib/host/boot.resid" > "$WORK/home/lib/host/boot_plain.resid"
for f in "$RT"/rt*.ll; do ln -s "$f" "$WORK/home/"; done
export RESID_HOME="$WORK/home"

pass=0; fail=0; skip=0
selected() {
    [ "${#FILTERS[@]}" -eq 0 ] && return 0
    for pat in "${FILTERS[@]}"; do [[ "$1" == *"$pat"* ]] && return 0; done
    return 1
}
ok() { pass=$((pass + 1)); echo "ok   $1"; }
no() { fail=$((fail + 1)); echo "FAIL $1: $2"; }
skipped() { selected "$1" && { skip=$((skip + 1)); echo "skip $1: $2"; }; }
# check NAME WANTED-FILE CMD...: exit 0 and this output.
check() {
    local n="$1" want="$2" rc=0; shift 2
    selected "$n" || return 0
    timeout 120 "$@" > "$WORK/$n.out" 2>&1 || rc=$?
    if [ "$rc" != 0 ]; then no "$n" "exit $rc: $(tail -n 2 "$WORK/$n.out")"
    elif ! diff "$want" "$WORK/$n.out" > "$WORK/$n.diff"; then no "$n" "output differs"; sed -n 1,10p "$WORK/$n.diff"
    else ok "$n"; fi
}
# A file of these lines, its name printed.
says() { local f; f="$(mktemp "$WORK/want.XXXXXX")"; printf '%s\n' "$@" > "$f"; echo "$f"; }

# ── Builds, side by side ────────────────────────────────────────────────
host() { "$COMPILER" "$RESID_HOME/lib/host/$1.resid" --target x86_64-linux-hosted -o "$2" > "$WORK/$1.log" 2>&1; }
host gpu_host "$WORK/real/resid-gpu-host" & host selftest "$WORK/self/resid-gpu-host" & host validate "$WORK/validate" &
host server "$WORK/serve/resid-gpu-host" & host upload "$WORK/upload/resid-gpu-host" & "$CC" -O2 -w "$HERE/host/forger.c" -o "$WORK/forged/resid-gpu-host" > "$WORK/forger.log" 2>&1 &
"$CC" -O2 -w -Wno-override-module "$HERE/launch.c" "$RT/rt.ll" -o "$WORK/launch" -lm -lpthread > "$WORK/launch.log" 2>&1 & wait
for b in real/resid-gpu-host:gpu_host self/resid-gpu-host:selftest validate:validate launch:launch serve/resid-gpu-host:server forged/resid-gpu-host:forger upload/resid-gpu-host:upload; do
    [ -x "$WORK/${b%:*}" ] || no "build_${b#*:}" "$(grep -m1 -A2 error "$WORK/${b#*:}.log")"
done
[ "$fail" = 0 ] || { echo "gpu: $pass passed, $fail failed, $skip skipped"; exit 1; }
cp "$WORK/launch" "$WORK/real/"; cp "$WORK/launch" "$WORK/self/"; cp "$WORK/launch" "$WORK/bare/"; cp "$WORK/launch" "$WORK/serve/"
# Programs, each pinning the host of the RESID_HOME it is built in.
prog() { # NAME HOST-DIRECTORY
    RESID_HOME="$WORK/$2" "$COMPILER" "$HERE/prog/$1.resid" -o "$WORK/$2/$1" > "$WORK/$2-$1.log" 2>&1 || no "build_$2_$1" "$(grep -m1 -A2 error "$WORK/$2-$1.log")"
}
for d in real serve forged upload; do
    ln -s "$WORK/home/lib" "$WORK/$d/lib"
    for f in "$RT"/rt*.ll; do ln -s "$f" "$WORK/$d/"; done
done
prog use real & prog use serve & prog confined serve & prog jobs serve & prog codec serve & prog forged forged & prog fuzz forged & prog upload upload & wait
[ -x "$WORK/real/use" ] && [ -x "$WORK/serve/use" ] && [ -x "$WORK/serve/confined" ] && [ -x "$WORK/serve/jobs" ] && [ -x "$WORK/serve/codec" ] && [ -x "$WORK/forged/forged" ] && [ -x "$WORK/forged/fuzz" ] && [ -x "$WORK/upload/upload" ] || no build_programs "see above"
sha() { sha256sum "$1" | cut -c1-64; }
REAL="$(sha "$WORK/real/resid-gpu-host")"; SELF="$(sha "$WORK/self/resid-gpu-host")"; SERVE="$(sha "$WORK/serve/resid-gpu-host")"

# ── Starting one ────────────────────────────────────────────────────────
A_HOST="$(says 'a host' 'closed: exit 0')"
check open "$A_HOST" "$WORK/self/launch" "$SELF" open
# The install's path, when there is none beside the program.
check open_installed "$A_HOST" "$WORK/bare/launch" "$SELF" open "$WORK/self/resid-gpu-host"
check no_image "$(says 'no host: 4')" "$WORK/bare/launch" "$SELF" open
check wrong_image "$(says 'no host: 5')" "$WORK/self/launch" "$REAL" open
check launcher_traced "$(says 'no host: 3')" "$WORK/self/launch" "$SELF" traced
check wrong_parent "$(says 'started: 0' 'host: exit 124')" "$WORK/self/launch" "$SELF" parent
check swapped_socket "$(says 'started: 0' 'host: exit 124')" "$WORK/self/launch" "$SELF" socket
check by_hand "$(says 124)" sh -c '"$1"; echo $?' - "$WORK/self/resid-gpu-host"
check many "$(says '8 hosts at once' 'kill the last: 0' 'one more: 0')" "$WORK/self/launch" "$SELF" many
check program_confined "$(says 'confined: 1' 'a host' 'kill: 0' 'host: killed by signal 9')" "$WORK/self/launch" "$SELF" confined
echo 0 > "$WORK/yama0"; echo 1 > "$WORK/yama1"
check secret_without_yama "$(says 'no host: 2')" "$WORK/self/launch" "$SELF" secret - "$WORK/yama0"
check secret_with_yama "$A_HOST" "$WORK/self/launch" "$SELF" secret - "$WORK/yama1"

# ── Ending one ──────────────────────────────────────────────────────────
check stuck_host "$(says 'an answer in 300 ms: no' 'running: 1' 'kill: 0' 'stuck: killed by signal 9' 'another: yes, the old one -1')" "$WORK/self/launch" "$SELF" stuck
check launcher_killed "$(says "the host's end: closed" 'the host: gone' 'another: 1')" "$WORK/self/launch" "$SELF" no_launcher
# The program ends, by itself or by SIGKILL, with its host running.
orphan() {
    selected "$1" || return 0
    local p; p="$("$WORK/self/launch" "$SELF" orphan "${@:2}" 2>/dev/null | head -n 1)"
    [[ "$p" =~ ^[0-9]+$ ]] || { no "$1" "no host"; return; }
    for _ in $(seq 100); do kill -0 "$p" 2>/dev/null || { ok "$1"; return; }; sleep 0.05; done
    no "$1" "its host still runs after 5 s"
}
orphan program_exits
orphan program_killed - x

# ── What a host may do ──────────────────────────────────────────────────
check calls "$HERE/calls.out" "$WORK/self/launch" "$SELF" calls
check calls_that_kill "$HERE/killed.out" "$WORK/self/launch" "$SELF" killed

# ── The wire ────────────────────────────────────────────────────────────
check codec "$HERE/codec.out" "$WORK/serve/codec"
# A program that breaks the protocol, and random commands and rings.
check hostile_program "$HERE/hostile.out" "$WORK/serve/launch" "$SERVE" hostile
for seed in 1 "$((RANDOM + 2))"; do
    [ "$seed" = 1 ] || echo "     (seed $seed)"
    check "hostile_random_$([ "$seed" = 1 ] && echo fixed || echo new)" "$(says 'random commands: all answered' 'random rings: 40 of 40, ended another way: 0')" "$WORK/serve/launch" "$SERVE" hostile_random - "$seed"
done

# ── Programs (lib/gpu.resid) ────────────────────────────────────────────
check use "$HERE/use.out" "$WORK/serve/use"
check jobs "$(says 40)" "$WORK/serve/jobs" 500 10
check upload "$(says 'all of it: done' "three bytes over a page's end: done" 'past the arena: out of range' 'past the memory: out of range' 'back as it went: true' 'fifteen wrong ones refused: done' 'closed true')" "$WORK/upload/upload"
check program_confined_uses "$(says 'confined: 1' '[1, 2, 3], closed true')" "$WORK/serve/confined"
if selected pinned; then
    # Another host in the pinned one's place is not run, and a program
    # with none to pin is not built.
    mkdir "$WORK/swapped" "$WORK/none"; cp "$WORK/serve/confined" "$WORK/swapped/"; cp "$WORK/forged/resid-gpu-host" "$WORK/swapped/"
    ln -s "$WORK/home/lib" "$WORK/none/lib"; ln -s "$RT/rt.ll" "$WORK/none/"
    check pinned "$(says 'confined: 1' 'no GPU host: the host file is not the one this program was built with')" "$WORK/swapped/confined"
    RESID_HOME="$WORK/none" "$COMPILER" "$HERE/prog/confined.resid" -o "$WORK/none/p" > "$WORK/none.log" 2>&1
    grep -q "there is no GPU host to pin at .*tools/gpu/build-host.sh builds it" "$WORK/none.log" && ok pinned_none || no pinned_none "$(tail -n 1 "$WORK/none.log")"
    python3 -I -c 'import sys; sys.exit(b"hgpu-host" + b"X " + bytes.fromhex(sys.argv[2]) not in open(sys.argv[1], "rb").read())' "$WORK/serve/confined.resid-prov.cbor" "$SERVE" && ok pinned_recorded || no pinned_recorded "not in the provenance record"
fi
# A host that lies: the device is lost, and the program goes on with
# another. Mode 0 tells the truth.
lie() {
    local o; o="$(timeout 60 "$WORK/forged/forged" "$1" 2>&1)" || { echo "exit $?: $o"; return; }
    [ "$1" = 0 ] && local want='done / done / done / closed' || local want='done / *the GPU device is lost / lost at close'
    # shellcheck disable=SC2053
    [[ "${o%%$'\n'*}" == $want && "${o#*$'\n'}" == 'done / done / done / closed' ]] || echo "$o"
}
export -f lie; export WORK
LIES="$(sed -n 's/^        case \([0-9]*\):.*/\1/p' "$HERE/host/forger.c") 35 36 37 38"
[ "$(echo $LIES | wc -w)" -ge 38 ] || no lies "only: $LIES"
if selected lie; then
    for m in $LIES; do echo "$m"; done | xargs -P 8 -I{} bash -c 'lie {} > "$WORK/lie.{}"'
    for m in $LIES; do [ -s "$WORK/lie.$m" ] && no "lie_$m" "$(cat "$WORK/lie.$m")" || ok "lie_$m"; done
fi
check fuzz_host "$(says 'all rounds: true' 'some lost: true')" "$WORK/forged/fuzz" 40

# ── The real one ────────────────────────────────────────────────────────
READY="$(says 'ready: Vulkan 1.3 or later yes, a name yes' 'threads: more than one yes, all confined yes' 'closed: exit 0')"
timeout 60 "$WORK/validate" > "$WORK/plain" 2>&1
if [ "$(tail -n 1 "$WORK/plain")" != started ]; then
    for n in real_host real_host_unprivileged real_host_used validation; do skipped "$n" "no Vulkan driver: $(tail -n 1 "$WORK/plain")"; done
else
    check real_host "$READY" "$WORK/real/launch" "$REAL" ready
    check real_host_used "$HERE/use.out" "$WORK/real/use"
    if [ "$(id -u)" = 0 ] && command -v setpriv > /dev/null; then
        # Not root, the host is non-dumpable from its first instruction.
        chmod 755 "$WORK" "$WORK/real"
        check real_host_unprivileged "$READY" setpriv --reuid 65534 --regid 65534 --clear-groups "$WORK/real/launch" "$REAL" ready
    else skipped real_host_unprivileged "needs root and setpriv"; fi
    if compgen -G "/usr/share/vulkan/explicit_layer.d/*khronos_validation*" > /dev/null || compgen -G "/etc/vulkan/explicit_layer.d/*khronos_validation*" > /dev/null; then
        check validation "$(says started)" env VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation VK_LAYER_ENABLES=VK_VALIDATION_FEATURE_ENABLE_SYNCHRONIZATION_VALIDATION_EXT "$WORK/validate"
    else skipped validation "no Khronos validation layer"; fi
fi

echo "gpu: $pass passed, $fail failed, $skip skipped"
[ "$fail" = 0 ]
