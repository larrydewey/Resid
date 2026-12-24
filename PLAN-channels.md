# Plan: channels between a function and a region

Status: design, nothing built. Phenom's N2 (its DESIGN.md §5.3, §21.1).

## 1. What is missing

A region gives its parent one value, when it ends. Three parts of a game
live as long as the game and have to talk all the while:

| Region | Gets | Gives |
|---|---|---|
| **IO** | "load cell (12, 40)", "write this save" | cells of some MB, already checked and unpacked |
| **Audio** | sounds to start and stop, once a tick | which sounds ended |
| **Network** | snapshots to send | what players did |

What there is today does not cover it. A region for each request works, but
its future is a name, not a value: a loop cannot carry it to the next tick or
ask whether it is done without waiting. A Unix socket to oneself works too,
at the price of the `network` grant, encoding every message and copying it
through the kernel twice.

## 2. The language

```text
import "chan.resid";

type Ask = Load(Int, Int) | Stop;

Ends { tx: ask, rx: asked } = chan(64);    // room for 64 messages
Ends { tx: give, rx: got } = chan(16);

Result(Int, RegionError) io = spawn (channel, filesystem(readonly)) {
    return serve(asked, give);
};
Int ticks = play(world, ask, got);         // the game's loop
```

(The exact way to take a pair apart is settled in C2.) The two ends need names
of their own: a spawn that says `pair.rx` captures the whole pair, and the
parent would lose its end as well. The compiler refuses that with a message
that says so.

| Call | Gives |
|---|---|
| `send(tx, v)` | `Sent`, `Full(v)` or `Closed(v)`, at once |
| `send_within(tx, v, ms)` | the same, after waiting up to `ms` for room |
| `poll(rx)` | `Got(v)`, `Empty` or `Closed`, at once |
| `recv(rx, ms)` | the same, after waiting up to `ms` |
| `close(tx)` | nothing more will come; what was sent can still be read |

- `Tx(T)` and `Rx(T)` are opaque, made only by `lib/chan.resid`. Inside, each
  holds a `File` box marked as a channel's end, with no descriptor in it, so
  no file verb can act on it. What Resid already proves of files then holds of
  ends with no new rule: **an end belongs to one region**, a capture moves it,
  a later use is refused at compile time and through an alias at run time, a
  region cannot return one, and a message cannot carry one.
- **There is no wait without a limit.** The game's loop uses only `send` and
  `poll`, which never wait.
- **Order:** messages arrive in the order they were sent. Between two channels
  there is no order.
- **What can be sent:** any type that can move between regions. Not closures
  in the first version, and not files or channel ends: each of those would
  need its owner changed twice, at the send and at the receive.
- Nothing about a channel is decided at compile time by the reducer: a program
  using one there is refused, as with a spawn.

## 3. Memory

Nothing is ever shared.

1. `send` copies the message out of the sender's memory into a small region of
   its own. This is the move a spawn's captures make now.
   One thing differs. A capture may leave behind what its caller owns, since
   the caller outlives the region. A message's reader may outlive every region
   the sender can see, so the copy takes everything that lies in any region
   (`mv_ctx` from id 1 up). Only the heap and constants stay where they are:
   nothing there is freed, and it is frozen at the send as at a capture.
2. The queue holds that region. Neither side can reach it.
3. The receiver adopts the region into its current one, as a join adopts a
   region's result. This copies nothing.

So a message is copied once whatever its size. A number or a Bool travels in
the queue itself, without a region.

**The limit counts messages, and memory is counted by the budget.** A send
that the budget refuses is an abort of the sender's, as any allocation is. It
does not wait: the queue's own content may be what fills the budget.

**Secrets:** a message of a type with `Secret` in it is wiped in the sender's
copy, the queue and the unread rest, by the rules regions follow today. Its
type is kept, so nothing is declassified by sending.

## 4. How it ends, and why it cannot hang

A block waits for its regions before it ends. If a region waits for a message
its parent will never send, both would wait for ever. Three rules prevent it:

1. An end closes when its region ends, however it ends, an abort included.
2. **When a thread waits for a region to end, the ends that thread holds to
   that region's channels close first.** The region's next `recv` gives what
   is left in the queue and then `Closed`.
3. Every wait has a limit, so two regions that wait for each other go on when
   it passes. This is slow, but never stuck.

