#!/usr/bin/env bash
# Builds the GPU host (lib/host/gpu_host.resid) as resid-gpu-host in a
# RESID_HOME, where the compiler finds it to pin its SHA-256 in each program
# that opens a device (lib/gpu.resid). A rebuilt host is another host:
# programs built before run only with the one they pinned.
#
# Usage: tools/gpu/build-host.sh [RESID_HOME] [COMPILER]
#
# Defaults: this checkout's build/boot. Needs the system C library's
# development files, as any program for --target x86_64-linux-hosted.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HOME_DIR="$(realpath "${1:-$ROOT/build/boot}")"
COMPILER="${2:-$HOME_DIR/stage2.bin}"
if [ -d "$HOME_DIR/lib" ]; then SRC="$HOME_DIR/lib"; else SRC="$(realpath "$HOME_DIR/../../lib")"; fi
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
RESID_HOME="$HOME_DIR" "$COMPILER" "$SRC/host/gpu_host.resid" --target x86_64-linux-hosted -o "$W/resid-gpu-host" > "$W/log" 2>&1 \
    || { grep -m 3 -i error "$W/log" >&2 || tail -n 3 "$W/log" >&2; echo "build-host: failed" >&2; exit 1; }
mv -f "$W/resid-gpu-host" "$HOME_DIR/resid-gpu-host"
echo "built $HOME_DIR/resid-gpu-host"
