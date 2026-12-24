# Plan: several threads work on one list

**Status (2026-12-23): accepted by the owner: private copies, and `air` as a
parameter (§9). Q1 is built (§10), with one change to how a failure is told.**
It is N1 of Phenom's design (§21.1 there), which every parallel system needs,
and it takes a share of N3 (cheap starts).

## 1. The problem

A tick updates whole columns: `x`, `y`, `z` of every body, 4 bytes an element.
Today a region can take a whole list, write it in place and hand it back, but
two regions cannot each take half. A parallel system has to split by column,
or build new pieces and join them on one thread.

## 2. The proposal in short

```resid
import "par.resid";

type Move = { List(Float(32)) x; List(Float(32)) y; List(Float(32)) vx; List(Float(32)) vy; };
type Air = { Float(32) dt; Float(32) wind; };

// One piece: rows lo, lo+1, ..; the lists it is given are its own.
Piece(Move, List(Hit)) fly(Air air, Int lo, Move m) { ... }

Swept(Move, List(Hit)) s = par_rows(moves, air, 1024, fly)?;
// s.rows: the columns, updated.  s.outs: every piece's hits, in piece order.
```

- `par_rows` cuts the columns into pieces of 1,024 rows. Each thread takes the
  next piece, **copies it into small lists of its own**, runs `fly` on them,
  and the runtime writes the result back to the same rows.
- `fly` is ordinary Resid. It runs with no capability, so it can only compute.
  It gets its piece and what `air` holds, which nobody changes meanwhile.
- The answer does not depend on the number of threads: pieces are fixed, and
  `outs` is in piece order.
- If a piece fails, the whole call is an `Err`, and always the failure of the
  lowest-numbered failing piece. Half-updated columns are never seen.

## 3. Why copies, when the aim was none

A list is a header pointing at a buffer that begins with its own count and
capacity. A piece in the middle has no such beginning, so a real "view" needs
a new kind of list that every read, update, move and check in the compiler
and runtime must know. That is hundreds of places, and a missed one reads or
writes the wrong memory. The question is what avoiding that costs.

`bench/forkjoin/pieces.c`, in C, six `float` columns, pieces of 1,024 rows, on
the cloud machine (4 CPUs, median, microseconds):

| Rows, work per row | Threads | In place | Private copy | Private copy, into a new buffer | Then joined by one thread |
|---|---:|---:|---:|---:|---:|
| 10,000, light | 1 | 4 | 11 | 14 | 20 |
| | 4 | 60 | 57 | 61 | 68 |
| 100,000, light | 1 | 72 | 130 | 240 | 408 |
| | 4 | 102 | 143 | 190 | 446 |
| 100,000, heavier | 1 | 191 | 293 | 438 | 633 |
| | 4 | 144 | 189 | 224 | 489 |
| 1,000,000, heavier | 4 | 814 | 1,578 | 1,812 | 4,320 |

- At Phenom's sizes the copies cost about **45 us for 100,000 rows of six
  columns**, of a tick's 6,500. A piece fits in the fastest cache.
- At a million rows they double the time: memory is the limit there. Phenom
  has no such table. If one appears, views can be added for that case.
- Joining on one thread, the way open today, is what really costs.
- **Light work does not gain from threads at all**, even in place, below
  100,000 rows. See §5.

## 4. Why it is safe

The program never holds the list while it is being written. There is nothing
new for the ownership analysis to prove, and nothing in it changes.

1. The destination is known only to the runtime until every thread is done.
2. The runtime hands out piece numbers from one atomic counter, so each row
   range is written by one thread, once. The program chooses no range.
3. Before a piece is written back, its lists' lengths and element kinds are
   checked against what was cut out. A piece that grew or shrank fails.
4. The columns are written in place only if the runtime finds them transient
   (nobody else holds them), the test that every in-place update makes today.
   Otherwise the pieces go into a new buffer. Code that also captures the old
   columns in `air` is therefore correct, and reads the old values.
5. Only elements without pointers are allowed: numbers and `Bool`, packed or
   not. Lists of strings or records come out through `outs`, moved as a
   region's result is moved today. `Secret` is refused.
6. After a failure the destination is dropped, never returned.
7. The builtins under it may be used only in `lib/par.resid`, checked by
   resolved path as `lib/gpu.resid`'s are.

## 5. Starting threads

A spawn joined at once costs about 25 us here and three about 50
(`bench/forkjoin/forkjoin.resid`). So:

