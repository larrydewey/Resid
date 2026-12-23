# Gate G1: what the GPU host costs

`PLAN-gpu-host.md` §11 puts limits on what it may cost to run a program's
GPU work in another process. `bench/gpu-host/run.sh` measures it, from one
command. This is part one, **G1a**: a cloud machine with a software Vulkan
driver (2026-12-23). Part two, **G1b**, is the same command on the ThinkPad
and has not been run.

## Result: two limits kept, two not

- **Kept, in every setup:** a command costs 0.36-0.41 us (limit 1), and an
  empty frame wakes the host within 33-40 us at the 99th percentile
  (limit 50).
- **Not kept: a paced 240 Hz frame** (B2). 108-183 us at the median (limit
  100), 284-333 us at the 99th percentile (limit 250). Of this 64 us is our
  work (108-115 us at the 99th). The rest is waking a process that has slept
  for 4 ms: 38-117 us here, and 74-119 us in C with nothing but a futex. On
  this machine C alone breaks the median limit in three of the four setups.
- **Not kept: a 16 MiB upload** (B4). The two copies take 2.25-3.05 times C's
  single copy (limit 2.2). Two C processes making the same two copies with
  `memcpy` take 2.19-2.92 times. The slower of our copies runs at 64-87% of
  C's speed (limit 80), and is within the limit in two setups of four.

So G1a is **not passed as written**. What is left of both misses is this
virtual machine's: how long a sleeping CPU takes to wake, and what it costs
to read on one CPU what another has just written. Whether the ThinkPad does
better is what G1b answers. No limit has been changed.

## What the first run found in the host

Both were the host's own cost, and are fixed:

| | before | after |
|---|---|---|
| one foreign call without buffers | about 1.4 us | about 0.2 us |
| 16 MiB from the arena into device memory | about 11 ms | about 1.6-2.0 ms |

A call used to be built as a request from many small lists; one with only
numbers, handles and nulls now is its argument words, checked by the same
code. An upload used to pass through a list of the host's own, in 16 MiB of
new pages each time; it now goes from the arena straight to the driver's
mapping, with both ranges checked and each byte read once.

## What to know about the numbers

- The bench has a host of its own (`bench/gpu-host/host.resid`): the real one
  refuses every command until phase P5. It uses the real rings, decoder,
  foreign calls and confinement, and adds a clock.
- `gpu_submit` encodes inside, so each frame is encoded twice and one
  encoding is taken off `cross`. A step's clock readings are part of it.
- In B2, C's 64 recorded commands were made back to back and ours once every
  4 ms with cold caches, so 2 us against 37 us overstates the difference;
  B3 compares like with like.
- The last wake-up of B2 is not on the frame's path: with two frames in
  flight the program collects an answer that is already there.
- The first 5% of each run is left out.
- An early version of the C baseline was wrong: its source held one repeated
  byte, and clang turned the copy into a fill, twice as fast. The first
  numbers it gave (a ratio of 5) are not used here.
- Not measured: a real graphics card, whole frames, pacing, CPU frequency
  changes.

## The report

- CPU: Intel(R) Xeon(R) Processor @ 2.10GHz, 4 CPUs, governor not readable, a virtual machine
- Kernel: 6.18.44-fc-v5705
- Vulkan device: llvmpipe (LLVM 20.1.2, 256 bits)
- Pinned runs: CPUs 0 and 1

Microseconds unless it says otherwise. A quantile over all repeats is
followed by its lowest and highest in one repeat.

### Verdicts

| bench | setup | measured | limit |  |
|---|---|---|---|---|
| B1 wake-up p99 | free, idle | 40.4 | < 50 us | pass |
| B2 boundary median | free, idle | 183.4 | < 100 us | FAIL |
| B2 boundary p99 | free, idle | 317.4 | < 250 us | FAIL |
| B3 per command | free, idle | 0.36 | < 1 us | pass |
| B4 both copies | free, idle | 2.75 | < 2.2 times C's one | FAIL |
| B4 slower copy's speed | free, idle | 69.7 | >= 80 % of C's | FAIL |
| B1 wake-up p99 | free, busy | 36.5 | < 50 us | pass |
| B2 boundary median | free, busy | 108.5 | < 100 us | FAIL |
| B2 boundary p99 | free, busy | 283.7 | < 250 us | FAIL |
| B3 per command | free, busy | 0.41 | < 1 us | pass |
| B4 both copies | free, busy | 2.43 | < 2.2 times C's one | FAIL |
| B4 slower copy's speed | free, busy | 81.2 | >= 80 % of C's | pass |
| B1 wake-up p99 | pinned, idle | 34.8 | < 50 us | pass |
| B2 boundary median | pinned, idle | 181.6 | < 100 us | FAIL |
| B2 boundary p99 | pinned, idle | 310.2 | < 250 us | FAIL |
| B3 per command | pinned, idle | 0.37 | < 1 us | pass |
| B4 both copies | pinned, idle | 3.05 | < 2.2 times C's one | FAIL |
| B4 slower copy's speed | pinned, idle | 63.8 | >= 80 % of C's | FAIL |
| B1 wake-up p99 | pinned, busy | 32.9 | < 50 us | pass |
| B2 boundary median | pinned, busy | 181.6 | < 100 us | FAIL |
| B2 boundary p99 | pinned, busy | 332.9 | < 250 us | FAIL |
| B3 per command | pinned, busy | 0.37 | < 1 us | pass |
| B4 both copies | pinned, busy | 2.25 | < 2.2 times C's one | FAIL |
| B4 slower copy's speed | pinned, busy | 86.5 | >= 80 % of C's | pass |

