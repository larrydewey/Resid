---
title: Concurrency
description: spawn regions, capability environments and failure as a value.
---

```text
Result(T, RegionError) r = spawn (cap1, cap2) {
    return value;
};
```

- The Result's type is declared where it goes (a binding or a return);
  the region's returns are checked against its `T`, and every path must
  return. A region returns values, not open files: its `T` may not reach
  `File` anywhere, through a record's field, a sum's variant, `Option`,
  `Result`, `List`, `Map`, `Set`, a generic type's argument or an alias.
  The checker names the path to the File (`Held -> Held.f: File`). A
  closure the region returns may not capture anything that reaches `File`
  (every lambda in the region and in the functions it calls is checked; a
  closure from outside the region is refused, since its captures cannot
  be known). Close the file inside the region and return what was read.
- The capabilities are listed explicitly, and the child's list must not
  exceed the parent's (`E0214`).
- The child receives a fresh capability environment: the spawn body and
  everything it calls may use only the listed capabilities (`E0214`,
  `E0215`), and the child thread runs in its own capability frame at run
  time. A closure the body calls by the name it is bound to counts as
  called; one reached any other way is bounded by that frame when it runs
  (see [closures](/Resid/reference/capabilities/#closures)).
- **Execution.** A region bound to a name starts when the binding runs and
  executes concurrently on its own thread; the first use of the name waits
  for its result. A spawn anywhere else (returned, matched inline) is
  started and waited for at once.
- **Structured completion.** Every region is finished before the block
  that bound it ends, and before any `return`, `break` or `continue` leaves
  that block, whether or not its result was used.
- **Sharing.** Captured values are shared from the point of capture:
  transient maps are frozen and unique records marked shared, so neither
  the parent nor the child updates them in place.
- **Handles move.** A handle a region captures may not be used by the
  parent after the spawn.
- A failure in the child (an abort of any kind) is delivered to the parent
  as `Err(RegionError)`; it does not end the process.
- Spawns nest.
- **No thread.** When no thread can be created for a region (a limit on
  processes or threads), a region the parent reads with nothing in
  between runs in the parent, at the spawn: the statements between the
  spawn and its first use are other spawns or plain computations (names,
  literals, operators, `match` and `else` over them), and that use comes
  first in its statement; or the block ends right after the spawn. Any
  other region waits up to about 60 ms for a thread (retrying after 1, 2,
  4, ... 32 ms), then does not run: its result is `Err(RegionError)` ("no
  thread could be started for it"). Running it in the parent would hang a
  region that waits for something the parent does after the spawn (a
  send, a reply). Once one such wait has failed, later spawns try once,
  without waiting, until one of the thread's regions ends. A region run in
  the parent that waits for a region spawned after it hangs.
- **Memory budget** (`RESID_MEM_LIMIT`). An allocation that is refused
  never counts against the budget, not even for a moment, so it cannot
  make another allocation fail. Four rules:
  1. An allocation that does not fit waits: the parent's, the own
     allocation of a region a tail loop lets run on, and that of any
     region such a region started, at any depth, including what their
     spawns take to start (the region's record, its result's cell, its
     capture copies). Any other (a start made by the parent, or by a
     region outside such a tree; a region the parent joins) fails at
     once: its result is `Err(RegionError)`. Before such a refusal, and
     before rule 4's, when the cached free memory held by threads waiting
     for a region to end could, all told, make up what is missing, they
     are asked to give it back and the allocation is tried again: a wait
     of at most 10 ms for those threads, never for room or a region. When
     it could not, the refusal comes at once (an allocation's still asks
     them to give it back, without waiting).
     The parent's wait gives up at once when no region runs at all
     (nothing else could give memory back).
  2. Waiters first. Memory given back while anyone waits goes to the
     waiters before any allocation that did not wait: while someone
     waits, an allocation that did not wait and would take room a waiter
     needs queues behind it (or fails, if it may not wait). Allocations
     of more than 64 KB are served first come, first served; one of
     64 KB or less goes ahead when no waiter ahead of it could use that
     room yet. Nobody waits on their own descendants: the waits of the
     regions a thread started, of the regions those started, and so on,
     never hold back that thread's allocations (the last eighth is the
     parent's, rule 3). A tail-loop region asking for more than it could
     ever get fails at once. A waiter gives up only after 10 seconds in
     which it was never offered enough room: regions that take memory and
     give it back, however often, do not keep anyone waiting. When
     nothing could give memory back (every running thread waits, for
     memory or for a region to end, and no waiter fits), the newest
     waiting tail-loop region gives up at once, then the next newest, so
     the older ones go on. A thread waiting for a region to end gives
     back its cached free memory when anyone waits for memory or a
     refusal asks for it (rule 1); otherwise
     it keeps it for its next step, and gives it back as soon as anyone
     waits (until then it counts as able to give memory back). At a function's return the
     memory of the function's loop is freed before the function waits for
     the regions it let run on. Giving up aborts the program for the parent,
     and is the region's `Err(RegionError)` for a region. A region is
     charged for the memory it touches, a page at a time, so many waiting
     regions hold little.
  3. A tail-loop region never takes the parent's last eighth of the
     budget (4 MB at least); allocations of 64 KB or less may use half of
     it. This covers its whole tree: the regions it starts, the regions
     those start, and so on, with their results and their starts, which
     wait as it does (rule 1). It holds on every try: a larger allocation
     goes no further on its first
     try than when it has had to wait.
  4. Refuse at once. A new tail-loop region's start is checked afresh
     each time, before its captures are copied: with less than that
     eighth free, it is refused at once (`Err(RegionError)`), with no
     wait for room or a region: the only wait it may make first is rule
     1's, at most 10 ms, for threads waiting for a region to end to give
     back cached free memory that could make up the room. That is the only start in such a tree refused at once for
     want of room: past this check, its copies wait (rule 1). Nothing is
     remembered from an earlier shortage: once room is
     back, regions start. So a program starting very many regions near its
     budget may see some starts refused while the machine is busy (the
     regions it started hold the room until they end); regions that start
     do not fail from it.
- A refused region whose result nobody reads is reported once per
  process on stderr: `resid: a spawn whose result nobody read was refused
  (memory budget, or no thread could start); its job did not run`. So is
  a region that failed and whose result nobody read: `resid: a spawn
  whose result nobody read failed: ` and its message.

## Channels

`lib/chan.resid` carries messages between a region and the function that
started it, or between two regions (`channel` capability, no modes).

| Call | Gives |
|---|---|
| `chan(n)` | `Ends(T)`: `tx` and `rx` of a channel with room for `n` messages |
| `send(tx, v)` | `Sent`, `Full(v)` or `Gone(v)`, at once |
| `send_within(tx, v, ms)` | the same, after waiting up to `ms` for room |
| `poll(rx)` | `Got(v)`, `Empty` or `Closed`, at once |
| `recv(rx, ms)` | the same, after waiting up to `ms` for a message |
| `close(tx)`, `close_rx(rx)` | whether the end was still open |

- An end moves into a region as an open file does. Using it afterwards is
  refused, through an alias at run time.
- Messages arrive in order, each a copy. A type that reaches a file, an end,
  a closure or a secret is refused (`E0322`).
- When a thread waits for a region, its ends whose other half went to that
  region close first.
- What is taken out is External ([labels](/Resid/reference/labels/)).
- A channel keeps up to 1 MB for its next messages until it is closed.