- One start per call, not per piece, and never more threads than cores.
- **The calling thread works too, and begins alone.** After its first piece it
  knows roughly how much is left. Only if that is worth more than about 100 us
  does it wake others. Time decides only who works, never the result.
- A thread that cannot be started, under a memory budget or a limit on
  processes, is not an error: fewer threads do the same pieces.
- `RESID_PAR_THREADS=n` caps the threads, for tests and servers.
- Inside a piece, another `par_rows` runs on that thread alone.

## 6. The columns and `air`

- `Rows(C)` is a behavior the compiler derives for a list of numbers and for a
  record whose fields are all such lists, 32 at most. Anything else is refused, naming the
  field. Lists of different lengths abort, naming both.
- `air` is a parameter rather than something a lambda captures because a
  function containing a lambda is left out of the in-place analysis today, so
  a schedule written with lambdas would copy its columns. It is also plainer:
  what a system reads is in its signature.

## 7. Other ways, and why not

| Way | Why not |
|---|---|
| Views: pieces that are lists into another's buffer | §3. Fastest at a million rows, and the most dangerous |
| One element at a time, `x.par_map(f)` | One column only, and a call per element, which stops the compiler using wide registers |
| New syntax, `parallel for` | Needs a proof that iterations do not overlap. The function form needs none |
| One list for each piece, kept that way | Safe today, but every other system and the GPU wants one column |

## 8. Phases

| Phase | Work | Done when |
|---|---|---|
| **Q1 One column** | Runtime: cut, write back, the counter, failure; `par_rows` on one list; both reseeds | Same bytes on 1, 2, 4 and 8 threads; a failing piece, a piece of the wrong length, a refused thread and a tiny budget each have a test |
| **Q2 Records** | `Rows(C)` derived; `outs`; the refusals | A program from §2; `tests/own/fuzz.sh` with a new mode that adds random `par_rows` calls, compared with a one-thread and a copy-everything build |
| **Q3 Speed** | Waking others only when it pays | At 100,000 rows, heavier work, 4 threads: at most 1.5 times the C column "private copy", and never slower than one thread by more than 10% at any size tested |

Not tested before other hardware is available: ARM, whose memory order makes
the counter and the join worth checking again there.

## 9. Decided by the owner, 2026-12-23

1. **Private copies rather than views** (§3).
2. **`air` as a parameter**, not a lambda (§6).

## 10. Q1 as built

`lib/par.resid`, `runtime/rt/par.resid`, `tests/par/run.sh`, spec §19.1.

**A failure is the caller's, not an `Err`.** The plan had `par_rows` return a
Result. A list inside a Result is frozen, by a rule that keeps a sum from
holding a list someone could still write, so the next turn of a loop copied
the whole column before writing it. For 100,000 `Float(32)` that was about
90 us a turn, one thread's work. So `par_rows` returns the columns bare and a
failing piece aborts the caller with that piece's message, as the same loop
written by hand would. `par_rows_try` is the plan's form, with the copy.

100,000 rows, middle of 300 turns, the cloud container's 4 processors:

| work a row | plain loop | `par_rows`, 1 thread | 2 | 4 | through a Result, 4 |
|---|---|---|---|---|---|
| 2 operations | 11 us | 38 us | 54 us | 58 us | 172 us |
| 40 operations | 800 us | 800 us | 590 us | 310 us | 397 us |

Left to itself it starts no thread for the light work. The light work's copies
cost more than the work: Q3 is where that is dealt with (§12).

Two things were needed that the plan did not name. A function's name is now a
value, because a lambda in the function that owns the columns would end the
in-place analysis there. And a closure or spawn could not capture a
`Float(32)`, an old gap that a system's time step would have met at once.

## 11. Q2 as built

The compiler writes the instance of `Rows` for each record of columns as
Resid source and adds it to the program (`rw_derive`, `compiler/mono.resid`),
so it is checked like any other code. A field's type has to be written as the
list it is: a list's own verbs refuse an alias of one, so a derived instance
over aliases would not compile either.

The first version was right and slow: each turn copied every column. Three
separate gaps in the ownership analysis did it, none of them about threads.
Reading a slice of a record's column counted as holding the record. Lists of
`Float(32)` had no way to move out of a loop's memory. And a function that
returns a record literal of its parameter's type was taken as one that may
rewrite the parameter. The first two are fixed for every program; the derived
code avoids the third by naming its piece. A test holds the bound.

