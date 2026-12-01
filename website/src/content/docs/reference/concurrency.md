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
  return. A region returns values, not handles.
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
- **Memory budget** (`RESID_MEM_LIMIT`). A region the budget refuses does
  not run: its result is `Err(RegionError)`. When the budget is short of
  room (less than an eighth left, 4 MB at least), a region a tail loop
  starts and does not read first waits for the thread's running regions
  to end and give memory back, for as long as they keep ending; it is
  refused only when none has ended for 10 seconds, and later ones at once
  until one ends. The parent's own allocation past the budget waits the
  same way before it aborts the program, and so does an allocation of
  such a region's own: it waits for other regions to end rather than
  fail at once, and it never takes the parent's last eighth of the
  budget (small allocations, 64 KB or less, may use half of that
  eighth). Only the end of a region that held memory and was already
  running when the wait began counts as progress: regions that start and
  end during the wait give back only what they took, and keep no one
  waiting. Once such a region has given up waiting, the tail loop's next
  regions are refused at once until room comes back or a region holding
  memory ends. The 10 seconds bound a stuck
  program (regions that never end holding the budget); a normal wait ends
  when a region ends.
- A refused region whose result nobody reads is reported once per
  process on stderr: `resid: a spawn whose result nobody read was refused
  (memory budget, or no thread could start); its job did not run`. So is
  a region that failed and whose result nobody read: `resid: a spawn
  whose result nobody read failed: ` and its message.
