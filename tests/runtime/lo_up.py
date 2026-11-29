"""Bring the loopback interface up (SIOCSIFFLAGS, IFF_UP | IFF_RUNNING),
for a fresh network namespace on a system without `ip`."""
import fcntl
import socket
import struct

s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
fcntl.ioctl(s, 0x8914, struct.pack("16sH14s", b"lo", 0x1 | 0x40, b""))
