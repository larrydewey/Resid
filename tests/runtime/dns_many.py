"""A DNS server for resolve_hosts.resid: on 127.0.0.1:53, names with more
addresses than the runtime used to keep (two), CNAMEs, a repeated record,
replies a resolver must not take (another id first, another question,
truncated, records it was not asked for), and NXDOMAIN for every other
name. Prints "ready" once bound, then each name asked with its type, and
exits after argv[1] seconds."""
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
    "wrongid.test": {A: [lo(30)]},
    "wrongq.test": {A: [lo(31)]},
    "tc.test": {A: [lo(32)]},
    "caseq.test": {A: [lo(33)]},
    # 16 addresses that hang (resolve_hosts.resid's "hang" mode).
    "hang.test": {A: [bytes([127, 0, 1, n]) for n in range(1, 17)]},
}
CNAMES = {"cname.test": "third.test"}


def chain(question, q):
    """chain.test -> mid.test -> third.test, the records out of order, and
    an A record for chain.test itself, which a CNAME owner cannot have."""
    recs = [name_bytes("third.test") + struct.pack(">HHIH", A, 1, 60, 4) + lo(40),
            name_bytes("mid.test") + struct.pack(">HHIH", CNAME, 1, 60, 12) + name_bytes("third.test"),
            b"\xc0\x0c" + struct.pack(">HHIH", A, 1, 60, 4) + lo(66),
            b"\xc0\x0c" + struct.pack(">HHIH", CNAME, 1, 60, 10) + name_bytes("mid.test")]
    return q[:2] + struct.pack(">BBHHHH", 0x81, 0x80, 1, len(recs), 0, 0) + question + b"".join(recs)


def extra(question, q):
    """One answer; an answer owned by another name; an A record for the
    name in the additional section."""
    an = [b"\xc0\x0c" + struct.pack(">HHIH", A, 1, 60, 4) + lo(20),
          name_bytes("evil.test") + struct.pack(">HHIH", A, 1, 60, 4) + lo(77)]
    ar = [b"\xc0\x0c" + struct.pack(">HHIH", A, 1, 60, 4) + lo(66)]
    return q[:2] + struct.pack(">BBHHHH", 0x81, 0x80, 1, len(an), 0, len(ar)) + question + b"".join(an + ar)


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
    if name == "chain.test" and qtype == A:
        s.sendto(chain(question, q), peer)
        continue
    if name == "extra.test" and qtype == A:
        s.sendto(extra(question, q), peer)
        continue
    if name == "wrongq.test":                     # another question: not a reply
        question = name_bytes("other.test") + question[-4:]
    if name == "caseq.test":                      # the name in other case: a reply
        question = name_bytes("CaseQ.TEST") + question[-4:]
    if name == "wrongid.test":                    # another id first, then the reply
        bad = bytes([q[0] ^ 0x5a, q[1]]) + q[2:]
        s.sendto(bad[:2] + struct.pack(">BBHHHH", 0x81, 0x80, 1, 1, 0, 0) + question
                 + b"\xc0\x0c" + struct.pack(">HHIH", qtype, 1, 60, 4 if qtype == A else 16)
                 + (lo(99) if qtype == A else bytes(15) + b"\x01"), peer)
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
    flags = 0x83 if name == "tc.test" else 0x81      # TC: truncated, not to be used
    head = q[:2] + struct.pack(">BBHHHH", flags, 0x80 | rcode, 1, len(answers), 0, 0)
    s.sendto(head + question + b"".join(answers), peer)
