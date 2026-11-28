---
title: Capabilities
description: No ambient authority. @requires, capability families and modes, sandboxes and attenuated imports.
---

A Resid function cannot touch the outside world unless it is **granted the
authority**. Reading a file, reading an environment variable, running a
process or opening a socket each needs a *capability*, declared with
`@requires`:

```resid
@requires(filesystem(readonly))
Int count_lines(Str path) {
    Str text = filesystem.read_all(path);
    return str_count(text, "\n");
}

@requires(args, filesystem(readonly))
Int main() {
    Str path = if (args.count() > 1) { args.get(1) } else { "/etc/hostname" };
    println(f"{path}: {count_lines(path)} line(s)");
    return 0;
    // check-only
}
```

The rule is checked **transitively**: a function needs every capability
used by anything it calls, including through closures and behaviors. So
authority enters a program only where `main` (or a `test` block) declares
it, and you can read a function's signature to know what it can do.

```resid
Str home() {
    return environment.get("HOME");   // error: home() is not granted `environment`
}

Int main() {
    println(home());
    return 0;
    // expect-error: E0219
}
```

Printing to stdout and stderr, reading stdin and OS randomness are not
capabilities.

## Families and modes

| Family | Grants |
|---|---|
| `filesystem` | the `filesystem.*` provider: `read_all`, `write_all`, `read_bytes`, `write_bytes`, `append_bytes`, `write_secret`, `exists`, `is_dir`, `list_dir`, `create_dir`, `remove`, `rename`, `size`, `modified_ms`, `read_range`, `write_at`, `sync`, `truncate`, `sha256`, `open` / `read_handle` / `close`, and files in pieces: `create` / `create_new` (each with an optional mode) / `write_handle`, `read_some` / `read_at` / `size` / `is_open`, `open_rw`, and `try_lock` / `unlock` / `set_mode` on an open `File` |
| `environment` | `environment.get(name)`, `environment.has(name)` |
| `args` | `args.count()`, `args.get(i)` |
| `process` | `process.run(cmd)`, `process.run_with_fds(cmd, fds)` and the native debugger builtins |
| `network` | the TCP builtins |
| `terminal` | the terminal builtins (`resid_term_*`) and `lib/readline.resid` |
| `clock` | `clock.now_ns()`, `clock.now_sec()`, `clock.monotonic_ns()`, `clock.sleep_ns(n)` and `lib/clock.resid` |
| `display` | the display builtins (`resid_disp_*`): connecting to a window server, bytes and descriptors on it, shared memory, waiting |
| `device` | the `device` provider: kernel devices, through descriptors from `lib/dev/` ([device access](/Resid/reference/devices/)) |
| `declassify` | `declassify(s, "reason")`: publishing a [secret value](/Resid/reference/secrets/) |
| `provision`, `assume` | relying on a provisioned key, or on an assumption instead of evidence |
| `native_<m>` | calling [native module](/Resid/learn/native/) `m` |

A family can be narrowed with a mode: `filesystem(readonly)` covers the
reading verbs only; a write needs `filesystem` or `filesystem(readwrite)`.
`terminal(readonly)` covers the TTY and window-size queries but not raw
mode. `clock(readonly)` covers reading the clock but not sleeping: reading
time observes it, sleeping consumes it. `network(readonly)` covers
connecting out and everything a server does on a loopback listener; only
binding an address other machines can reach needs the full `network`, so a
server's worker regions can run with `network(readonly)`.

`display`, `declassify`, `provision`, `assume` and `native_<m>` take no mode.
`display` in particular: a program that draws a window and reads from it is
either given the display or given nothing. It reaches only this machine's own
session — a `DISPLAY` naming another host is refused — and a shared memory
buffer is a handle, never a pointer into the program.

## Sandboxes

A region of code can be limited further. Everything declared inside a
`sandbox`, and everything it imports, sees at most the listed capabilities:

```text
sandbox (filesystem(readonly)) {
    // code here can read files, and nothing else
}
```

An import can be attenuated the same way:

```text
import "vendor/parser.resid" @requires(filesystem(readonly));
```

Authority can only be narrowed across these boundaries, never widened.
The [security model](/Resid/tools/security/) lists every guarantee and how
it is enforced.