### B1: an empty frame, sent and waited for

| setup | wake p50 | wake p99 | C wake p50 | C wake p99 | answer p99 | C answer p99 |
|---|---|---|---|---|---|---|
| free, idle | 14.1 (12.5-15.5) | 40.4 (29.2-44.0) | 12.2 (10.8-12.5) | 32.7 (22.4-38.1) | 37.9 (30.6-42.7) | 35.2 (27.2-47.1) |
| free, busy | 12.9 (12.1-14.8) | 36.5 (29.4-46.0) | 12.4 (10.3-13.9) | 33.3 (25.0-41.3) | 41.6 (31.9-51.4) | 32.0 (22.9-35.6) |
| pinned, idle | 13.6 (10.5-14.0) | 34.8 (29.4-40.4) | 12.9 (11.7-13.8) | 30.4 (29.0-34.2) | 37.0 (27.7-41.3) | 30.1 (26.9-31.7) |
| pinned, busy | 12.1 (1.4-13.8) | 32.9 (6.3-37.4) | 12.2 (11.2-12.8) | 33.5 (32.2-34.4) | 33.9 (3.8-41.0) | 32.3 (27.2-41.2) |

### B2: 64 commands a frame at 240 Hz, two frames in flight

`boundary` is everything from making the commands to holding the answer,
the device left out; `work` the same without the sleeping host's wake-up.

| setup | boundary p50 | boundary p99 | work p50 | work p99 | C wake at 240 Hz p50 | p99 |
|---|---|---|---|---|---|---|
| free, idle | 183.4 (181.5-186.6) | 317.4 (315.2-319.7) | 63.6 (63.3-64.0) | 111.3 (110.7-113.3) | 119.1 (114.6-124.2) | 217.6 (207.9-220.7) |
| free, busy | 108.5 (89.2-173.4) | 283.7 (256.7-316.4) | 63.6 (62.2-64.5) | 107.5 (102.8-111.8) | 74.0 (10.6-106.5) | 219.5 (185.1-250.8) |
| pinned, idle | 181.6 (176.6-185.8) | 310.2 (293.2-317.6) | 63.5 (62.5-64.2) | 115.3 (112.0-122.8) | 116.2 (114.2-118.3) | 221.8 (209.6-311.1) |
| pinned, busy | 181.6 (178.8-182.8) | 332.9 (318.6-344.6) | 63.6 (63.3-64.0) | 113.8 (111.3-116.0) | 112.3 (105.5-117.4) | 223.9 (201.0-232.5) |

Each step, p50 / p99, and C recording the same 64 commands:

| setup | make | encode | cross | decode | record | finish | answer | C record |
|---|---|---|---|---|---|---|---|---|
| free, idle | 6.0 / 21.8 | 7.3 / 27.0 | 117.3 / 235.1 | 9.6 / 32.6 | 37.0 / 77.9 | 0.8 / 1.3 | 2.2 / 7.3 | 2.3 |
| free, busy | 5.9 / 23.8 | 7.4 / 27.6 | 37.8 / 208.2 | 9.6 / 30.6 | 36.9 / 71.0 | 0.8 / 1.3 | 2.1 / 7.7 | 2.2 |
| pinned, idle | 6.0 / 16.8 | 7.3 / 20.9 | 116.3 / 228.3 | 9.7 / 31.2 | 36.9 / 80.1 | 0.8 / 1.3 | 2.2 / 7.5 | 2.6 |
| pinned, busy | 6.0 / 19.6 | 7.3 / 27.0 | 116.3 / 241.8 | 9.6 / 30.3 | 36.9 / 76.0 | 0.8 / 1.4 | 2.2 / 10.5 | 2.2 |

### B3: nanoseconds a command, from 1,000, 2,500 and 5,000 a frame

| setup | make | encode | decode | record | all | C record |
|---|---|---|---|---|---|---|
| free, idle | 29 | 56 | 61 | 215 | 364 | 30 |
| free, busy | 33 | 63 | 69 | 240 | 406 | 43 |
| pinned, idle | 29 | 54 | 61 | 216 | 366 | 31 |
| pinned, busy | 31 | 57 | 63 | 226 | 370 | 41 |

### B4: 16 MiB a frame

`C, two processes` makes the same two copies with `memcpy`: what this
machine asks for them, whoever makes them.

| setup | program to arena | arena to device memory | C, one copy | both / C | C, two processes | the same / C |
|---|---|---|---|---|---|---|
| free, idle | 1759.4 (1672.4-1893.2) | 1912.4 (1792.6-1921.2) | 1332.8 (1278.4-1518.5) | 2.75 | 1757.5 + 1718.2 | 2.57 |
| free, busy | 1654.7 (1584.9-1690.7) | 1698.7 (1635.9-1817.7) | 1379.0 (1333.6-1437.0) | 2.43 | 1604.0 + 1725.7 | 2.42 |
| pinned, idle | 1921.7 (1694.2-2091.7) | 2030.1 (1828.7-2153.4) | 1295.3 (1218.1-1364.1) | 3.05 | 1892.3 + 1873.3 | 2.92 |
| pinned, busy | 1556.0 (1511.1-1691.4) | 1641.0 (1622.3-1710.9) | 1419.7 (1369.9-1477.2) | 2.25 | 1580.6 + 1559.2 | 2.19 |

The device is the CPU itself, so whole frames and pacing were not
compared: they are for a real card (G1b).
