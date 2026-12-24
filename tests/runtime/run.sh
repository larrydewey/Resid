#!/usr/bin/env bash
# Runtime unit tests: each C file links the Resid runtime (build/boot/rt.ll)
# and checks one property directly (immediate boxes, the capability guard, UTF-8 bounds);
# term/ checks buffered stdin and lib/readline.resid on a pty;
# rt/primitives.resid checks the runtime primitives; and lib/ and tools/
# must not use any compiler internal.
set -uo pipefail
cd "$(dirname "$0")"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
pass=0; fail=0
ROOT="$(cd ../.. && pwd)"
for t in *.c; do
    n="${t%.c}"
    # With the Resid runtime's IR: part of the runtime lives there.
    if clang -O2 -w "$t" "$ROOT/build/boot/rt.ll" -Wno-override-module -o "$W/$n" -lm -lpthread 2> "$W/$n.log" && "$W/$n" > "$W/$n.out" 2>&1; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL $n: $(tail -2 "$W/$n.log" "$W/$n.out" 2>/dev/null | tr '\n' ' ')"
    fi
done
# Runtime primitives compile only in runtime/rt/ (or the compiler's own
# sources) with --runtime-internals.
COMPILER="${COMPILER:-$ROOT/build/boot/stage2.bin}"
for t in rt/*.out; do
    n="$(basename "$t" .out)"
    if (cd "$ROOT" && "$COMPILER" "tests/runtime/rt/$n.resid" -o "$W/rt_$n" --runtime-internals) > "$W/rt_$n.log" 2>&1 && "$W/rt_$n" > "$W/rt_$n.out" 2>&1 && cmp -s "$W/rt_$n.out" "$t"; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL rt/$n: $(grep -m1 -i error "$W/rt_$n.log")"
    fi
done
# A lib/ file imported by an allowed entry still may not use internals.
(cd "$ROOT" && "$COMPILER" tests/runtime/rt/uses_lib.resid -o "$W/ul" --runtime-internals) > "$W/ul.log" 2>&1
if grep -q "E0220.*resid_raw_load64" "$W/ul.log"; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL a lib/ file used an internal"
fi
# Nor may a file the entry reaches outside its own runtime/rt/ or compiler/
# tree: through "..", or under another directory of those names.
mkdir -p "$W/ri/a/runtime/rt" "$W/ri/b/compiler" "$W/ri/b/runtime/rt"
printf 'pub Int sneaky(Int x) { return resid_raw_load64(x); }\n' > "$W/ri/b/compiler/z.resid"
cp "$W/ri/b/compiler/z.resid" "$W/ri/b/runtime/rt/z.resid"
printf 'import "../../../b/compiler/z.resid";\nInt main() { return sneaky(0); }\n' > "$W/ri/a/runtime/rt/x.resid"
printf 'import "../../../b/runtime/rt/z.resid";\nInt main() { return sneaky(0); }\n' > "$W/ri/a/runtime/rt/y.resid"
ri_ok=1
for e in x y; do
    (cd "$ROOT" && "$COMPILER" "$W/ri/a/runtime/rt/$e.resid" -o "$W/ri/$e" --runtime-internals) > "$W/ri_$e.log" 2>&1
    grep -q "E0220.*resid_raw_load64" "$W/ri_$e.log" || ri_ok=0
done
if [ "$ri_ok" = 1 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL a file outside the entry's tree used an internal"; fi
# The standard library and the tools never name a compiler internal.
if grep -nE 'resid_raw_|resid_(arena|bulk)_(push|pop)|resid_list_str_persist_copy|resid_dec_persist|resid_internals|resid_rtmod|@export\(|@import\(' "$ROOT"/lib/*.resid "$ROOT"/tools/*.resid > "$W/lint.out"; then
    fail=$((fail + 1)); echo "FAIL internals outside the compiler: $(head -1 "$W/lint.out")"
else
    pass=$((pass + 1))
fi
# A native module (spec §47) is bound by a program or package, never by
# the standard library, the tools or the runtime (E0232); and lib/ and
# tools/ name no native family.
mkdir -p "$W/nat/lib" "$W/nat/tools" "$W/nat/runtime/rt"
printf '@link("tiny")\npub Int tiny_add(Int a, Int b) {}\n' > "$W/nat/lib/bind.resid"
printf 'import "lib/bind.resid";\n@requires(native_tiny)\nInt main() { return tiny_add(1, 2); }\n' > "$W/nat/main.resid"
printf '@link("tiny")\nInt tiny_add(Int a, Int b) {}\nInt main() { return 0; }\n' > "$W/nat/tools/t.resid"
nat_ok=1
(cd "$ROOT" && "$COMPILER" "$W/nat/main.resid" -o "$W/nat/m") > "$W/nat1.log" 2>&1; grep -q "E0232" "$W/nat1.log" || nat_ok=0
(cd "$ROOT" && "$COMPILER" "$W/nat/tools/t.resid" -o "$W/nat/t") > "$W/nat2.log" 2>&1; grep -q "E0232" "$W/nat2.log" || nat_ok=0
cp "$W/nat/tools/t.resid" "$W/nat/runtime/rt/x.resid"
(cd "$ROOT" && "$COMPILER" "$W/nat/runtime/rt/x.resid" --runtime-module -o "$W/nat/r") > "$W/nat3.log" 2>&1; grep -q "E0232" "$W/nat3.log" || nat_ok=0
grep -nE '@link\(|@requires\([^)]*native_' "$ROOT"/lib/*.resid "$ROOT"/tools/*.resid > "$W/natlint.out" && nat_ok=0
if [ "$nat_ok" = 1 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL @link outside a program was not refused (E0232): $(grep -h -m1 -i error "$W"/nat*.log | head -1) $(head -1 "$W/natlint.out")"; fi

# The display transport (runtime/rt/unix.resid): a Unix socket pair, bytes
# and descriptors over it, a shared mapping through its handle, and the
# same descriptors pollable under `display` alone.
if (cd "$ROOT" && "$COMPILER" tests/runtime/display.resid -o "$W/display") > "$W/display.log" 2>&1; then
    "$W/display" > "$W/display.out" 2>&1
    run_rc=$?
    if [ $run_rc -eq 0 ] && cmp -s "$W/display.out" display.out; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL display transport: $(grep -m1 -i error "$W/display.log") $(diff "$W/display.out" display.out 2>/dev/null | head -3 | tr '
' ' ')"
    fi
else
    fail=$((fail + 1)); echo "FAIL display transport: $(grep -m1 -i error "$W/display.log") $(diff "$W/display.out" display.out 2>/dev/null | head -3 | tr '
' ' ')"
fi
# Unix-domain sockets (resid_unix_*): the behaviour one process can see
# (unixsock.resid), then a server against python3: its socket is 0600 in a
# 0700 directory, a foreign client is served and its uid read, and the file
# is gone after close. Listening needs a `network` write.
mkdir -m 700 "$W/ux"; mkdir -m 755 "$W/uxloose"; touch "$W/ux/plain"
python3 -I -c "import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])" "$W/ux/stale.sock"
if (cd "$ROOT" && "$COMPILER" tests/runtime/unixsock.resid -o "$W/unixsock") > "$W/unixsock.log" 2>&1 \
    && UX_DIR="$W/ux" UX_LOOSE="$W/uxloose" timeout 30 "$W/unixsock" > "$W/unixsock.out" 2>&1 && cmp -s "$W/unixsock.out" unixsock.out; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL unix sockets: $(grep -m1 -i error "$W/unixsock.log") $(diff "$W/unixsock.out" unixsock.out 2>/dev/null | head -3 | tr '\n' ' ')"
fi
# A deadline past the socket's 30 s default (io_dl): a receive under a 45 s
# deadline waits for bytes a client sends 32 s after connecting (about 33 s).
mkdir -m 700 "$W/uxlate"
if (cd "$ROOT" && "$COMPILER" tests/runtime/long_deadline.resid -o "$W/long_deadline") > "$W/long_deadline.log" 2>&1; then
    python3 -I long_deadline_client.py "$W/uxlate/late.sock" & LDC=$!
    UX_DIR="$W/uxlate" timeout 60 "$W/long_deadline" > "$W/long_deadline.out" 2>&1
    wait $LDC 2>/dev/null
fi
if [ "$(cat "$W/long_deadline.out" 2>/dev/null)" = "$(printf 'listen true\naccepted true\nreceived 5 bytes after more than 30 s: true')" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL a deadline past 30 s: $(grep -m1 -i error "$W/long_deadline.log") $(tr '\n' ' ' < "$W/long_deadline.out" 2>/dev/null)"
fi
# The same on AArch64, under qemu-user (skipped without it): the runtime
# reads stat buffers by architecture, and a wrong offset there refuses every
# directory (the owner was read from st_nlink, so Android could not listen).
if command -v qemu-aarch64 > /dev/null; then
    rm -rf "$W/ux" "$W/uxloose"; mkdir -m 700 "$W/ux"; mkdir -m 755 "$W/uxloose"; touch "$W/ux/plain"
    python3 -I -c "import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])" "$W/ux/stale.sock"
    if (cd "$ROOT" && "$COMPILER" tests/runtime/unixsock.resid --target aarch64 -o "$W/unixsock-a64") > "$W/unixsock-a64.log" 2>&1 \
        && UX_DIR="$W/ux" UX_LOOSE="$W/uxloose" timeout 60 qemu-aarch64 "$W/unixsock-a64" > "$W/unixsock-a64.out" 2>&1 && cmp -s "$W/unixsock-a64.out" unixsock.out; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL unix sockets on aarch64: $(grep -m1 -i error "$W/unixsock-a64.log") $(diff "$W/unixsock-a64.out" unixsock.out 2>/dev/null | head -3 | tr '\n' ' ')"
    fi
    rm -rf "$W/ux" "$W/uxloose"; mkdir -m 700 "$W/ux"; mkdir -m 755 "$W/uxloose"; touch "$W/ux/plain"
    python3 -I -c "import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])" "$W/ux/stale.sock"
else
    echo "skip unix sockets on aarch64: no qemu-aarch64"
fi
ux_ok=0
if (cd "$ROOT" && "$COMPILER" tests/runtime/unixsock_serve.resid -o "$W/uxserve") > "$W/uxserve.log" 2>&1; then
    mkfifo "$W/uxready"
    UX_PATH="$W/ux/s/serve.sock" timeout 20 "$W/uxserve" > "$W/uxready" 2>&1 &
    uxpid=$!
    read -r line < "$W/uxready" || true
    exec 7< "$W/uxready"
    if [ "$line" = ready ] && [ "$(stat -c %a "$W/ux/s")" = 700 ] && [ "$(stat -c %a "$W/ux/s/serve.sock")" = 600 ] \
        && [ "$(python3 -I -c 'import socket,sys; s=socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); s.sendall(b"hi\x00\xff"); print(s.recv(16).hex())' "$W/ux/s/serve.sock")" = 686900ff ]; then
        wait "$uxpid" && read -r line2 <&7 && [ "$line2" = "peer uid $(id -u)" ] && [ ! -e "$W/ux/s/serve.sock" ] && ux_ok=1
    fi
    exec 7<&-
fi
printf '@requires(network(readonly))\nInt main() { return resid_unix_listen("/tmp/x/y.sock"); }\n' > "$W/uxro.resid"
(cd "$ROOT" && "$COMPILER" "$W/uxro.resid" -o "$W/uxro") > "$W/uxro.log" 2>&1
grep -q "E0219" "$W/uxro.log" || ux_ok=0
if [ "$ux_ok" = 1 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL unix socket server: $(grep -m1 -i error "$W/uxserve.log" "$W/uxro.log")"; fi
# Name lookup with RESID_RESOLV_CONF in place of /etc/resolv.conf, and its
# search domains (dns_search.resid), against dns_fake.py on port 53 of a
# loopback of its own: a user and network namespace (skipped without one).
if unshare -rn true 2> /dev/null; then
    if (cd "$ROOT" && "$COMPILER" tests/runtime/dns_search.resid -o "$W/dns_search") > "$W/dns.log" 2>&1 \
        && unshare -rn sh -c '
            ip link set lo up 2> /dev/null || python3 -I "$3" || exit 1
            python3 -I "$1" 20 > "$2/dns_q.log" 2>&1 & p=$!
            n=0; until grep -qs ready "$2/dns_q.log" || [ $n -ge 50 ]; do sleep 0.1; n=$((n + 1)); done
            RESID_RESOLV_CONF="$(printf "nameserver 127.0.0.1\nsearch first.test second.test")" timeout 30 "$2/dns_search"
            r=$?; kill $p 2> /dev/null; exit $r' _ "$PWD/dns_fake.py" "$W" "$PWD/lo_up.py" > "$W/dns.out" 2>&1 \
        && [ "$(cat "$W/dns.out")" = "true true true true" ] \
        && grep -qx "pylonhost.first.test 1" "$W/dns_q.log" && grep -qx "nohost 1" "$W/dns_q.log" \
        && ! grep -q "pylonhost.second.first.test" "$W/dns_q.log"; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL RESID_RESOLV_CONF lookup: $(grep -m1 -i error "$W/dns.log") $(tr '\n' ' ' < "$W/dns.out")"
    fi
else
    echo "skip RESID_RESOLV_CONF lookup: no user and network namespace"
fi
# Every address of a name (resolve_hosts.resid: resid_tcp_resolve,
# lib/net.resid, and resid_tcp_connect dialling the same list), in a user,
# mount and network namespace of its own (resolve_hosts.sh: /etc/hosts
# bound over, dns_many.py on port 53; skipped without one). Literals and
# /etc/hosts names never reach the nameserver; a name with no address and
# a nameserver that does not answer are told apart; at most three
# nameservers and six search domains are asked; lookup and connect end
# within one 30 s budget.
if unshare -rmn true 2> /dev/null; then
    if (cd "$ROOT" && "$COMPILER" tests/runtime/resolve_hosts.resid -o "$W/resolve_hosts") > "$W/rh.log" 2>&1 \
        && unshare -rmn sh "$PWD/resolve_hosts.sh" "$W" "$W/resolve_hosts" > "$W/rh.out" 2>&1 \
        && cmp -s "$W/rh.out" resolve_hosts.out \
        && ! grep -q "hosts.test\|alias.test\|big.test\|nul.test\|far.test\|1.2.3.4\|127.0.0.1\|127.1\|localhost" "$W/rh_q.log" \
        && [ "$(grep -c '^lone' "$W/rh_q.log")" = 42 ] && ! grep -q '^lone.d7' "$W/rh_q.log"; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL every address of a name: $(grep -m1 -i error "$W/rh.log") $(diff "$W/rh.out" resolve_hosts.out 2>/dev/null | head -6 | tr '\n' ' ') $(grep -c '^lone' "$W/rh_q.log" 2>/dev/null)"
    fi
else
    echo "skip every address of a name: no user, mount and network namespace"
fi
# With no display named in the environment, connecting is refused rather
# than guessed at.
printf '@requires(display)
Int main() { return if (resid_disp_connect() < 0) { 0 } else { 1 }; }
' > "$W/nodisplay.resid"
if (cd "$ROOT" && "$COMPILER" "$W/nodisplay.resid" -o "$W/nodisplay") > "$W/nodisplay.log" 2>&1     && env -u DISPLAY -u WAYLAND_DISPLAY -u WAYLAND_SOCKET -u XDG_RUNTIME_DIR "$W/nodisplay"; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL display connect with no display: $(grep -m1 -i error "$W/nodisplay.log")"
fi
# A display socket the launcher passes (RSP_SOCKET) is adopted at startup
# and made close-on-exec; a number that named nothing at startup, later
# taken by the PTY broker, is not a display (display_inherit.py).
if command -v python3 > /dev/null; then
    if (cd "$ROOT" && "$COMPILER" tests/runtime/display_inherit.resid -o "$W/dinh") > "$W/dinh.log" 2>&1 \
        && { python3 display_inherit.py "$W/dinh" pass; python3 display_inherit.py "$W/dinh" stale; } > "$W/dinh.out" 2>&1 \
        && cmp -s "$W/dinh.out" display_inherit.out; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL inherited display socket: $(grep -m1 -i error "$W/dinh.log") $(diff "$W/dinh.out" display_inherit.out 2>/dev/null | head -4 | tr '\n' ' ')"
    fi
fi
# Files that end before the size they report (short_end.resid): a FUSE
# file (short_fs.py) cut off at 1 MiB of 2,000,000 bytes, by an empty read
# ("eof") or EIO, one read in full, and one whose reads fail with EINTR
# once (made again); and an mqueue file (80 bytes reported, 60 held), on a
# file system whose sizes are not its contents. Skipped without FUSE
# (fusepy, /dev/fuse) or without mounting mqueue.
if (cd "$ROOT" && "$COMPILER" tests/runtime/short_end.resid -o "$W/short") > "$W/short.log" 2>&1; then
    if python3 -c "import fusepy" 2> /dev/null && [ -w /dev/fuse ] && command -v fusermount > /dev/null; then
        mkdir -p "$W/fmnt"
        : > "$W/short_fuse.out"
        for m in "eof 1048576" "eio 1048576" "eof 3000000" "eintr 1048576"; do
            set -- $m
            python3 short_fs.py "$W/fmnt" 2000000 "$2" "$1" > "$W/fuse.log" 2>&1 &
            for _ in 1 2 3 4 5 6 7 8 9 10; do [ -e "$W/fmnt/f.bin" ] && break; sleep 0.3; done
            echo "== $1 $2" >> "$W/short_fuse.out"
            "$W/short" "$W/fmnt/f.bin" 2>&1 | sed "s#$W#W#g" >> "$W/short_fuse.out"
            fusermount -u "$W/fmnt"; wait
        done
        if cmp -s "$W/short_fuse.out" short_end_fuse.out; then
            pass=$((pass + 1))
        else
            fail=$((fail + 1)); echo "FAIL short ends on FUSE: $(diff "$W/short_fuse.out" short_end_fuse.out | head -6 | tr '\n' ' ')"
        fi
        # The same file under /sys and at an ordinary path, with /proc
        # unmounted, in a mount namespace of its own (skipped without one).
        if unshare -m true 2> /dev/null; then
            unshare -m bash short_end_ns.sh "$W/short" "$W" > "$W/short_ns.out" 2>&1
            if cmp -s "$W/short_ns.out" short_end_ns.out; then
                pass=$((pass + 1))
            else
                fail=$((fail + 1)); echo "FAIL short ends by path, /proc unmounted: $(diff "$W/short_ns.out" short_end_ns.out | head -6 | tr '\n' ' ')"
            fi
        else
            echo "skip short ends by path: no mount namespace"
        fi
    else
        echo "skip short ends on FUSE: no fusepy or /dev/fuse"
    fi
    mkdir -p "$W/mq"
    if mount -t mqueue none "$W/mq" 2> /dev/null; then
        : > "$W/mq/short_end_q"
        "$W/short" "$W/mq/short_end_q" > "$W/short_mq.out" 2>&1
        rm -f "$W/mq/short_end_q"; umount "$W/mq"
        if cmp -s "$W/short_mq.out" short_end_mq.out; then
            pass=$((pass + 1))
        else
            fail=$((fail + 1)); echo "FAIL short ends on mqueue: $(tr '\n' ' ' < "$W/short_mq.out")"
        fi
    else
        echo "skip short ends on mqueue: cannot mount mqueue"
    fi
else
    fail=$((fail + 1)); echo "FAIL short ends: $(grep -m1 -i error "$W/short.log")"
fi
# `residc test`: the generated test entry point is a complete process.
if (cd "$ROOT" && "$COMPILER" test examples/math_test.resid) > "$W/tm.log" 2>&1 && grep -q "Failures: 0 | Passed: 6" "$W/tm.log"; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL residc test: $(grep -v '^OK' "$W/tm.log" | tail -2 | tr '\n' ' ')"
fi
# `residc test` matchers on every value shape: each test in expect/fail_test
# must fail (and the run exit non-zero, printing both values by their type,
# never "null"), each in expect/pass_test must pass.
(cd "$ROOT" && "$COMPILER" test tests/runtime/expect/fail_test.resid -o "$W/xf") > "$W/xf.log" 2>&1
xf=$?
if [ "$xf" -ne 0 ] && grep -q "Failures: 57 | Passed: 0" "$W/xf.log" && ! grep -qE "(actual|expected): +null" "$W/xf.log" \
    && grep -q "actual:   \[1, 2, 3\]" "$W/xf.log" && grep -q "expected: \[9, 9\]" "$W/xf.log" \
    && grep -q "expected: None" "$W/xf.log" && grep -q 'actual:   Pt { x: 1, y: "a" }' "$W/xf.log" \
    && grep -q "actual:   {1: \"a\"}" "$W/xf.log" && grep -q "actual:   Some(\[1\])" "$W/xf.log"; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL residc test failing matchers (exit $xf): $(grep -E '✓|Failures' "$W/xf.log" | head -6 | tr '\n' ' ')"
fi
if (cd "$ROOT" && "$COMPILER" test tests/runtime/expect/pass_test.resid -o "$W/xp") > "$W/xp.log" 2>&1 && grep -q "Failures: 0 | Passed: 47" "$W/xp.log"; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL residc test passing matchers: $(grep -E '✗|Failures|error' "$W/xp.log" | head -6 | tr '\n' ' ')"
fi
# Buffered stdin: bytes then lines, one longer than the 64 KB buffer.
if (cd "$ROOT" && "$COMPILER" tests/runtime/term/stdin.resid -o "$W/stdin" --profile debug) > "$W/stdin.log" 2>&1 \
    && { printf 'xyhello\n'; head -c 100000 /dev/zero | tr '\0' a; printf '\nlast'; } | "$W/stdin" > "$W/stdin.out" \
    && printf '120 121\n6\n100001\n4\n3 -1\n' | cmp -s - "$W/stdin.out"; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL buffered stdin: $(grep -m1 -i error "$W/stdin.log")"
fi
# lib/readline.resid on a pseudo-terminal (needs python3).
if command -v python3 > /dev/null; then
    if (cd "$ROOT" && "$COMPILER" tests/runtime/term/readline.resid -o "$W/rl" --profile debug) > "$W/rl.log" 2>&1 \
        && python3 term/drive.py "$W/rl" > "$W/rl.out" 2>&1 && cmp -s "$W/rl.out" term/drive.out; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL readline on a pty: $(grep -m1 -i error "$W/rl.log") $(diff "$W/rl.out" term/drive.out | head -3 | tr '\n' ' ')"
    fi
fi
# A native module's host started by hand (spec §47, hs_auth): run as
# `resid-native-host tiny` with a socket on fd 3 and a request already in
# it, by a parent (python3) that does not answer its challenge, it sends
# the challenge and refuses (exit 124, no reply); called by the program
# itself it answers.
if command -v python3 > /dev/null; then
    if (cd "$ROOT" && "$COMPILER" tests/conformance/cases/native_stateless.resid -native tiny=tests/conformance/native/tiny.ll -o "$W/nh") > "$W/nh.log" 2>&1 \
        && [ "$("$W/nh")" = "1 1 1" ] \
        && python3 - "$W/nh" > "$W/nh.out" 2>&1 <<'PY'
import os, socket, struct, sys
a, b = socket.socketpair()
a.sendall(struct.pack("<q", 0)); a.shutdown(socket.SHUT_WR)
pid = os.fork()
if pid == 0:
    os.dup2(b.fileno(), 3)
    os.execve(sys.argv[1], ["resid-native-host", "tiny"], {})
b.close()
data = b""
while True:
    try:
        c = a.recv(4096)
    except ConnectionResetError:   # it exited with our request unread
        break
    if not c: break
    data += c
_, st = os.waitpid(pid, 0)
ok = os.WIFEXITED(st) and os.WEXITSTATUS(st) == 124 and len(data) == 16
print("refused" if ok else f"answered: status {st}, {len(data)} bytes")
sys.exit(0 if ok else 1)
PY
    then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL native host by hand: $(grep -m1 -i error "$W/nh.log") $(cat "$W/nh.out" 2>/dev/null)"
    fi
fi
# A native module's host while it runs (spec §47): seccomp in filter mode,
# no new privileges, and, where the CPU and kernel have it, the shadow
# stack on and locked (x86-64 CET; tests/conformance/native/spin.ll spins
# so the test can read the live host's /proc status).
if command -v python3 > /dev/null; then
    printf '@link("spin") Int spin(Int n) {}\n@requires(native_spin)\nInt main() { println(f"{spin(rt 2000000000)}"); return 0; }\n' > "$W/spin.resid"
    if (cd "$ROOT" && "$COMPILER" "$W/spin.resid" -native spin=tests/conformance/native/spin.ll -o "$W/spin") > "$W/spin.log" 2>&1 \
        && python3 - "$W/spin" > "$W/spin.out" 2>&1 <<'PY'
import os, subprocess, sys, time
p = subprocess.Popen([sys.argv[1]], stdout=subprocess.PIPE)
status = None
deadline = time.time() + 20
while status is None and time.time() < deadline and p.poll() is None:
    for pid in os.listdir("/proc"):
        if not pid.isdigit():
            continue
        try:
            argv = open(f"/proc/{pid}/cmdline", "rb").read().split(b"\0")
            if argv[:2] == [b"resid-native-host", b"spin"]:
                status = dict(l.split(":", 1) for l in open(f"/proc/{pid}/status").read().splitlines() if ":" in l)
        except OSError:
            pass
    time.sleep(0.02)
out = p.communicate()[0].decode().strip()
if status is None:
    sys.exit(f"no live host seen (program printed {out!r})")
flags = open("/proc/cpuinfo").read().split()
want = {"Seccomp": "2", "NoNewPrivs": "1"}
bad = [f"{k}={status.get(k, '').strip()}" for k, v in want.items() if status.get(k, "").strip() != v]
if "user_shstk" in flags and "x86_Thread_features_locked" in status:
    if "shstk" not in status["x86_Thread_features"] or "shstk" not in status["x86_Thread_features_locked"]:
        bad.append("shadow stack not on and locked: " + status["x86_Thread_features_locked"].strip())
if out != "2000000000":
    bad.append(f"result {out!r}")
print("host confined" if not bad else "; ".join(bad))
sys.exit(1 if bad else 0)
PY
    then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL native host confinement: $(grep -m1 -i error "$W/spin.log") $(cat "$W/spin.out" 2>/dev/null)"
    fi
fi
# An AArch64 build hardens a native module's own code (compiler/native.resid,
# nt_harden): every function signs its return address, gets landing pads
# and is GCS-compatible, in its own section between page-aligned marks
# that bound every module symbol (the host maps those pages PROT_BTI).
# Needs the AArch64 builtins and the AArch64 runtime IR; it only builds.
RH="${RESID_HOME:-$ROOT/build/boot}"
# Runs a program with transparent huge pages off (PR_SET_THP_DISABLE), so
# resident-memory bounds do not depend on the machine's THP setting.
NOTHP='import ctypes, os, sys; ctypes.CDLL(None).prctl(41, 1, 0, 0, 0); os.execv(sys.argv[1], sys.argv[1:])'
if { [ -n "${RESID_AARCH64_BUILTINS:-}" ] || [ -f "$RH/aarch64/libclang_rt.builtins.a" ]; } && [ -f "$RH/rt-aarch64.ll" ] && command -v nm > /dev/null && command -v python3 > /dev/null; then
    if (cd "$ROOT" && "$COMPILER" tests/conformance/cases/native_ok.resid --target aarch64 -native tiny=tests/conformance/native/aarch64/tiny.ll -o "$W/a64") > "$W/a64.log" 2>&1 \
        && nm "$W/a64" > "$W/a64.nm" && python3 - "$W/a64.native.tiny.ll" "$W/a64.nm" > "$W/a64.out" 2>&1 <<'PY'
import sys
ir = open(sys.argv[1]).read().splitlines()
defs = [l for l in ir if l.startswith("define ")]
need = ['"branch-target-enforcement"', '"guarded-control-stack"', '"sign-return-address"="non-leaf"', '"sign-return-address-key"="a_key"', 'section "resid_native_tiny"']
bad = [l.split("(")[0] for l in defs if not all(n in l for n in need)]
syms = {}
for l in open(sys.argv[2]):
    f = l.split()
    if len(f) == 3 and f[2].startswith("native.tiny."):
        syms[f[2]] = int(f[0], 16)
lo, hi = syms.get("native.tiny.__resid_lo"), syms.get("native.tiny.__resid_hi")
if lo is None or hi is None or lo % 4096 or hi % 4096 or hi <= lo:
    bad.append(f"marks {lo} {hi}")
else:
    bad += [n for n, a in syms.items() if n != "native.tiny.__resid_hi" and not lo <= a < hi]
print("hardened" if not bad and len(defs) > 2 else f"not hardened: {bad} ({len(defs)} functions)")
sys.exit(1 if bad or len(defs) <= 2 else 0)
PY
    then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL aarch64 native hardening: $(grep -m1 -i error "$W/a64.log") $(cat "$W/a64.out" 2>/dev/null)"
    fi
fi
# Secret mode turns core dumps off (runtime/rt/malloc.resid): a program
# holding a secret aborts with exit 134 and its message, not SIGABRT, and a
# stack overflow in it dumps no core (it exits 121, start.resid); the
# control without a secret still aborts with SIGABRT (needs python3 to tell
# an exit from a signal).
if command -v python3 > /dev/null; then
    nd_ok=1; nd_why=""
    for p in secret_abort public_abort secret_overflow; do
        (cd "$ROOT" && "$COMPILER" "tests/runtime/nodump/$p.resid" -o "$W/nd_$p") > "$W/nd_$p.log" 2>&1 \
            || { nd_ok=0; nd_why="$nd_why $p: $(grep -m1 -i error "$W/nd_$p.log")"; continue; }
        python3 nodump/check.py "$W/nd_$p" > "$W/nd_$p.out" 2>&1
    done
    msg="resid: abort: integer overflow in checked arithmetic"
    [ "$(head -1 "$W/nd_secret_abort.out" 2>/dev/null)" = "exit 134" ] && grep -qF "$msg" "$W/nd_secret_abort.out" \
        || { nd_ok=0; nd_why="$nd_why secret_abort: $(tr '\n' ' ' < "$W/nd_secret_abort.out")"; }
    head -1 "$W/nd_public_abort.out" 2>/dev/null | grep -q '^signal 6 ' && grep -qF "$msg" "$W/nd_public_abort.out" \
        || { nd_ok=0; nd_why="$nd_why public_abort: $(tr '\n' ' ' < "$W/nd_public_abort.out")"; }
    [ "$(head -1 "$W/nd_secret_overflow.out" 2>/dev/null)" = "exit 121" ] && grep -qF "resid: abort: stack overflow" "$W/nd_secret_overflow.out" \
        || { nd_ok=0; nd_why="$nd_why secret_overflow: $(tr '\n' ' ' < "$W/nd_secret_overflow.out")"; }
    if [ "$nd_ok" = 1 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL secret mode core dumps:$nd_why"; fi
fi
# A stack overflow fails loudly (start.resid, segv_handler): a recursion
# with no end, on main's thread and in a spawn, prints "stack overflow" on
# stderr and exits 121, its earlier output kept; in a test run the test
# that overflowed is reported failed after the ones before it. A fault
# outside every guard (a wild read, as RESID_UNMAP_FREED makes of a read
# after free) still dies of SIGSEGV. Before, an overflow was a silent
# SIGSEGV (exit 139), and in `residc test` exit 255 with the report lost.
ov_ok=1; ov_why=""
ov_msg="resid: abort: stack overflow"
for p in main spawn; do
    (cd "$ROOT" && "$COMPILER" "tests/runtime/overflow/$p.resid" -o "$W/ov_$p") > "$W/ov_$p.log" 2>&1 \
        || { ov_ok=0; ov_why="$ov_why $p: $(grep -m1 -i error "$W/ov_$p.log")"; continue; }
    RESID_STACK_MB=16 RESID_SPAWN_STACK_MB=16 timeout 60 "$W/ov_$p" > "$W/ov_$p.out" 2> "$W/ov_$p.err"
    rc=$?
    [ "$rc" = 121 ] && [ "$(cat "$W/ov_$p.out")" = "before" ] && grep -qF "$ov_msg" "$W/ov_$p.err" \
        || { ov_ok=0; ov_why="$ov_why $p: exit $rc $(tr '\n' ' ' < "$W/ov_$p.out") $(tr '\n' ' ' < "$W/ov_$p.err")"; }
done
(cd "$ROOT" && RESID_STACK_MB=16 timeout 120 "$COMPILER" test tests/runtime/overflow/in_test.resid -o "$W/ov_test") > "$W/ov_test.log" 2>&1
rc=$?
[ "$rc" = 121 ] && grep -qF "✓ fine" "$W/ov_test.log" && grep -qF "✗ too deep (stack overflow)" "$W/ov_test.log" \
    && grep -qF "$ov_msg in test \"too deep\"" "$W/ov_test.log" && ! grep -qF "never runs" "$W/ov_test.log" \
    || { ov_ok=0; ov_why="$ov_why in_test: exit $rc $(tr '\n' ' ' < "$W/ov_test.log")"; }
if [ -x "$W/ov_test" ]; then
    RESID_STACK_MB=16 RESID_TEST_FORMAT=tap timeout 60 "$W/ov_test" > "$W/ov_tap.out" 2>&1
    rc=$?
    [ "$rc" = 121 ] && grep -qx "ok 1 in_test.fine" "$W/ov_tap.out" && grep -qx "not ok 2 in_test.too deep" "$W/ov_tap.out" \
        && grep -qx "Bail out! stack overflow" "$W/ov_tap.out" \
        || { ov_ok=0; ov_why="$ov_why in_test tap: exit $rc $(tr '\n' ' ' < "$W/ov_tap.out")"; }
fi
if command -v python3 > /dev/null; then
    (cd "$ROOT" && "$COMPILER" tests/runtime/rt/wild_fault.resid -o "$W/ov_wild" --runtime-internals) > "$W/ov_wild.log" 2>&1 \
        && python3 nodump/check.py "$W/ov_wild" > "$W/ov_wild.out" 2>&1
    head -1 "$W/ov_wild.out" 2>/dev/null | grep -q '^signal 11 ' && ! grep -qF "stack overflow" "$W/ov_wild.out" \
        || { ov_ok=0; ov_why="$ov_why wild_fault: $(tr '\n' ' ' < "$W/ov_wild.out" 2>/dev/null) $(grep -m1 -i error "$W/ov_wild.log")"; }
fi
if [ "$ov_ok" = 1 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL stack overflow reports:$ov_why"; fi
# Large objects (region.resid): a 64 MB list made inside a loop and carried
# through its compactions is adopted, not copied, so the loop stays within
# 220 MB. Measured: the adopting runtime needs 175-200 MB depending on the
# machine (200 on a 16-core desktop), the copying one (v0.10.1) 260-300.
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/large_carry.resid -o "$W/large_carry") > "$W/large_carry.log" 2>&1 \
    && RESID_MEM_LIMIT=220 timeout 120 "$W/large_carry" > "$W/large_carry.out" 2>&1 \
    && [ "$(cat "$W/large_carry.out")" = "30244212908" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL large objects carried through a loop: $(tail -1 "$W/large_carry.out" "$W/large_carry.log" 2>/dev/null | tr '\n' ' ')"
fi
# Freed large blocks: kept warm without a budget (32 MB at most), given back
# at once under one, and never showing old contents in a new list.
# A function of an attenuated import that can reach no capability check has
# no frame, and one that calls a closure keeps it (compiler/frameless.resid).
if (cd "$ROOT" && "$COMPILER" tests/conformance/cases/frameless.resid -o "$W/frameless") > "$W/frameless.log" 2>&1 \
    && ! grep -qE '^define .*(total|weigh)\.sb\(' "$W/frameless.ll" && grep -qE '^define .*by_name\.sb\(' "$W/frameless.ll"; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL frames only where a check can be reached: $(tail -1 "$W/frameless.log")"
fi
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/warm_runs.resid -o "$W/warm_runs") > "$W/warm_runs.log" 2>&1 \
    && timeout 120 "$W/warm_runs" kept > "$W/warm_runs.out" 2>&1 && [ "$(cat "$W/warm_runs.out")" = "0 0 0 0 ok ok" ] \
    && RESID_MEM_LIMIT=200 timeout 120 "$W/warm_runs" given > "$W/warm_runs.out" 2>&1 && [ "$(cat "$W/warm_runs.out")" = "0 0 0 0 ok ok" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL freed large blocks kept warm: $(tail -1 "$W/warm_runs.out" "$W/warm_runs.log" 2>/dev/null | tr '\n' ' ')"
fi
# SHA-512 (lib/crypto.resid's sha512_bytes) and Ed25519 over 1 MB stay
# within 64 MB. Measured 2026-11-27: passes at 48 MB, aborts at 32; the
# message alone is 8 MB as a List(Int).
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/sha512_bound.resid -o "$W/sha512_bound") > "$W/sha512_bound.log" 2>&1 \
    && RESID_MEM_LIMIT=64 timeout 120 "$W/sha512_bound" > "$W/sha512_bound.out" 2>&1 \
    && [ "$(cat "$W/sha512_bound.out")" = "6572ea278d86161f26300749198491b7 true" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL SHA-512 memory bound: $(tail -1 "$W/sha512_bound.out" "$W/sha512_bound.log" 2>/dev/null | tr '\n' ' ')"
fi
# Loop regions for lists of sums, of 64-bit integers and of lists, and for
# a loop returning a Result (lower.resid, lr_move and lr_region_ok): eight
# loops of two million steps whose carried state holds them each keep a few
# hundred bytes live. Measured: under 20 MB with regions; the compiler that
# gave these loops none (v0.13.0) needed over 4 GB.
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/loop_shapes.resid -o "$W/loop_shapes") > "$W/loop_shapes.log" 2>&1 \
    && RESID_MEM_LIMIT=64 timeout 120 "$W/loop_shapes" > "$W/loop_shapes.out" 2>&1 \
    && [ "$(tr '\n' ' ' < "$W/loop_shapes.out")" = "2000015 7999993 6 2000001 4 3999998 3999998 5 " ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL loop regions for lists of sums and 64-bit integers: $(tail -1 "$W/loop_shapes.out" "$W/loop_shapes.log" 2>/dev/null | tr '\n' ' ')"
fi
# --loop-report (lower.resid, The loop report): a loop that allocates and
# has no region is named with its reason; without the flag nothing is said.
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/loop_report.resid -o "$W/loop_report" --loop-report) > "$W/loop_report.log" 2>&1 \
    && [ "$(grep -c '^note: loop: ' "$W/loop_report.log")" = 3 ] \
    && grep -q '^note: loop: tree keeps .*: it also calls itself outside the tail' "$W/loop_report.log" \
    && grep -q '^note: loop: join keeps .*: it carries a StrBuf' "$W/loop_report.log" \
    && grep -q '^note: loop: again keeps each step.s garbage of its for loop over i until it returns: it returns a call of itself from the loop' "$W/loop_report.log" \
    && (cd "$ROOT" && "$COMPILER" tests/runtime/mem/loop_report.resid -o "$W/loop_report2") > "$W/loop_report2.log" 2>&1 \
    && ! grep -q '^note: loop: ' "$W/loop_report2.log" \
    && [ "$("$W/loop_report")" = "true true true 3 4" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL loop report: $(grep '^note: loop: \|rror' "$W/loop_report.log" | head -3 | tr '\n' ' ')"
fi
# Builders in loop regions (lower.resid, lr_move): eight loops that carry
# a ListBuf and allocate at each step, their results read back in full.
# Measured: 306 MB, nearly all of it the eight results; the compiler that
# gave a loop carrying a builder no region needed 620 MB.
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/builder_loops.resid -o "$W/builder_loops") > "$W/builder_loops.log" 2>&1 \
    && RESID_MEM_LIMIT=420 timeout 120 "$W/builder_loops" > "$W/builder_loops.out" 2>&1 \
    && [ "$(tr '\n' ' ' < "$W/builder_loops.out")" = "125000250002 500000 500000 29638890 14500002 -11111112 41667879633 1500000 " ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL builders in loop regions: $(tail -1 "$W/builder_loops.out" "$W/builder_loops.log" 2>/dev/null | tr '\n' ' ')"
fi
# Loops carrying a File and the other values whose moves were missing
# (lower.resid, lr_handle_ty and lr_move; RB-52): a File, a heap Bytes and
# a list of wide integers, each in a record, a nested record, a list, an
# Option and a Result. The File moves
# as the handle it is, so closing the original closes the copy a loop
# returned. Measured: 11 MB with the moves (passes at 12, aborts at 8);
# the compiler without them kept each loop's garbage (2.4 GB).
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/handle_moves.resid -o "$W/handle_moves") > "$W/handle_moves.log" 2>&1 \
    && mkdir -p "$W/hm" && (cd "$W/hm" && RESID_MEM_LIMIT=32 timeout 120 "$W/handle_moves") > "$W/handle_moves.out" 2>&1 \
    && [ "$(tr '\n' '|' < "$W/handle_moves.out")" = "file 7 250000 7 250000 7 7 7|bytes 3 250000 3 250000 3 3 3|wlist 7 250000 7 250000 7 7 7|true false true|" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL loops carrying handles: $(tail -1 "$W/handle_moves.out" "$W/handle_moves.log" 2>/dev/null | tr '\n' ' ')"
fi
# Loop generations (region.resid, Generations): a loop carrying a structure
# that keeps growing (a list kept every 97 steps, a map of 500 entries
# rewritten), a loop inside a loop, and one returning through a function.
# Its first compaction makes an old region, later ones move only what is
# new into it, and a full one runs when the old region has doubled.
# Measured: 39 MB.
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/generations.resid -o "$W/generations") > "$W/generations.log" 2>&1 \
    && RESID_MEM_LIMIT=96 timeout 120 "$W/generations" > "$W/generations.out" 2>&1 \
    && [ "$(tr '\n' '|' < "$W/generations.out")" = "4124 27719 500 v399507-garbage  v399999-garbage  1183175|400 10 514|3093907677|" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL loop generations: $(tail -1 "$W/generations.out" "$W/generations.log" 2>/dev/null | tr '\n' ' ')"
fi
# Helpers that only format with an f-string are not leaves (codegen.resid's
# leaf_calls, lower.resid's lf_node): a tail loop calling one gets a region,
# a scalar binding a scope, an Int recursion a scope per call; each at n
# and 10 n. Measured: 8 MB; taken for leaves, 126, 220 and 79 MB at a
# million steps and 1.25 GB, 2.2 GB and 781 MB at ten million. So are
# helpers concatenating in brackets, calling a list's `with` or slicing a
# list (paren, with, slice; lf_scalar): 0.3 MB at both sizes, where taken
# for leaves they passed 40 MB within a million steps (with, slice) or
# ten million (paren). And helpers concatenating two calls' pointer
# results, multiplying or negating a Dec, concatenating a match arm's
# binding, or calling a closure parameter named like a leaf (both, dmul,
# dneg, pat, clo): taken for leaves, each passed 40 MB by ten million.
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/fstr_leaf.resid -o "$W/fstr_leaf") > "$W/fstr_leaf.log" 2>&1 \
    && [ "$(for fl in "count 1000000" "count 10000000" "sum 1000000" "sum 10000000" "walk 1000000" "walk 10000000" "paren 1000000" "paren 10000000" "with 1000000" "with 10000000" "slice 1000000" "slice 10000000" "both 1000000" "both 10000000" "dmul 1000000" "dmul 10000000" "dneg 1000000" "dneg 10000000" "pat 1000000" "pat 10000000" "clo 1000000" "clo 10000000"; do RESID_MEM_LIMIT=40 timeout 120 "$W/fstr_leaf" $fl 2>&1; done | tr '\n' ' ')" = "918920 18918920 3785855 7497175 9888890 108888890 1000000 10000000 2999998 29999997 2000000 20000000 1000000 10000000 2000000 20000000 2000000 20000000 1000000 10000000 1000000 10000000 " ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL f-string helpers are not leaves: $(for fl in "count 10000000" "sum 10000000" "walk 10000000" "paren 10000000" "with 10000000" "slice 10000000" "both 10000000" "dmul 10000000" "dneg 10000000" "pat 10000000" "clo 10000000"; do RESID_MEM_LIMIT=40 timeout 120 "$W/fstr_leaf" $fl 2>&1 | tail -1; done | tr '\n' ' ') $(grep -m1 -i error "$W/fstr_leaf.log")"
fi
# Loop regions for `for` and `while` (lower.resid, lw_iter): loops whose
# bodies allocate and carry nothing, each run at n and at 10 n steps (the
# while-let shape over a file of n and 10 n pieces). Measured: 8 MB at
# both sizes; the compiler before kept every step's garbage: 13 to 47 MB
# at 200,000 steps, 140 to 469 MB at 2 million. The list-literal shapes
# (lit, wlit, and spawn: a for loop inline in a spawn's body) run on an
# 8 MB stack: each literal's staging array is one slot in the entry
# block; the compiler before took a new one each step and died of
# SIGSEGV within 200,000 steps.
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/iter_loops.resid -o "$W/iter_loops") > "$W/iter_loops.log" 2>&1; then
    il_ok=1; il_why=""
    il_exp() { # il_exp SHAPE N: the expected output, lines joined by |
        local q=$(($2 / 4))
        case "$1" in
            bind) echo "0 200 /p/0 x: 0|$q 200 /p/0 x: $q|$((2 * q)) 200 /p/0 x: $((2 * q))|$((3 * q)) 200 /p/0 x: $((3 * q))|done 0|" ;;
            expr) echo "done 0|" ;;
            list) echo "0 1:one:10|$q 3:three:$(((q - 2) / 3 + 30))|$((2 * q)) 2:two:$(((2 * q - 1) / 3 + 20))|$((3 * q)) 1:one:$((3 * q / 3 + 10))|done 0|" ;;
            nested) echo "0 row 0 col 0|$q row $((q / 100)) col 0|$((2 * q)) row $((2 * q / 100)) col 0|$((3 * q)) row $((3 * q / 100)) col 0|done 0|" ;;
            brk) echo "0 200 /p/0 x: 0|$q 200 /p/0 x: $q|$((3 * q)) 200 /p/0 x: $((3 * q))|$2 200 /p/0 x: $2|done 0|" ;;
            lit|spawn) local k o=""; for k in 0 $q $((2 * q)) $((3 * q)); do o="$o$k $((k + 11)) $((k % 10)):$((k + 3)) 5 $(case $((k % 3)) in 0) echo 7 ;; 1) echo 8 ;; *) echo 0 ;; esac)|"; done; echo "${o}done 0|" ;;
        esac
    }
    for il_n in 200000 2000000; do
        for il_s in bind expr list nested brk lit spawn; do
            il_out="$(RESID_STACK_MB=8 RESID_SPAWN_STACK_MB=8 RESID_MEM_LIMIT=40 timeout 120 "$W/iter_loops" "$il_s" "$il_n" 2>&1 | tr '\n' '|')"
            [ "$il_out" = "$(il_exp "$il_s" "$il_n")" ] || { il_ok=0; il_why="$il_why $il_s/$il_n: $il_out"; }
        done
        { echo F; yes 'y 2 abc' | head -n $((il_n - 1)); } | head -c $((il_n * 16)) > "$W/iter_loops_$il_n.txt"
        il_out="$(RESID_MEM_LIMIT=40 timeout 120 "$W/iter_loops" while "$W/iter_loops_$il_n.txt" 2>&1 | tr '\n' '|')"
        [ "$il_out" = "0 200 /p/6 x: 86|done 0|" ] || { il_ok=0; il_why="$il_why while/$il_n: $il_out"; }
        il_out="$(RESID_STACK_MB=8 RESID_MEM_LIMIT=40 timeout 120 "$W/iter_loops" wlit "$W/iter_loops_$il_n.txt" 2>&1 | tr '\n' '|')"
        [ "$il_out" = "0 97 6:89 5 0|done 0|" ] || { il_ok=0; il_why="$il_why wlit/$il_n: $il_out"; }
    done
    if [ "$il_ok" = 1 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL for and while loop regions:$il_why" | cut -c1-600; fi
else
    fail=$((fail + 1)); echo "FAIL for and while loop regions: $(grep -m1 -i error "$W/iter_loops.log")"
fi
# str_repeat's result is region memory (strutil.resid), so a loop and a
# scoped recursion that pad with it keep none of it. Measured: 4 MB; the
# runtime that took it from the heap kept every one (250 MB).
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/str_repeat.resid -o "$W/str_repeat") > "$W/str_repeat.log" 2>&1 \
    && RESID_MEM_LIMIT=24 timeout 120 "$W/str_repeat" > "$W/str_repeat.out" 2>&1 \
    && [ "$(tr '\n' ' ' < "$W/str_repeat.out")" = "137500000 23976000 xyxyxy " ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL str_repeat in a loop: $(tail -1 "$W/str_repeat.out" "$W/str_repeat.log" 2>/dev/null | tr '\n' ' ')"
fi
# Spawned regions in a loop (ctl.resid, Structured spawn): control blocks,
# each job's garbage and an aborted job's memory are given back at the
# join, and a job past the memory budget fails alone. Measured: 66 MB, the
# budget the memory bomb runs into; before, the first loop alone kept
# 120 MB and the bomb aborted the process.
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_jobs.resid -o "$W/spawn_jobs") > "$W/spawn_jobs.log" 2>&1 \
    && RESID_MEM_LIMIT=64 timeout 120 "$W/spawn_jobs" > "$W/spawn_jobs.out" 2>&1 \
    && [ "$(tr '\n' ' ' < "$W/spawn_jobs.out")" = "599997 -100000 40000780 4999950000 -2 3003 " ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL spawned regions in a loop: $(tail -1 "$W/spawn_jobs.out" "$W/spawn_jobs.log" 2>/dev/null | tr '\n' ' ')"
fi
# Spawns made at depth 0 whose results point into the job's region
# (ctl.resid, resid_spawn_out): the job's return moves the result to the
# heap and the job frees its region, and the join frees the control
# block. 300k string results, 20k lists and 20k records: 35 MB; before,
# each join kept the job's region page (the budget ran out after about
# 12k spawns; without one, the region range ran out at 262k, 1.6 GB).
# 5k options and 5k lists of closures too: a container of closures was
# moved as a closure (a list crashed; an option kept the job's region).
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_depth0.resid -o "$W/spawn_depth0") > "$W/spawn_depth0.log" 2>&1 \
    && RESID_MEM_LIMIT=48 timeout 300 "$W/spawn_depth0" > "$W/spawn_depth0.out" 2>&1 \
    && [ "$(cat "$W/spawn_depth0.out")" = "ok ok ok ok ok" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL depth-0 spawns returning region values: $(tail -1 "$W/spawn_depth0.out" "$W/spawn_depth0.log" 2>/dev/null | tr '\n' ' ')"
fi
# Loops whose body spawns (RB-33, lower.resid lr_region_ok and lw_ret;
# ctl.resid moves a job's result out of its region when its block lies in
# one): tail loops spawning on no step, every step or every 100th, each
# step making 160 KB of garbage, a loop carrying spawn results, a for loop,
# and 300k spawning steps. Measured: 7 MB; before, 4000 steps kept 644 MB
# whether the spawn ran or not, and a loop spawning every step recursed.
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_loops.resid -o "$W/spawn_loops") > "$W/spawn_loops.log" 2>&1 \
    && RESID_MEM_LIMIT=32 timeout 120 "$W/spawn_loops" > "$W/spawn_loops.out" 2>&1 \
    && [ "$(tr '\n' ' ' < "$W/spawn_loops.out")" = "53786 85234 54102 3997 3997 3 4000 300000 " ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL loops whose body spawns: $(tail -1 "$W/spawn_loops.out" "$W/spawn_loops.log" 2>/dev/null | tr '\n' ' ')"
fi
# Which spawns overlap, by loop form (tests/runtime/spawn_overlap.resid):
# a tail loop's unread spawns run on past their step and are joined when
# the function returns (a tail call is a nested call); a for or while
# body's spawns are joined at the body's end; a spawn read in its step is
# joined there. Timed: four 400 ms jobs, and a server whose first client
# is slow. From 03a98d6e to 0.15.0 a tail loop joined each step's spawns.
if (cd "$ROOT" && "$COMPILER" tests/runtime/spawn_overlap.resid -o "$W/spawn_overlap") > "$W/spawn_overlap.log" 2>&1 \
    && timeout 60 "$W/spawn_overlap" > "$W/spawn_overlap.out" 2>&1 \
    && [ "$(tr '\n' '|' < "$W/spawn_overlap.out")" = "tail loop, unread: overlapped|tail loop, half read: two rounds|tail loop, read in the step: one at a time|for loop, unread: one at a time|for loop, read in the step: one at a time|tail loop server: every client accepted at once, joined at its return|while loop server: the slow client held it|" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL spawns overlapping by loop form: $(grep -m1 -i error "$W/spawn_overlap.log") $(tr '\n' '|' < "$W/spawn_overlap.out" 2>/dev/null)"
fi
# A tail loop starting two servers that never end (Symbolon's run_all):
# within 4 s both have run and main has printed its line.
if (cd "$ROOT" && "$COMPILER" tests/runtime/spawn_tail_servers.resid -o "$W/spawn_tail_servers") > "$W/spawn_tail_servers.log" 2>&1; then
    timeout 4 "$W/spawn_tail_servers" > "$W/spawn_tail_servers.out" 2>&1
fi
# Tail loops whose spawns no step reads (tests/runtime/mem/spawn_unread.resid;
# ctl.resid, Loop jobs: captures moved into the job's own region, so the
# loop compacts without joining): 4000 steps dropping 160 KB and one job
# running through 4000 steps of garbage, and 300k steps, under a budget
# (152 s and 1055 threads while the pool's and the region range's locks
# were spins; futex locks now, ctl.resid Worker pool).
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_unread.resid -o "$W/spawn_unread") > "$W/spawn_unread.log" 2>&1 \
    && RESID_MEM_LIMIT=64 timeout 120 "$W/spawn_unread" mem > "$W/spawn_unread.out" 2> "$W/spawn_unread.err" \
    && RESID_MEM_LIMIT=64 timeout 120 "$W/spawn_unread" many >> "$W/spawn_unread.out" 2>> "$W/spawn_unread.err" \
    && [ "$(tr '\n' ' ' < "$W/spawn_unread.out")" = "3999 3999 300000 " ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL unread spawns in tail loops: $(tail -1 "$W/spawn_unread.out" "$W/spawn_unread.err" "$W/spawn_unread.log" 2>/dev/null | tr '\n' ' ')"
fi
# A job reading values the loop's old generation held when it started
# (red team F0: the first fix freed them under it), a List(Int) and a
# List(Str).
for t in spawn_oldgen spawn_oldgen_str; do
    want=$([ $t = spawn_oldgen ] && echo 300076 || echo 503)
    if (cd "$ROOT" && "$COMPILER" tests/runtime/$t.resid -o "$W/$t") > "$W/$t.log" 2>&1 \
        && timeout 120 "$W/$t" 300000 3000 > "$W/$t.out" 2>&1 \
        && [ "$(cat "$W/$t.out")" = "$want" ]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL a job reading the old generation ($t): $(sort "$W/$t.out" 2>/dev/null | uniq -c | head -3 | tr '\n' ' ') $(grep -m1 -i error "$W/$t.log" 2>/dev/null)"
    fi
done
# A tail loop with unread jobs, called 100 times under a budget (F1), and
# one whose phase after it needs 64 MB of 72 (F2): nothing stays charged.
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_leak.resid -o "$W/spawn_leak") > "$W/spawn_leak.log" 2>&1 \
    && RESID_MEM_LIMIT=64 timeout 300 "$W/spawn_leak" 100 > "$W/spawn_leak.out" 2>&1 \
    && [ "$(tail -1 "$W/spawn_leak.out")" = "89700" ] \
    && (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_stale.resid -o "$W/spawn_stale") > "$W/spawn_stale.log" 2>&1 \
    && RESID_MEM_LIMIT=72 timeout 120 "$W/spawn_stale" 100 > "$W/spawn_stale.out" 2>&1 \
    && [ "$(tail -1 "$W/spawn_stale.out")" = "done 7" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL unread jobs leaving memory behind: $(tail -1 "$W/spawn_leak.out" "$W/spawn_stale.out" 2>/dev/null | tr '\n' ' ')"
fi
# Tail calls to another function, and a growable parameter's musttail self
# call, in functions that let jobs run on (F3): 10M steps.
if (cd "$ROOT" && "$COMPILER" tests/runtime/spawn_mutual.resid -o "$W/spawn_mutual") > "$W/spawn_mutual.log" 2>&1 \
    && timeout 120 "$W/spawn_mutual" 10000000 > "$W/spawn_mutual.out" 2>&1 \
    && [ "$(cat "$W/spawn_mutual.out")" = "10000000 1000000" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL mutual tail calls with running jobs: $(tail -1 "$W/spawn_mutual.out" 2>/dev/null)"
fi
# What a running job captured is never written in place by ownership
# (own.resid, ow_spawn_names; P1, 0.5.0 to 0.15.0): records, lists, maps and
# strings, in tail loops and in plain functions, read or not.
if (cd "$ROOT" && "$COMPILER" tests/runtime/spawn_inplace.resid -o "$W/spawn_inplace") > "$W/spawn_inplace.log" 2>&1 \
    && timeout 120 "$W/spawn_inplace" > "$W/spawn_inplace.out" 2>&1 \
    && [ "$(tr '\n' '|' < "$W/spawn_inplace.out")" = "200 201 0 0|11 11 6 6|9 2 6 9 100 100|" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL in-place writes under a running job: $(grep -c BAD "$W/spawn_inplace.out" 2>/dev/null) BAD $(grep -m1 BAD "$W/spawn_inplace.out" 2>/dev/null)"
fi
# A server's tail loop with 1000 live connections and 1.6 GB of garbage
# made while they run (F4): the connections hold their jobs, not the
# garbage (base: 3.9 GB). The program reports its resident memory.
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_pin.resid -o "$W/spawn_pin") > "$W/spawn_pin.log" 2>&1 \
    && timeout 120 python3 -I -c "$NOTHP" "$W/spawn_pin" 100000 100 16 > "$W/spawn_pin.out" 2>&1 \
    && [ "$(tail -1 "$W/spawn_pin.out")" = "99999" ] \
    && [ "$(sed -n 's/^live connections 1000: rss \([0-9]*\) MB$/\1/p' "$W/spawn_pin.out")" -le 96 ] 2> /dev/null; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL live connections pinning garbage: $(tr '\n' ' ' < "$W/spawn_pin.out" 2>/dev/null)"
fi
# Round 3 of the review: 300 servers a tail loop starts all run under a
# budget (L1: a worker cap queued all but 129 until joined); jobs aborting
# while their children run finish (D1: the abort's discard waited for a
# child queued behind them); a generic tail loop's spawns, instantiated
# twice, compile and overlap (X1).
if (cd "$ROOT" && "$COMPILER" tests/runtime/spawn_servers.resid -o "$W/spawn_servers") > "$W/spawn_servers.log" 2>&1; then
    RESID_MEM_LIMIT=64 timeout 4 "$W/spawn_servers" 300 > "$W/spawn_servers.out" 2>&1
fi
if [ "$(grep '^task [0-9]* running$' "$W/spawn_servers.out" 2>/dev/null | sort -u | wc -l)" = 300 ] && grep -q "^main done$" "$W/spawn_servers.out"; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL 300 servers under a budget: $(sort -u "$W/spawn_servers.out" 2>/dev/null | grep -c running) ran $(grep -m1 -i error "$W/spawn_servers.log" 2>/dev/null)"
fi
if (cd "$ROOT" && "$COMPILER" tests/runtime/spawn_abort_child.resid -o "$W/spawn_abort_child") > "$W/spawn_abort_child.log" 2>&1 \
    && RESID_MEM_LIMIT=1024 timeout 120 "$W/spawn_abort_child" > "$W/spawn_abort_child.out" 2>&1 \
    && [ "$(cat "$W/spawn_abort_child.out")" = "errs 300" ] \
    && (cd "$ROOT" && "$COMPILER" tests/runtime/spawn_generic.resid -o "$W/spawn_generic") > "$W/spawn_generic.log" 2>&1 \
    && timeout 60 "$W/spawn_generic" > "$W/spawn_generic.out" 2>&1 \
    && [ "$(tr '\n' '|' < "$W/spawn_generic.out")" = "plain: overlapped|generic over Str: overlapped|generic over Int: overlapped|" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL aborting jobs with children, generic spawns: $(cat "$W/spawn_abort_child.out" 2>/dev/null) $(tr '\n' '|' < "$W/spawn_generic.out" 2>/dev/null) $(grep -m1 -i error "$W/spawn_generic.log" 2>/dev/null)"
fi
# Round 4 of the review: under a budget, jobs capturing only an Int are
# not refused by the capture headroom (H1: 50 of 50 run with 75% of the
# budget live); a step waits for its jobs to give memory back rather than
# abort (H2); a loop job no thread can start is refused, not run inline
# where it held the loop for ever (T1). Memory rule 4 (round 11): with
# room below the reserve, starts are refused at once (90% live: 0 of 50
# run; before, 50, as a start went ahead whenever no job ran), and jobs
# holding 2 MB each have the later starts refused (before, they waited
# for room: 200 of 200 ran); the jobs that start all finish (no "failed").
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_headroom.resid -o "$W/spawn_headroom") > "$W/spawn_headroom.log" 2>&1 \
    && RESID_MEM_LIMIT=64 timeout 60 "$W/spawn_headroom" false 6000000 > "$W/spawn_headroom.out" 2> "$W/spawn_headroom.err" \
    && [ "$(grep -c '^ran ' "$W/spawn_headroom.out")" = 50 ] && grep -q "^held 6000000$" "$W/spawn_headroom.out" && [ ! -s "$W/spawn_headroom.err" ] \
    && RESID_MEM_LIMIT=64 timeout 60 "$W/spawn_headroom" false 7300000 > "$W/spawn_headroom.out" 2> "$W/spawn_headroom.err" \
    && [ "$(grep -c '^ran ' "$W/spawn_headroom.out")" = 0 ] && grep -q "^held 7300000$" "$W/spawn_headroom.out" \
    && [ "$(cat "$W/spawn_headroom.err")" = "resid: a spawn whose result nobody read was refused (memory budget, or no thread could start); its job did not run" ] \
    && RESID_MEM_LIMIT=64 timeout 120 "$W/spawn_headroom" jobs 200 > "$W/spawn_headroom2.out" 2> "$W/spawn_headroom2.err" \
    && [ "$(tail -1 "$W/spawn_headroom2.out")" = "steps 200" ] && [ "$(grep -c '^hog ' "$W/spawn_headroom2.out")" -ge 1 ] && [ "$(cat "$W/spawn_headroom2.err")" = "resid: a spawn whose result nobody read was refused (memory budget, or no thread could start); its job did not run" ] \
    && RESID_MEM_LIMIT=64 timeout 120 "$W/spawn_headroom" jobs 1500 > "$W/spawn_headroom2.out" 2> "$W/spawn_headroom2.err" \
    && [ "$(tail -1 "$W/spawn_headroom2.out")" = "steps 200" ] && [ "$(grep -c '^hog ' "$W/spawn_headroom2.out")" -ge 1 ] && [ "$(cat "$W/spawn_headroom2.err")" = "resid: a spawn whose result nobody read was refused (memory budget, or no thread could start); its job did not run" ] \
    && (cd "$ROOT" && "$COMPILER" tests/runtime/spawn_no_thread.resid -o "$W/spawn_no_thread") > "$W/spawn_no_thread.log" 2>&1; then
    RESID_SPAWN_STACK_MB=1048576 timeout 20 "$W/spawn_no_thread" 400 > "$W/spawn_no_thread.out" 2>&1
    RESID_FAULT=5 RESID_FAULT_EVERY=1 timeout 20 "$W/spawn_no_thread" 400 >> "$W/spawn_no_thread.out" 2>&1
    if [ "$(grep -c "^main done$" "$W/spawn_no_thread.out")" = 2 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL a loop job no thread can start: $(grep -v '^up' "$W/spawn_no_thread.out" | head -3 | tr '\n' ' ')"; fi
else
    fail=$((fail + 1)); echo "FAIL the budget's headroom for loop jobs: $(grep -c '^ran ' "$W/spawn_headroom.out" 2>/dev/null) ran; $(grep -c '^hog ' "$W/spawn_headroom2.out" 2>/dev/null) hogs; $(tail -1 "$W/spawn_headroom2.out" "$W/spawn_headroom.err" "$W/spawn_headroom2.err" 2>/dev/null | tr '\n' ' ')"
fi
# Round 5 of the review: a loop job's start under a budget with room does
# not wait on a server (P1: 3000 starts behind 10 servers took 6.5 s under
# 1024 MB); a refused loop job left unread is said even when the step reads
# other refused jobs, or one twice (N1); a spawn no thread can start is
# Err, never run inline where its job waited for the spawner for ever, and
# 16 GB thread stacks start (I1).
if (cd "$ROOT" && "$COMPILER" tests/runtime/spawn_pace.resid -o "$W/spawn_pace") > "$W/spawn_pace.log" 2>&1 \
    && RESID_MEM_LIMIT=1024 timeout 60 "$W/spawn_pace" 10 > "$W/spawn_pace.out" 2>&1 \
    && [ "$(tr '\n' '|' < "$W/spawn_pace.out")" = "fast|main done|" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL loop job starts behind servers under a budget: $(tr '\n' ' ' < "$W/spawn_pace.out" 2>/dev/null) $(grep -m1 -i error "$W/spawn_pace.log" 2>/dev/null)"
fi
if (cd "$ROOT" && "$COMPILER" tests/runtime/spawn_note.resid -o "$W/spawn_note") > "$W/spawn_note.log" 2>&1; then
    ok=1
    for m in alone:0 withread:5 twice:10; do
        RESID_FAULT=1 RESID_FAULT_EVERY=1 timeout 60 "$W/spawn_note" "${m%%:*}" > "$W/spawn_note.out" 2> "$W/spawn_note.err"
        [ "$(cat "$W/spawn_note.out")" = "read errs ${m##*:}" ] \
            && [ "$(cat "$W/spawn_note.err")" = "resid: a spawn whose result nobody read was refused (memory budget, or no thread could start); its job did not run" ] \
            || { ok=0; echo "FAIL the note for an unread refused loop job (${m%%:*}): $(cat "$W/spawn_note.out" "$W/spawn_note.err" | tr '\n' ' ')"; }
    done
    if [ $ok = 1 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); fi
else
    fail=$((fail + 1)); echo "FAIL the note for an unread refused loop job: $(grep -m1 -i error "$W/spawn_note.log")"
fi
if (cd "$ROOT" && "$COMPILER" tests/runtime/spawn_inline_wait.resid -o "$W/spawn_inline_wait") > "$W/spawn_inline_wait.log" 2>&1 \
    && RESID_SPAWN_STACK_MB=16384 timeout 20 "$W/spawn_inline_wait" > "$W/spawn_inline_wait.out" 2>&1 \
    && [ "$(cat "$W/spawn_inline_wait.out")" = "received 5 bytes, sent true" ] \
    && RESID_FAULT=5 RESID_FAULT_EVERY=1 timeout 20 "$W/spawn_inline_wait" > "$W/spawn_inline_wait.out" 2>&1 \
    && [ "$(cat "$W/spawn_inline_wait.out")" = "received -1 bytes, sent true" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL a spawn no thread can start, 16 GB stacks: $(cat "$W/spawn_inline_wait.out" 2>/dev/null) $(grep -m1 -i error "$W/spawn_inline_wait.log" 2>/dev/null)"
fi
# Round 6 of the review: with no thread to be had, a fork-join read with
# nothing in between, and a spawn at a block's end, run on the spawning
# thread; any other is refused after a short wait, said once on stderr
# when nobody reads it, whatever its kind (R1). A stuck loop under a
# budget (jobs that do not end holding it) ends: its starts are refused
# at once once room is below the reserve (R2; rule 4, round 11).
if (cd "$ROOT" && "$COMPILER" tests/runtime/spawn_nothread_read.resid -o "$W/spawn_nothread_read") > "$W/spawn_nothread_read.log" 2>&1 \
    && RESID_FAULT=5 RESID_FAULT_EVERY=1 timeout 20 "$W/spawn_nothread_read" > "$W/spawn_nothread_read.out" 2> "$W/spawn_nothread_read.err" \
    && [ "$(tr '\n' '|' < "$W/spawn_nothread_read.out")" = "12497500 37497500|job 0 ran|job 1 ran|job 2 ran|main done|" ] \
    && [ "$(cat "$W/spawn_nothread_read.err")" = "resid: a spawn whose result nobody read was refused (memory budget, or no thread could start); its job did not run" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL spawns with no thread, read or not: $(cat "$W/spawn_nothread_read.out" "$W/spawn_nothread_read.err" 2>/dev/null | tr '\n' ' ') $(grep -m1 -i error "$W/spawn_nothread_read.log" 2>/dev/null)"
fi
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_stall.resid -o "$W/spawn_stall") > "$W/spawn_stall.log" 2>&1 \
    && RESID_MEM_LIMIT=40 timeout 90 "$W/spawn_stall" > "$W/spawn_stall.out" 2> "$W/spawn_stall.err" \
    && [ "$(cat "$W/spawn_stall.out")" = "loop ended under 15 s: true" ] && [ -s "$W/spawn_stall.err" ] \
    && ! grep -v -x -e "resid: a spawn whose result nobody read was refused (memory budget, or no thread could start); its job did not run" \
        -e "resid: a spawn whose result nobody read failed: memory budget exceeded (40 MB); set RESID_MEM_LIMIT (MB) to raise it" "$W/spawn_stall.err" > /dev/null; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL a stuck loop under a budget: $(cat "$W/spawn_stall.out" "$W/spawn_stall.err" 2>/dev/null | tr '\n' ' ') $(grep -m1 -i error "$W/spawn_stall.log" 2>/dev/null)"
fi
# Rule 3 of the memory rules: loop jobs leave the step its reserve (red
# team E, round 8).
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_reserve.resid -o "$W/spawn_reserve") > "$W/spawn_reserve.log" 2>&1 \
    && RESID_MEM_LIMIT=40 timeout 60 "$W/spawn_reserve" > "$W/spawn_reserve.out" 2> "$W/spawn_reserve.err" \
    && [ "$(cat "$W/spawn_reserve.out")" = "step work done within 12 s: true" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL the step's reserve under loop jobs: $(cat "$W/spawn_reserve.out" "$W/spawn_reserve.err" 2>/dev/null | tr '\n' ' ') $(grep -m1 -i error "$W/spawn_reserve.log" 2>/dev/null)"
fi
# Round 11, memory rules 2 and 4: memory given back goes to waiters before
# allocations that did not wait (a waiter served within 2 s while jobs
# keep starting; 3.5 s with the rule broken), and a start with room below
# the reserve is refused at once (a server loop of 40 starts of 4 and 8 MB
# ends within 3 s; with starts waiting, about 10 s each).
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_waiters_first.resid -o "$W/spawn_waiters_first") > "$W/spawn_waiters_first.log" 2>&1 \
    && RESID_MEM_LIMIT=32 timeout 60 "$W/spawn_waiters_first" > "$W/spawn_waiters_first.out" 2> "$W/spawn_waiters_first.err" \
    && grep -qx "waiter served within 2 s: true" "$W/spawn_waiters_first.out" && grep -qx "main done" "$W/spawn_waiters_first.out" \
    && ! grep -v -x -e "resid: a spawn whose result nobody read was refused (memory budget, or no thread could start); its job did not run" "$W/spawn_waiters_first.err" > /dev/null \
    && (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_refuse_now.resid -o "$W/spawn_refuse_now") > "$W/spawn_refuse_now.log" 2>&1 \
    && RESID_MEM_LIMIT=40 timeout 60 "$W/spawn_refuse_now" 4096 > "$W/spawn_refuse_now.out" 2> "$W/spawn_refuse_now.err" \
    && grep -qx "loop done within 3 s: true" "$W/spawn_refuse_now.out" && grep -qx "up" "$W/spawn_refuse_now.out" && [ "$(cat "$W/spawn_refuse_now.err")" = "resid: a spawn whose result nobody read was refused (memory budget, or no thread could start); its job did not run" ] \
    && RESID_MEM_LIMIT=40 timeout 60 "$W/spawn_refuse_now" 8192 > "$W/spawn_refuse_now.out" 2> "$W/spawn_refuse_now.err" \
    && grep -qx "loop done within 3 s: true" "$W/spawn_refuse_now.out" && grep -qx "up" "$W/spawn_refuse_now.out" && [ "$(cat "$W/spawn_refuse_now.err")" = "resid: a spawn whose result nobody read was refused (memory budget, or no thread could start); its job did not run" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL waiters first, starts refused at once: $(cat "$W/spawn_waiters_first.out" "$W/spawn_refuse_now.out" "$W/spawn_waiters_first.err" "$W/spawn_refuse_now.err" 2>/dev/null | grep -v '^ran$\|^up$' | tr '\n' ' ') $(grep -m1 -i error "$W/spawn_waiters_first.log" "$W/spawn_refuse_now.log" 2>/dev/null)"
fi
# Round 12, "main never waits on its jobs", over the whole job tree
# (round 13): a step's own charges never queue behind the waits of its
# jobs, its jobs' jobs and so on, so no step pauses while one waits (4 28
# at depths 1 to 3; before, one step took 10 s); a request that fits is
# served (5 26); a loop job asking for more than it could ever get fails at
# once (1 60), so it never holds a sibling back (spawn_over_cap). Once the loop and the servers above the job wait at their
# returns, a job that cannot fit gives up at once (rule 2's jam): the loop
# ends within 5 s. A side job's waiting jobs do not slow the step's work
# (spawn_side_jobs; before, 29 s). A step's caches go back while anyone
# waits: every job that starts finishes (stepfirst2 512; with the caches
# kept, jobs waited 10 s for the lists the step had freed, and failed).
F40="resid: a spawn whose result nobody read failed: memory budget exceeded (40 MB); set RESID_MEM_LIMIT (MB) to raise it"
R0="resid: a spawn whose result nobody read was refused (memory budget, or no thread could start); its job did not run"
own_ok=1
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_own_jobs.resid -o "$W/spawn_own_jobs") > "$W/spawn_own_jobs.log" 2>&1; then
    for a in "4 28 1" "4 28 2" "4 28 3" "5 26 1" "5 26 2" "1 60 1" "1 60 2"; do
        case "$a" in 5*) exp="job got 26 MB|loop ended within 5 s: true|no step took 1 s: true|"; ee="";; *) exp="loop ended within 5 s: true|no step took 1 s: true|"; ee="$F40";; esac
        # shellcheck disable=SC2086
        RESID_MEM_LIMIT=40 timeout 60 "$W/spawn_own_jobs" $a > "$W/spawn_own_jobs.out" 2> "$W/spawn_own_jobs.err"
        if [ "$(sort "$W/spawn_own_jobs.out" | tr '\n' '|')" != "$exp" ] || [ "$(cat "$W/spawn_own_jobs.err")" != "$ee" ]; then
            own_ok=0; echo "  spawn_own_jobs $a: $(sort "$W/spawn_own_jobs.out" | tr '\n' '|') $(tr '\n' ' ' < "$W/spawn_own_jobs.err")"
        fi
    done
else
    own_ok=0
fi
if [ $own_ok = 1 ] \
    && (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_side_jobs.resid -o "$W/spawn_side_jobs") > "$W/spawn_side_jobs.log" 2>&1 \
    && RESID_MEM_LIMIT=40 timeout 60 "$W/spawn_side_jobs" > "$W/spawn_side_jobs.out" 2> "$W/spawn_side_jobs.err" \
    && [ "$(cat "$W/spawn_side_jobs.out")" = "work took under 1 s: true (1)" ] && ! grep -v -x -e "$R0" -e "$F40" "$W/spawn_side_jobs.err" > /dev/null \
    && (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_over_cap.resid -o "$W/spawn_over_cap") > "$W/spawn_over_cap.log" 2>&1 \
    && RESID_MEM_LIMIT=40 timeout 60 "$W/spawn_over_cap" > "$W/spawn_over_cap.out" 2> "$W/spawn_over_cap.err" \
    && [ "$(cat "$W/spawn_over_cap.out")" = "B got 2 MB within 1 s: true" ] && [ "$(cat "$W/spawn_over_cap.err")" = "$F40" ] \
    && (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_step_garbage.resid -o "$W/spawn_step_garbage") > "$W/spawn_step_garbage.log" 2>&1 \
    && RESID_MEM_LIMIT=32 timeout 60 "$W/spawn_step_garbage" 512 > "$W/spawn_step_garbage.out" 2> "$W/spawn_step_garbage.err" \
    && [ "$(grep -c '^start$' "$W/spawn_step_garbage.out")" -ge 1 ] && [ "$(grep -c '^start$' "$W/spawn_step_garbage.out")" = "$(grep -c '^done$' "$W/spawn_step_garbage.out")" ] \
    && grep -qx "steps 200" "$W/spawn_step_garbage.out" && ! grep -v -x -e "$R0" "$W/spawn_step_garbage.err" > /dev/null; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL a thread never waits on its jobs: $(cat "$W/spawn_side_jobs.out" "$W/spawn_side_jobs.err" "$W/spawn_over_cap.out" 2>/dev/null | tr '\n' ' ') $(grep -c '^start$' "$W/spawn_step_garbage.out" 2>/dev/null)/$(grep -c '^done$' "$W/spawn_step_garbage.out" 2>/dev/null) $(cat "$W/spawn_step_garbage.err" 2>/dev/null | tr '\n' ' ') $(grep -m1 -i error "$W/spawn_own_jobs.log" "$W/spawn_side_jobs.log" "$W/spawn_over_cap.log" "$W/spawn_step_garbage.log" 2>/dev/null)"
fi
# Round 14: a step that waits for its loop job at its return gives back
# its cached pages first, and its return pops the loop before it waits for
# a job it let go of, so the job's ask fits (spawn_cachejoin, the job
# started at the first step and at the last; spawn_joinorder, the other
# jobs' results in the loop's region). Before, rule 2's jam ended the job.
# The queue's kept sums leave a step's own job out of what is ahead of it
# when the job's wait began first (spawn_desc_ahead).
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_cachejoin.resid -o "$W/spawn_cachejoin") > "$W/spawn_cachejoin.log" 2>&1 \
    && RESID_MEM_LIMIT=40 timeout 60 "$W/spawn_cachejoin" 18 20 6 0 > "$W/spawn_cachejoin.out" 2> "$W/spawn_cachejoin.err" \
    && RESID_MEM_LIMIT=40 timeout 60 "$W/spawn_cachejoin" 18 20 6 1 >> "$W/spawn_cachejoin.out" 2>> "$W/spawn_cachejoin.err" \
    && [ "$(tr '\n' '|' < "$W/spawn_cachejoin.out")" = "job got 6 MB|loop 190 1|job got 6 MB|loop 190 1|" ] && [ ! -s "$W/spawn_cachejoin.err" ] \
    && (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_joinorder.resid -o "$W/spawn_joinorder") > "$W/spawn_joinorder.log" 2>&1 \
    && RESID_MEM_LIMIT=40 timeout 60 "$W/spawn_joinorder" 22 20 600 6 > "$W/spawn_joinorder.out" 2> "$W/spawn_joinorder.err" \
    && [ "$(tr '\n' '|' < "$W/spawn_joinorder.out")" = "job 0 got 6 MB|ended 20 1|" ] && [ ! -s "$W/spawn_joinorder.err" ] \
    && (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_desc_ahead.resid -o "$W/spawn_desc_ahead") > "$W/spawn_desc_ahead.log" 2>&1 \
    && RESID_MEM_LIMIT=40 timeout 60 "$W/spawn_desc_ahead" 19 > "$W/spawn_desc_ahead.out" 2> "$W/spawn_desc_ahead.err" \
    && [ "$(tr '\n' '|' < "$W/spawn_desc_ahead.out")" = "step served within 1.5 s: true|J got 8 MB|ended 3 1|" ] && [ ! -s "$W/spawn_desc_ahead.err" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL a step waiting for its job at its return: $(cat "$W/spawn_cachejoin.out" "$W/spawn_cachejoin.err" "$W/spawn_joinorder.out" "$W/spawn_joinorder.err" "$W/spawn_desc_ahead.out" "$W/spawn_desc_ahead.err" 2>/dev/null | tr '\n' ' ') $(grep -m1 -i error "$W/spawn_cachejoin.log" "$W/spawn_joinorder.log" "$W/spawn_desc_ahead.log" 2>/dev/null)"
fi
# Round 15: a thread waiting at a join keeps its cached pages while
# nobody waits for memory, so fork-join code under a
# budget does not fault its pages in again at every step (spawn_joinkeep:
# page faults with a budget at most four times those without, plus 10,000,
# as parked workers' give-backs under load add a few thousand; before,
# 300,000 against 1,200). It counts as holding them, so rule 2's
# jam waits for it, and gives them back once anyone waits (spawn_joinheld;
# the first waiter wakes it, round 16; RESID_FAULT=7 makes it wait 300 ms
# after a wake before it looks). With RESID_FAULT=6 a
# memory waiter looks for room only every 2 s, so a small charge racing it
# for room that came back is decided: it stops at the waiter's mark
# (spawn_smallrule, with the marks taken again after an older waiter left,
# and with one waiter). Rule 3 as written (owner decision): a loop job's
# charge of more than 64 KB stops at its cap on its first try as when it
# waits (spawn_bigcap: a first try that went into half the reserve was
# served at once, past a waiter's cap).
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_joinkeep.resid -o "$W/spawn_joinkeep") > "$W/spawn_joinkeep.log" 2>&1 \
    && python3 -I -c '
import os, resource, subprocess, sys
def run(lim):
    e = dict(os.environ); e.pop("RESID_MEM_LIMIT", None)
    if lim: e["RESID_MEM_LIMIT"] = lim
    b = resource.getrusage(resource.RUSAGE_CHILDREN).ru_minflt
    o = subprocess.run(sys.argv[1:], env=e, capture_output=True, text=True, timeout=60)
    return resource.getrusage(resource.RUSAGE_CHILDREN).ru_minflt - b, o.stdout, o.stderr
a, oa, ea = run(None); b, ob, eb = run("512")
print(a, b)
sys.exit(0 if oa == ob and oa.strip() != "" and ea == "" and eb == "" and b <= 4 * a + 10000 else 1)' "$W/spawn_joinkeep" 5000 30000 > "$W/spawn_joinkeep.out" 2>&1 \
    && (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_joinheld.resid -o "$W/spawn_joinheld") > "$W/spawn_joinheld.log" 2>&1 \
    && RESID_MEM_LIMIT=64 timeout 60 "$W/spawn_joinheld" 8000 20 30 39500 > "$W/spawn_joinheld.out" 2> "$W/spawn_joinheld.err" \
    && RESID_FAULT=7 RESID_FAULT_EVERY=300 RESID_MEM_LIMIT=64 timeout 60 "$W/spawn_joinheld" 8000 20 30 39500 >> "$W/spawn_joinheld.out" 2>> "$W/spawn_joinheld.err" \
    && [ "$(tr '\n' '|' < "$W/spawn_joinheld.out")" = "job got 39500 KB within 2 s: true|loop 5700 1|job got 39500 KB within 2 s: true|loop 5700 1|" ] && [ ! -s "$W/spawn_joinheld.err" ] \
    && (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_smallrule.resid -o "$W/spawn_smallrule") > "$W/spawn_smallrule.log" 2>&1 \
    && RESID_FAULT=6 RESID_FAULT_EVERY=2000 RESID_MEM_LIMIT=40 timeout 60 "$W/spawn_smallrule" 12 8 4 14 8400 > "$W/spawn_smallrule.out1" 2> "$W/spawn_smallrule.err" \
    && RESID_FAULT=6 RESID_FAULT_EVERY=2000 RESID_MEM_LIMIT=40 timeout 60 "$W/spawn_smallrule" 20 0 4 10 6400 > "$W/spawn_smallrule.out2" 2>> "$W/spawn_smallrule.err" \
    && { LC_ALL=C sort "$W/spawn_smallrule.out1"; LC_ALL=C sort "$W/spawn_smallrule.out2"; } > "$W/spawn_smallrule.out" \
    && [ "$(tr '\n' '|' < "$W/spawn_smallrule.out")" = "H took 2100 lists|W1 got 8 MB|W2 got 4 MB within 3 s: true|ended 4 1|H took 1600 lists|W2 got 4 MB within 3 s: true|ended 4 1|" ] && [ ! -s "$W/spawn_smallrule.err" ] \
    && (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_bigcap.resid -o "$W/spawn_bigcap") > "$W/spawn_bigcap.log" 2>&1 \
    && RESID_MEM_LIMIT=40 timeout 60 "$W/spawn_bigcap" 18 8 5 > "$W/spawn_bigcap.out" 2> "$W/spawn_bigcap.err" \
    && [ "$(tr '\n' '|' < "$W/spawn_bigcap.out")" = "J got 5 MB after G ended: true|ended 2 1|" ] && [ ! -s "$W/spawn_bigcap.err" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL a join's caches, the small-charge rule and the cap: $(cat "$W/spawn_joinkeep.out" "$W/spawn_joinheld.out" "$W/spawn_joinheld.err" "$W/spawn_smallrule.out" "$W/spawn_smallrule.err" "$W/spawn_bigcap.out" "$W/spawn_bigcap.err" 2>/dev/null | tr '\n' ' ') $(grep -m1 -i error "$W/spawn_joinkeep.log" "$W/spawn_joinheld.log" "$W/spawn_smallrule.log" "$W/spawn_bigcap.log" 2>/dev/null)"
fi
# Round 16: a thread waiting at a join holding caches sleeps until its job
# ends or a first memory waiter wakes it, with no polling
# (spawn_joinsleep: 200 such joiners for 2 s make at most twice the
# voluntary context switches they make with no budget, plus 10,000; with
# a 10 ms poll, about 42,000 against 5,000).
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_joinsleep.resid -o "$W/spawn_joinsleep") > "$W/spawn_joinsleep.log" 2>&1 \
    && python3 -I -c '
import os, resource, subprocess, sys
def run(lim):
    e = dict(os.environ); e.pop("RESID_MEM_LIMIT", None)
    if lim: e["RESID_MEM_LIMIT"] = lim
    b = resource.getrusage(resource.RUSAGE_CHILDREN).ru_nvcsw
    o = subprocess.run(sys.argv[1:], env=e, capture_output=True, text=True, timeout=60)
    return resource.getrusage(resource.RUSAGE_CHILDREN).ru_nvcsw - b, o.stdout, o.stderr
a, oa, ea = run(None); b, ob, eb = run("4096")
print(a, b, oa.strip())
sys.exit(0 if oa == ob and oa == "started 200\n" and ea == "" and eb == "" and b <= 2 * a + 10000 else 1)' "$W/spawn_joinsleep" 200 2000 > "$W/spawn_joinsleep.out" 2>&1; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL joiners holding caches sleep: $(cat "$W/spawn_joinsleep.out" 2>/dev/null | tr '\n' ' ') $(grep -m1 -i error "$W/spawn_joinsleep.log" 2>/dev/null)"
fi
# Round 16, owner decision "rule 3 covers the whole job tree": every
# charge for a loop job or a job it started, at any depth (a job's result
# page on its worker, refused spawns' blocks, starts), stops at the loop
# job's cap (spawn_treecap: main gets 1600 KB at once while the loop
# job's tree holds 650 Results, one level down, two and three, with jobs
# that only return a number or also make a list; before, the tree took
# the step's reserve up to the budget and main waited until it let go),
# and such a job waits for room as a loop job does (kind "wait": a job
# the loop job joins is served once a sibling ends, not refused).
TC="main got 1600 KB within 1 s: true|ended 2 1|"
TF="resid: a spawn whose result nobody read failed: memory budget exceeded (40 MB); set RESID_MEM_LIMIT (MB) to raise it"
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_treecap.resid -o "$W/spawn_treecap") > "$W/spawn_treecap.log" 2>&1 \
    && RESID_MEM_LIMIT=40 timeout 60 "$W/spawn_treecap" 25 1 650 pad 1600 > "$W/spawn_treecap.out1" 2> "$W/spawn_treecap.err1" \
    && [ "$(tr '\n' '|' < "$W/spawn_treecap.out1")" = "$TC" ] && [ "$(cat "$W/spawn_treecap.err1")" = "$TF" ] \
    && RESID_MEM_LIMIT=40 timeout 60 "$W/spawn_treecap" 25 2 650 page 1600 > "$W/spawn_treecap.out2" 2> "$W/spawn_treecap.err" \
    && RESID_MEM_LIMIT=40 timeout 60 "$W/spawn_treecap" 25 3 650 page 1600 >> "$W/spawn_treecap.out2" 2>> "$W/spawn_treecap.err" \
    && RESID_MEM_LIMIT=40 timeout 60 "$W/spawn_treecap" 25 2 650 own 1600 >> "$W/spawn_treecap.out2" 2>> "$W/spawn_treecap.err" \
    && RESID_MEM_LIMIT=40 timeout 60 "$W/spawn_treecap" 20 1 8 wait 4096 >> "$W/spawn_treecap.out2" 2>> "$W/spawn_treecap.err" \
    && [ "$(tr '\n' '|' < "$W/spawn_treecap.out2")" = "$TC$TC${TC}C got 4096 KB: true|ended 2 1|" ] && [ ! -s "$W/spawn_treecap.err" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL a loop job's tree held to its cap: $(cat "$W/spawn_treecap.out1" "$W/spawn_treecap.err1" "$W/spawn_treecap.out2" "$W/spawn_treecap.err" 2>/dev/null | tr '\n' ' ') $(grep -m1 -i error "$W/spawn_treecap.log" 2>/dev/null)"
fi
# Round 17, owner decision "wait, like other charges": a start made in a
# loop job's tree (its block, cell, capture copies) that does not fit
# waits under rules 1-2 as the job's other charges do (spawn_treestart:
# 200 starts made while the room is below the tree's cap all start once a
# sibling gives its room back; before, 63 were refused at once; kind
# "jam": with nothing else running, each such wait is ended by rule 2's
# jam at once, as a loop job's own, not after its 10 s). The red team's
# stress (600 children under load; before, 41 to 56 refused at once) is
# in the heavy-load set, not here: under that pressure rule 2's jam may
# rightly end a child too, which its output cannot tell apart.
T40="resid: a spawn whose result nobody read failed: memory budget exceeded (40 MB); set RESID_MEM_LIMIT (MB) to raise it"
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_treestart.resid -o "$W/spawn_treestart") > "$W/spawn_treestart.log" 2>&1 \
    && RESID_MEM_LIMIT=40 timeout 60 "$W/spawn_treestart" 20 10000 200 5000 wait > "$W/spawn_treestart.out" 2> "$W/spawn_treestart.err" \
    && [ "$(tr '\n' '|' < "$W/spawn_treestart.out")" = "J refused 0 of 200|ended 2 1|" ] && [ ! -s "$W/spawn_treestart.err" ] \
    && RESID_MEM_LIMIT=40 timeout 20 "$W/spawn_treestart" 20 10500 3000 0 jam > "$W/spawn_treestart.out2" 2> "$W/spawn_treestart.err2" \
    && [ "$(cat "$W/spawn_treestart.out2")" = "ended 2 1" ] && [ "$(cat "$W/spawn_treestart.err2")" = "$T40" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL starts in a loop job's tree wait: $(cat "$W/spawn_treestart.out" "$W/spawn_treestart.err" "$W/spawn_treestart.out2" "$W/spawn_treestart.err2" 2>/dev/null | tr '\n' ' ') $(grep -m1 -i error "$W/spawn_treestart.log" 2>/dev/null)"
fi
# Round 17: a charge about to be refused with no wait (rule 4's start
# check, a plain job's allocation, a refused spawn's block) first asks
# the threads asleep at a join holding caches to give them back, and
# looks again (ctl.resid, sp_jr_reclaim): rule 4 refuses none of a loop
# job's starts made while its step waits for it holding its loop's pages
# (spawn_jr_rule4; before, the refused note), and a plain job holds as
# much after main joined ten jobs as before (spawn_jr_plain; before,
# 8,128 KB then 7,104).
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_jr_rule4.resid -o "$W/spawn_jr_rule4") > "$W/spawn_jr_rule4.log" 2>&1 \
    && (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_jr_plain.resid -o "$W/spawn_jr_plain") > "$W/spawn_jr_plain.log" 2>&1 \
    && RESID_MEM_LIMIT=64 timeout 60 "$W/spawn_jr_rule4" 30000 20 30 12000 > "$W/spawn_jr_rule4.out" 2> "$W/spawn_jr_rule4.err" \
    && [ "$(tr '\n' '|' < "$W/spawn_jr_rule4.out")" = "J refused 0 of 20|loop 5700 1 G 1|" ] && [ ! -s "$W/spawn_jr_rule4.err" ] \
    && RESID_MEM_LIMIT=40 timeout 60 "$W/spawn_jr_plain" 30000 10 0 > "$W/spawn_jr_plain.out" 2> "$W/spawn_jr_plain.err" \
    && [ ! -s "$W/spawn_jr_plain.err" ] \
    && FB=$(sed -n 's/^refused 0 of 0; failed 0; fit before \([0-9]*\) after \([0-9]*\) 1$/\1 \2/p' "$W/spawn_jr_plain.out") \
    && [ -n "$FB" ] && [ "${FB% *}" = "${FB#* }" ] && [ "${FB% *}" -gt 0 ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL joiners' caches before a refusal: $(cat "$W/spawn_jr_rule4.out" "$W/spawn_jr_rule4.err" "$W/spawn_jr_plain.out" "$W/spawn_jr_plain.err" 2>/dev/null | tr '\n' ' ') $(grep -m1 -i error "$W/spawn_jr_rule4.log" "$W/spawn_jr_plain.log" 2>/dev/null)"
fi
# Round 17: refused spawns' blocks that a job's abort skipped are given
# back when the job ends (ctl.resid, sp_rl_drop_since): 200 jobs each
# abort holding 25 refused spawns' Results (RESID_FAULT=1 refuses every
# other start), RESID_AUDIT=1 says any block a job left live (none), and
# a job then holds 30 MB of the 40 (blocks left live took 10 MB).
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_rl_drop.resid -o "$W/spawn_rl_drop") > "$W/spawn_rl_drop.log" 2>&1 \
    && RESID_AUDIT=1 RESID_FAULT=1 RESID_MEM_LIMIT=40 timeout 60 "$W/spawn_rl_drop" 200 50 30000 > "$W/spawn_rl_drop.out" 2> "$W/spawn_rl_drop.err" \
    && [ "$(cat "$W/spawn_rl_drop.out")" = "failed 200 of 200; 30000 KB after: true" ] && [ ! -s "$W/spawn_rl_drop.err" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL refused spawns' blocks given back at a job's end: $(cat "$W/spawn_rl_drop.out" 2>/dev/null) $(sort "$W/spawn_rl_drop.err" 2>/dev/null | uniq -c | head -3 | tr '\n' ' ') $(grep -m1 -i error "$W/spawn_rl_drop.log" 2>/dev/null)"
fi
# Round 18: a refusal waits for the joiners' caches only when they, all
# told, could close its gap (ctl.resid, sp_jr_reclaim): 300 starts rule
# 4 refuses while 8 fork-join jobs hold a few pages each at their joins
# take no time between them (spawn_jr_gap, under RESID_FAULT=7, where a
# woken joiner looks again only after 200 ms; before, each refusal waited
# its 10 ms: 2.6 s).
REF="resid: a spawn whose result nobody read was refused (memory budget, or no thread could start); its job did not run"
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_jr_gap.resid -o "$W/spawn_jr_gap") > "$W/spawn_jr_gap.log" 2>&1 \
    && RESID_FAULT=7 RESID_FAULT_EVERY=200 RESID_MEM_LIMIT=64 timeout 60 "$W/spawn_jr_gap" 54000 8 300 3000 > "$W/spawn_jr_gap.out" 2> "$W/spawn_jr_gap.err" \
    && [ "$(tr '\n' '|' < "$W/spawn_jr_gap.out")" = "300 refused starts took under 300 ms: true|end 0 1|" ] \
    && [ "$(grep -cx -e "$REF" "$W/spawn_jr_gap.err")" = 1 ] && ! grep -qv -x -e "$REF" -e 'took [0-9]* ms' "$W/spawn_jr_gap.err"; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL a refusal waits for joiners' caches only when they could serve it: $(cat "$W/spawn_jr_gap.out" "$W/spawn_jr_gap.err" 2>/dev/null | sort | uniq -c | head -5 | tr '\n' ' ') $(grep -m1 -i error "$W/spawn_jr_gap.log" 2>/dev/null)"
fi
# Round 19: a refused charge never shows on the budget's total (malloc.resid,
# mem_charge_now: checked and moved in one step): 8 fork-join jobs, whose
# children may not wait, run while main's jobs ask for 100 MB under 64 MB
# 20,000 times; none of them or their children fails (spawn_overcount;
# before, the refused 100 MB counted for a moment and all 8 failed).
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_overcount.resid -o "$W/spawn_overcount") > "$W/spawn_overcount.log" 2>&1 \
    && RESID_MEM_LIMIT=64 timeout 60 "$W/spawn_overcount" 1000 8 20000 0 3000 > "$W/spawn_overcount.out" 2> "$W/spawn_overcount.err" \
    && [ "$(cat "$W/spawn_overcount.out")" = "refused 20000 of 20000; fork-join jobs failed 0 of 8; children refused 0" ] \
    && ! grep -qv '^took [0-9]* ms; rounds [0-9]*$' "$W/spawn_overcount.err"; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL a refused charge never counts against the budget: $(cat "$W/spawn_overcount.out" "$W/spawn_overcount.err" 2>/dev/null | sort | uniq -c | head -5 | tr '\n' ' ') $(grep -m1 -i error "$W/spawn_overcount.log" 2>/dev/null)"
fi
# r5 merge: a File a loop job captures moves into it at the start, as any
# spawn's does, before its captures move into the job's own region; a
# refused start keeps its File moved and never hands it to the next job
# (spawn_file_loopjob). RESID_FAULT=1 refuses every third start: each
# step starts a loop job and a probe, so every other one refused only
# probes.
mkdir -p "$W/fl" "$W/flf"
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_file_loopjob.resid -o "$W/spawn_file_loopjob") > "$W/spawn_file_loopjob.log" 2>&1 \
    && timeout 60 "$W/spawn_file_loopjob" "$W/fl" 100 > "$W/spawn_file_loopjob.out" 2> "$W/spawn_file_loopjob.err" \
    && [ "$(cat "$W/spawn_file_loopjob.out")" = "read 50 of 50 jobs: ok 50, refused false; spawner's copies usable 0" ] \
    && RESID_FAULT=1 RESID_FAULT_EVERY=3 timeout 60 "$W/spawn_file_loopjob" "$W/flf" 100 > "$W/spawn_file_loopjob_f.out" 2> "$W/spawn_file_loopjob_f.err" \
    && grep -qx "read 50 of 50 jobs: ok [0-9]*, refused true; spawner's copies usable 0" "$W/spawn_file_loopjob_f.out"; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL Files moved into loop jobs: $(cat "$W/spawn_file_loopjob.out" "$W/spawn_file_loopjob_f.out" 2>/dev/null | tr '\n' ' ') $(head -3 "$W/spawn_file_loopjob.err" 2>/dev/null | tr '\n' ' ') $(grep -m1 -i error "$W/spawn_file_loopjob.log" 2>/dev/null)"
fi
# Round 13, "charge less + break the jam": a started job is charged the
# pages it touches, so 200 waiting jobs never hold the loop's cap between
# them and all finish (spawn_pile; before, 180 jobs each charged 141 KB up
# front left about 35 waiting 10 s and failing), and 200 sleeping jobs
# leave the step its 20 MB (spawn_idle_charge); when every job waits and
# none could fit, with nothing else running, the newest gives up at once
# and the others go on (spawn_jam; before, each waited 10 s).
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_pile.resid -o "$W/spawn_pile") > "$W/spawn_pile.log" 2>&1 \
    && RESID_MEM_LIMIT=40 timeout 60 "$W/spawn_pile" 200 > "$W/spawn_pile.out" 2> "$W/spawn_pile.err" \
    && [ "$(grep -c '^done$' "$W/spawn_pile.out")" = 200 ] && grep -qx "started 200" "$W/spawn_pile.out" && [ ! -s "$W/spawn_pile.err" ] \
    && (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_idle_charge.resid -o "$W/spawn_idle_charge") > "$W/spawn_idle_charge.log" 2>&1 \
    && RESID_MEM_LIMIT=40 timeout 60 "$W/spawn_idle_charge" > "$W/spawn_idle_charge.out" 2> "$W/spawn_idle_charge.err" \
    && [ "$(grep -v '^up$' "$W/spawn_idle_charge.out")" = "step got 20 MB within 500 ms: true (200)" ] && [ "$(grep -c '^up$' "$W/spawn_idle_charge.out")" = 200 ] && [ ! -s "$W/spawn_idle_charge.err" ] \
    && (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_jam.resid -o "$W/spawn_jam") > "$W/spawn_jam.log" 2>&1 \
    && RESID_MEM_LIMIT=40 timeout 60 "$W/spawn_jam" > "$W/spawn_jam.out" 2> "$W/spawn_jam.err" \
    && grep -qx "loop ended within 5 s: true (40)" "$W/spawn_jam.out" && [ "$(grep -c '^done$' "$W/spawn_jam.out")" -ge 1 ] \
    && grep -qx -e "$F40" "$W/spawn_jam.err" && ! grep -v -x -e "$R0" -e "$F40" "$W/spawn_jam.err" > /dev/null; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL many waiting jobs: $(grep -c '^done$' "$W/spawn_pile.out" 2>/dev/null) of 200 done; $(grep -v '^up$' "$W/spawn_idle_charge.out" 2>/dev/null) $(tr '\n' ' ' < "$W/spawn_pile.err" 2>/dev/null) jam: $(grep -c '^done$' "$W/spawn_jam.out" 2>/dev/null) done, $(grep -v '^done$' "$W/spawn_jam.out" 2>/dev/null | tr '\n' ' ') $(sort "$W/spawn_jam.err" 2>/dev/null | uniq -c | tr '\n' ' ') $(grep -m1 -i error "$W/spawn_pile.log" "$W/spawn_idle_charge.log" "$W/spawn_jam.log" 2>/dev/null)"
fi
# Round 9 of the review: after a loop job gives up for room, starts go
# ahead again when room comes back (G).
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_stuck_lift.resid -o "$W/spawn_stuck_lift") > "$W/spawn_stuck_lift.log" 2>&1 \
    && RESID_MEM_LIMIT=40 timeout 60 "$W/spawn_stuck_lift" > "$W/spawn_stuck_lift.out" 2> "$W/spawn_stuck_lift.err" \
    && [ "$(grep -c '^phase 2 job ' "$W/spawn_stuck_lift.out")" = 20 ] && grep -qx "phase 2 over" "$W/spawn_stuck_lift.out"; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL loop jobs after the budget was stuck once: $(grep -c '^phase 2 job ' "$W/spawn_stuck_lift.out" 2>/dev/null) ran; $(cat "$W/spawn_stuck_lift.err" 2>/dev/null | tr '\n' ' ') $(grep -m1 -i error "$W/spawn_stuck_lift.log" 2>/dev/null)"
fi
# Round 8 of the review: tiny jobs taking memory and giving it back keep
# no waiter waiting past its 10 s (F; rule 2).
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_starve.resid -o "$W/spawn_starve") > "$W/spawn_starve.log" 2>&1 \
    && RESID_MEM_LIMIT=64 timeout 90 "$W/spawn_starve" > "$W/spawn_starve.out" 2> "$W/spawn_starve.err" \
    && [ "$(tr '\n' '|' < "$W/spawn_starve.out")" = "waiter done within 15 s: true|main done|" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL a wait for memory while tiny jobs end: $(cat "$W/spawn_starve.out" "$W/spawn_starve.err" 2>/dev/null | tr '\n' ' ') $(grep -m1 -i error "$W/spawn_starve.log" 2>/dev/null)"
fi
# Round 7 of the review: a loop job that fails and that nobody reads is
# said on stderr (A); jobs an abort's pop joins are freed, so a job that
# aborts with many jobs let go leaks nothing (B).
if (cd "$ROOT" && "$COMPILER" tests/runtime/spawn_failed_note.resid -o "$W/spawn_failed_note") > "$W/spawn_failed_note.log" 2>&1 \
    && timeout 60 "$W/spawn_failed_note" > "$W/spawn_failed_note.out" 2> "$W/spawn_failed_note.err" \
    && [ "$(cat "$W/spawn_failed_note.out")" = "steps 50" ] && [ "$(wc -l < "$W/spawn_failed_note.err")" = 1 ] \
    && grep -q "^resid: a spawn whose result nobody read failed: list index out of bounds: index [0-9]*, length 10$" "$W/spawn_failed_note.err"; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL the note for a failed job nobody read: $(cat "$W/spawn_failed_note.out" "$W/spawn_failed_note.err" 2>/dev/null | tr '\n' ' ') $(grep -m1 -i error "$W/spawn_failed_note.log" 2>/dev/null)"
fi
if (cd "$ROOT" && "$COMPILER" tests/runtime/spawn_abort_mem.resid -o "$W/spawn_abort_mem") > "$W/spawn_abort_mem.log" 2>&1 \
    && timeout 120 "$W/spawn_abort_mem" > "$W/spawn_abort_mem.out" 2>&1 \
    && [ "$(cat "$W/spawn_abort_mem.out")" = "oks 0, grew under 8 MB: true" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL memory of jobs an abort joins: $(cat "$W/spawn_abort_mem.out" 2>/dev/null | tr '\n' ' ') $(grep -m1 -i error "$W/spawn_abort_mem.log" 2>/dev/null)"
fi
# Fixed-capacity captures of a loop job (red team G1): their staged copies
# lie in the loop's region; their bytes move into the job's own.
for t in spawn_fixed_list spawn_fixed_str; do
    if (cd "$ROOT" && "$COMPILER" tests/runtime/$t.resid -o "$W/$t") > "$W/$t.log" 2>&1 \
        && timeout 120 "$W/$t" > "$W/$t.out" 2>&1 && [ "$(cat "$W/$t.out")" = "300000" ]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL a fixed-capacity capture ($t): $(sort "$W/$t.out" 2>/dev/null | uniq -c | head -3 | tr '\n' ' ') $(grep -m1 -i error "$W/$t.log" 2>/dev/null)"
    fi
done
# A loop job's capture moves refused (G3, RESID_FAULT=4: every other one):
# the spawn's Err, never an abort (the refusals fall on the steps that
# read their job, so nothing is said on stderr).
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_caps_refused.resid -o "$W/spawn_caps_refused") > "$W/spawn_caps_refused.log" 2>&1 \
    && timeout 60 "$W/spawn_caps_refused" > "$W/spawn_caps_refused.out" 2>&1 \
    && RESID_FAULT=4 RESID_FAULT_EVERY=2 timeout 60 "$W/spawn_caps_refused" >> "$W/spawn_caps_refused.out" 2>&1 \
    && [ "$(tr '\n' '|' < "$W/spawn_caps_refused.out")" = "read 100, all Ok or Err: true|refused some: false|main went on|read 100, all Ok or Err: true|refused some: true|main went on|" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL refused capture moves: $(tr '\n' '|' < "$W/spawn_caps_refused.out" 2>/dev/null)"
fi
if grep -q "^task 0 running$" "$W/spawn_tail_servers.out" 2>/dev/null && grep -q "^task 1 running$" "$W/spawn_tail_servers.out" && grep -q "^main done$" "$W/spawn_tail_servers.out"; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL a tail loop starting servers: $(grep -m1 -i error "$W/spawn_tail_servers.log" 2>/dev/null) $(sort "$W/spawn_tail_servers.out" 2>/dev/null | uniq -c | tr '\n' ' ')"
fi
# Tail loops carrying a Str that changes (RB-32, lower.resid lr_evac_tys):
# 300k steps of 16 KB garbage each, in three shapes, in a spawn too, and an
# in-place accumulator (which keeps no region). Measured: 9 MB; before,
# each loop kept every step's garbage (about 5 GB).
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/str_carry.resid -o "$W/str_carry") > "$W/str_carry.log" 2>&1 \
    && RESID_MEM_LIMIT=32 timeout 120 "$W/str_carry" > "$W/str_carry.out" 2>&1 \
    && [ "$(tr '\n' ' ' < "$W/str_carry.out")" = "ok 2000 299999 even 01234560 100000 012345678901 ok 2000 299999 " ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL loops carrying a Str: $(tail -1 "$W/str_carry.out" "$W/str_carry.log" 2>/dev/null | tr '\n' ' ')"
fi
# Owned lists ending in a Result or an Option (RB-37, lo_ce_con): two
# million writes or pushes. Measured: 43 MB; before, 112 MB for the two
# Result loops (each `with` copied a path).
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/result_lists.resid -o "$W/result_lists") > "$W/result_lists.log" 2>&1 \
    && [ "$(for m in b d p; do RESID_MEM_LIMIT=80 timeout 120 "$W/result_lists" $m; done | tr '\n' ' ')" = "2000127 2097279 2000127 " ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL owned lists ending in a sum: $(tail -1 "$W/result_lists.log" 2>/dev/null | tr '\n' ' ')"
fi
# A spawn made in a loop's region takes its result region's page from the
# spawning thread's cache, and the join gives it back (ctl.resid,
# rt_spawn_start): with no budget, spawn_depth0's 350k spawns make a few
# madvise calls. Before, a page the worker took went back to the kernel at
# every compaction: about a million (and three times the run time).
# Skipped without strace.
if command -v strace > /dev/null 2>&1 && [ -x "$W/spawn_depth0" ]; then
    nmad=$(strace -f -c -e trace=madvise "$W/spawn_depth0" 2>&1 > /dev/null | awk '$NF == "madvise" { print $4 }')
    if [ -n "$nmad" ] && [ "$nmad" -lt 10000 ]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL spawn result pages from the spawning thread's cache: ${nmad:-no count} madvise calls"
    fi
fi
# Refusals forced at each point of a spawn's start and of a job's region
# push (ctl.resid, rt_fault: RESID_FAULT=k, every RESID_FAULT_EVERY-th
# reach): half the spawns refused, as Err, the rest run. At point 2 (the
# start's heap copy of the frames made, its region copy refused), the
# copy is given back: before, 500,000 lost copies ran the budget out and
# about 36,000 more starts were refused.
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_faults.resid -o "$W/spawn_faults") > "$W/spawn_faults.log" 2>&1 \
    && [ "$(for k in 1 2 3; do RESID_FAULT=$k RESID_FAULT_EVERY=2 RESID_MEM_LIMIT=32 timeout 120 "$W/spawn_faults" 1000000; done | tr '\n' ' ')" = "job ran true refused 500000 main refused 500 job ran true refused 500000 main refused 0 job ran true refused 500000 main refused 500 " ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL forced refusals in spawn starts: $(tail -1 "$W/spawn_faults.log" 2>/dev/null)"
fi
# Tail loops returning a sum with only scalars carried, and a non-tail
# fold returning one (RB-42, lower.resid lr_region_ok and lw_con): 200
# steps that each call a function making a 4 MB list. Measured: 12 MB;
# before, 1.6 GB.
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/result_loops.resid -o "$W/result_loops") > "$W/result_loops.log" 2>&1 \
    && RESID_MEM_LIMIT=64 timeout 120 "$W/result_loops" > "$W/result_loops.out" 2>&1 \
    && [ "$(cat "$W/result_loops.out")" = "794 total 794 794 200 1 794" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL loops returning a sum: $(tail -1 "$W/result_loops.out" "$W/result_loops.log" 2>/dev/null | tr '\n' ' ')"
fi
# Spawns under a used-up budget (ctl.resid, rt_spawn_start's catch;
# region.resid, region_grow; ctl.resid, sp_snapshot): a refused start is
# the spawn's Err(RegionError), from main and from a job, and 1500 jobs the
# budget aborts while their regions run leave room for a 12 MB job. Before,
# main aborted at the first refused start, a job at its own, and the
# aborted jobs' lost pages and heap left no room.
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_refused.resid -o "$W/spawn_refused") > "$W/spawn_refused.log" 2>&1 \
    && RESID_MEM_LIMIT=40 timeout 150 "$W/spawn_refused" > "$W/spawn_refused.out" 2>&1 \
    && [ "$(tr '\n' ' ' < "$W/spawn_refused.out")" = "main: refused some true job: ran true, refused some true aborted 1500: 12 MB before true, after true " ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL spawns under a used-up budget: $(tail -1 "$W/spawn_refused.out" "$W/spawn_refused.log" 2>/dev/null | tr '\n' ' ')"
fi
# Large results of spawns in a loop with a region (ctl.resid, rt_spawn_out:
# a large run moves into the job's result region by adoption), read back.
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_big.resid -o "$W/spawn_big") > "$W/spawn_big.log" 2>&1 \
    && RESID_MEM_LIMIT=48 timeout 120 "$W/spawn_big" > "$W/spawn_big.out" 2>&1 \
    && [ "$(tr '\n' ' ' < "$W/spawn_big.out")" = "2075 6003000050 " ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL large spawn results in a loop: $(tail -1 "$W/spawn_big.out" "$W/spawn_big.log" 2>/dev/null | tr '\n' ' ')"
fi
# Owned updates of a large list a call froze (map.resid, no_thaw_cost):
# after about one copy's worth of path copies the list is thawed and then
# written in place, in loops that have no region. Measured: under 1 MB;
# before, each update copied a path for good (1.2 GB). The debt is each
# list's own: another list's thaw every 25 steps does not reset it (3 MB;
# with one debt per thread, 87 MB).
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/list_with.resid -o "$W/list_with") > "$W/list_with.log" 2>&1 \
    && RESID_MEM_LIMIT=32 timeout 120 "$W/list_with" > "$W/list_with.out" 2>&1 \
    && [ "$(tr '\n' ' ' < "$W/list_with.out")" = "257 999994 999999 15 5001 99999 7 0 1 1 " ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL owned updates of a frozen list: $(tail -1 "$W/list_with.out" "$W/list_with.log" 2>/dev/null | tr '\n' ' ')"
fi
# A list shortened where it lies (compiler/shorten.resid): a copy a step
# would be 24 GB.
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/list_shorten.resid -o "$W/list_shorten") > "$W/list_shorten.log" 2>&1 \
    && RESID_MEM_LIMIT=16 timeout 120 "$W/list_shorten" > "$W/list_shorten.out" 2>&1 \
    && [ "$(cat "$W/list_shorten.out")" = "50000 1 1 49998 10000 9999" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL owned lists shortened in place: $(tail -1 "$W/list_shorten.out" "$W/list_shorten.log" 2>/dev/null | tr '\n' ' ')"
fi
# xs.grow shares its buffer's tip as an append does (map.resid,
# list_grow), so a run of grows is amortized and leaves no copies behind.
# Measured: 30 MB; before, every grow copied the list (over 13 GB here).
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/list_grow.resid -o "$W/list_grow") > "$W/list_grow.log" 2>&1 \
    && RESID_MEM_LIMIT=48 timeout 120 "$W/list_grow" > "$W/list_grow.out" 2>&1 \
    && [ "$(tr '\n' ' ' < "$W/list_grow.out")" = "50000 49999 101000 999 140010 19999 900000 223 " ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL grow in a loop: $(tail -1 "$W/list_grow.out" "$W/list_grow.log" 2>/dev/null | tr '\n' ' ')"
fi
# Owned appends to a frozen trie charge their paths to the list's debt
# (map.resid, append_cost) and thaw it after a copy's worth, as owned
# updates do. Measured: 43 MB; before, every append copied a path for good
# (749 MB).
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/list_push.resid -o "$W/list_push") > "$W/list_push.log" 2>&1 \
    && RESID_MEM_LIMIT=48 timeout 120 "$W/list_push" > "$W/list_push.out" 2>&1 \
    && [ "$(tr '\n' ' ' < "$W/list_push.out")" = "1005001 4999 7 999999 1 5000 9 205001 7 199998 199999 1 5000 " ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL owned appends of a frozen list: $(tail -1 "$W/list_push.out" "$W/list_push.log" 2>/dev/null | tr '\n' ' ')"
fi
# A list frozen again after every thaw, a few updates apart, is kept
# persistent and updated by paths (map.resid, no_thaw_cost: freeze
# cycles) instead of copied whole at each freeze. Measured: 150 MB;
# before, 2.5 GB.
for unm in 0 1; do
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/thaw_levels.resid -o "$W/thaw_levels") > "$W/thaw_levels.log" 2>&1 \
    && RESID_UNMAP_FREED=$unm RESID_MEM_LIMIT=256 timeout 120 "$W/thaw_levels" > "$W/thaw_levels.out" 2>&1 \
    && [ "$(cat "$W/thaw_levels.out")" = "20000 200 2017 2017" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL a list frozen after every thaw (RESID_UNMAP_FREED=$unm): $(tail -1 "$W/thaw_levels.out" "$W/thaw_levels.log" 2>/dev/null | tr '\n' ' ')"
fi
done
# A list or map read after it is passed on is frozen where it is bound,
# and only it (lower.resid, lo_stmts and lw_bind): the chain it came from
# stays linear. Measured: 35 MB (16 MB when every thaw after a freeze was
# whole; map.resid's freeze cycles now probe one cycle in four with
# paths); before, every call result in the function was frozen and each
# update copied the list (over 3 GB).
for unm in 0 1; do
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/late_read.resid -o "$W/late_read") > "$W/late_read.log" 2>&1 \
    && RESID_UNMAP_FREED=$unm RESID_MEM_LIMIT=48 timeout 120 "$W/late_read" > "$W/late_read.out" 2>&1 \
    && [ "$(tr '\n' ' ' < "$W/late_read.out")" = "20 40 0 312 620 100000 20061 false 0 " ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL a late read freezes only its local (RESID_UNMAP_FREED=$unm): $(tail -1 "$W/late_read.out" "$W/late_read.log" 2>/dev/null | tr '\n' ' ')"
fi
done
# An anonymous chain indexed where it ends, or chosen by an if, is not
# frozen (lower.resid, lo_rets and lo_anon): the IR of by_index and
# by_choice calls no resid_list_freeze. Before, each froze both call
# results (RB-35's minimal reproduction).
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/anon_chain.resid -o "$W/anon_chain" --emit-llvm) > "$W/anon_chain.log" 2>&1 \
    && [ "$(awk '/^define/{fn=$3} /resid_list_freeze\(ptr %/{print fn}' "$W/anon_chain.ll" | grep -c '@by_\(index\|choice\)(')" = 0 ] \
    && RESID_MEM_LIMIT=32 timeout 120 "$W/anon_chain" > "$W/anon_chain.out" 2>&1 \
    && [ "$(cat "$W/anon_chain.out")" = "999999 1001999 1999" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL anonymous chains not frozen: $(tail -1 "$W/anon_chain.out" "$W/anon_chain.log" 2>/dev/null | tr '\n' ' ')"
fi
# A list made by grow and then written in place by owned updates: the
# grow hands its result on as the only reference, so it is a transient the
# updates write (map.resid list_grow_own, lower.resid lo_anon). Measured:
# 48 MB; before, the first update copied each list whole (96 MB).
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/grow_owned.resid -o "$W/grow_owned") > "$W/grow_owned.log" 2>&1 \
    && python3 -I -c '
import resource, subprocess, sys, os
r = subprocess.run([sys.argv[1]], capture_output=True, text=True, timeout=120, env=dict(os.environ, RESID_MEM_LIMIT="200"))
peak = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss // 1024
print(r.stdout.strip(), "peak", peak, "MB")
sys.exit(0 if r.returncode == 0 and r.stdout.strip() == "35 271 5999997" and peak <= 64 else 1)
' "$W/grow_owned" > "$W/grow_owned.out" 2>&1; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL a grown list written in place: $(tail -1 "$W/grow_owned.out" "$W/grow_owned.log" 2>/dev/null | tr '\n' ' ')"
fi
# A grow that copies its list out takes exactly the new length
# (map.resid grow_cap); only one extending a full buffer doubles it. Two
# 64 MB grows of empty lists under RESID_MEM_LIMIT=200: 128 MB charged;
# before, each copy was doubled and the second was refused (256 MB).
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/grow_exact.resid -o "$W/grow_exact") > "$W/grow_exact.log" 2>&1 \
    && RESID_MEM_LIMIT=200 timeout 120 "$W/grow_exact" > "$W/grow_exact.out" 2>&1 \
    && [ "$(cat "$W/grow_exact.out")" = "3 5 0" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL a copying grow takes its exact length: $(tail -1 "$W/grow_exact.out" "$W/grow_exact.log" 2>/dev/null | tr '\n' ' ')"
fi
# A list grown to its exact length, then appended to by its owner: the
# buffer grows where it lies (list.resid buf_extend, heap_regrow), outside
# every region and in a spawn's, words and bytes. Each under
# RESID_MEM_LIMIT=140 (64 MB lists); before, each took 192 MB.
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/grow_append.resid -o "$W/grow_append") > "$W/grow_append.log" 2>&1; then
    ga=""
    for m in own ownb s-own s-ownb; do
        ga="$ga$(RESID_MEM_LIMIT=140 timeout 120 "$W/grow_append" "$m" 2>&1 | tail -1)|"
    done
    if [ "$ga" = "own 8000010 0|ownb 64000010 0|own 8000010 0|ownb 64000010 0|" ]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL a grown list appended to: $ga"
    fi
else
    fail=$((fail + 1)); echo "FAIL a grown list appended to: $(tail -1 "$W/grow_append.log")"
fi
# A growth the memory budget refuses leaves the buffer as it was
# (list.resid buf_extend charges before it claims the capacity, and a
# shared tip never grows in place): the parent's 64 MB list is refused
# under RESID_MEM_LIMIT=40. Before, a child's refused append left the
# capacity claimed and the parent filled the pages uncharged.
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/grow_charge.resid -o "$W/grow_charge") > "$W/grow_charge.log" 2>&1 \
    && [ "$(RESID_MEM_LIMIT=40 timeout 120 "$W/grow_charge" more 2>&1 | tail -1)" = "outer region error" ] \
    && [ "$(RESID_MEM_LIMIT=40 timeout 120 "$W/grow_charge" 2>&1 | tail -1)" = "child region error; parent 4200000 1" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL a refused growth stays refused: $(RESID_MEM_LIMIT=40 timeout 120 "$W/grow_charge" more 2>&1 | tail -1) $(tail -1 "$W/grow_charge.log")"
fi
# RESID_MEM_LIMIT charges memory as it is handed out (malloc.resid,
# mem_charge): 1-1.2 GB allocations (str_repeat, str_replace, grow) are
# refused before they are touched, as Err(RegionError) in a spawn and by
# the budget's abort at the top level, and the peak stays under the limit:
# 20 MB. Before, a large fresh mapping was not resident yet and went
# through (1.1 GB resident under a 100 MB limit).
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/big_alloc.resid -o "$W/big_alloc") > "$W/big_alloc.log" 2>&1 \
    && python3 -I -c '
import resource, subprocess, sys, os
r = subprocess.run([sys.argv[1]], capture_output=True, text=True, timeout=120, env=dict(os.environ, RESID_MEM_LIMIT="100"))
peak = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
ok = r.returncode != 0 and r.stdout == "refused refused refused ok 20000000 ok 20000000\n" and "memory budget exceeded (100 MB)" in r.stdout + r.stderr and peak < 100 * 1024
print(f"rc {r.returncode} peak {peak} KB: {r.stdout.strip()} {r.stderr.strip()}")
sys.exit(0 if ok else 1)' "$W/big_alloc" > "$W/big_alloc.out" 2>&1; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL large allocations under RESID_MEM_LIMIT: $(tail -1 "$W/big_alloc.out" "$W/big_alloc.log" 2>/dev/null | tr '\n' ' ')"
fi
# A ListBuf growing past RESID_MEM_LIMIT is refused at the take of each
# doubling, whatever is resident (RB-27): in a spawn as Err(RegionError),
# with a job that fits run afterwards, and at the top level by the
# budget's abort; the peak stays under the limit (129 MB). The runtime the
# report was made against peaked at 266 MB here.
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/listbuf_budget.resid -o "$W/listbuf_budget") > "$W/listbuf_budget.log" 2>&1 \
    && python3 -I -c '
import resource, subprocess, sys, os
r = subprocess.run([sys.argv[1]], capture_output=True, text=True, timeout=120, env=dict(os.environ, RESID_MEM_LIMIT="200"))
peak = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
ok = r.returncode != 0 and r.stdout == "refused refused ok 1000000\n" and "memory budget exceeded (200 MB)" in r.stdout + r.stderr and peak < 200 * 1024
print(f"rc {r.returncode} peak {peak} KB: {r.stdout.strip()} {r.stderr.strip()}")
sys.exit(0 if ok else 1)' "$W/listbuf_budget" > "$W/listbuf_budget.out" 2>&1; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL ListBuf growth under RESID_MEM_LIMIT: $(tail -1 "$W/listbuf_budget.out" "$W/listbuf_budget.log" 2>/dev/null | tr '\n' ' ')"
fi
# RESID_MEM_LIMIT under concurrent spawns (malloc.resid mem_take,
# region.resid page_charge): 100 jobs that each fill a fresh region page
# after a sleep; the ones past the budget get Err(RegionError) and the
# peak stays under the limit plus 8 MB. The 8 MB is this test's slack for
# what the budget does not charge (its jobs' small thread stacks, the
# runtime's tables), not a general bound: stacks are outside the budget,
# up to RESID_SPAWN_STACK_MB for each concurrent spawn. Measured 31-38
# MB. Then three sequential 20 MB jobs must run: once half the budget is
# charged, no idle worker keeps freed pages charged.
# Before: every job ran, 83 MB resident under 50, and the three were
# refused.
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_budget.resid -o "$W/spawn_budget") > "$W/spawn_budget.log" 2>&1 \
    && python3 -I -c '
import re, resource, subprocess, sys, os
r = subprocess.run([sys.argv[1]], capture_output=True, text=True, timeout=120, env=dict(os.environ, RESID_MEM_LIMIT="50"))
peak = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
m = re.fullmatch(r"burst 100 ok (\d+) refused (\d+)\nafter ok 3 refused 0\n", r.stdout)
ok = r.returncode == 0 and m is not None and int(m.group(1)) > 0 and int(m.group(2)) > 0 and int(m.group(1)) + int(m.group(2)) == 100 and peak < 58 * 1024
print(f"rc {r.returncode} peak {peak} KB: {r.stdout.strip()} {r.stderr.strip()}")
sys.exit(0 if ok else 1)' "$W/spawn_budget" > "$W/spawn_budget.out" 2>&1; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL concurrent spawns under RESID_MEM_LIMIT: $(tail -1 "$W/spawn_budget.out" "$W/spawn_budget.log" 2>/dev/null | tr '\n' ' ')"
fi
# The compiler builds the runtime with freed big blocks unmapped at once
# (malloc.resid, RESID_UNMAP_FREED=1), so a value read after its arena is
# freed faults instead of finding the old bytes. Before, --runtime-module
# printed a file name made in the code generator's arena after the arena
# was popped (driver.resid), and crashed this way (exit 139).
if (cd "$ROOT" && RESID_UNMAP_FREED=1 timeout 600 "$COMPILER" runtime/rt/rt.resid --runtime-module -o "$W/rt_unmapped") > "$W/rt_unmapped.log" 2>&1 \
    && grep -q "^wrote $W/rt_unmapped.ll$" "$W/rt_unmapped.log"; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL runtime build with freed blocks unmapped: $(tail -1 "$W/rt_unmapped.log" 2>/dev/null)"
fi
# Idle workers under a budget give their caches back before they park
# (ctl.resid, pool_main): after four 10 MB jobs, well under half the
# budget, an 80 MB job runs under RESID_MEM_LIMIT=100. Before, the parked
# workers kept their pages charged and it was refused.
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/spawn_strand.resid -o "$W/spawn_strand") > "$W/spawn_strand.log" 2>&1 \
    && RESID_MEM_LIMIT=100 timeout 120 "$W/spawn_strand" 23000 a b c d > "$W/spawn_strand.out" 2>&1 \
    && [ "$(tr '\n' ' ' < "$W/spawn_strand.out")" = "burst 4 ok 4 refused 0 main job 23000 " ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL caches of parked workers under a budget: $(tail -1 "$W/spawn_strand.out" "$W/spawn_strand.log" 2>/dev/null | tr '\n' ' ')"
fi
# A large region block is charged by the pages it covers, not by its
# whole power-of-two run (region.resid, lg_new): jobs holding a 17 MB and
# a 9 MB string (25 MB resident) run under RESID_MEM_LIMIT=30. Before,
# they were charged 48 MB and refused even at a 48 MB limit.
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/large_block.resid -o "$W/large_block") > "$W/large_block.log" 2>&1 \
    && python3 -I -c '
import ctypes, resource, subprocess, sys, os
ctypes.CDLL(None).prctl(41, 1, 0, 0, 0)  # PR_SET_THP_DISABLE: huge pages inflate the peak
r = subprocess.run([sys.argv[1]], capture_output=True, text=True, timeout=120, env=dict(os.environ, RESID_MEM_LIMIT="30"))
peak = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
print(f"rc {r.returncode} peak {peak} KB: {r.stdout.strip()} {r.stderr.strip()}")
sys.exit(0 if r.returncode == 0 and r.stdout == "26000000 26000000 26000000\n" and peak < 30 * 1024 else 1)' "$W/large_block" > "$W/large_block.out" 2>&1; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL large blocks charged by the pages they cover: $(tail -1 "$W/large_block.out" "$W/large_block.log" 2>/dev/null | tr '\n' ' ')"
fi
# A large object whose page charge the budget refuses (region.resid,
# lg_new) is linked into its region first, so the pop frees its page.
# Under ulimit -v the region range is 1024 pages; 1100 jobs are refused
# for the budget, all of them. Before, each refusal lost a page: after
# 986 jobs the rest were refused for "region address space exhausted".
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/lg_refused.resid -o "$W/lg_refused") > "$W/lg_refused.log" 2>&1 \
    && (ulimit -v 2500000; RESID_MEM_LIMIT=40 RESID_SPAWN_STACK_MB=8 timeout 300 "$W/lg_refused") > "$W/lg_refused.out" 2>&1 \
    && [ "$(cat "$W/lg_refused.out")" = "budget 1100 other 0 then 20" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL refused large objects keep the region range: $(tail -1 "$W/lg_refused.out" "$W/lg_refused.log" 2>/dev/null | tr '\n' ' ')"
fi
# CBOR encoding appends packed bytes (lib/cbor.resid): 2 MB encoded in
# 54 MB. The encoder that kept a cons cell per output byte took 486 MB.
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/cbor_bytes.resid -o "$W/cbor_bytes") > "$W/cbor_bytes.log" 2>&1 \
    && RESID_MEM_LIMIT=96 timeout 120 "$W/cbor_bytes" > "$W/cbor_bytes.out" 2>&1 \
    && [ "$(cat "$W/cbor_bytes.out")" = "2000005 90 128 0 31 995216952 [162, 97, 97, 131, 1, 33, 98, 195, 188, 97, 98, 66, 0, 255]" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL CBOR encoding of a large byte string: $(tail -1 "$W/cbor_bytes.out" "$W/cbor_bytes.log" 2>/dev/null | tr '\n' ' ')"
fi
# Lists sharing a buffer (each level's list its parent's plus one, built
# through a self-recursive helper whose region is left once per level)
# share one copy when the loop exits move them (map.resid, flat_more;
# RB-31): 16000 levels peak at about 35 MB, under 64 MB here. Copying the
# buffer once per list took 2.4 GB. With "chain", a compacting loop
# settles 30000 byte lists sharing a buffer into its old generation in
# about 9 MB (mv_into_fw); one copy per list took 842 MB.
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/shared_prefix.resid -o "$W/shared_prefix") > "$W/shared_prefix.log" 2>&1 \
    && python3 -I -c '
import resource, subprocess, sys
r = subprocess.run([sys.argv[1], "16000"], capture_output=True, text=True, timeout=120)
p1 = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
c = subprocess.run([sys.argv[1], "30000", "chain"], capture_output=True, text=True, timeout=120)
p2 = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
print(f"rc {r.returncode} {c.returncode} peak {p1} {p2} KB: {r.stdout.strip()} {c.stdout.strip()} {r.stderr.strip()} {c.stderr.strip()}")
ok = r.returncode == 0 and r.stdout == "16000256016000\n" and p1 < 64 * 1024
ok = ok and c.returncode == 0 and c.stdout == "30000 30000 15001 2985000 995000\n" and p2 < 64 * 1024
sys.exit(0 if ok else 1)' "$W/shared_prefix" > "$W/shared_prefix.out" 2>&1; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL lists sharing a buffer share one copy at a loop exit: $(tail -1 "$W/shared_prefix.out" "$W/shared_prefix.log" 2>/dev/null | tr '\n' ' ')"
fi
# Substring search is linear in the worst case (c_memmem, libc.resid):
# each mode of perf/str_search.resid is a needle that keeps almost
# matching, through str_index_of, str_contains, str_count, str_replace,
# str_split, resid_bytes_find and lib/http.resid's http_find. Measured:
# at most 40 ms each; the naive search took 6 s for the first (the RB-29
# proof of concept) and from 9 s to over a minute for the others but
# `pieces` (many short pieces, linear before too). The bounds (1 s for the
# first, 2 s for each other) allow a loaded machine.
ss_ok=1; ss_why=""
if (cd "$ROOT" && "$COMPILER" tests/runtime/perf/str_search.resid -o "$W/str_search") > "$W/str_search.log" 2>&1; then
    for ss in "poc -1 1000" "contains 0 2000" "count 0 2000" "replace 900001 2000" "split 1 2000" "pieces 1500001 2000" "bytes -1 2000" "http -1 2000"; do
        read -r ssm ssw ssb <<< "$ss"
        t0=$(date +%s%N)
        got="$(timeout 60 "$W/str_search" "$ssm" 2>&1)"
        ms=$(( ($(date +%s%N) - t0) / 1000000 ))
        if [ "$got" != "$ssw" ] || [ "$ms" -gt "$ssb" ]; then ss_ok=0; ss_why="$ss_why $ssm: '$got' in $ms ms;"; fi
    done
else
    ss_ok=0; ss_why="$(grep -m1 -i error "$W/str_search.log")"
fi
if [ "$ss_ok" = 1 ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL substring search is not linear:$ss_why"
fi
# A large buffer shared by two carried lists, the shorter moved first, at
# a loop's first compaction: the longer list's new slots settle where the
# buffer was adopted, not on the heap (map.resid, flat_move).
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/adopt_settle.resid -o "$W/adopt_settle") > "$W/adopt_settle.log" 2>&1 \
    && python3 -I -c '
import resource, subprocess, sys
r = subprocess.run([sys.argv[1], "30"], capture_output=True, text=True, timeout=120)
p = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
print(f"rc {r.returncode} peak {p} KB: {r.stdout.strip()} {r.stderr.strip()}")
sys.exit(0 if r.returncode == 0 and r.stdout == "bad 0\n" and p < 100 * 1024 else 1)' "$W/adopt_settle" > "$W/adopt_settle.out" 2>&1; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL a shared large buffer's new slots settle where it was adopted: $(tail -1 "$W/adopt_settle.out" "$W/adopt_settle.log" 2>/dev/null | tr '\n' ' ')"
fi
# Scalar calls inside one expression or statement free their memory as they
# return (RB-46, lower.resid's lw_call_scoped, lw_stmt's expression
# statements): eight 16 MB calls in an operand chain, arguments, a list
# literal, f-string holes, comparisons, a non-tail recursion and statements
# each run under 64 MB. Measured 19 MB each; the compiler before held every
# call to the statement's end (165 MB, refused at 64).
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/expr_calls.resid -o "$W/expr_calls") > "$W/expr_calls.log" 2>&1 \
    && [ "$(for ec in sum args list fstr cmp deep stmts; do RESID_MEM_LIMIT=64 timeout 120 "$W/expr_calls" $ec 2>&1; done | tr '\n' ' ')" = "8 8 8 1 1 1 1 1 1 1 1 true 8 8 " ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL scalar calls in one expression keep each other's memory: $(for ec in sum args list fstr cmp deep stmts; do RESID_MEM_LIMIT=64 timeout 120 "$W/expr_calls" $ec 2>&1 | tail -1; done | tr '\n' ' ') $(grep -m1 -i error "$W/expr_calls.log")"
fi
# `residc test` frees each test's memory before the next test (RB-46,
# ctl.resid's rt_test_run): seven tests holding 16 MB each run under 64 MB.
# The runner before ran tests at depth 0 and kept them all (refused at 64).
if (cd "$ROOT" && "$COMPILER" test tests/runtime/mem/per_test_test.resid -o "$W/per_test") > "$W/per_test.log" 2>&1 \
    && RESID_MEM_LIMIT=64 timeout 120 "$W/per_test" > "$W/per_test.out" 2>&1 && grep -q "Failures: 0 | Passed: 7" "$W/per_test.out"; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL a test's memory outlives it: $(grep -E 'budget|Failures|error' "$W/per_test.out" "$W/per_test.log" 2>/dev/null | head -3 | tr '\n' ' ')"
fi
# The red team's shapes against those scopes (tests/runtime/mem/
# scope_shapes.resid; each header names what it held): deep non-tail
# recursions (a page a level before), bindings that keep their scopes past
# the cap and through a two-function recursion, a sort whose comparator
# spawns, a 1 KB abort text cut on a character,
# scoped calls beside an address-taken spawner, a
# returned `a && f(..)` 3 million deep (stays a tail call), scalar aliases
# and constraint types in holes and arguments (SIGSEGV on 73faa5d5), a Show
# instance that spawns (its jobs' regions go at each join), and an aborted
# job's message (read after its region was wiped).
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/scope_shapes.resid -o "$W/scope_shapes") > "$W/scope_shapes.log" 2>&1 \
    && [ "$(RESID_MEM_LIMIT=64 timeout 120 "$W/scope_shapes" deep 2>&1)" = "90909 90909" ] \
    && [ "$(RESID_MEM_LIMIT=160 timeout 120 "$W/scope_shapes" tail 2>&1)" = "true" ] \
    && [ "$(RESID_MEM_LIMIT=64 timeout 120 "$W/scope_shapes" alias 2>&1 | tr '\n' ' ')" = "true 8 11 2 " ] \
    && [ "$(RESID_MEM_LIMIT=64 timeout 120 "$W/scope_shapes" show 2>&1 | wc -c)" = "601" ] \
    && [ "$(RESID_MEM_LIMIT=64 timeout 120 "$W/scope_shapes" spawnmsg 2>&1 | grep -c 'detail xxxxxxxxxxxxxxxxxxxx)\]')" = "2" ] \
    && [ "$(RESID_MEM_LIMIT=64 timeout 120 "$W/scope_shapes" bindcap 2>&1)" = "8893" ] \
    && [ "$(RESID_MEM_LIMIT=64 timeout 120 "$W/scope_shapes" sortspawn 2>&1)" = "60" ] \
    && [ "$(RESID_MEM_LIMIT=64 timeout 120 "$W/scope_shapes" sortinst 2>&1)" = "60" ] \
    && [ "$(RESID_MEM_LIMIT=64 timeout 120 "$W/scope_shapes" mutual 2>&1)" = "209091" ] \
    && [ "$(RESID_MEM_LIMIT=64 timeout 120 "$W/scope_shapes" utf8 2>&1)" = "1022 true" ] \
    && [ "$(RESID_MEM_LIMIT=64 timeout 120 "$W/scope_shapes" cbsum 2>&1)" = "8" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL scoped call shapes: $(for ss in deep tail alias show spawnmsg bindcap sortspawn sortinst mutual utf8 cbsum; do RESID_MEM_LIMIT=64 timeout 120 "$W/scope_shapes" $ss 2>&1 | tail -1 | cut -c1-60; done | tr '\n' ' ') $(grep -m1 -i error "$W/scope_shapes.log")"
fi
# A test that spawns runs at depth 0 (each job's region goes at its join),
# the others run in scopes even where a spawning function's address is
# taken, and failure texts made in scopes survive secret wiping (RB-46).
if (cd "$ROOT" && "$COMPILER" test tests/runtime/mem/scope_tests_test.resid -o "$W/scope_tests") > "$W/scope_tests.log" 2>&1; RESID_MEM_LIMIT=64 timeout 120 "$W/scope_tests" > "$W/scope_tests.out" 2>&1; \
    grep -q "Failures: 5 | Passed: 6" "$W/scope_tests.out" && [ "$(grep -c 'not negative (detail xxxxxxxxxxxxxxxxxxxx)' "$W/scope_tests.out")" = "3" ] \
    && python3 -I -c 'import sys; open(sys.argv[1], "rb").read().decode("utf-8")' "$W/scope_tests.out"; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL test-run scopes and spawns: $(grep -E 'budget|Failures|error' "$W/scope_tests.out" "$W/scope_tests.log" 2>/dev/null | head -3 | tr '\n' ' ')"
fi
# Argon2id over 64 MiB once in main and three times in one expression
# (RB-46) within 320 MB, with the tag RFC 9106's algorithm gives (the crypto
# suite checks the vectors; this one is from the implementation itself).
# Measured 270 MB; before, 1.2 GB.
if (cd "$ROOT" && "$COMPILER" tests/runtime/mem/argon2_bound.resid -o "$W/argon2_bound") > "$W/argon2_bound.log" 2>&1 \
    && RESID_MEM_LIMIT=320 timeout 120 "$W/argon2_bound" > "$W/argon2_bound.out" 2>&1 \
    && [ "$(tr '\n' ' ' < "$W/argon2_bound.out")" = "7d131dcff56188d98bd95a9d8976e8d98ffdc13af9465f6beb44bc543f43fb9b 192 " ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL Argon2id memory bound: $(tail -1 "$W/argon2_bound.out" "$W/argon2_bound.log" 2>/dev/null | tr '\n' ' ')"
fi
# Volatile raw loads and stores (lower.resid): two processes pass a counter
# through a shared page, each polling with resid_raw_loadv64; a plain load
# is hoisted out of the loop and the program never ends. Built from its own
# directory (the entry's path must hold runtime/rt/), so the compiler is
# told where its runtime is.
# From that directory keys/ is not found: name the repository's key.
VK="${RESID_SIGNING_KEY:-}"; [ -z "$VK" ] && [ -f "$ROOT/keys/resid-ed25519.key" ] && VK="$ROOT/keys/resid-ed25519.key"
if (cd "$ROOT/tests/runtime/internals" && RESID_HOME="$RH" RESID_SIGNING_KEY="$VK" "$COMPILER" runtime/rt/volatile_poll.resid --runtime-internals -o "$W/volatile_poll") > "$W/volatile_poll.log" 2>&1 \
    && [ "$(timeout 60 "$W/volatile_poll")" = "45150 1 8 9" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL volatile raw loads: $(grep -m1 -i error "$W/volatile_poll.log")"
fi
# Locks and modes on a File (runtime/rt/fsio.resid): a lock held by one
# process refuses another (1), and goes with the holder when it is killed
# with SIGKILL; create_new/create with a mode give exactly 0600 under any
# umask (000, 022, 077, 277), an existing 0644 file included; set_mode
# (fchmod) on an open file. The same program on AArch64 under qemu-user.
fl_run() { # fl_run <bin> [qemu]: the checks against one build
    local B="$1" Q="${2:-}" D="$W/fl$RANDOM" ok=1 holder line
    mkdir -p "$D"; : > "$D/db"
    mkfifo "$D/in" "$D/ready"
    $Q "$B" hold "$D/db" < "$D/in" > "$D/ready" 2>&1 & holder=$!
    exec 8> "$D/in"
    read -r line < "$D/ready" || true
    [ "$line" = "hold 0" ] || { ok=0; echo "  holder: '$line'"; }
    line="$($Q "$B" try "$D/db")"; [ "$line" = "try 1" ] || { ok=0; echo "  second process while held: '$line'"; }
    kill -9 "$holder"; wait "$holder" 2>/dev/null
    exec 8>&-
    line="$($Q "$B" try "$D/db")"; [ "$line" = "try 0" ] || { ok=0; echo "  after kill -9: '$line'"; }
    for m in 000 022 077 277; do
        rm -f "$D/n$m" "$D/c$m"; : > "$D/c$m"; chmod 644 "$D/c$m"
        line="$(umask "$m"; $Q "$B" new "$D/n$m")"; [ "$line" = "new true true" ] || { ok=0; echo "  new under $m: '$line'"; }
        line="$(umask "$m"; $Q "$B" create "$D/c$m")"; [ "$line" = "create true true" ] || { ok=0; echo "  create under $m: '$line'"; }
        [ "$(stat -c %a "$D/n$m")" = 600 ] && [ "$(stat -c %a "$D/c$m")" = 600 ] && [ "$(cat "$D/c$m")" = hi ] \
            || { ok=0; echo "  umask $m: $(stat -c %a "$D/n$m" "$D/c$m" | tr '\n' ' ')"; }
    done
    line="$($Q "$B" chmod "$D/n000" 416)"; [ "$line" = "chmod true" ] && [ "$(stat -c %a "$D/n000")" = 640 ] || { ok=0; echo "  set_mode 0640: '$line' $(stat -c %a "$D/n000")"; }
    line="$($Q "$B" chmod "$D/n000" 2496)"; [ "$line" = "chmod false" ] && [ "$(stat -c %a "$D/n000")" = 640 ] || { ok=0; echo "  set_mode 04700 refused: '$line' $(stat -c %a "$D/n000")"; }
    # A File open for reading only cannot take the lock (2).
    line="$($Q "$B" ro "$D/db")"; [ "$line" = "ro 2" ] || { ok=0; echo "  read-only File locks: '$line'"; }
    # create(path, mode) never goes through a symbolic link (the target
    # keeps its mode and contents), a hard link, a FIFO (no hang, mode
    # kept) or a device.
    echo keep > "$D/target"; chmod 600 "$D/target"; ln -s "$D/target" "$D/link"; ln "$D/target" "$D/hard"
    mkfifo -m 666 "$D/fifo"; mknod -m 666 "$D/null" c 1 3 2>/dev/null || : > "$D/null"
    # Without root mknod fails and "null" is a plain file, which create may take.
    local devs="null"; [ -c "$D/null" ] || devs=""
    for p in link hard fifo $devs; do
        line="$(timeout 10 $Q "$B" create "$D/$p")"; [ "$line" = "create false false" ] || { ok=0; echo "  create over $p: '$line'"; }
    done
    line="$(timeout 10 $Q "$B" new "$D/link")"; [ "$line" = "new false false" ] || { ok=0; echo "  create_new over a link: '$line'"; }
    [ "$(stat -c %a "$D/target")" = 600 ] && [ "$(cat "$D/target")" = keep ] && [ "$(stat -c %a "$D/fifo")" = 666 ] \
        || { ok=0; echo "  target or FIFO changed: $(stat -c %a "$D/target" "$D/fifo" | tr '\n' ' ') $(cat "$D/target")"; }
    # The cut of an existing file: fchmod to mode & old, ftruncate, then
    # fchmod to mode, so the old contents are never under a wider mode.
    if command -v strace > /dev/null && [ -z "$Q" ]; then
        echo old > "$D/st"; chmod 200 "$D/st"
        strace -f -o "$D/st.trace" -e trace=fchmod,ftruncate "$B" create "$D/st" > /dev/null 2>&1
        [ "$(grep -oE '^[0-9]+ +(fchmod|ftruncate)\([0-9]+, [0-7x]+' "$D/st.trace" | sed -E 's/^[0-9]+ +//; s/\([0-9]+, /(/' | tr '\n' ' ')" = "fchmod(0200 ftruncate(0 fchmod(0600 " ] \
            || { ok=0; echo "  cut order: $(tr '\n' ' ' < "$D/st.trace")"; }
    fi
    # Confined: the lock works there (flock is allowed), and create_new(path,
    # mode), whose fchmod is refused, leaves no file behind.
    # create(path, mode) and open_rw never go through a symbolic link in a
    # directory component either (openat2 RESOLVE_NO_SYMLINKS);
    # create_new(path, mode) follows one there, as open does.
    mkdir "$D/real"; echo keep > "$D/real/f"; chmod 600 "$D/real/f"; ln -s "$D/real" "$D/dl"
    line="$($Q "$B" create "$D/dl/f")"; [ "$line" = "create false false" ] || { ok=0; echo "  create through a directory link: '$line'"; }
    line="$($Q "$B" try "$D/dl/f")"; [ "$line" = "try -1" ] || { ok=0; echo "  open_rw through a directory link: '$line'"; }
    line="$($Q "$B" new "$D/dl/n")"; [ "$line" = "new true true" ] && [ -f "$D/real/n" ] || { ok=0; echo "  create_new through a directory link: '$line'"; }
    [ "$(stat -c %a "$D/real/f")" = 600 ] && [ "$(cat "$D/real/f")" = keep ] || { ok=0; echo "  file behind the directory link changed"; }
    # The clean-up unlink of a file create_new(path, mode) made acts in the
    # directory resolved once: a directory link swapped while it runs (the
    # fchmod failed and the unlink delayed with strace) cannot make it remove
    # a same-named file elsewhere.
    if command -v strace > /dev/null && [ -z "$Q" ]; then
        mkdir "$D/att" "$D/home"; echo precious > "$D/home/out.db"; ln -s "$D/att" "$D/sw"
        strace -f -o /dev/null -e inject=fchmod:error=EPERM -e inject=unlinkat:delay_enter=2000000 "$B" new "$D/sw/out.db" > "$D/sw.out" 2>&1 &
        local sp=$!; sleep 1; ln -sfn "$D/home" "$D/sw"; wait "$sp"
        [ -f "$D/home/out.db" ] && [ "$(cat "$D/home/out.db")" = precious ] && [ ! -e "$D/att/out.db" ] \
            || { ok=0; echo "  clean-up unlink after a swap: home $(ls "$D/home") att $(ls "$D/att") $(cat "$D/sw.out")"; }
    fi
    ln -s "$D" "$D/self"
    line="$($Q "$B" confine "$D")"
    case "$line" in "confine 0 "*) echo "  (no Landlock: confinement skipped)" ;; "confine 1 lock 0 new false left false via link false") ;; *) ok=0; echo "  confined: '$line'" ;; esac
    [ "$ok" = 1 ]
}
# A file another user planted is not taken over, even by root (setpriv and
# root needed; skipped otherwise).
fl_foreign() { # fl_foreign <bin>
    local B="$1" D line
    D="$(mktemp -d /tmp/flforeign.XXXXXX)"; chmod 1777 "$D"
    setpriv --reuid 65534 --regid 65534 --clear-groups sh -c "umask 0; : > $D/out.db" || return 1
    line="$("$B" create "$D/out.db")"
    [ "$line" = "create false false" ] && [ "$(stat -c '%U %a %s' "$D/out.db")" = "nobody 666 0" ] || { echo "  foreign file: '$line' $(stat -c '%U %a %s' "$D/out.db")"; rm -rf "$D"; return 1; }
    rm -rf "$D"
}
if (cd "$ROOT" && "$COMPILER" tests/runtime/flock.resid -o "$W/flock") > "$W/flock.log" 2>&1 && fl_run "$W/flock" > "$W/flock.out" 2>&1; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL locks and modes across processes: $(grep -m1 -i error "$W/flock.log") $(tr '\n' ' ' < "$W/flock.out" 2>/dev/null)"
fi
if [ "$(id -u)" = 0 ] && command -v setpriv > /dev/null && [ -x "$W/flock" ]; then
    if fl_foreign "$W/flock" > "$W/flforeign.out" 2>&1; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL create(path, mode) over another user's file: $(tr '\n' ' ' < "$W/flforeign.out")"
    fi
else
    echo "skip create(path, mode) over another user's file: needs root and setpriv"
fi
if command -v qemu-aarch64 > /dev/null; then
    if (cd "$ROOT" && "$COMPILER" tests/runtime/flock.resid --target aarch64 -o "$W/flock-a64") > "$W/flock-a64.log" 2>&1 && fl_run "$W/flock-a64" qemu-aarch64 > "$W/flock-a64.out" 2>&1; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL locks and modes on aarch64: $(grep -m1 -i error "$W/flock-a64.log") $(tr '\n' ' ' < "$W/flock-a64.out" 2>/dev/null)"
    fi
else
    echo "skip locks and modes on aarch64: no qemu-aarch64"
fi
# Shared memory is reached only through shm.resid's access operations, and
# the check notices a plain load.
if shmc="$(python3 -I "$ROOT/tools/check_shm_ops.py")"; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL shared memory operations: $shmc"
fi
mkdir -p "$W/shmbad"; cp "$ROOT"/runtime/rt/*.resid "$W/shmbad/"
sed -i 's/^Int shm_load64(.*/Int shm_load64(Int e, Int off) { return ld64(at(e, off)); }/' "$W/shmbad/shm.resid"
if python3 -I "$ROOT/tools/check_shm_ops.py" "$W/shmbad" > /dev/null; then
    fail=$((fail + 1)); echo "FAIL a plain load of shared memory went unnoticed"
