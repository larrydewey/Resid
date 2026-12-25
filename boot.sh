#!/usr/bin/env bash
# Resid boot build + self-hosting fixed-point verification (cargo-free).
#
# Default flow — no Rust anywhere:
#   1. clang links the committed seed build/boot/seed.ll -> stage1.bin
#   2. stage1 compiles the driver source  -> stage2.ll (must byte-match seed)
#   3. stage2 compiles the driver source  -> stage3.ll
#   4. stage3.ll must be byte-identical to stage2.ll (fixed point)
#   5. CLI smoke-test
#
# Re-seeding (only needed when the compiler source changes the fixed point):
#   ./boot.sh --bootstrap-from-self  rebuild stage2.ll/stage2.bin using the
#                                    CURRENT committed seed as the starting
#                                    compiler, no Rust anywhere. A source
#                                    change doesn't take full effect in one
#                                    round -- the compiler that compiled the
#                                    new source doesn't yet BEHAVE per that
#                                    new source until it's compiled AGAIN by
#                                    the result -- so this iterates
#                                    stage1->stage2->stage3->... up to
#                                    MAX_SELF_ROUNDS, comparing consecutive
#                                    outputs, until two consecutive rounds
#                                    match.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SRC="${SCRIPT_DIR}/compiler/driver.resid"
OUT="${SCRIPT_DIR}/build/boot"
SEED_LL="${OUT}/seed.ll"
# The Resid runtime (runtime/rt/), lowered to IR by the compiler itself;
# committed like the seed and linked into every binary.
RT_SRC="runtime/rt/rt.resid" # relative: symbol names follow the import path
RT_LL="${OUT}/rt.ll"
# The same runtime lowered for AArch64 (--target aarch64), also committed.
RT_A64_LL="${OUT}/rt-aarch64.ll"
# And for the hosted target (--target x86_64-linux-hosted), which links the
# system C library: its own entry file, runtime/rt/rt_hosted.resid.
RT_HOST_LL="${OUT}/rt-hosted.ll"
# And for the Hafen microkernel (--target x86_64-hafen, PLAN-hafen-target.md):
# runtime/rt/rt_hafen.resid.
RT_HAFEN_LL="${OUT}/rt-hafen.ll"

# Force stdlib resolution to this checkout's freshly-synced build/boot/
export RESID_HOME="${OUT}"
BOOTSTRAP_SELF=0
[ "${1:-}" = "--bootstrap-from-self" ] && BOOTSTRAP_SELF=1

mkdir -p "$OUT"
cd "$SCRIPT_DIR"

step() { echo -e "\033[1;34m==>\033[0m $*"; }
ok()   { echo -e "  \033[0;32m✓\033[0m $*"; }
die()  { echo -e "  \033[0;31m✗\033[0m $*"; exit 1; }

# An install (install.sh) that already exists is refreshed after every
# successful build or reseed, so ~/.resid never runs a stale compiler or
# runtime; RESID_NO_INSTALL_REFRESH=1 skips it.
refresh_install() {
    local target="${RESID_INSTALL:-$HOME/.resid}"
    [ "${RESID_NO_INSTALL_REFRESH:-0}" = "1" ] && return 0
    [ -x "$target/bin/residc" ] || return 0
    step "Refreshing the install in $target"
    "${SCRIPT_DIR}/install.sh" > "${OUT}/install.log" 2>&1 || die "install refresh failed (see build/boot/install.log)"
    ok "install refreshed"
}

# Optimization level for linking the compiler binaries (RESID_OPT=-O0 for a
# fast, unoptimized bootstrap). Programs the compiler builds take -O<n> on
# its own command line instead, also defaulting to -O2.
RESID_OPT="${RESID_OPT:--O2}"

link_clang() { # link_clang <ll> <out-bin>
    # IR with its own process entry links without the C library; an older
    # seed (before _start) still links against it.
    if grep -q "^define void @_start" "$1"; then
        clang "$RESID_OPT" -static-pie -nostdlib "$1" "$RT_LL" -lgcc -o "$2" -Wno-override-module
    else
        clang "$RESID_OPT" -no-pie "$1" "$RT_LL" -o "$2" -Wno-override-module -pthread
    fi
}

