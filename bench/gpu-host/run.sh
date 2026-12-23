#!/bin/sh
# bench/gpu-host/run.sh — gate G1 of PLAN-gpu-host.md: what the GPU host
# costs, against its limits and against C calling Vulkan by itself.
#
#   bench/gpu-host/run.sh            (about four minutes)
#   bench/gpu-host/run.sh --quick    (one repeat of fewer frames)
#
# x86-64 Linux with four CPUs or more, a Vulkan 1.3 driver and its headers
# (Debian: libvulkan-dev). Close other programs; plug a laptop in. RESID_BOOT
# is the directory of a built compiler (default: this checkout's build/boot).
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
BOOT=${RESID_BOOT:-$ROOT/build/boot}
[ -x "$BOOT/stage2.bin" ] || { echo "no compiler in $BOOT; run ./setup.sh" >&2; exit 1; }
CC=${CC:-$(command -v clang || command -v cc)}
OUT=$(mktemp -d)
trap 'rm -rf "${OUT:?}"' EXIT
mkdir "$OUT/home"
cp -r "$ROOT/lib" "$OUT/home/lib"
cp "$HERE/host.resid" "$OUT/home/lib/host/bench_host.resid"
for f in rt.ll rt-hosted.ll; do ln -s "$BOOT/$f" "$OUT/home/$f"; done
export RESID_HOME="$OUT/home"
if [ -z "$RESID_SIGNING_KEY" ]; then
    for k in "$BOOT/keys/resid-ed25519.key" "$ROOT/keys/resid-ed25519.key" "$HOME/.resid/keys/resid-ed25519.key"; do
        [ -f "$k" ] && RESID_SIGNING_KEY=$k && export RESID_SIGNING_KEY && break
    done
fi
step() { "$@" > "$OUT/log" 2>&1 || { cat "$OUT/log" >&2; exit 1; }; }
step "$BOOT/stage2.bin" "$OUT/home/lib/host/bench_host.resid" --target x86_64-linux-hosted -o "$OUT/home/resid-gpu-host"
step "$BOOT/stage2.bin" "$HERE/program.resid" -o "$OUT/program"
python3 -I - "$ROOT/lib/host/boot_shaders.resid" > "$OUT/boot_compute.h" <<'P'
import re, sys
b = re.search(r'boot_compute\(\) \{\s*return \[(.*?)\]', open(sys.argv[1]).read(), re.S)[1]
print("static _Alignas(4) const unsigned char boot_compute[] = {" + b + "};")
P
step "$CC" -O2 -I"$OUT" "$HERE/baseline.c" -o "$OUT/baseline" -lvulkan
python3 -I "$HERE/report.py" "$OUT" "$@"