else
    pass=$((pass + 1))
fi
# shm_ops on AArch64 (its copy loop and atomics are other instructions),
# under qemu-user with a cross libc.
A64GCC="$(ls -d /usr/lib/gcc-cross/aarch64-linux-gnu/* 2>/dev/null | sort -V | tail -1)"
if command -v qemu-aarch64 > /dev/null && [ -n "$A64GCC" ] && [ -f /usr/aarch64-linux-gnu/lib/libc.a ]; then
    if clang --target=aarch64-linux-gnu -fuse-ld=lld -static -O2 -w -Wno-override-module shm_ops.c "$ROOT/build/boot/rt-aarch64.ll" \
        -B"$A64GCC" -L"$A64GCC" -L/usr/aarch64-linux-gnu/lib -o "$W/shm_ops-a64" -lm -lpthread 2> "$W/shm_ops-a64.log" \
        && timeout 120 qemu-aarch64 "$W/shm_ops-a64" > "$W/shm_ops-a64.out" 2>&1; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL shm_ops on aarch64: $(tail -2 "$W/shm_ops-a64.log" "$W/shm_ops-a64.out" 2>/dev/null | tr '\n' ' ')"
    fi
else
    echo "skip shm_ops on aarch64: no qemu-aarch64 or cross libc"