Rule 2 covers a region that passed its end on to a region of its own. Ends
only ever move from a region to one it starts, so an end keeps the list of
regions it moved through. Waiting for region J closes this thread's ends whose
other half has J in its list, and leaves every other channel alone: the game's
loop waits for `par_rows` each tick, and that must not end the IO region.
What is already in the queue can still be read afterwards.

A region can still refuse to end: one that loops for ever without looking at
`Closed` keeps its parent waiting, as one without channels does today.

## 5. What a program may do with it

**A capability, `channel`.** Whether a message has come yet depends
on the machine's timing. A game's systems must not see that, or two machines
would disagree. `par_rows` runs its function with no capability, so with a
`channel` family no system can read a channel, and the compiler proves it. The
World's own tick lists it and decides when a message enters the game.

The label of a received message is External, as a region's result is.

## 6. What an attacker can try

The regions are one program, so the message is not hostile, but its *content*
may have come from a file. Channels add these risks:

| Risk | Answer | Shown by |
|---|---|---|
| A message still points into the sender's memory | The one mover every region move uses; a type without one is refused at compile time | Random programs with freed memory unmapped (`RESID_UNMAP_FREED=1`) |
| An end is used after it moved, or a number is forged | Owner and generation are checked under the channel's lock | A case for each |
| A closed channel's slot is reused | The generation grows at each reuse | 100,000 open and close in a loop |
| A sleeper misses its wake | Sleeper and waker exchange the word, as in `shm.resid`; a line in `a64_order.py` | ThreadSanitizer cannot see our runtime, so: a forced delay at each step (`RESID_FAULT`), and the ordering check on ARM code |
| A sender fills memory | The queue is bounded, and every byte is charged | A fast sender under 32 MB |
| An abort in the middle of a send | The message's region is dropped by the catch; the queue changes only in the last step | A refusal forced at each step |

**The pool's memory rules** (reference, Concurrency) know two reasons to
wait: for memory and for a region's end. A thread asleep at a channel is a
third.

- Its cached memory: it sleeps on the same word as a thread waiting for a
  region, so whoever needs memory wakes it and it gives its caches back.
- When everything is stuck, the newest waiter gives up at once rather than
  after ten seconds. A sleeper whose limit is shorter than those ten seconds
  counts as running, since it may free something when it wakes. One with a
  longer limit counts as stuck: the waiter would have given up before it woke,
  so this changes only how soon.

Getting this wrong brings back the ten-second stalls of the RB-33 work, so it
gets its own tests and is settled in C1, not at the end.

## 7. Limits to meet

Measured on the container and again on the ThinkPad.

| | Limit |
|---|---|
| `poll` on an empty channel | 50 ns |
| Send and receive of a record of 8 numbers, nobody asleep | 1 us |
| Waking a sleeping receiver | 1.3 times a futex wake in C |
| A list of 4 MB, sent and received | 1.3 times one `memcpy` to fresh memory |
| Memory after a million messages of mixed sizes | flat |

The second one is at risk: a region for each small message is taken from the
sender's cache of pages and given back into the receiver's. If the pages do
not find their way back, each message costs a system call. The answer then is
to return the empty region through the queue.

## 8. Phases

| Phase | Work | Done when |
|---|---|---|
| **C1** | The queue in `runtime/rt/chan.resid`, numbers only; closing (§4); the memory rules (§6) | No hang in 100,000 random runs of two to six regions that send, stop, abort and end in any order |
| **C2** | Any type that moves; `lib/chan.resid`; the capability; the refusals and labels | 1,000 random programs agree with the same program that sends nothing and passes values directly |
| **C3** | Speed, and an example: a loader that streams files into a loop | §7's table |

## 9. Not in this plan

- **Several senders or receivers on one channel.** One of each is enough for
  the three regions of §1, and a merge of two channels is a loop of polls.
- **Waiting for a socket or a channel, whichever comes first.** The network
  region needs it in the end. Until then it looks at its channel each time its
  socket wait passes, at most a tick late.
- **Making it deterministic.** When a message arrives is not. Phenom deals with
  that at the tick: ground and things enter at a fixed distance, waiting if
  they must, and the replay writes down what entered when.

## 10. Decided by the owner, 2026-12-24

1. A capability, `channel` (§5).
2. One sender and one receiver for each channel (§9).
3. A full channel answers `Full` at once and hands the message back; waiting
   up to a given time is a second form (§2).
