#!/bin/bash
# short_end_ns.sh PROGRAM W (tests/runtime/run.sh, in `unshare -m`): a FUSE
# file (short_fs.py) that ends at 1 MiB but claims 2,000,000 bytes, at an
# ordinary path and under /sys (on a tmpfs over /sys/fs/cgroup, private to
# this mount namespace). Under /sys the short end is the end (lxcfs-style
# emulation); elsewhere it is a failure. Judged by /proc/self/fd/N while
# /proc is mounted, so spellings that only look like /proc or /sys
# (/sys/../, /proc/..//, /proc/self/root) and a symbolic link into /sys are
# judged by where the file is; then with /proc unmounted, by the opened
# path normalised as text (a link is judged by its own path).
P=$1; W=$2; HERE=$(cd "$(dirname "$0")" && pwd)
mount --make-rprivate /
mkdir -p "$W/plain"
mount -t tmpfs none /sys/fs/cgroup && mkdir -p /sys/fs/cgroup/lx || exit 3
python3 "$HERE/short_fs.py" "$W/plain" 2000000 1048576 eof > /dev/null 2>&1 &
python3 "$HERE/short_fs.py" /sys/fs/cgroup/lx 2000000 1048576 eof > /dev/null 2>&1 &
for _ in $(seq 1 50); do [ -e "$W/plain/f.bin" ] && [ -e /sys/fs/cgroup/lx/f.bin ] && break; sleep 0.1; done
ln -sf /sys/fs/cgroup/lx/f.bin "$W/lnk"
one() { echo "== $1"; "$P" "$2" | sed "s#$W#W#g"; }
for pass in mounted unmounted; do
    [ $pass = unmounted ] && umount -l /proc
    one "under /sys, /proc $pass" /sys/fs/cgroup/lx/f.bin
    one "ordinary path, /proc $pass" "$W/plain/f.bin"
    one "/sys/.. spelling, /proc $pass" "/sys/..$W/plain/f.bin"
    one "/proc/..// spelling, /proc $pass" "/proc/..//$W/plain/f.bin"
    one "./ and // spelling, /proc $pass" "$W/plain/.//f.bin"
    one "symbolic link into /sys, /proc $pass" "$W/lnk"
    [ $pass = mounted ] && one "/proc/self/root spelling, /proc $pass" "/proc/self/root$W/plain/f.bin"
done
fusermount -u "$W/plain"; fusermount -u /sys/fs/cgroup/lx
