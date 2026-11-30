#!/bin/bash
# short_end_ns.sh PROGRAM W (tests/runtime/run.sh, in `unshare -m`): a FUSE
# file (short_fs.py) that ends at 1 MiB but claims 2,000,000 bytes, at an
# ordinary path and under /sys (on a tmpfs over /sys/fs/cgroup, private to
# this mount namespace), each read with /proc unmounted: the path the
# program opened decides (path_hint), not /proc/self/fd/N. Under /sys the
# short end is the end (lxcfs-style emulation); elsewhere it is a failure.
P=$1; W=$2; HERE=$(cd "$(dirname "$0")" && pwd)
mount --make-rprivate /
mkdir -p "$W/plain"
mount -t tmpfs none /sys/fs/cgroup && mkdir -p /sys/fs/cgroup/lx || exit 3
python3 "$HERE/short_fs.py" "$W/plain" 2000000 1048576 eof > /dev/null 2>&1 &
python3 "$HERE/short_fs.py" /sys/fs/cgroup/lx 2000000 1048576 eof > /dev/null 2>&1 &
for _ in $(seq 1 50); do [ -e "$W/plain/f.bin" ] && [ -e /sys/fs/cgroup/lx/f.bin ] && break; sleep 0.1; done
umount -l /proc
echo "== under /sys, /proc unmounted"; "$P" /sys/fs/cgroup/lx/f.bin
echo "== ordinary path, /proc unmounted"; "$P" "$W/plain/f.bin" | sed "s#$W#W#g"
fusermount -u "$W/plain"; fusermount -u /sys/fs/cgroup/lx
