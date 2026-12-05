#!/bin/sh
# Run by run.sh inside `unshare -rmn`: resolve_hosts.resid's modes against
# dns_many.py (127.0.0.1:53), a nameserver that never answers
# (127.0.0.3:53), a port whose connects hang (blackhole, 18443), and an
# /etc/hosts made from resolve_hosts.txt.
#   resolve_hosts.sh WORKDIR BINARY
W=$1; B=$2; D=$(cd "$(dirname "$0")" && pwd)
# The hosts file: resolve_hosts.txt, a NUL inside a line, 70 KiB of
# comments, then a name past the first 64 KiB.
python3 -I -c '
import sys
src, out = sys.argv[1], sys.argv[2]
b = open(src, "rb").read()
b += b"10.0.0.5 nul.test\0" + b"10.0.0.6 nul.test\n"
b += b"# padding padding padding padding padding padding padding\n" * 1200
b += b"10.0.0.8 far.test\n"
open(out, "wb").write(b)
big = open(out + ".big", "wb")
big.write(b"# padding padding padding padding padding padding padding\n" * 300000)
big.write(b"10.0.0.8 far.test\n")
' "$D/resolve_hosts.txt" "$W/hosts" || exit 1
mount --bind "$W/hosts" /etc/hosts || exit 1
ip link set lo up 2> /dev/null || python3 -I "$D/lo_up.py" || exit 1
python3 -I "$D/dns_many.py" 120 > "$W/rh_q.log" 2>&1 & p=$!
python3 -I -c '
import socket, time
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.bind(("127.0.0.3", 53))
h = socket.socket(); h.bind(("0.0.0.0", 18443)); h.listen(0)
held = []
for _ in range(3):
    c = socket.socket(); c.setblocking(False)
    try: c.connect(("127.0.0.1", 18443))
    except BlockingIOError: pass
    held.append(c)
print("ready", flush=True)
time.sleep(120)' > "$W/sink.log" 2>&1 & q=$!
n=0; until { grep -qs ready "$W/rh_q.log" && grep -qs ready "$W/sink.log"; } || [ $n -ge 50 ]; do sleep 0.1; n=$((n + 1)); done
DOMS="search d1.test d2.test d3.test d4.test d5.test d6.test d7.test d8.test d9.test d10.test"
SLOW="$DOMS
$(printf 'nameserver 127.0.0.3\n%.0s' 1 2 3 4 5)"
CAPS="$DOMS
$(printf 'nameserver 127.0.0.1\n%.0s' 1 2 3 4 5)"
RESID_RESOLV_CONF="nameserver 127.0.0.1" timeout 60 "$B" hang 18443 > "$W/rh_hang.out" 2>&1 & h1=$!
RESID_RESOLV_CONF="$SLOW" timeout 60 "$B" slow > "$W/rh_slow.out" 2>&1 & h2=$!
r=0
RESID_RESOLV_CONF="nameserver 127.0.0.1" timeout 60 "$B" || r=1
RESID_RESOLV_CONF="nameserver 127.0.0.2" timeout 30 "$B" dead || r=1
RESID_RESOLV_CONF="$CAPS" timeout 60 "$B" caps || r=1
wait $h1 || r=1
wait $h2 || r=1
cat "$W/rh_hang.out" "$W/rh_slow.out"
mount --bind "$W/hosts.big" /etc/hosts || exit 1
RESID_RESOLV_CONF="nameserver 127.0.0.1" timeout 30 "$B" big || r=1
kill $p $q 2> /dev/null
exit $r
