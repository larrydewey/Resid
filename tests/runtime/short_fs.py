#!/usr/bin/python3
# short_fs.py MOUNTPOINT SIZE CUT MODE (tests/runtime/run.sh, short_end.resid)
# One read-only file, f.bin, of SIZE bytes by getattr (byte i is "A" + i % 26).
# Reads below CUT succeed. At or past CUT, MODE says what happens: "eio"
# fails with EIO, "eof" returns no bytes (a short file that claims SIZE),
# "eintr" fails with EINTR once per offset then works. direct_io: every
# read(2) reaches here.
import errno, stat, sys, time
from fusepy import FUSE, FuseOSError, Operations

MNT, SIZE, CUT, MODE = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
PAT = bytes(65 + i % 26 for i in range(26 * 630))
seen = set()

def content(off, n):
    out = bytearray()
    while n > 0:
        i = off % 26
        k = min(n, len(PAT) - i)
        out += PAT[i:i + k]; off += k; n -= k
    return bytes(out)

class F(Operations):
    def getattr(self, path, fh=None):
        now = time.time()
        if path == "/":
            return dict(st_mode=stat.S_IFDIR | 0o755, st_nlink=2, st_size=0, st_ctime=now, st_mtime=now, st_atime=now)
        if path == "/f.bin":
            return dict(st_mode=stat.S_IFREG | 0o444, st_nlink=1, st_size=SIZE, st_ctime=now, st_mtime=now, st_atime=now)
        raise FuseOSError(errno.ENOENT)
    def readdir(self, path, fh):
        return [".", "..", "f.bin"]
    def open(self, path, flags):
        if path != "/f.bin": raise FuseOSError(errno.ENOENT)
        return 0
    def read(self, path, size, offset, fh):
        if offset >= CUT:
            if MODE == "eio": raise FuseOSError(errno.EIO)
            if MODE == "eof": return b""
            if MODE == "eintr" and offset not in seen:
                seen.add(offset); raise FuseOSError(errno.EINTR)
        end = SIZE if MODE == "eintr" else min(CUT if offset < CUT else SIZE, SIZE)
        return content(offset, max(0, min(size, end - offset)))

if __name__ == "__main__":
    FUSE(F(), MNT, foreground=True, ro=True, direct_io=True, allow_other=True)