## 12. Q3 as built

Most of the time was not the threads'. A loop over a record of six columns,
the way a system is written, took 9.7 ns a row for the light step where C
needs about 1.7 with the same instructions: a column that is only read, one
that sits in a record, and a record returned at the end each kept the
compiler from the copy without checks that a single column's loop gets. All
three are in that copy now, for every program, parallel or not.

What `par_rows` itself wasted was the cache: each piece's private copies went
to fresh memory, 4 MB before any was used again. A piece whose result is a
number or a Bool now leaves its memory to the next one.

`bench/forkjoin/move.resid` against `pieces.c`, 100,000 rows of six columns,
the cloud container's 4 processors, microseconds, the middle of 300 turns:

| | light, 1 thread | light, 4 | heavier, 1 | heavier, 4 |
|---|---:|---:|---:|---:|
| Resid, plain loop, before | 975 | | 2,767 | |
| Resid, plain loop | 66 to 100 | | 310 to 450 | |
| `par_rows`, before | 2,013 | 482 | 5,243 | 953 |
| `par_rows` | 245 | 170 | 560 | 235 |
| C, private copy, SSE4.1 (what Resid builds for) | 269 | 215 | 1,386 | 478 |
| C, private copy, AVX2 | 132 | 158 | 300 | 194 to 220 |

The machine is shared and some rows moved by half between runs. Both limits
hold there: 235 is under 1.5 times the C column of §3 (189), and left to
itself `par_rows` was at most a few percent slower than on one thread at the
eight sizes from 64 rows to a million.

**The plain loop is still the faster one for work that is light or fits in
the cache**: 10,000 rows of the light step take 5 us in a loop and 23 through
`par_rows`, whose copies cost more than the work. At 100,000 rows of the
heavier step four threads win by a quarter. A schedule should send a system
to `par_rows` by its measured time, not by its row count.

## 13. A whole tick, and whether starts need to be cheaper (2026-12-24)

Phenom's N3 asked for cheaper thread starts, unmeasured.
`bench/forkjoin/tick.resid` is a small world's tick: walkers choose where to
go, are sorted into a grid (one thread), keep clear of each other and move.
10,000 walkers, eight columns, pieces of 256, the cloud container's 4
processors, microseconds, the middle of 800 ticks:

| | think | grid | avoid | move | tick |
|---|---:|---:|---:|---:|---:|
| plain calls, one thread | 246 | 251 | 817 | 30 | 1,346 |
| `par_rows`, 1 thread | 275 | 255 | 861 | 87 | 1,481 |
| 2 | 244 | 258 | 662 | 128 | 1,299 |
| 4 | 207 | 255 | 466 | 132 | 1,074 |

The world was the same on 1, 2, 4 and 8 threads and in plain calls.

Where `avoid`'s 466 goes, when a quarter of 817 is 204:

- **Starting and joining: about 80 us a call.** The caller spends 29 us
  waking three threads one after another, they begin 47 to 65 us in, and the
  join takes 18 more. A C pool that sleeps between jobs
  (`bench/forkjoin/pool.c`) loses about 67. What is left to win without
  spinning is some 12 us a call.
- **Memory: about 70 us.** The same rows took 1,084 us of work on four
  threads and 812 on one: each reads positions another processor wrote.
- The rest is the private copies, the first piece running alone, and the last
  pieces ending unevenly; these were not timed apart.

Tried:

- **Each thread wakes the next**, so that the caller wakes one: slower, 1,400
  to 1,450 us a tick against 1,160 to 1,210. Not kept.
- **Threads that spin before they sleep**, in the C pool: 50 us of spinning
  took 7% off the tick for 28% more processor time; spinning the whole tick
  took 21% off for five times the processor time. Not worth it for a game
  that also has a GPU to feed, and a battery.
- **Rows kept in the grid's order**, sorted again every 64 ticks: `avoid` on
  four threads 10% faster at 10,000 walkers, 26% at 40,000. That is the
  engine's to do, and needs nothing from the language.

So starts stay as they are. What a schedule should do instead: call light
systems plainly (`move`: 30 us, or 130 through `par_rows`), give several
threads only to systems worth about 0.2 ms or more, and use pieces of 256 to
512 rows for heavy ones. Waking a sleeping processor costs more in a virtual
machine than on a real one, so the ThinkPad's numbers decide whether this is
looked at again.