fi
# The hosted target (--target x86_64-linux-hosted, PLAN-gpu-host.md §5): it
# behaves as the static build does, exports nothing, needs only the C
# library, and a library loaded into it (hosted/preload.c) reaches libc's
# functions, not the program's own of the same name; a stack overflow on a
# thread of the C library's is reported as on our own.
ho_ok=1; ho_why=""
for o in -O2 -O0; do
    (cd "$ROOT" && "$COMPILER" tests/runtime/hosted/main.resid $o -o "$W/ho_static" && "$COMPILER" tests/runtime/hosted/main.resid $o --target x86_64-linux-hosted -o "$W/ho_main") > "$W/ho.log" 2>&1 \
        || { ho_ok=0; ho_why="$ho_why build $o: $(grep -m1 -i error "$W/ho.log")"; continue; }
    HOSTED_T=yes timeout 60 "$W/ho_static" one > "$W/ho_static.out" 2>&1; rs=$?
    HOSTED_T=yes timeout 60 "$W/ho_main" one > "$W/ho_main.out" 2>&1; rm=$?
    [ "$rs" = 7 ] && [ "$rm" = 7 ] && cmp -s "$W/ho_static.out" "$W/ho_main.out" || { ho_ok=0; ho_why="$ho_why run $o: exit $rm, static $rs"; }
    [ -z "$(nm -D --defined-only "$W/ho_main")" ] || { ho_ok=0; ho_why="$ho_why $o exports $(nm -D --defined-only "$W/ho_main" | head -2 | tr '\n' ' ')"; }
    [ "$(readelf -dW "$W/ho_main" | grep -c NEEDED)" = 1 ] && readelf -dW "$W/ho_main" | grep -q "NEEDED.*libc.so.6" && readelf -dW "$W/ho_main" | grep -q "NOW" || { ho_ok=0; ho_why="$ho_why $o libraries"; }
    clang -shared -fPIC -O2 hosted/preload.c -o "$W/ho_pre.so" 2>> "$W/ho.log" \
        && HOSTED_T=yes LD_PRELOAD="$W/ho_pre.so" timeout 60 "$W/ho_main" one > "$W/ho_pre.out" 2> "$W/ho_pre.err"
    cmp -s "$W/ho_pre.out" "$W/ho_static.out" && grep -qx "library ok" "$W/ho_pre.err" || { ho_ok=0; ho_why="$ho_why $o preload: $(tr '\n' ' ' < "$W/ho_pre.err")"; }
done
for p in main spawn; do
    (cd "$ROOT" && "$COMPILER" "tests/runtime/overflow/$p.resid" --target x86_64-linux-hosted -o "$W/ho_ov_$p") > "$W/ho.log" 2>&1
    RESID_STACK_MB=16 RESID_SPAWN_STACK_MB=16 timeout 60 "$W/ho_ov_$p" > "$W/ho_ov.out" 2> "$W/ho_ov.err"; rc=$?
    [ "$rc" = 121 ] && [ "$(cat "$W/ho_ov.out")" = "before" ] && grep -qF "$ov_msg" "$W/ho_ov.err" || { ho_ok=0; ho_why="$ho_why overflow $p: exit $rc"; }
done
if [ "$ho_ok" = 1 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL hosted target:$ho_why"; fi
# Locks and done words are atomics in the ARM runtime (read, not run).
if ord="$(python3 -I "$ROOT/tests/runtime/a64_order.py" "$ROOT/build/boot/rt-aarch64.ll")"; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL hand-over between threads on aarch64: $ord"
fi
echo "runtime: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
