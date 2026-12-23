---
title: Concurrency
description: Structured concurrency with spawn, capability lists, and failures delivered as values.
---

`spawn` runs a block on its own thread, **concurrently** with the code
that started it, and gives back a `Result`:

```resid
Int work(Int i, Int n, Int acc) {
    if (i >= n) { return acc; }
    return work(i + 1, n, (acc + i * i) % 1000003);
}

@requires(args)
Int main() {
    Int n = 1000000 + args.count();
    Result(Int, RegionError) a = spawn () { return work(0, n, 0); };
    Result(Int, RegionError) b = spawn () { return work(1, n, 0); };
    // Both regions are running now; each is waited for where it is used.
    Int total = (a else { 0 }) + (b else { 0 });
    println(f"{total > 0}");
    return 0;
}
```

```text title="Output"
true
```

- A region **starts immediately** and runs in parallel with the rest of the
  function (and with other regions).
- Using its result (in `match`, `else`, `?` or an f-string) **waits** for
  it. Later uses do not wait again.
- Completion is **structured**: every region is finished before the block
  that started it ends, and before a `return`, `break` or `continue` leaves
  that block, even if its result was never used. No thread outlives the
  code that owns it.
- The block sees the values it captures. Values are immutable, and what a
  region captures is shared from then on (never updated in place), so there
  are no data races.
- It receives **only the capabilities it lists**: `spawn (filesystem) { ... }`.
  The list may not exceed the parent's grants, and the block and everything
  it calls may use nothing else.
- A handle (an open `File`) captured by a region is **moved** into it: the
  parent may not use it afterwards.
- The Result's type is declared where it goes:
  `Result(T, RegionError) r = spawn (...) { ... };`, and the region's
  returns are checked against `T`.
- A failure inside the region (an overflow, an index out of range, an
  explicit abort) does not bring the process down. The parent gets
  `Err(RegionError)`:

```resid
Int boom(Int i) {
    List(Int) xs = [1];
    return xs[i];
}

Int main() {
    Result(Int, RegionError) r = spawn () {
        return boom(5);
    };
    Str s = match r { Ok(n) => f"ok {n}", Err(e) => "the region failed" };
    println(s);
    return 0;
}
```

```text title="Output"
the region failed
```

Regions nest: a region can start regions of its own.

## Several threads, one list

`par_rows` from `par.resid` cuts a list of numbers into pieces, gives each
piece to a thread and puts the results back in place. The answer is the
same with one thread or sixteen:

```resid
import "par.resid";

List(Float) step(List(Float) p, Float dt, Int i) {
    if (i >= p.len()) { return p; }
    return step(p.with(i, p[i] * dt + 0.25), dt, i + 1);
}

// The rows from `lo` on, changed, and one more value: how many.
Piece(List(Float), Int) moved(Float dt, Int lo, List(Float) p) {
    return Piece { .rows = step(p, dt, 0), .out = p.len() };
}

Int main() {
    List(Float) ys = [1.0, 2.0, 3.0, 4.0, 5.0];
    Swept(List(Float), Int) s = par_rows(ys, 0.5, 2, moved);
    println(f"{s.rows} {s.outs}");
    return 0;
}
```

```text title="Output"
[0.75, 1.25, 1.75, 2.25, 2.75] [2, 2, 1]
```

- The second argument (`0.5` here) is whatever else the function reads.
- The function runs with no capability, so all it can do is compute.
- A piece that fails fails the call. `par_rows_try` gives it as an `Err`,
  but copies the list each time where `par_rows` can write it in place.
- Pick a piece that takes tens of microseconds, often a few thousand rows.
  Threads start only when enough work is left after the first piece.
