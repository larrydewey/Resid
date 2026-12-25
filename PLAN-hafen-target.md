# Plan: programs for the Hafen microkernel

Status: H1 built (`--target x86_64-hafen`, `lib/hafen.resid`), and of H2 a
driver's device and DMA pages (§5a); the rest of H2, and H3 to H5, are not. §8 says what was measured and what is missing.

This is the first instance of `PLAN-hardware-access.md` §5 (freestanding): a
Resid program on a system that is not Linux.

## 1. What is wanted

[Hafen](https://github.com/HafenOS/hafen) is a capability microkernel. Its
kernel, loader and first programs are Rust; its native tools are meant to be
Resid. A program there starts with a stack, one capability (an endpoint of the
log service in slot 1, send only) and nothing else: no files, no descriptors,
no environment, no way to ask for memory, one thread, no thread pointer.

## 2. Decisions

| Question | Decision | Rejected |
|---|---|---|
| Runtime | The one there is (`rt_all.resid`), on a platform file | A second, small runtime: two of everything to keep correct |
| Where Linux ends | Every `resid_raw_syscall` becomes a call of one function, `resid_plat_syscall` (`runtime/rt/hafen.resid`), on this target | Editing each of the runtime's calls: the x86-64 runtime would change |
| What it cannot do | `-ENOSYS`, so that part of the runtime fails as on a kernel without the call | Pretending success |
| A program that needs more | Refused when built (E0324), by the capability families its code uses | Failing at run time |
| A driver's device | The sessions Linux drivers use (`@device(dma = ...)`), made in place | A second way to declare registers; addresses in the program; a word like `unsafe` |
| Giving hardware memory back | When a block ends | New ownership rules in the language |
| The kernel's own calls | One builtin, `resid_hafen_call`, for `lib/hafen.resid` alone (E0323), family `hafen`, no `readonly` | An intrinsic for each call |
| Memory | Laid out by the linker script; the program never asks for any | Untyped memory passed to each program (later, §7) |
| Thread-local storage | Plain storage: there is one thread | `%fs`, which Hafen does not switch |

## 3. The binary

A static executable at fixed addresses (Hafen has no relocation and no
loader but root), whose five segments are code, constants, data, the stack (1
MB at 0x8000000) and the heap (32 MB at 0x10000000, or `--heap-mb`). None is both writable
and executable, and nothing is mapped between them: running off the stack is a
fault, which ends the program. It holds **one** system call instruction, in
`resid_hafen_sys`; no code uses a red zone (`noredzone` on every function) or
a thread pointer. `tests/hafen/run.sh` reads all of this off the file.

## 4. The platform

`_start` moves to the program's stack and calls `resid_start_hafen(heap, end,
stack)`. Regions take the heap from the bottom, in pages of 1 MB; the
allocator takes it from the top, in pages of 4 KB zeroed when they come back.
Loop regions compact without slack (`rg_slack_w`): what is only
address space on Linux is memory here, since root maps a program whole. Then main runs, on the same thread.

| The runtime's call | Here |
|---|---|
| `write`, `writev` to 1 and 2 | messages to the log service (slot 1), a line ended with its last piece |
| `mmap` (anonymous), `munmap`, `MADV_DONTNEED` | pages of the heap |
| `futex` | a wake does nothing; a timed wait is over at once; one with no limit can never end, so it ends the program and says so |
| `sched_yield`, `exit`, `exit_group` | `YIELD`, `EXIT` (a status that is not 0 is logged, since EXIT carries none) |
| `getpid`, `gettid` | 1 |
| anything else | `-ENOSYS` |

A `spawn` does what it does wherever no thread can start: one whose result is
read before anything else happens runs on the program's own thread (and its 1
MB stack), and any other gives `Err` ("the region could not start").

## 5. The library

`lib/hafen.resid`: `hf_send`, `hf_recv`, `hf_call`, `hf_call_for_cap`,
`hf_reply_recv`, `hf_yield`, `hf_retype`, `hf_mint`, `hf_cap_delete`,
`hf_cap_revoke`, `hf_console_put`, `hf_start_arg`, `hf_dma_lend`. The kernel checks every call, so a wrong
slot is an error value and never harm. What a call returns is External.

## 5a. A driver's device

A driver is written as on Linux (`PLAN-hardware-access.md` §3 and §11): it
declares its device's registers (`@registers`), gets them and the shared
memory inside `edu_session(windows, lambda(s) { ... })`, and never sees an
address. On Linux each access is a message to a confined process that holds
the device. A Hafen program is already such a process, so there the access is
made in place, after the same checks (resource, bounds, width, alignment).

- **Where the device is.** Its maker maps it at fixed addresses: resource
  (BAR) r at 0x50000000 + r x 16 MB, the shared memory at 0x56000000, at most
  2 MB. The program's own memory ends at or below 0x50000000, so no access
  through a session can reach it. A resource that was not mapped is a fault,
  which ends the program.
- **One session at a time**, numbered. A handle kept after its session ended
  is refused, also while a later session is open.
- **Lending a page to the device** is a block too: `hf_dma_lend(window, frame,
  page, write, f)` maps the frame into the DMA window, runs `f` and unmaps it.
  The kernel decides whether it may be lent and with which rights.
- `hf_start_arg()` is the word the maker started the program with.

What it does not do: check the device's PCI ids (the program cannot read them;
its maker chose the device), wait for an interrupt (Hafen has none for drivers
yet), or tie a page of the shared memory to the frame lent for it (that they
are the same is the maker's doing). A wrong idea of the device can end the
driver or confuse the device, never reach memory it was not given.

`tests/hafen/edu.resid` is Hafen's `edu` driver.

## 6. Trust

New in the trusted base: `runtime/rt/hafen.resid`, the entry and the system
call's 17 instructions (`hafen_entry_ir`, `hafen_sys_asm`), and the linker
script. There is no randomness for keys yet: the runtime wants the system's as
well as the CPU's (`getrandom` and RDSEED), Hafen has none to give, and so a
program that makes a key aborts and says why.

## 7. Phases

- **H1.** The target, the platform, IPC and capability calls; Hafen's `hello`
  in Resid. *Done.*
- **H2.** Shared memory as values. A driver's registers and DMA pages, and
  Hafen's `edu` driver: *done* (§5a). Next `MAP` and frames through a minting
  layer (`PLAN-hardware-access.md` §4), never an address in the program, and
  most of `root`.
- **H3.** Memory that a program is given instead of a fixed heap.
- **H4.** Firmware: the loader's target (`x86_64-uefi`).
- **H5.** The kernel: the state loop, bounded memory, no allocation after
  start.

Hafen's red-team programs (`rogue`, `probe`) read addresses they must not and
run instructions they may not. A safe language cannot say that, by design;
they stay as they are.

## 8. Measured

Hafen's `hello`, written in Resid (`tests/hafen/hello.resid`), was put in
Hafen's demo image in place of the Rust one and booted under QEMU with Secure
Boot on: all 28 of Hafen's demo checks pass, preemption, the capability passed
over IPC and its revocation included. The file is 80 KB (59 KB of code); root
made its 8,594 pages before the program started.

Of 510 conformance programs with a plain expected output, built for the target
and run under `tests/hafen/kernel.c`: 145 are refused (E0324), 338 give the
same output, 27 do not. Those need a thread, randomness, more than 32 MB, more
than 1 MB of stack, or print their own path.

What is missing or worse than it should be:

- The heap is memory from the start. A program that needs little can ask for
  8 MB; less needs regions with smaller pages than 1 MB.
- A run of region pages is never split or joined, so a program that keeps
  changing the size of its large values can run out early ("region address
  space exhausted").
- E0324 looks at all the code a program holds, called or not.
- `EXIT` has no status, so root cannot tell a failure from an end but by the
  log.
- Nothing here has run on real hardware.