build_rt() { # build_rt <compiler> <out-base> [target]: runtime IR to <out-base>.ll
    # Diagnostics and aborts go to STDOUT, so a progress stream cannot be
    # piped to /dev/null without also swallowing the reason a build failed.
    # Log it, and on failure show the tail and the exit status (124 = the
    # timeout, not the compiler).
    local rc=0
    local log="${2}.log"
    local src="$RT_SRC"
    case "${3:-}" in *-hosted) src="${RT_SRC%rt.resid}rt_hosted.resid" ;; *-hafen) src="${RT_SRC%rt.resid}rt_hafen.resid" ;; esac
    timeout 7200 "$1" "$src" --runtime-module ${3:+--target "$3"} -o "$2" > "$log" 2>&1 || rc=$?
    if [ "$rc" -ne 0 ]; then
        [ "$rc" -eq 124 ] && echo "  (no exit after 900s — raise the timeout in build_rt)" >&2
        tail -40 "$log" >&2
        die "runtime module failed to compile (exit ${rc}, full log: ${log})"
    fi
    rm -f "$log"
}

# Release builds must be signed (spec §33.1). Without a configured key,
# generate a throwaway one under build/boot/keys with the given compiler
# (a compiler that predates keygen doesn't need one).
ensure_key() { # ensure_key <compiler>
    [ -n "${RESID_SIGNING_KEY:-}" ] && return 0
    [ -f "${SCRIPT_DIR}/keys/resid-ed25519.key" ] && return 0
    if [ ! -f "${OUT}/keys/resid-ed25519.key" ]; then
        "$1" keygen "${OUT}/keys" >/dev/null 2>&1 || return 0
    fi
    [ -f "${OUT}/keys/resid-ed25519.key" ] || return 0
    export RESID_SIGNING_KEY="${OUT}/keys/resid-ed25519.key"
    export RESID_VERIFY_PUB="$(cat "${OUT}/keys/resid-ed25519.pub")"
}

# ── Re-seed path: iterate the self-hosted compiler to a new fixed point ──
MAX_SELF_ROUNDS=10
if [ "$BOOTSTRAP_SELF" -eq 1 ]; then
    step "Bootstrap: reseeding from the self-hosted compiler (no Rust)"
    [ -f "$SEED_LL" ] || die "missing committed seed $SEED_LL (restore it from git)"
    link_clang "$SEED_LL" "${OUT}/stage1.bin"
    PREV_LL="${OUT}/seed.ll"
    PREV_BIN="${OUT}/stage1.bin"
    i=1
    while [ "$i" -le "$MAX_SELF_ROUNDS" ]; do
        # The compiler links to -o itself and writes its IR to <out>.ll,
        # so each round hands us both a binary and the IR to compare.
        NEXT_BIN="${OUT}/reseed_round${i}.bin"
        NEXT_LL="${NEXT_BIN}.ll"
        ensure_key "$PREV_BIN"
        # The runtime first: the round's binary links the runtime its
        # compiler lowers.
        build_rt "$PREV_BIN" "${OUT}/reseed_rt${i}"
        build_rt "$PREV_BIN" "${OUT}/reseed_rta${i}" aarch64
        build_rt "$PREV_BIN" "${OUT}/reseed_rth${i}" x86_64-linux-hosted
        build_rt "$PREV_BIN" "${OUT}/reseed_rtf${i}" x86_64-hafen
        RT_SAME=0
        cmp -s "${OUT}/reseed_rt${i}.ll" "$RT_LL" && cmp -s "${OUT}/reseed_rta${i}.ll" "$RT_A64_LL" && cmp -s "${OUT}/reseed_rth${i}.ll" "$RT_HOST_LL" && cmp -s "${OUT}/reseed_rtf${i}.ll" "$RT_HAFEN_LL" && RT_SAME=1
        cp "${OUT}/reseed_rt${i}.ll" "$RT_LL"
        cp "${OUT}/reseed_rta${i}.ll" "$RT_A64_LL"
        cp "${OUT}/reseed_rth${i}.ll" "$RT_HOST_LL"
        cp "${OUT}/reseed_rtf${i}.ll" "$RT_HAFEN_LL"
        # The compiler pins the runtime and the verify closure
        # (compiler/verify_pins.resid): regenerate before compiling.
        if command -v python3 >/dev/null 2>&1; then python3 tools/attest/verify_pins.py --write > /dev/null; fi
        timeout 600 "$PREV_BIN" "$SRC" -o "$NEXT_BIN" --runtime-internals
        [ -f "$NEXT_LL" ] || die "round $i produced no output"
        if cmp -s "$PREV_LL" "$NEXT_LL" && [ "$RT_SAME" -eq 1 ]; then
            ok "converged after $i round$([ "$i" -eq 1 ] && echo "" || echo "s")"
            cp "$NEXT_LL" "$SEED_LL"
            link_clang "$SEED_LL" "${OUT}/stage2.bin"
            rm -f "${OUT}"/reseed_round*.ll "${OUT}"/reseed_round*.bin "${OUT}"/reseed_rt*.ll
            ok "stage2 seeded from the self-hosted compiler"
            refresh_install
            echo ""
            echo "Verify with a clean ./boot.sh (no args) and commit the new seed:"
            echo "  git add -f build/boot/seed.ll build/boot/rt.ll build/boot/rt-aarch64.ll build/boot/rt-hosted.ll build/boot/rt-hafen.ll build/boot/stage2.bin && git commit"
            exit 0
        fi
        PREV_LL="$NEXT_LL"
        PREV_BIN="$NEXT_BIN"
        i=$((i + 1))
    done
    rm -f "${OUT}"/reseed_round*.ll "${OUT}"/reseed_round*.bin
    die "did not converge after ${MAX_SELF_ROUNDS} rounds — likely a genuinely new language construct the old seed can't parse at all (not just new behavior); reseed in two steps (old source first)"
