"""A DNS server for resolve_hosts.resid: on 127.0.0.1:53, names with more
addresses than the runtime used to keep (two), CNAMEs, a repeated record,
and NXDOMAIN for every other name. Prints "ready" once bound, then each
name asked with its type, and exits after argv[1] seconds."""
import socket
import struct
import sys
import time


def v4(*xs):
    return [bytes(x) for x in xs]


def lo(n):
    return bytes([127, 0, 0, n])


A, AAAA, CNAME = 1, 28, 5
ZONE = {
    # 20 A records and 3 AAAA (one IPv4-mapped): 16 A are kept.
    "many.test": {A: [lo(n) for n in range(2, 22)],
                  AAAA: [socket.inet_pton(socket.AF_INET6, a) for a in ("fd00::a", "fd00::b", "::ffff:127.0.0.99")]},
    # The listener's address third: reached only when more than two are kept.
    "third.test": {A: [lo(2), lo(3), lo(1)]},
    # The listener's address 17th: past the 16 IPv4 addresses kept.
    "past.test": {A: [lo(n) for n in range(2, 18)] + [lo(1)]},
    "dup.test": {A: [lo(5), lo(5), lo(6)]},
}
CNAMES = {"cname.test": "third.test"}


def name_bytes(name):
    return b"".join(bytes([len(l)]) + l.encode() for l in name.split(".")) + b"\0"


s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(("127.0.0.1", 53))
s.settimeout(0.2)
print("ready", flush=True)
end = time.time() + float(sys.argv[1])
while time.time() < end:
    try:
        q, peer = s.recvfrom(512)
    except socket.timeout:
        continue
    p, labels = 12, []
    while q[p]:
        labels.append(q[p + 1:p + 1 + q[p]].decode())
        p += 1 + q[p]
    name = ".".join(labels).lower()
    qtype = struct.unpack(">H", q[p + 1:p + 3])[0]
    question = q[12:p + 5]
    print(name, qtype, flush=True)
    answers, owner = [], b"\xc0\x0c"
    target = name
    if name in CNAMES:
        target = CNAMES[name]
        rdata = name_bytes(target)
        answers.append(owner + struct.pack(">HHIH", CNAME, 1, 60, len(rdata)) + rdata)
        owner = name_bytes(target)
    known = target in ZONE
    for rd in ZONE.get(target, {}).get(qtype, []):
        answers.append(owner + struct.pack(">HHIH", qtype, 1, 60, len(rd)) + rd)
    rcode = 0 if known else 3
    head = q[:2] + struct.pack(">BBHHHH", 0x81, 0x80 | rcode, 1, len(answers), 0, 0)
    s.sendto(head + question + b"".join(answers), peer)
