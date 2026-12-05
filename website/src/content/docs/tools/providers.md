---
title: Providers
description: The capability-gated interfaces to the outside world.
---

A **provider** is how authorized external knowledge enters a program.
Calling one is an effect, needs its capability family, and is checked
twice: at compile time (`E0219`) and again, before it runs, against the
calling thread's sandbox frames.

## clock

| Verb | Signature | Mode |
|---|---|---|
| `now_ns()` | `Int`, nanoseconds since the Unix epoch (1677-09-21 … 2262-04-11) | read |
| `now_sec()` | `Int`, whole seconds over the whole range of `Int` | read |
| `monotonic_ns()` | `Int`, from an unspecified origin; immune to a clock step | read |
| `sleep_ns(ns)` | `Int`, the part still unslept after an interruption, `-1` for a request that makes no sense | **write** |

`lib/clock.resid` wraps these as `clock_now()`, `clock_monotonic_ns()`,
`clock_sleep_ms()` and friends, and is the only place in the standard
library that reads the clock. Reading it is an effect like any other: the
answer to "what time is it" is knowledge the program does not have. See
[capabilities](../reference/capabilities/).

## filesystem

| Verb | Signature | Mode |
|---|---|---|
| `read_all(path)` | `Str` | read |
| `read_bytes(path)` | `List(Int)` | read |
| `exists(path)`, `is_dir(path)` | `Bool` | read |
| `list_dir(path)` | `List(Str)` | read |
| `sha256(path)` | `List(Int)`, 32 bytes, without loading the file | read |
| `open(path)` → `File`, `read_handle(File)` → `Str` | | read |
| `close(File)` | `Bool`: the open file ended for every copy of the `File`. A write, so code under a read-only grant cannot close a `File`, even one it opened. The end of a `with` closes the `File`s it binds: read-only code may `with` only a `File` it opens in the header itself (`with (File f = filesystem.open(p))`) | write |
| `read_some(File, n)` | `List(UInt(8))`: the next `n` bytes from the handle's offset, fewer only at the end of the file, empty there | read |
| `read_at(File, offset, n)` | `List(UInt(8))`: `n` bytes at `offset` (fewer at the end, empty past it); the handle's offset does not move | read |
| `size(File)` | `Int`: the file's size, `-1` when the handle is closed or not a regular file | read |
| `is_open(File)` | `Bool`: the handle holds an open file | read |
| `read_failed(File)` | `Bool`: a read through this `File` (any copy of it) has failed since it was opened; stays `true` (a later read that works, and `close`, keep it) | read |
| `create(path)` → `File` | open for writing: created, or an existing file truncated | write |
| `create_new(path)` → `File` | open for writing only when nothing is at the path: an existing file, directory or symbolic link (even a dangling one) is refused | write |
| `create(path, mode)`, `create_new(path, mode)` → `File` | the same, with the file's permission bits exactly `mode` (`0` to `0x1FF`, i.e. `0o777`; `384` = `0x180` = `0o600` is owner-only) whatever the umask. Never through a symbolic link at the last component; `create(path, mode)` also refuses one in any directory component, while `create_new(path, mode)` follows those as `open` does. `create` takes an existing file only when it is a regular file the program's user owns, with one link (see [Permissions](#permissions)) | write |
| `open_rw(path)` → `File` | an existing regular file open for reading and writing, neither created nor cut; never through a symbolic link in any component of the path, never waiting on a FIFO | write |
| `try_lock(File)` | `Int`: an exclusive advisory lock without waiting: `0` taken (or already held through this `File`), `1` held through another open file, `2` the `File` is open for reading only, `-1` the `File` is not open or the lock cannot be taken | write |
| `unlock(File)` | `Bool`: the `File`'s lock let go (`true` also when it held none) | write |
| `set_mode(File, mode)` | `Bool`: the open file's permission bits set to exactly `mode` (fchmod; `0` to `0x1FF`; `mode` is an `Int`, never a narrower integer) | write |
| `write_handle(File, bytes)` | `Bool`: all of `bytes` (`List(Int)` or `List(UInt(8))`) at the handle's offset | write |
| `write_all(path, text)` | `Bool` | write |
| `write_bytes(path, bytes)`, `append_bytes(path, bytes)` | `Bool` | write |
| `write_hex(path, hex)`, `append_hex(path, hex)` | `Bool` | write |
| `write_secret(path, bytes)` | `Bool`: created readable by the owner only; a symlink is refused | write |
| `create_dir(path)` | `Bool` | write |
| `remove(path)` | `Bool` | write (a file or an empty directory) |
| `rename(from, to)` | `Bool` | write (atomic within one file system) |
| `size(path)` | `Int`: the size of the file at a path, without opening it (`size` takes a path or a `File`) | read (bytes; -1 when it cannot be read) |
| `modified_ms(path)` | `Int` | read (ms since the epoch; -1 likewise) |
| `read_range(path, off, n)` | `List(Int)` | read (up to `n` bytes at `off`; fewer at the end, none when it cannot be read) |
| `write_at(path, off, bytes)` | `Bool` | write (in place; the file created when missing; not durable until `sync`) |
| `sync(path)` | `Bool` | write (fsync: a file's data, or a directory's entries, reach the disk) |
| `truncate(path, len)` | `Bool` | write (cut, or extended with zeros, to `len` bytes) |

Whole-file reads (`read_all`, `read_bytes`, `read_bytes_u8`, `sha256`,
and `read_handle` through a `File`) read to the end of the file, whatever
size it reports, so a `/proc` file or a FIFO gives its content. A read
that fails fails the whole read: the result is what an unreadable file
gives (`""` or no bytes), never the part read before the failure (nor its
hash). A regular file that ends before the size it reported has failed
too, unless it really shrank, on file systems whose sizes are their
contents: the disk and network file systems (ext4, xfs, btrfs, zfs,
tmpfs, overlay, nfs, smb, ...) and FUSE outside `/proc` and `/sys`. On any
other (`/proc`, sysfs, mqueue, selinuxfs, ...) the end is the end.
`read_range` and `read_range_u8` follow the same rule: a range that
reaches past such a short end gives nothing. A device that never
ends (`/dev/zero`) is read until the memory budget stops the program.

`filesystem(readonly)` grants the read verbs only. `close` is a write:
it ends the open file for every copy of the `File`, so read-only code
lets go of a `File` by opening it in a `with` header,
`with (File f = filesystem.open(p)) { ... }` (or reads with
`read_range(path, offset, n)`, which holds no handle). A `with` over any
other `File` is a write too.

A file is read or written **in pieces** through one `File`, so a large one
never has to be held in memory whole:

```resid
@requires(filesystem)
Int pump(File r, File w, Int total) {
    List(UInt(8)) piece = filesystem.read_some(r, 32768);
    if (piece.len() == 0) { return if (filesystem.is_open(r)) { total } else { -1 }; }
    if (!filesystem.write_handle(w, piece)) { return -1; }
    return pump(r, w, total + piece.len());
}
```

A `File` is a handle, not a value: copies of it name the same open file,
and `close` (or the end of a `with`) closes it for all of them. A `File`
dropped without either keeps its descriptor until the program exits, so
open one with `with` or close it on every path. An open that fails still
gives a `File`, one that `is_open` says is not open; every verb on it
fails (`false`, `-1` or an empty list). A write that fails returns
`false` and leaves the handle open; so does a *read* that fails, after
returning the bytes read before the failure. A read never closes a
`File`: its copies may be in use elsewhere, and code that may read may
not close (`close` is a write). It sets the `File`'s flag instead:
`read_failed(f)` is `true` once a read through any copy of `f` has
failed (EIO, a directory, a `File` open for writing only) and stays
`true`, so a loop that reads until an empty piece asks it once at the
end: an empty piece with `read_failed` false is the end of the file.
A regular file that ends before its reported size (on a file system
whose sizes are its contents, and not because it shrank; see the
whole-file reads below) sets it too. `read_failed` is a read, so
read-only code may ask it. `n <= 0` or a negative offset reads nothing and leaves the
handle as it was. Writes through a handle opened by `open`, and reads
through one opened by `create`, fail (the handle stays open).
`create` follows a symbolic link at the path as `write_bytes` does;
`create_new` (`O_EXCL`) never does. Both make the file with mode 0666 less
the umask; secrets go through `write_secret` (owner-only), never
`write_handle` (`E0255`).

### Permissions

`create(path, mode)` and `create_new(path, mode)` give the file exactly
`mode`, whatever the umask. A new file is made with `O_EXCL` and `mode`
(the umask can only narrow it), then set to `mode` with fchmod before the
`File` is returned, so a new private file is never readable by anyone
else, not even for an instant:

```resid
@requires(filesystem)
File open_private(Str path) { return filesystem.create_new(path, 0x180); }   // 0o600
```

Both forms resolve the path's parent directory once, to a descriptor,
and open, check and (on failure) unlink the last component relative to
it. Neither ever follows a symbolic link at the last component
(`O_NOFOLLOW`) or waits on a FIFO (`O_NONBLOCK`, cleared once the file is
checked). `create(path, mode)` and `open_rw(path)` refuse a symbolic link
in *any* component of the path: the parent is opened with `openat2` and
`RESOLVE_NO_SYMLINKS`, or, where the kernel or a seccomp filter (such as
`resid_sandbox_confine`'s) has no `openat2`, one component at a time with
`O_NOFOLLOW`. So a path like `/home/me/data` fails when `/home` is a
link: give these verbs a path without links (resolve it once yourself if
you must). `create_new(path, mode)` follows links in directory components,
as `open`, `create`, `create_new` and the path verbs (`write_bytes`,
`write_at`, ...) do: it only ever makes a new file, never changes an
existing one. `create(path, mode)` takes an existing file only when it
is a regular file owned by the program's effective user with exactly one
link: a symbolic link, a hard link, a FIFO, a device, a directory or a
file another user owns (even when the program runs as root) gives a
`File` that is not open, with the file left exactly as it was, its mode
included. Such a file is then set to `mode & old mode` (never wider than
it was while it still holds its old contents), cut to zero bytes, and set
to `mode`. When a step after making a new file fails, the file is
unlinked again, relative to the directory descriptor (only when that name
there is still the same file), so a failed call leaves nothing behind and
can never remove a file in some other directory. Changing the mode does not take the file away from anyone
who opened it earlier, so for a file that must be private from the start
use `create_new`. Only permission bits are accepted (`0` to `0x1FF`):
set-user-ID, set-group-ID and sticky bits, and negative modes, are refused
(the `File` is not open, `set_mode` is `false`). Inside
`resid_sandbox_confine` fchmod is refused, so both forms and `set_mode`
fail there (and leave no file). `set_mode(File, mode)` changes the mode of a file already open,
by handle (fchmod), so it never follows a path that changed underneath.
The one-argument `create` and `create_new` keep their default, 0666 less
the umask, the same as `write_bytes` and every other verb that makes a
file.

### Locks

`try_lock(File)` takes an exclusive advisory lock on the open file the
`File` names, without waiting. It is `flock(2)` with `LOCK_EX | LOCK_NB`:
the lock belongs to the open file, not to the process or the path, so

- two `File`s opened on the same file conflict, in one process as in two
  (a second open of a database in the same program is refused too);
- the lock goes when the `File` is closed (`close`, the end of a `with`) or
  the process ends in any way, `kill -9` and crashes included: there is no
  stale lock to clean up;
- only a `File` open for writing can take it (`create`, `create_new`,
  `open_rw`): one from `open` (read-only) gets `2`, so anyone who can read
  a file cannot lock its writers out.

A database opens its file with `open_rw(path)` (the existing file, neither
created nor cut) and locks that `File`. Never take the lock on a `File`
from `create` or `create(path, mode)` for a file that may be in use: the
cut happens at the open, before the lock is asked for, so the holder's
data would already be gone. Make a new database with `create_new(path,
mode)`, which refuses anything already at the path, and lock that.

`lib/filelock.resid` wraps it as a `Result`:

```resid
import "filelock.resid";

// The File stays open, and locked, for as long as the database is in use.
@requires(filesystem)
Result(File, Str) open_database(Str path) {
    File db = filesystem.open_rw(path);
    return match file_lock_exclusive(db) {
        Ok(_) => Ok(db),
        Err(e) => Err(if (lock_is_held(e)) { "the database is in use by another program" } else { f"cannot lock {path}: {e}" })
    };
}
```

`Err(e)` with `lock_is_held(e)` (or a `match` on `e`: `LockHeld`,
`LockNotOpen`, `LockReadOnly`, `LockFailed`) tells "someone else has it"
from a failure.

Closing a `File` lets go of its lock; a read that fails does not (it
leaves the `File` open; see above). A read through a `File` open for
writing only (`create`, `create_new`) fails, so read through an
`open_rw` `File`.

The lock is advisory: it keeps out only programs that also take it. Taking
and letting go of a lock are writes, so `filesystem(readonly)` does not
cover them. What `flock` does not promise: on NFS (Linux 2.6.12 and later)
it is emulated with a whole-file byte-range lock, which other NFS clients
see but which is lost if the server forgets its lock state; on a few other
network file systems it is local to the machine. A forked copy of the
process shares the lock for as long as it holds the descriptor: a child of
`process.run` holds it only between fork and exec (every runtime
descriptor is close-on-exec, and `run_with_fds` refuses a file), so a
`close` racing a `process.run` in another thread can leave the lock held
until that exec. `resid_sandbox_confine` forks the whole program and the
original process keeps its copy of every descriptor while it waits, so a
`File` locked *before* confining stays locked after the confined program
closes it, until the program ends: lock after confining (flock is allowed
in confinement), or `unlock` before closing (`unlock` acts on the shared
open file). There is no
blocking or shared (reader) lock.

## environment, args, process

| Call | Returns | Family |
|---|---|---|
| `environment.get(name)` | the value, or `""` | `environment` |
| `environment.has(name)` | `Bool`: the variable is set, even to `""` | `environment` |
| `args.count()`, `args.get(i)` | the command line; `args.get(0)` is the program | `args` |
| `process.run(cmd)` | the exit status | `process` (a write) |
| `process.run_with_fds(cmd, fds)` | the same; -2, running nothing, when a descriptor in `fds` is refused | `process` (a write) |
| `resid_sandbox_confine(rw, ro)` | 1 when the program now runs confined, 0 without Landlock | `process` (a write) |
| `resid_sandbox_confine_listening(rw, ro)` | the same, leaving TCP bind possible | `process` (a write) |

`process.run` runs a program directly (no shell) with its standard streams
inherited. It returns the program's exit status, 127 when the program
cannot be run, and -1 for an empty command, a failed fork or a program
killed by a signal. Every descriptor the runtime makes is close-on-exec, so
the program inherits nothing else.

`process.run_with_fds(cmd, fds)` is `process.run` where the descriptors in
`fds` (a `List(Int)`, at most 64) stay open in that one program, at the
same numbers, so `cmd` can name them. A server that listens once and hands
the listener to children it retires after some connections:

```resid
@requires(process, network)
Int serve_one(Str dir, Int lfd) {
    return process.run_with_fds(f"relay child {dir} {lfd}", [lfd]);
}
```

Only descriptors the runtime made and the program still holds can be
listed: a TCP listener or connection (`resid_tcp_listen*`,
`resid_tcp_connect`, `resid_tcp_accept*`) or a `resid_unix_*` socket. Any
other number -- stdio, a UDP socket, the display, a file, a closed or
unmade descriptor -- makes the call return -2 without running anything.
Close-on-exec is cleared only in the child, so other programs started at the
same time inherit nothing. A Resid child uses an inherited TCP descriptor
with the `resid_tcp_*` builtins as usual; the `resid_unix_*` verbs take only
sockets the child made itself.

`resid_sandbox_confine` confines the rest of the program (it continues in
a forked child): files only beneath the `rw` paths (every right but
execute) and `ro` paths (reading), no Unix socket, no other process, no
terminal input pushed, nothing executed, and with Landlock ABI 4 no TCP
port bound. A server that listens on ports it picks after confining
itself calls `resid_sandbox_confine_listening` instead, which leaves TCP
bind possible; `resid_tcp_listen` still binds loopback only, and any other
address needs `network`'s write (`resid_tcp_listen_at`). See
"Program confinement" in [`SECURITY.md`](https://github.com/larrydewey/Resid/blob/master/SECURITY.md).

## network

| Builtin | Returns | Mode |
|---|---|---|
| `resid_tcp_connect(host, port)` | a connected socket, or -1; `host` is an IPv4 or IPv6 literal (brackets allowed), dialled with no lookup, or a name, whose IPv6 and IPv4 addresses are tried in turn | read |
| `resid_tcp_resolve(host)` | `List(Int)`: `[status, then n, address (n bytes) per address]`, the addresses `resid_tcp_connect` would try, in its order; status 0 found, 1 `host` is no name, 2 not found, 3 no nameserver answered | read |
| `resid_tcp_send(fd, s)`, `resid_tcp_send_bin(fd, bytes)` | `Bool`; at most 1 MB of bytes per call | read |
| `resid_tcp_recv_all(fd)` | `Str`: everything until the peer closes, at most 4 MB | read |
| `resid_tcp_recv_bin(fd, n)` | `List(Int)`: exactly `n` bytes, zero-filled past EOF | read |
| `resid_tcp_recv_some(fd, max)` | `List(Int)`: what one receive returns, empty at EOF or timeout | read |
| `resid_tcp_listen(port)` | a listener on 127.0.0.1 (`0` = any free port), or -1 | read |
| `resid_tcp_listen_at(host, port)` | a listener on an interface address such as `"0.0.0.0"`, `"::"` (IPv6 and IPv4) or one IPv6 address, or -1 | write |
| `resid_tcp_bound_port(lfd)` | the port a listener bound | read |
| `resid_tcp_accept(lfd)` | an accepted connection, or -1 | read |
| `resid_tcp_shutdown(fd)` | `Bool`: no more sends; receives end 2 s from now | read |
| `resid_tcp_deadline(fd, ms)` | `Bool`: receives and sends end `ms` from now, however the bytes are paced; 0 clears | read |
| `resid_tcp_accept_now(lfd)` | a waiting connection, -2 when none is, -1 on failure; makes the listener non-blocking | read |
| `resid_tcp_poll(fds, wants, ms)` | `List(Int)`: per socket 1 readable, 2 writable, 4 deadline passed, 8 not a socket; waits at most `ms` (-1 no bound) and never past the nearest deadline | read |
| `resid_tcp_send_some(fd, bytes)` | `Int`: bytes sent without waiting, 0 when the buffer is full, -1 on error | read |
| `resid_tcp_peer(fd)` | `List(Int)`: the peer as `[n, address (n bytes), port_hi, port_lo]`, `n` 4 for IPv4 and 16 for IPv6; empty when `fd` is not a connected socket | read |
| `resid_tcp_close(fd)` | `Bool` | read |
| `resid_udp_open()` | a client UDP socket on every interface (IPv6 carrying IPv4 too, or IPv4 alone without IPv6), or -1 | read |
| `resid_udp_bind(port)`, `resid_udp_bind_at(host, port)` | a UDP socket on 127.0.0.1, or on an interface address (`"0.0.0.0"`, `"::"`, one address), or -1 | read, write |
| `resid_udp_send_to(fd, addr, port, bytes)` | `Bool`: one datagram to `addr` (4 or 16 bytes) | read |
| `resid_udp_recv_from(fd, max)` | `List(Int)`: one waiting datagram as `[n, address (n bytes), port_hi, port_lo, data...]` (an IPv4 sender is 4 bytes, also on an IPv6 socket), empty when none is waiting | read |

Sockets have a 30 s timeout on any one receive or blocked send. A
connect, its name lookup included, gives up after 30 s; each address of
a name but the last gets at most 5 s. An address literal is never looked
up: an IPv4 one is a strict dotted quad (no leading zeros), and a host
that looks like a literal but is none (`127.1`, `0x7f.1`, `[::1`) is
refused. `localhost` and names under it are 127.0.0.1; other names are
looked up in `/etc/hosts` (every line naming them), then with AAAA and A
queries (3 s each) to the first three nameservers of `/etc/resolv.conf`
(IPv4 or IPv6), a dotless name under the first six search domains first;
at most 16 IPv6 and 16 IPv4 addresses are kept, each once, IPv6 first,
and an IPv4-mapped IPv6 address counts as its IPv4 address. `network(readonly)` grants every row
marked read: exposing a port to other machines is the only write; a
lookup is a read, like the connect that makes it.

### Checking where a name leads

A program that fetches what strangers name (a URL in a message) must not
reach this machine, its private network or a metadata service, and must
dial the address it checked: a second lookup, a connect to the name
included, may answer differently (DNS rebinding). `lib/net.resid` gives
the addresses first, by connect's own lookup, and dials a checked address
as a literal, which is never looked up again. For TLS, the handshake runs
on that socket against the name:

```resid
import "net.resid";
import "tlsclient.resid";

// The policy: the public Internet only (RFC 6890's special-purpose
// ranges excluded, and IPv6 forms that carry IPv4 judged by it).
Bool allowed(List(Int) a) { return net_addr_is_public(a); }

// A socket to the first address of `name` that `allowed` accepts, or -1.
@requires(network(readonly))
Int dial_checked(Str name, Int port) {
    return match net_resolve(name) {             // every address, once
        Ok(xs) => dial_first(xs, 0, port),
        Err(e) => 0 - 1
    };
}

@requires(network(readonly))
Int dial_first(List(List(Int)) xs, Int i, Int port) {
    if (i >= xs.len()) { return 0 - 1; }
    if (!allowed(xs[i])) { return dial_first(xs, i + 1, port); }
    Int fd = net_connect_addr(xs[i], port);       // the checked address, no lookup
    return if (fd >= 0) { fd } else { dial_first(xs, i + 1, port) };
}

// TLS on the checked socket; the certificate must be the name's.
@requires(network(readonly), clock(readonly), declassify)
Str fetch_hello(Str name, TrustStore store) {
    Int fd = dial_checked(name, 443);
    if (fd < 0) { return "refused: no allowed address"; }
    TlsDial d = tls_client_on(fd, tls_client_cfg(name, store, ["http/1.1"]));
    return if (d.err == "") { "connected" } else { d.err };
}
```

`net_resolve` returns `Err(ResolveNotFound)` when a nameserver says the
name has no address, `Err(ResolveNoAnswer)` when the lookup could not
finish (no nameserver answered within the 30 s), and
`Err(ResolveBadName)` for a host no name could be (a malformed literal
included); `Ok` always holds at least one address. `net_connect_addr`
refuses an unspecified address (0.0.0.0, ::) and an IPv4-mapped one.
`net_addr_is_public(a)` is false for 0/8, 10/8, 100.64/10, 127/8,
169.254/16, 172.16/12, 192.0.0/24, 192.0.2/24, 192.88.99/24, 192.168/16,
198.18/15, 198.51.100/24, 203.0.113/24, 224/4 and 240/4; for ::, ::1,
everything outside 2000::/3 (fc00::/7, fe80::/10, ff00::/8, ...),
2001::/23, 2001:db8::/32 and 3fff::/20; and it judges ::a.b.c.d,
::ffff:a.b.c.d, ::ffff:0:a.b.c.d, 64:ff9b::/96, 2002::/16 and Teredo by
the IPv4 address inside. `net_peer_addr(fd)` gives a connected socket's
peer in the same form, to compare with what was checked.
`lib/http.resid`, `lib/httpserv.resid` and `lib/tls.resid` are built on
these builtins.

## terminal

| Builtin | Returns | Mode |
|---|---|---|
| `resid_term_is_tty(fd)` | `Bool`: fd 0, 1 or 2 is a terminal | read |
| `resid_term_cols()`, `resid_term_rows()` | the window size (80 x 24 when unknown) | read |
| `resid_term_raw()` | `Bool`: stdin in raw mode (no echo, no line editing, no signal keys) | write |
| `resid_term_restore()` | `Bool`: stdin back to the settings `resid_term_raw` saved | write |

`terminal(readonly)` grants the queries only. The runtime restores the
terminal when `main` returns and on an uncaught abort. `lib/readline.resid`
is built on these builtins.

## device

| Verb | Does | Mode |
|---|---|---|
| `device.ioctl(d, ...)` | one ioctl on the descriptor's device file | read, or write when the descriptor says so |
| `device.transact(d, cmd)` | one command and its response (a TPM) | as above |
| `device.transact_chain(d, cmds)` | up to 16 commands on one open file, handles linked between them | as above |
| `device.configfs_report(d, ...)` | a configfs-tsm attestation report | as above |
| `device.read_attr(d)`, `device.read_pci_attr(d, addr)` | a sysfs attribute, of a PCI function for the second | read |
| `device.mmio(d, access)` | one load or store in a device's mapped memory (a register); [register blocks](/Resid/reference/layouts/#register-blocks) write these calls | a load under a descriptor that does not write: read; otherwise as the descriptor says |
| `device.mmio_pci(d, addr, access)` | the same in a PCI function found at run time, whose ids must be the descriptor's | as `device.mmio` |
| `device.mmio_win(d, window, access)` | the same, in a block the device places at run time | as `device.mmio` |
| `device.session_open(d, window)` | a device host kept alive for that window (register blocks declared with `session` open and end it for you) | as the descriptor says |
| `device.dma_open(d, windows)` | a session for a device that is given memory, through VFIO and an IOMMU (written by `@device(dma = ...)`) | write |
| `device.pci_list(d)` | the PCI functions present | read |
| `device.sequence(d, ...)` | a fixed sequence of the operations above | as above |

`d` is a descriptor from the standard library's `lib/dev/`, never one a
program writes itself (`E0260`); the compiler checks it and records it in
the provenance record, and each call runs in a fresh, confined device host.
Programs normally call the typed wrappers in `lib/dev/` (`sev_guest`,
`tdx_guest`, `nsm`, `tsm_report`, `tpm`, `pci_tsm`) instead. See
[Device access](/Resid/reference/devices/).

## Other families

`display` (the window-server builtins `resid_disp_*`), `declassify`
(publishing a [secret](/Resid/reference/secrets/)), `provision` (relying on
a provisioned key), `assume` (relying on an assumption instead of evidence)
and `native_<m>` (calling [native module](/Resid/reference/native-modules/)
`m`) are families without providers: each gates builtins or library calls,
and none has modes. See [Capabilities](/Resid/reference/capabilities/).

## Not capabilities

Printing (`print`, `println`, `eprintln`), reading standard input
(`resid_read_line()` for a line with its newline, `""` at end of input;
`resid_read_byte()` for one byte, `-1` at end of input), and OS randomness
are available to every function. Standard input is read through one 64 KB
buffer, so the two builtins can be mixed; reading `/dev/stdin` through
`filesystem` bypasses it.