fi

# ── 0. the verify closure's pins are current ─────────────────────────────
if command -v python3 >/dev/null 2>&1; then
    step "verify closure: compiler/verify_pins.resid matches lib/verify/ and the runtime"
    python3 tools/attest/verify_pins.py > /dev/null || die "compiler/verify_pins.resid is stale: run tools/attest/verify_pins.py --write, then ./boot.sh --bootstrap-from-self"
    ok "pins current"
fi

# ── 1. stage1 from committed seed ────────────────────────────────────────
step "stage1: clang from committed seed.ll"
[ -f "$SEED_LL" ] || die "missing committed seed $SEED_LL (restore it from git)"
link_clang "$SEED_LL" "${OUT}/stage1.bin"
ok "stage1 linked"

step "runtime: stage1 lowers runtime/rt/ (must byte-match build/boot/rt.ll)"
# Lowering the runtime is a release build too: the key comes first.
ensure_key "${OUT}/stage1.bin"
build_rt "${OUT}/stage1.bin" "${OUT}/rt_check"
cmp -s "${OUT}/rt_check.ll" "$RT_LL" || die "runtime IR differs from build/boot/rt.ll — runtime or compiler source changed; re-seed with --bootstrap-from-self"
build_rt "${OUT}/stage1.bin" "${OUT}/rta_check" aarch64
cmp -s "${OUT}/rta_check.ll" "$RT_A64_LL" || die "AArch64 runtime IR differs from build/boot/rt-aarch64.ll — re-seed with --bootstrap-from-self"
build_rt "${OUT}/stage1.bin" "${OUT}/rth_check" x86_64-linux-hosted
cmp -s "${OUT}/rth_check.ll" "$RT_HOST_LL" || die "hosted runtime IR differs from build/boot/rt-hosted.ll — re-seed with --bootstrap-from-self"
build_rt "${OUT}/stage1.bin" "${OUT}/rtf_check" x86_64-hafen
cmp -s "${OUT}/rtf_check.ll" "$RT_HAFEN_LL" || die "Hafen runtime IR differs from build/boot/rt-hafen.ll — re-seed with --bootstrap-from-self"
ok "runtime IR reproduced (x86-64, AArch64, hosted and Hafen)"

# ── 2. stage1 -> stage2 (must reproduce the committed seed) ──────────────
# The compiler links to -o itself and writes its IR to <out>.ll, so each
# stage yields both a ready-to-run binary and the IR to compare.
step "stage2: stage1 compiles the driver source"
ensure_key "${OUT}/stage1.bin"
timeout 600 "${OUT}/stage1.bin" "$SRC" -o "${OUT}/stage2.bin" --runtime-internals
[ -f "${OUT}/stage2.bin.ll" ] || die "stage1 produced no output"
if cmp -s "${OUT}/stage2.bin.ll" "$SEED_LL"; then
    HASH=$(sha256sum "$SEED_LL" | cut -c1-16)
    ok "reproduced committed seed exactly (sha256 ${HASH})"
else
    diff "${OUT}/stage2.bin.ll" "$SEED_LL" | head -20 || true
    die "reproduced IR differs from committed seed — compiler source changed; re-seed with --bootstrap-from-self and commit the new seed"
fi
[ -x "${OUT}/stage2.bin" ] || die "stage1 produced no linked stage2 binary"
ok "stage2 linked"

# ── 3+4. stage2 -> stage3, fixed-point check ─────────────────────────────
step "stage3: stage2 compiles the driver source"
ensure_key "${OUT}/stage2.bin"
timeout 600 "${OUT}/stage2.bin" "$SRC" -o "${OUT}/stage3.bin" --runtime-internals
[ -f "${OUT}/stage3.bin.ll" ] || die "stage2 produced no output"
ok "stage3 emitted"

step "Fixed-point check: stage2 output == stage3 output"
if cmp -s "${OUT}/stage2.bin.ll" "${OUT}/stage3.bin.ll"; then
    HASH=$(sha256sum "${OUT}/stage2.bin.ll" | cut -c1-16)
    ok "deterministic (sha256 ${HASH})"
else
    diff "${OUT}/stage2.bin.ll" "${OUT}/stage3.bin.ll" | head -20 || true
    die "FIXED POINT BROKEN: stage2 and stage3 outputs differ"
fi

# ── smoke: stage2 CLI compiles, links and runs a program ─────────────────
step "Smoke: stage2 CLI compiles + links + runs"
cat > /tmp/resid_smoke.resid <<'SMOKE_EOF'
Int add(Int a, Int b) { return a + b; }
Int main() {
    expect(add(2, 3)).toEqual(5);
    println("smoke test passed");
    return 0;
}
SMOKE_EOF
timeout 120 "${OUT}/stage2.bin" /tmp/resid_smoke.resid -o "${OUT}/smoke.bin" >/dev/null
[ -x "${OUT}/smoke.bin" ] || die "smoke did not produce a linked binary"
RESULT="$("${OUT}/smoke.bin")"
echo "$RESULT" | grep -q "smoke test passed" || die "smoke output was '$RESULT'"
ok "smoke output correct"
"${OUT}/stage2.bin" verify "${OUT}/smoke.bin" >/dev/null || die "smoke binary failed provenance verification"
ok "smoke binary provenance verified"

# AArch64: cross-compiled when compiler-rt's builtins are at hand
# (tools/aarch64-builtins.sh), and run when the host can execute it.
if [ -f "${OUT}/aarch64/libclang_rt.builtins.a" ] || [ -n "${RESID_AARCH64_BUILTINS:-}" ]; then
    step "Smoke: stage2 cross-compiles for AArch64"
    timeout 300 "${OUT}/stage2.bin" /tmp/resid_smoke.resid --target aarch64 -o "${OUT}/smoke-a64.bin" >/dev/null
    [ -x "${OUT}/smoke-a64.bin" ] || die "AArch64 smoke did not produce a linked binary"
    if RESULT="$("${OUT}/smoke-a64.bin" 2>/dev/null)"; then
        echo "$RESULT" | grep -q "smoke test passed" || die "AArch64 smoke output was '$RESULT'"
        ok "AArch64 smoke output correct"
    else
        ok "AArch64 smoke linked (this host cannot run it: no qemu-user binfmt)"
    fi
fi

step "Generating build/boot/residc wrapper"
cat > "${OUT}/residc" <<'WRAPPER_EOF'
#!/usr/bin/env bash
# Cargo-free CLI wrapper: passes arguments straight to the self-hosted
# stage2 compiler, which links the Resid runtime (rt.ll next to it).
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
export RESID_HOME="${RESID_HOME:-$SCRIPT_DIR}"
exec "$SCRIPT_DIR/stage2.bin" "$@"
WRAPPER_EOF
chmod +x "${OUT}/residc"
ok "residc wrapper written"

# The GPU host links the system C library, so a machine without its
# development files has none, and only programs that open a GPU miss it.
step "GPU host (tools/gpu/build-host.sh)"
if "${SCRIPT_DIR}/tools/gpu/build-host.sh" "${OUT}" "${OUT}/stage2.bin" > "${OUT}/gpu-host.log" 2>&1; then
    ok "resid-gpu-host written"
else
    rm -f "${OUT}/resid-gpu-host"
    ok "none: $(tail -n 2 "${OUT}/gpu-host.log" | head -n 1) (programs that use lib/gpu.resid do not build)"
fi
refresh_install

echo ""
echo "Self-hosting verified: fixed point holds (no Rust in the build path)."