# GPU Access through a Confined Host — Implementation Plan (revision 5)

**Status: revision 5 (2026-12-23). The owner accepted the answers to the
review of revision 4 (§16). S1, H1, H2, P3 and P4 are built. Gate G1a was
run and is not passed as written: two of its four limits are missed on the
cloud machine, where C alone misses or nearly misses them too (§11). G1b,
on the ThinkPad, is due in January 2027; nothing after it is built.**
- Revision 1 proposed a C host. The owner rejected it as a shortcut.
- Revision 2 made the host Resid, on a hosted target.
- Revision 3 answered an adversarial review of revision 2 (§15).
- Revision 4 makes three changes: the plan serves **Phenom** (not
  Surreal, which Phenom replaces), an all-Resid GPU driver is **planned
  for later** (D9, was "not planned"), and Android has its own section
  (§8A).
- Revision 5 works the answers to that revision's review into the text.

Development happens in cloud containers, using software Vulkan until real
GPUs are arranged. Foreign descriptors are for the GPU host only, and on
Android for one small shell process beside it (D7).

This is the GPU part of **Phenom**, a game engine written in Resid. Its
targets are Linux PCs (first a ThinkPad P14s with integrated AMD
graphics), Android (first a Pixel 8a) and Hafen. The plan ends in a
measured go/no-go (§11).

Read first: `resid_specification.txt` §16 (handles), §19 (spawn), §20-21
(capabilities, sandboxes), §38 (non-goals), §47 (native modules), §48
(secrets), §49 (device access); `PLAN-native-modules.md`;
`PLAN-device-access.md` §5; `PLAN-macos.md`; `SECURITY.md` (threat model;
the `display`, sandbox and native rows).

## Goal, and exactly what is guaranteed

A Resid program can drive a GPU through Vulkan at a cost small enough for
a 240 Hz renderer, with:

1. **No undefined behavior in the program.** No native code runs in it,
   and every byte it reads from shared memory is read with defined
   semantics, even if the host is hostile (§4).
2. **No new ambient authority.** The program reaches the GPU only
   through the `gpu` family. What that grant covers is stated in §10.
3. **No code of ours outside Resid.** The host is a Resid program.
4. **Every existing law and `SECURITY.md` row stays true**, with the
   amendments listed in §13. Each one narrows a statement; none widens
   authority.

The **host process is a trusted base**, as the kernel is, and §9 states
this honestly. Its own Resid code is free of UB by the language. Its
calls into the vendor driver must satisfy Vulkan's valid-usage rules,
and a mistake there is UB *inside the host*. That UB cannot reach the
program, because the program trusts nothing from the host (guarantee 1),
and §9 sets out how such mistakes are prevented and caught.

---

## 0. Design in one paragraph

- The vendor driver never enters the program. A separate, long-lived,
  confined **GPU host** loads it. The host is written in Resid and built
  for a new **hosted target** (§5).
- The host calls Vulkan only through **foreign descriptors** generated
  from Khronos's `vk.xml`. Each becomes a typed call stub, much as device
  access calls the kernel through descriptors generated from uapi
  headers (§6).
- The program writes a **command stream** into rings in shared memory
  that **our launcher creates and seals, and the program checks** (§7). Both sides read that
  memory only through new atomic and unordered-atomic operations (§4).
- Hosts are started by a **launcher** forked before `main` (§8). So a
  confined program never needs `exec`, and a host's lifetime does not
  depend on any thread.
- The host confines itself in two phases. Landlock is applied before the
  driver starts any thread, and seccomp is applied to every thread at
  once (`TSYNC`) (§8.2).
- GPU objects are handles. Barriers, image layouts and object lifetimes
  are tracked by a state model in the host (§9).
- Any host failure reaches the program as `Err(DeviceLost)`.

## 1. Why not the alternatives

| Alternative | Why not |
|---|---|
| `@link` the driver (§47) | Each call is a fresh process (~2 ms) with no state. |
| A trusted in-process FFI in the program | Driver bugs become UB in the program, and the driver holds the program's authority. **Rejected.** |
| Re-execute the program as the host (`hs_spawn`) | Resid binaries are `-static-pie -nostdlib`. Vendor drivers need the system C library and dynamic loader. |
| A host in C or Rust | Code of ours outside the compiler's checks. **Rejected** (revision 1). |
| A Resid userspace driver | Planned for later, not instead (§14, D9). One family at a time and years of work; until then this host is how Phenom reaches a GPU. |

## 2. Development and test environment

All work happens in cloud containers (Ubuntu 24.04), and nothing
requires a local machine or a GPU:

- **Vulkan:** Mesa's software driver, lavapipe (`mesa-vulkan-drivers`,
  checked 2026-11-23: Mesa 25.2.8, Vulkan 1.4.318, a CPU device). It is
  the primary driver for every phase and for CI.
- **Real GPUs:** none for now. The steps that need one (the AMD and
  NVIDIA syscall census, gate G2) are **deferred, not skipped**. They are
  listed in §12 and block the final go/no-go, not the work before it.
- **Toolchain:** whatever `boot.sh` needs in the container. Network
  access the container lacks is requested through the environment's
  settings, never worked around.

## 3. Spec conformance matrix

| Spec rule | How the design meets it | Enforced by | Test |
|---|---|---|---|
| §5, §38: no exposed storage | Handles (index + generation) in the program and the host. Foreign stubs never return an address to Resid code. | runtime `gpu_tab`, `fx_tab` | `gpu_no_address_leak`, `foreign_no_address_leak`, `gpu_stale_handle_refused` |
| Memory safety against untrusted input, with no UB | Shared memory is read only through atomic loads and unordered-atomic copies (§4). The launcher creates and seals every mapping; the program checks each before mapping it. | lowering, runtime `shm_*` | `shm_hostile_writer`, `gpu_unsealed_fd_refused`, `gpu_truncate_refused` |
| §4, §16: only handles carry mutable state; mutable handles move | An arena moves into `submit` and comes back from `wait` (§10.1). Today's checker follows only `File` handles into spawns, so consuming calls are new checker work (P4). A generation in the handle refuses a stale one at run time in any case. | runtime from P4, checker from P5 | `gpu_inflight_write_refused`, `err_gpu_arena_used_after_move` |
| §38: structured concurrency | A `Gpu` lives in a `with` block. Leaving it waits for all submitted work and destroys the device. A `with` releases nothing when an abort unwinds past it, so each job also keeps a list of the devices it opened, closed when the job ends or unwinds. | runtime `gpu_close`, `gpu_drop_since` | `gpu_scope_joins_work`, `gpu_abort_in_spawn_closes` |
| §47 and the threat model (untrusted library code) | Programs never call foreign code. Descriptors exist only in `lib/host/` (E0313), and verbs only in the host's entry (E0314), both resolved against the install root. Owner decision: never widened. | checker | `err_foreign_outside_host`, `err_foreign_descriptor_outside_lib_host`, `err_foreign_lookalike_path` |
| Laws 8-10: providers and effects | `gpu.*` and `foreign.*` are effects and never reduced. | `gx_collect`, `ga_effect` | `gpu_never_folded`, `gpu_graph_effect` |
| Law 11: provenance | The host is a signed Resid binary, pinned by SHA-256 at compile time. It runs from a write-sealed memfd copy of exactly the bytes that were hashed. Driver identity (ICD, library hash, driver ID and version) is reported at run time by `g.info()`. | driver, launcher | `gpu_host_hash_mismatch`, `gpu_host_swapped_after_hash`, `gpu_in_provenance` |
| Law 12: explicit uncertainty | Every failure is a `GpuError`. A crashed, hung, misbehaving or stuck host is `DeviceLost`. | runtime, launcher | `gpu_host_killed`, `gpu_forged_completion`, `gpu_host_stuck_killed`, `gpu_in_spawn_err` |
| §20, Law 14: no ambient authority | Family `gpu` (mode `readonly`), transitive (E0219). §10 states exactly what the grant covers. | checker | `err_gpu_ungranted`, `err_gpu_readonly_write`, `gpu_sandboxed_lib_refused` |
| §21: sandboxes cannot amplify | The GPU socket and rings are **runtime-owned descriptors**. They get a family of their own (`fam_gpu`) in the table that already marks sockets by family (`rt_fd_fam`), and are never returned as an `Int`. The poll builtins filter by family too. So a sandbox holding `display` but not `gpu` cannot reach the host. | runtime `rt_fd_fam` | `gpu_socket_not_display`, `gpu_socket_not_polled`, `gpu_handle_without_grant` |
| §48: secrets | `Secret(T)` never crosses to the GPU (a type error). | checker | `err_gpu_secret` |
| Self-hosting | Static targets' IR is unchanged. The hosted target is a new target word. New builtins and checks need a reseed, as `AGENTS.md` describes. | `boot.sh` | existing fixed point |

## 4. Prerequisite: defined access to shared memory

**Finding (blocker).** Resid's raw `load`/`store` lower to plain LLVM
loads and stores, and `copy` lowers to an ordinary `memmove`
(`compiler/lower.resid`, the `load`/`store`/`copy` arms). In LLVM's
memory model, a plain load that races with a store by another process
returns `undef`, and branching on `undef` is UB. LLVM may also re-read
the source of a copy, which brings back the double fetch that copying
was meant to prevent.

The runtime's `loadvN`/`storevN` (volatile) are not enough: volatile stops
the re-read, but it is no atomic, so the race is still undefined.

**Change.** New runtime-internal operations, and a rule:

- `load_acq` and `store_rel` (acquire and release atomics, 32 and 64 bits)
  for ring indices and completion records. An address that is not a multiple
  of the width **aborts**: ARM can fault on one, and LLVM would call a
  library we do not have.
- `xchg_seq`, an atomic exchange (sequentially consistent), for the sleep
  protocol below, which loads and stores alone cannot express.
- `copy_shared(dst, src, n)`, emitted as **inline assembly** with a memory
  clobber: `rep movsb` on x86-64, a pair-load loop on AArch64. LLVM cannot
  split it, merge it or read the source twice, and alignment does not
  matter. (Its element-wise atomic `memcpy` becomes a call to a library
  function at every size, and a loop of atomic loads took up to twice as
  long as `memcpy`, five times when misaligned.) If the other side writes
  during a copy, the result is **any mix of old and new bytes**, never
  undefined.
- **Rule:** memory in a shared mapping is reached **only** through these
  operations. One file, `runtime/rt/shm.resid`, holds the mappings; it hands
  out handles and never an address. A source check
  (`tools/check_shm_ops.py`, run by `tests/runtime`) refuses a plain load,
  store or copy in it. **The display shared-memory writers move there** in
  S1: today they use plain copies.
- After a `copy_shared` into private memory, the copy is ordinary data,
  and decoding it is ordinary checked Resid.

**Sleeping and waking.** The word slept on is separate from the ring index.

| Sleeper | Waker |
|---|---|
| 1. `xchg_seq(flag, 1)` | 1. `store_rel(index, new)` |
| 2. `load_acq(index)`; if it moved, clear the flag and go on | 2. `xchg_seq(flag, 0)` |
| 3. `FUTEX_WAIT(flag, 1)`, with the deadline | 3. if it was 1, `FUTEX_WAKE(flag)` |

It loses nothing because both sides *exchange the same word*, and exchanges
on one word have one order. If the sleeper's came first, the waker reads 1
and wakes it. If the waker's came first, the sleeper's exchange reads what
the waker left, so its next load must see the new index. If the waker comes
between steps 2 and 3, the flag is no longer 1 and `FUTEX_WAIT` returns at
once. With a plain store and load of the flag instead, each side can miss the
other's write, on x86 too.

The other side may write anything to the flag, so a wake-up is only ever a
hint: the sleeper reads the index again, and the deadline always holds.
`tests/runtime/shm_wake_stress` runs two processes for a million hand-overs
and fails on one missed wake.

**Mapping lifetime.** A mapping counts its users. A copy takes a count under
the table's lock, copies **outside** it, then drops the count, and the last
one out unmaps. So a 16 MiB upload does not hold up any other mapping.

**Budget.** Shared mappings count against `RESID_MEM_LIMIT`, and one past it
is an `Err`.

**Bulk copies.** `shm_put_bytes` and `shm_get_bytes` for a packed
`List(UInt(8))`, and `shm_put_words` and `shm_get_words` for a packed
`List(Int(32))` or `List(Float(32))` (`PLAN-packed-words.md`): Phenom's
columns, copied as they are. Bounds checks cannot overflow. They are
required before gate B4 means anything.

## 5. The hosted target

`--target x86_64-linux-hosted` (and later `aarch64-linux-hosted`): a
dynamically linked PIE, started by the system C library, which calls
Resid's `main`. Only the GPU host may load shared objects (§6). Any other
program built for this target behaves as its static build does.

| Static target today | Hosted target |
|---|---|
| `_start` calls `resid_start` | No `_start`. The C library calls `main`, which calls `resid_start_hosted` (argv, envp, `getauxval`). |
| `self_relocate` | Skipped: the loader relocates. |
| TLS installed with `resid_raw_tp_set` | Skipped: the loader owns the thread pointer. The runtime's `thread_local(localexec)` globals live in the executable's static TLS, which is valid in a dynamically linked executable (checked by the review). |
| Threads by raw `clone(SETTLS)` (`thread_spawn`) | `pthread_create`, so every thread has the C library's per-thread state. The stack is ours (`pthread_attr_setstack`), with the guard below it and the signal stack above it where the overflow handler expects them. |
| `memcpy`/`memmove`/`memset` emitted as naked assembly under the C names | Not emitted. The C library's are used. (`setjmp`/`longjmp` are already `resid_setjmp`/`resid_longjmp`.) |
| External linkage under source names | **Hidden visibility** for every symbol, plus a version script that exports nothing (the C library's start code finds `main` at link time), so nothing in the host interposes on a symbol the C library or the driver imports. **E0315**: a hosted build that defines a name its own runtime calls there (`fork`, `memcpy`, ...) or the allocator's. |
| `SIGCHLD` default; a `SIGSEGV` handler that reports a stack overflow, with a guard and an alternate stack for each thread | Same for our threads, installed only if the driver has not set its own, and never on a driver's thread. |
| Allocator over private anonymous `mmap` | Unchanged; it coexists with the C library's `malloc`, which the driver uses. |
| `-static-pie -nostdlib` | `-pie`, linked against the system C library, with `--no-undefined`, full RELRO and no lazy binding. Its runtime IR is `build/boot/rt-hosted.ll` (`runtime/rt/rt_hosted.resid`), committed, checked by `boot.sh` and pinned (E0290) as `rt.ll` is. |

The C library entry points the hosted runtime calls (`getauxval`, `fork`,
`pthread_*`; `dlopen` and its kin from H2) are declared in
`runtime/rt/hosted.resid`, compiled only for hosted targets and only
with `--runtime-internals` (E0220).

**Gate:** the whole conformance suite passes on the hosted target, and
the static self-compile fixed point is unchanged.

## 6. Foreign descriptors (Vulkan only, host only)

**Generated.** `tools/resid-vkgen` reads `vk.xml` (pinned by version and
hash in `tools/vkgen/registry.toml`) and an input list
(`tools/vkgen/commands.toml`) of exactly the commands, structs and
extensions the host uses. It probes the pinned headers with clang on
each target for sizes, offsets and alignments, as `resid-devgen` does,
and writes `lib/host/vk_*.resid`, headed `GENERATED`. `--check` and
`--matrix` behave as they do for devgen. **A command whose shape vkgen
cannot model is refused**: it is never hand-written in.

**Typed call stubs, not a generic engine.** Vulkan needs float, 32-bit
and many-argument calls, and Resid's only indirect call is `call2`
(two `i64`s). So for each listed command the compiler emits an LLVM
function with that command's exact C signature, which calls through the
function pointer obtained from `vkGet*ProcAddr`. This needs no assembly
and no libffi, and LLVM applies the platform ABI.

**What vkgen models**, each with tests:

| `vk.xml` feature | Model |
|---|---|
| Scalars, enums, flags | Range-checked against the registry (valid enum values, valid flag bits). |
| `len` expressions | A small grammar: a parameter or member, `/`, `*`, `+`, `-`, constants, `null-terminated`. Evaluated with checked arithmetic. `altlen` is used where `vk.xml` gives one. Anything else is refused. |
| Unions (`VkClearValue`, ...) | A Resid sum type. The stub writes the selected member and zeroes the rest. |
| `void*` blobs with size or stride (push constants, query results, specialization data) | `Blob(size, stride)`, from a packed byte list, checked against size, stride and flags. |
| `VK_INCOMPLETE` two-call queries | The stub runs the count/fill loop itself (bounded) and returns the full list. |
| Dispatchable handles | Resid handles of the right type. |
| Non-dispatchable handles, which may not be unique | A handle table keyed by (type, value) with a reference count. |
| Input `pNext` chains | Only the structs the input list allows for that parent, built in order. |
| Output `pNext` chains | Built empty by the stub from an allowed list, then read back. |
| Mapped memory | A mapping handle with a size. Non-coherent memory is flushed and invalidated automatically, on `nonCoherentAtomSize` boundaries. |
| Function pointers, allocation callbacks | Never passed. Allocation callbacks are always null. Debug messages go to a log file through layer settings, with no messenger callback. |

Structs are built in a scratch region with guard pages and canaries, and
outputs are read back only within their declared capacity.

**As built (H2, 2026-12-23).** `tools/resid-vkgen`, `lib/host/`,
`runtime/rt/foreign.resid`, `compiler/foreign.resid`; run on lavapipe by
`tests/foreign/run.sh`. What differs from the above:

- **The host's entry lies in `lib/host/`**, not `tools/`: then one resolved
  directory says both who may name a foreign call and which program may
  hold one.
- A call is described by data the generated Resid code builds, and one
  runtime engine lays it out; the compiler's stub is only the C call.
- A handle the library returns twice from two creates is two entries, each
  ended by its own destroy, so no reference count is needed. What is only
  looked up (queues, physical devices) is one entry.
- Freeing memory ends its mapping, a mapping must lie inside its memory,
  and memory has one at a time.
- One thread makes all calls. The host's other threads (§8) must hand
  their calls to it.
- `--headers DIR` compares layouts with installed headers, in place of
  `--matrix`: Vulkan's ABI does not vary between kernels.
- Not done yet: automatic flush and invalidate of memory that is not
  coherent (the commands are there; the host does it, P3-P4), and output
  blobs with a stride (query results), which vkgen refuses. `len` takes
  only a name and `/ 4`, all the listed commands need.
- The bindings check types, enum values, flag bits, counts and handles.
  The rest of Vulkan's valid usage is for the host's own checks (§7.1).

## 7. Shared memory and the rings

- **The launcher creates every shared mapping**: the rings and every
  arena. (A confined program may not call `memfd_create`.) Each is a
  `memfd` sealed `F_SEAL_SHRINK | F_SEAL_GROW | F_SEAL_SEAL`, made with
  `MFD_NOEXEC_SEAL`, and sent to the program and the host (`SCM_RIGHTS`).
  **Both check** `F_GET_SEALS` and the `fstat` size of every descriptor
  they receive, and refuse anything else. **The program never maps a descriptor the
  host created**, so a hostile host cannot cause `SIGBUS` by truncating
  a file, or hang a load through a FUSE or userfaultfd mapping.
- **The GPU does not read an arena directly.** The host copies from it into
  its own staging buffer. Importing the memory instead cannot work on AMD:
  its library asks the kernel for anonymous memory only, and the kernel
  refuses a memfd (`EPERM`). Software Vulkan would not have shown this.
  `/dev/udmabuf` would save the copy but usually needs the `kvm` group; it
  may come later as an optimization, never as a requirement. G1 counts the
  copy.
- **Command ring**: program to host. **Completion ring**: host to
  program. 64-bit indices that only grow. Records are length-prefixed and
  16-byte aligned.
- **Wake-ups**: futex words in the rings, using the *shared* futex
  operations (no private flag), by §4's sleep protocol.

### 7.1 Neither side trusts the other

The host `copy_shared`s each command record into private memory, then
decodes the copy (§8.3). The program `copy_shared`s each completion,
then checks it: the ticket is pending, the status is known, timeline
values only grow. Any failure kills the host, and every handle of that
device becomes `DeviceLost` (one self-test mode per kind of bad
completion).

## 8. The launcher and the host

### 8.1 Starting, identity and lifetime

- **Launcher.** When a program's graph reaches `gpu.open`, the compiler
  puts `resid_gpu_launcher()` first in `main` (`gpu_hook_main`, as
  `dv_hook_main` does for device hosts). This forks a small launcher from
  the process's first thread, before `main` runs and before any
  `resid_sandbox_confine`. The launcher keeps one end of a socketpair and
  a pidfd of the program. It does nothing but start hosts on request and
  kill them when the program's pidfd reports exit. A confined program
  therefore never needs `execve`, `clone` or `memfd_create`: the launcher
  makes the arenas too. The sandbox's list gains nothing.
- **Why this is not the spawner that was removed.** Device access once had
  a process forked before `main`; its `/proc` was readable and a tracer of
  it could forge replies (`PLAN-device-access.md`). So the launcher's first
  act is to become non-dumpable, which closes both; it refuses to start if
  it is already traced, and in secret mode needs Yama `ptrace_scope` >= 1.
  The program does not go on until the launcher has said so. The hook comes
  after `resid_device_host` and `resid_native_host`, so those helper
  processes never fork a launcher.
- **Three parties.** `hs_auth` expects a host's parent to be the program,
  and here it is the launcher. The launcher makes one socketpair for each
  host and gives the program one end over the socketpair they already
  share; the host has the other from birth. Program and host then exchange
  `hs_auth`'s challenge over it. Test modes: a wrong parent, a swapped
  socket, a traced launcher.
- **Identity is by possession.** The program and the launcher are
  connected by a socketpair made before the fork, not by pid. So
  `resid_sandbox_confine`'s fork changes nothing. The socket is a
  runtime-owned descriptor that no `display` or `unix` verb accepts
  (§3).
- **The host image is pinned.** At compile time the program pins the
  host's SHA-256. The launcher copies the host file into a memfd while
  hashing it, seals it against writes (`F_SEAL_WRITE`), compares the
  hash, and executes the memfd (`execveat(fd, "", AT_EMPTY_PATH)`). So
  the bytes that run are exactly the bytes that were hashed. The memfd is
  made with `MFD_EXEC`, which `vm.memfd_noexec = 1` requires. If the
  kernel forbids executable memfds (`vm.memfd_noexec = 2`), the launcher
  fails closed with `Err(HostUnavailable)`.
- **Where the host is.** Beside the program's own executable
  (`resid-gpu-host` next to `/proc/self/exe`), else at the absolute
  install path recorded at compile time. No environment variable is read
  (§10).
- **One host per device a program opens.** The program keeps a
  per-device record (host pidfd, socket, rings), not the single
  `hs_peer` slot that device calls use, which another host call on the
  same thread could overwrite. Host start-up reuses `hs_auth`'s
  challenge, non-dumpable before anything else, tracer refusal, and Yama
  in secret mode.
- **Stuck hosts.** Every wait has a deadline. When one passes, the
  program asks the launcher to kill the host (`pidfd_send_signal`
  `SIGKILL`) and reports `DeviceLost`. That host's arenas stay in flight
  until its pidfd reports exit, because until then it can still write to
  them.

### 8.2 Two-phase confinement

**Phase A (before the driver loads, and before any driver thread exists).**
- `/dev/null` on descriptors 0-2 and `close_range` on every descriptor but
  the host's own, before `execve`.
- Working directory `/`. The environment contains only a fixed list: no
  `HOME`, no `XDG_*`, and `VK_LOADER_LAYERS_DISABLE=~implicit~`. The
  loader version is checked (>= 1.3.234, which honours that variable);
  an older loader gives `Err(Unsupported)`.
- **Landlock first**, while the host is still single-threaded, so every
  driver thread inherits it. The ruleset allows reading the ICD manifest
  directories, the driver and loader libraries, and `/sys/class/drm`
  and `/sys/devices` (read-only), and opening `/dev/dri/renderD*` (plus
  `/dev/nvidia*` on NVIDIA); never the mode-setting `card*` nodes. No other path. Where the kernel supports
  restricting every thread, it is used as well.
- `dlopen` the loader, create the instance, select the device, create the
  device with a single universal queue, require the features in §9, and
  **create one pipeline of each kind** (graphics, compute), so the driver's
  compiler libraries are loaded now and not lazily later. A game makes
  pipelines while it runs, so **each driver's census must also show that
  one can be made after phase B**.
- Record the descriptors the driver opened.

**Phase B (before reading the first command).**
- seccomp with **`SECCOMP_FILTER_FLAG_TSYNC`**, applied to every thread
  the driver started. The kernel refuses `TSYNC` if any thread cannot
  take the filter, and then the host fails closed. (It says so with a
  *positive* thread id: test for non-zero, not for negative.)
- Policy, written from the census (§12):
  - **Allowed:** what the C library and threads need (`futex`,
    `clone` with thread flags only, `rt_sigprocmask`,
    `set_robust_list`, `rseq`, `madvise`, `brk`, `mmap`/`munmap`/
    `mprotect`, `close`, `sched_yield`, `nanosleep`, `ppoll`, `exit`,
    `exit_group`); `ioctl` **by request type**: DRM, sync_file and
    dma-buf (and the driver's own type on NVIDIA and Mali), so never a
    terminal's `TIOCSTI` or Android's binder; `ftruncate`, which software
    Vulkan needs to grow its memory; and `read`/`write`/`recvmsg` on the
    socket.
  - **ENOSYS:** `clone3`, so the C library falls back to `clone`, whose
    flags seccomp can inspect.
  - **EPERM:** anything else not listed as dangerous, so a code path the
    census never saw fails as a value instead of killing a shipped game.
    That includes `mmap`/`mprotect` with `PROT_EXEC` on a hardware
    device (D3), and `open*` and `memfd_create`, which C libraries and
    drivers call lazily (Landlock already refuses the paths).
  - **Kill:** the dangerous set: `exec*`, `ptrace`,
    `process_vm_*`, `socket`, `connect`, `bind`, `kill` of other pids,
    `userfaultfd`, `bpf`, `perf_event_open`, `mount`, the
    `*xattr` calls, and `prctl` except `PR_GET_*`.
- **Software device (lavapipe):** `PROT_EXEC` is allowed, because
  lavapipe compiles shaders to CPU code. This is decided in phase A from
  the selected device's type (`VK_PHYSICAL_DEVICE_TYPE_CPU`) and reported
  in `g.info()`.

**First measurements (2026-12-23; H2's Vulkan test under strace, unconfined:
Linux 6.18, loader 1.3.275, Mesa 25.2.8's lavapipe).**

- Landlock (ABI 7), `TSYNC`, a sealed executable memfd run by `execveat`,
  and pidfds all work in the cloud container. It has no Yama, so a host of
  a program in secret mode cannot start there; that part needs another
  machine.
- lavapipe started 11 threads, all through `clone3`.
- It opened Mesa's shader cache for writing under the home directory. The
  host's fixed environment has no `HOME`; it should also set
  `MESA_SHADER_CACHE_DISABLE=true`, as the driver can find the home by user
  id.
- The loader reads implicit and explicit layer manifests even with the
  implicit ones disabled, so phase A must allow those directories or show
  that the loader takes a refusal well.
- This is not the census: that is taken of the host itself, split at phase
  B, with the pipelines of §8.2.

**As built (P3, 2026-12-23).** Different from the text above, or not in it:

- `tools/gpu/census/lavapipe.txt`. The loader opens every installed
  driver's library and reads the layer manifests; the host allows both
  directories. A refusal of `/dev/dri` or `/sys/class/drm` is taken well.
- **Making a pipeline after phase B is not enough**: lavapipe compiles when
  a shader first runs. The host runs both pipelines and checks the pixels,
  before the filter and after it, on every start, so a driver that cannot
  work confined fails at `open` and not in a game.
- The image has mode 0111, so a host of an ordinary user is non-dumpable
  from its first instruction. Yama is still required in secret mode.
- `prctl` allows `PR_SET_NAME` (drivers name their threads) and refuses
  `PR_SET_VMA` as a value; the other setters kill. `clone` is allowed with
  exactly the C library's thread flags. `fcntl` without `F_SETOWN`.
- The launcher has a session of its own, so a terminal's Ctrl-C does not
  take the host away from a program that wants to end in order.
- Left for the NVIDIA phase:
  `/dev/nvidia*`. Not done, as nothing uses it: the list of descriptors the
  driver opened.

**As built (P4, 2026-12-23).** Different from §7, §8.3 and §10, or not in
them:

- The surface is functions in `lib/gpu.resid` (`gpu_open`, `gpu_put`,
  `gpu_submit`, ...) and not a provider `gpu.open(...)`: it needs no new
  syntax and its errors are an ordinary sum. E0310 is therefore "a
  `resid_gpu_*` builtin outside `lib/gpu.resid`".
- **E0311 is not used.** The calls take `List(UInt(8))`, so a secret is
  already a type error (`err_gpu_secret`).
- No `with` scope: `with` releases only files. A device ends with the job
  that opened it, its abort included, and `gpu_close` waits for the work.
- No choice of device (`GpuPick`) yet: the host takes the best.
- On loss the program unmaps its arenas at once and does not keep them "in
  flight": a host the kernel has not ended yet then writes to pages nobody
  reads. For the same reason a new arena never reuses an old one's memory.
- One mapping holds both rings: a page of indices, 1 MB of commands, 64 KB
  of completions. A record is at most half its ring. 47 submissions and 32
  arenas a device, 8 devices.
- "Hung" is 10 seconds with work pending and *no completion*, so a queue of
  slow work that moves is not taken for hung.
- The launcher makes the memory (operation 4), so a confined program needs
  no `memfd_create`.
- The host's hash is in the provenance record under `native`, as
  `gpu-host`. `tools/gpu/build-host.sh` builds the host where the compiler
  pins it; it is not committed.
- The host decodes and checks commands and refuses each one as "not
  supported yet"; running them is P5. A submission of none completes.
- Consuming calls in the checker stay with P5: until then a used-up arena
  is refused at run time.

### 8.3 One schema, two generated ends

`tools/resid-gpugen` generates both ends of the wire from
`tools/gpugen/commands.toml`: the program's encoder
(`lib/gpu_wire.resid`) and the host's decoder
(`lib/host/gpu_decode.resid`), both `GENERATED`. Both work on **packed
byte cursors**, not `List(Int)`, for speed. The decoder is total and
returns `Err` on any input, never aborting. It is fuzzed in the style of
`tests/crypto`'s mutation fuzz, and a round-trip test runs in the suite.
`--check` fails on any difference. The schema also lists, for each
command, the Vulkan valid-usage IDs the host checks before replaying it
(§9).

## 8A. Android

Read on 2026-12-22 from the Android sources (bionic's seccomp lists, the
SELinux policy of `android16-release`, the common kernel's
`gki_defconfig`), not yet tried on the Pixel 8a.

### 8A.1 What differs from §5-§8

| This plan's Linux design | On Android |
|---|---|
| Landlock in phase A | The app seccomp filter allows the calls, but the common kernel's config enables Landlock only from 6.12: not in 5.15, 6.1 or 6.6. Without it the host is held by seccomp and by SELinux's app domain, which sees every file of the app. |
| Launcher copies the host to a memfd and executes that | Refused: an app may map its tmpfs files for reading and writing, not execute them, and may not execute files in its data directory. A program must be installed with the app (its native library directory, read-only to the app). Pinning is then by the app's signature, and the host's hash is checked but the file cannot be swapped. |
| A process started with `clone` and `execveat` | Possible from the native library directory, but such a process has no Android framework in it, and the system kills an app's extra processes under pressure ("phantom processes"). The supported way is a service in its own process. |
| `isolatedProcess` as a stronger sandbox | No GPU: SELinux keeps isolated apps from the GPU device. The host must be an ordinary app process, with the app's user id. |
| `/dev/dri/*` | The vendor's device (`/dev/mali0` on the Pixel 8a); drivers are loaded by the system's Vulkan loader in the app's linker namespace. |
| Hosted target: a PIE started by the C library | bionic, not glibc. A service process is started by Android and *loads* our code, so it needs a **shared library** target: no `main`, and `thread_local(localexec)` is not valid in one. |
| Shared memory: sealed memfds | `memfd_create` is allowed. Whether seals and mappings of them work between two processes of one app is for A0. |
| Binder | An Android process holds an open binder descriptor. Phase B's "`ioctl` on any descriptor" would let a taken-over host speak to system services as the app: so §8.2 allows `ioctl` by request type, and binder's is not one of them. Until A0 shows Landlock on the phone, no claim of file confinement is made there. |

### 8A.2 Processes (decided 2026-12-23)

Three processes: **shell, game, host.**

- **The shell** is the process Android starts. It holds the window, touch
  and the sound output, and nothing else: no assets, no saves, no game
  code. It is Resid on the hosted library target, and its foreign calls are
  one short generated list (`lib/shell/android_*.resid`), as the host's are.
  It talks to the game over a socket the game treats as hostile, as it
  treats the host.
- **The game** is a static Resid binary, as on Linux, with no foreign code
  (goal 1 holds).
- **The host** is a service process.

The cost: the game's process is one Android did not start, and the system
may kill such processes under pressure. A0 measures whether that happens to
a game in the foreground. If it does, the game becomes a service process of
its own, on the library target; still no foreign code of ours in it, but the
framework's code would share it, and that goes back to the owner.

### 8A.3 Showing a frame

The host renders into `AHardwareBuffer`s, which cross processes over a
Unix socket. The process with the window hands them to the compositor
with `ASurfaceTransaction` and a fence. The host needs no binder after
phase A. It is the same shape as dma-bufs to a Wayland compositor on
Linux, so one presentation plan can cover both.

### 8A.4 Phases

- **A0, on the phone, before H1 is designed in detail:** print the kernel
  version and config, whether Landlock answers, whether a sealed memfd
  crosses processes, the Vulkan version, limits and extensions (above all
  `VK_EXT_robustness2` with `nullDescriptor`, which §9 requires), and time
  a futex wake between two processes. It needs the owner's phone.
- **A1:** the library target. **A2:** the host as a service process, its
  census (`census/mali.txt`) and phase B. **A3:** presentation. **A4:**
  gates G1 and G2 on the phone, with a phone's frame budget and heat.

## 9. The host's state model and GPU-side UB

The host checks valid usage itself. The validation layer only
*confirms* its checks; it never replaces them.

| Hazard | Answer |
|---|---|
| Valid usage per command | A host-side object model: which parent owns each object; memory bindings with their alignment; pools and the objects a pool reset frees implicitly (`vkResetCommandPool`, `vkResetDescriptorPool`, `vkFreeCommandBuffers` all invalidate their children's handles); device limits. Each command is checked against the VU IDs the schema lists for it. |
| Barriers and image layouts | Each command declares its reads and writes per resource and subresource. The host tracks each image subresource's layout and derives barriers and layout transitions. There is no barrier command. |
| Queues | One universal queue in this plan, so there are no queue-family ownership transfers. More queues need their own plan. |
| Use-after-free | Destruction is deferred until the timeline passes the last use. Uses are counted from submits, descriptor sets, recorded command buffers and memory bindings. |
| CPU/GPU races on arenas | Arenas move (§10.1). Arenas stay in flight across device loss until the host exits (§8.1). |
| Readback | A barrier to `HOST_READ`, a timeline wait, then invalidating non-coherent memory, all inside `readback`. |
| Out-of-bounds shader access | Requires `robustBufferAccess2`, `robustImageAccess2` and `nullDescriptor` (`VK_EXT_robustness2`), and `timelineSemaphore`. A device without them gives `Err(Unsupported)`. Bounds-checked shader compilation belongs to the shader plan. |
| Limits | Dispatch sizes, offsets and alignments are checked against the device's limits: at compile time when they are known (E0312), at run time otherwise. |
| Hangs | Deadlines and launcher kill (§8.1). |
| **Mistakes the model misses** | Every CI test runs with the Khronos validation layer, **synchronization validation and GPU-assisted validation** enabled. Any message fails the test. The layers need files that phase A refuses, so CI runs everything twice: with the layers and without confinement, then exactly as shipped. |

**Stated in `SECURITY.md`:** the host's Vulkan calls are its trusted
base. The model above and the CI validation are how that trust is
earned, and a remaining host or driver bug is contained in the host
process.

## 10. The program side

### 10.1 Surface (spike scope)

```resid
@requires(gpu)
Int main() {
    with (Gpu g = gpu.open(GpuPick.Discrete)?) {     // scope joins all work
        GpuBuf out = g.buffer(1024 * 1024, Usage.Storage)?;
        Arena a0 = g.arena(1024 * 1024)?;
        Arena a1 = a0.put(0, input_bytes)?;           // moved: a0 is gone
        Ticket t = g.submit(a1, [                     // a1 moves to the GPU
            Cmd.Upload(0, out, 0, input_bytes.count()),
            Cmd.Dispatch(Kernel.Saxpy, 1024, 1, 1, [out]),
        ])?;
        Arena a2 = g.wait(t)?;                        // the arena comes back
        List(UInt(8)) r = g.readback(out, 0, 4096)?;
    }
    return 0;
}
```

- Arenas are **moved** handles. `put` consumes one and returns the next.
  `submit` consumes the arena its commands read from, and `wait` returns
  it. Using an arena after it has moved is refused at run time from P4
  (its generation differs), and at compile time from P5, once the checker
  follows handles that a call consumes.
- `GpuBuf` is a reference to GPU memory that the CPU never writes, so
  it may appear in several commands.
- The spike's shaders are fixed pipelines built into the host from
  SPIR-V the repository commits.

### 10.2 What the `gpu` grant covers

Stated in its `SECURITY.md` row, as `display`'s row states its
Xauthority exception:

- starting the pinned host through the launcher (no `process` or
  `filesystem` grant is needed or used);
- the driver's phase-A reads, confined by the Landlock ruleset in §8.2;
- GPU work on the devices the program opened.

`gpu(readonly)` covers `open` for enumeration, `info` and `limits`.
It still starts a host and runs phase A, and the row says so. There is
**no persistent shader cache** in this plan (no state that survives a
host). A later plan may add one, keyed per program and verified.

### 10.3 Errors and codes

- **E0310**: a `resid_gpu_*` builtin outside `lib/gpu.resid`.
- **E0311**: not used (a secret is a type error there).
- **E0312**: a command known after reduction to be invalid (out of
  range, over a device's minimum guaranteed limits).
- **E0313**: a foreign descriptor outside `lib/host/`.
- **E0314**: a program that holds a foreign call and whose entry is not in
  `lib/host/`, or a static-target build of one.
- **E0315**: a hosted build defining a name its runtime calls in the C
  library, or the allocator's. Other C names (`dup`, `floor`, both used by
  programs in the conformance suite) are the program's own: hidden, so
  nothing resolves to them.
- E0316-E0319 are reserved for the shader plan. (Revision 4 used E0295-E0300,
  which other checks have taken since.)
- E0313 and E0314 are checked by **resolved path against the install
  root**, as E0260 is, so a user file in a directory named `lib/host/`
  does not pass.
- `GpuError`: `Unsupported`, `HostMismatch`, `HostUnavailable`,
  `HostFailed(stage)`, `DeviceLost`, `OutOfMemory`, `InvalidHandle`,
  `OutOfRange`, `Timeout`, each with the verb's name.

## 11. Measurement and gates

`bench/gpu-host/` runs from one command. It runs each bench pinned to
cores (`taskset`) and free, idle and with the other cores busy, records the
CPU governor when it can be read, repeats each run and reports the variance.
**Every step across the boundary is timed on its own** (encode, publish,
wake, copy, decode, replay, completion), so the boundary's cost is read
directly and not as the difference of two totals.

| Bench | Workload |
|---|---|
| B1 | Empty submit + wait, 10,000 times: round-trip and wake-up latency |
| B2 | 64 commands per frame, 2 frames in flight, a 240 Hz paced loop, 10,000 frames |
| B3 | 1,000 / 2,500 / 5,000 commands per frame: the slope per command |
| B4 | 16 MiB arena upload per frame through `shm_put_bytes` |

**Baseline:** the same work with Vulkan called in-process, as a
benchmark opponent (`bench/gpu-host/baseline/`), the way the AWFY ports
are opponents in `bench/v2`. It is never part of the product.

**Gate G1, in two parts.** G1a runs on lavapipe in the cloud and checks only
what does not depend on the driver: encode, wake, copy and decode. Software
Vulkan draws on the same cores, so whole-frame numbers there mean little.
G1b is the same benches on the ThinkPad, against its own driver, **before
P5**, run by the owner from one command.
- B2: the boundary's steps, summed for each frame, median **< 100 µs**, p99
  **< 250 µs** (G1a and G1b).
- B2 pacing (G1b): each frame is paired with the baseline's in alternating
  runs, and the p99 of the paired difference is **< 0.5 ms**.
- B1: wake-up latency p99 **< 50 µs**.
- B3: slope **< 1 µs per command**.
- B4: both copies together (program to arena, arena to staging) within
  **2.2 times** the baseline's single copy, and each alone **>= 80%** of its
  speed.

**Gate G2: needs a real GPU (deferred, §12).** Submit-to-GPU-start
latency p99 from GPU timestamps, and B4 against device-local memory.

**Decision points.** Passing G1a and G1b is the go to build P5 onward. The
final go/no-go needs G2 **and** two plans this one does not hold, both
written before P5: **presentation** (showing a frame across processes, the
other cost that matters at 240 Hz; `PLAN-gpu-present.md`) and **shaders**
(Resid functions to SPIR-V, `phenom` design §14.2; `PLAN-gpu-shaders.md`).
Both were written on 2026-12-23. The owner decided to wait for G1b before P5.

If G1 fails, profile first: the encoder and decoder (Resid's CPU speed,
`PLAN-awfy-lead.md`), copies, or wake-ups (a short spin before the
futex). The design changes only if those cannot close the gap.

**G1a, run (2026-12-23; `docs/gpu-host-gate.md`).** `bench/gpu-host/run.sh`,
lavapipe in the cloud, four CPUs of a virtual machine, against each limit
over the four setups:

| | measured | limit | |
|---|---|---|---|
| B1 wake-up p99 | 33-40 us | 50 us | kept |
| B2 median | 108-183 us, 64 us of it work | 100 us | missed; a C futex alone takes 74-119 us |
| B2 p99 | 284-333 us | 250 us | missed; a C futex alone takes 218-224 us |
| B3 | 0.36-0.41 us | 1 us | kept |
| B4 both copies | 2.25-3.05 | 2.2 | missed; two C processes: 2.19-2.92 |
| B4 slower copy | 64-87% | 80% | missed in two setups of four |

Profiling came first, as above, and found two costs of the host's own, both
fixed (calls with no buffers, uploads with no list between). What differs
from the text above: the baseline is one file, `bench/gpu-host/baseline.c`;
the bench has its own host, as the real one runs no commands yet; B4's
second copy is `mapping_upload`. A spin before the futex was not tried: it
cannot span the 4 ms between frames.

## 12. Phases

| Phase | Work | Done when | Where |
|---|---|---|---|
| **S1 Shared memory** | §4: `load_acq`, `store_rel`, `xchg_seq`, `copy_shared`; `runtime/rt/shm.resid` with counted mappings, the budget, bytes and packed words; the sleep protocol; the display writers moved over; `fam_gpu` and the poll filter. | Hostile-writer, wake-stress, misalignment and family tests green, and the source check. Static fixed point after reseed. ARM: IR only, until hardware. | Cloud |
| **H1 Hosted target** | §5, including hidden visibility, the version script and E0315. | Conformance suite green on the hosted target; static fixed point unchanged. | Cloud |
| **H2 Foreign descriptors** | `resid-vkgen`, typed stubs, the models in §6, E0313, E0314. Tested against a test-only shared object, then lavapipe. | Create an instance and device on lavapipe from Resid. Fault tests refuse cleanly. | Cloud |
| **P3 Launcher and host** | §8.1, §8.2, the census on lavapipe (`tools/gpu/census/lavapipe.txt`), and phase B from it. | Host starts, initializes and locks down on lavapipe. A forbidden call in a self-test mode is refused or kills the host as specified. Stuck-host kill works. | Cloud |
| **P4 Wire** | `resid-gpugen`, the rings, sealing checks, completion validation, fuzzing, the `gpu` family, E0310, E0311. | Round-trip and fuzz green. Every forged-completion mode gives `DeviceLost`. | Cloud |
| **P5 Commands** | §9's state model and §10, E0312. | Saxpy and an offscreen triangle match the expected bytes on lavapipe, with sync and GPU-assisted validation clean. | Cloud |
| **P6 Gate G1** | Before P5: §11's G1a on lavapipe and G1b on the ThinkPad; report in `docs/`. | Both recorded in this file's status. | Cloud, then the owner's ThinkPad |
| **P7 Real GPUs** | The census on radv and NVIDIA (`census/radv.txt`, `census/nvidia.txt`), phase-B adjustments, gate G2. | G2 recorded. | **Deferred** until real GPUs are available |

Each phase adds its `SECURITY.md` rows and tests before the next starts.
Spec §50 (GPU access) and §51 (shared memory, the hosted target and
foreign descriptors) are drafted in S1 and H1 and finished in P6.

## 13. Spec and `SECURITY.md` changes

- §20: the families `gpu` (modes: none, `readonly`) and `foreign`
  (mode-less, host only).
- §38: unchanged in meaning. The `with` scope keeps GPU work structured
  (§10.1).
- §47.4 and the `SECURITY.md` native row ("native code runs only in a
  re-executed `/proc/self/exe` with no vDSO or TSC") are amended to:
  *native code runs only in a confined host: the per-call native host
  (unchanged), or the GPU host, whose own rows state its confinement*.
- New rows: shared-memory access (§4), runtime-owned descriptors (§3),
  the launcher and host pinning (§8.1), confinement (§8.2), the `gpu`
  grant (§10.2), and the host's trusted base (§9).
- §50 and §51 as in §12.

## 14. Decisions and open questions

Decided (2026-11-23):
- **D1:** the host is Resid on the hosted target. No C or Rust of ours.
- **D2:** `SECURITY.md` states the host and driver as a contained
  trusted base, in the words of §9 and §10.2.
- **D3:** executable memory only for a software (CPU) device.
  Elsewhere it is `EPERM`.
- **D4:** one host per device a program opens, never shared.
- **D6:** development entirely in cloud containers; lavapipe until real
  GPUs are arranged (§2).
- **D9 (2026-12-22):** an all-Resid GPU driver is planned for later, as
  `PLAN-hardware-access.md` §4 describes it (software, then virtio-gpu,
  then one native family through the kernel's DRM interface). That plan
  rejected a confined host of a vendor's driver except as a fallback; the
  owner has since put the host first. So that the change is not a
  rewrite, the program side (§7, §10) must not show Vulkan: the wire's
  commands are Phenom's own, and a Resid driver replaces the host behind
  them.
- **D7 (widened 2026-12-23):** foreign descriptors for the GPU host, and on
  Android for one shell process with its own short list (window, touch,
  sound; §8A.2). Nowhere else, and never in the game's process.

Open:
- **Q5, the census on real drivers.** A post-initialization need that
  cannot be confined is decided per case: move it into phase A, allow it
  narrowly, or refuse that driver version.
- **Q7, Hafen.** What Hafen gives a program to reach a GPU with is not
  known here. If it has no vendor Vulkan driver, this host cannot run
  there and Hafen waits for D9 or draws in software.

Decided later the same day:
- **D8, the benchmark baseline:** a non-Resid benchmark opponent under
  `bench/gpu-host/baseline/`, reviewed like the AWFY ports, never part of
  the product.

**Resumed 2026-12-22** (paused 2026-11-23 until Resid was ready). Next:
phase S1.

## 15. Review of revision 2 and how revision 3 answers it

| # | Severity | Finding | Answer |
|---|---|---|---|
| 1 | Blocker | Plain loads and memmove on shared memory are UB under races and allow double fetches | §4: atomic and unordered-atomic operations only, enforced by mapping kind |
| 2 | Blocker | Landlock covers only the calling thread; seccomp lacked `TSYNC` | §8.2: Landlock before any driver thread exists; seccomp with `TSYNC`; fail closed |
| 3 | Blocker | "No UB" overclaimed for the host; descriptor checks cover little valid usage | Goal restated; §9 state model, VU IDs per command, sync and GPU-assisted validation in CI |
| 4 | Major | `display` code could drive the GPU socket | `fd_owner` registry; display and unix verbs refuse runtime-owned descriptors |
| 5 | Major | `hs_peer` TLS slot, thread-bound `PDEATHSIG`, confinement's fork | §8.1: per-device records, a pre-`main` launcher, identity by socketpair, pidfd lifetime |
| 6 | Major | Program mapped host-made memory (SIGBUS, FUSE hangs) | §7: the program creates and seals every mapping; the host checks seals and size |
| 7 | Major | Census-built seccomp would kill real hosts; `clone3`; fds created later; lazy `PROT_EXEC` | §8.2: tiered policy (allow / ENOSYS / EPERM / kill), `ioctl` on any fd, pipelines created in phase A |
| 8 | Major | Generic engine unbuildable; `len` expressions, unions, blobs, `VK_INCOMPLETE`, pools | §6: typed compiler-emitted stubs; each feature modelled, or the command refused |
| 9 | Major | Hazard table incomplete | §9: layouts, one queue, readback sequence, timeline semaphores, limits, use counting, arenas across device loss |
| 10 | Major | Gate unsound (B4 copy path, CPU time only, present excluded) | §4 bulk copy; §11 wall-clock pacing, wake-ups, B3 slope, pinned cores; final go/no-go includes present |
| 11 | Major | Symbols exported under the hosted link interpose on the C library | §5: hidden visibility, version script, E0300, the C library's mem* used |
| 12 | Minor | File can change between hash and exec; driver identity unrecorded | §8.1: hash into a write-sealed memfd and exec that; §3: driver identity reported |
| 13 | Minor | Ambient authority in `open` (`RESID_HOME`, cache, phase A) | §8.1: no environment read; §10.2: the grant's coverage stated; no persistent cache |
| 14 | Minor | Loader version; cwd and `HOME`/`XDG` | §8.2: loader >= 1.3.234 checked; cwd `/`; fixed environment |
| 15 | Minor | Spec and `SECURITY.md` gaps; example misused a moved arena | §13; §10.1 example corrected with moved arenas and a `with` scope |
| 16 | Minor | E0298/E0299 path look-alikes | §10.3: resolved against the install root, with a look-alike test |

## 16. Review of revision 4, and how revision 5 answers it

An independent adversarial review, plus the author's own reading. The owner
accepted every answer on 2026-12-23, and the text above holds them.
"Checked" means confirmed in source or by experiment; the rest is reasoning.

| # | Severity | Finding | Answer |
|---|---|---|---|
| F1 | Blocker, checked | §4: LLVM 22 turns `copy_shared`'s intrinsic into a call of `__llvm_memcpy_element_unordered_atomic_8`, which no library in our binaries has. A loop of atomic loads links but is not vectorized: up to twice as slow as `memcpy`, five times when misaligned | An assembly copy the compiler emits (`rep movsb` or SSE; `ldp`/`stp`), which LLVM can neither split nor read twice. As fast as `memcpy` in the experiment. State that a racing writer gives any mix of old and new bytes |
| F2 | Blocker, checked | §7-§9: the GPU cannot import our shared memory on AMD. libdrm asks for anonymous memory only and the kernel refuses a memfd (`EPERM`). Software Vulkan has no such check, so every phase to G1 would pass and the ThinkPad would then fail | The host copies from the arena to its own staging buffer; G1 counts that copy. `/dev/udmabuf` avoids it but usually needs the `kvm` group: an optimization later, never a requirement |
| F3 | Blocker, checked | §8.1 against §7: a confined program must not need `memfd_create`, yet it creates every arena with it; the confinement list refuses the call | The launcher creates and seals arenas; the program checks seals and size before mapping |
| F4 | Major | S1: acquire and release alone lose wake-ups (each side can miss the other's last write), which would show as a false `DeviceLost` | A sequentially consistent exchange in S1, the sleep/wake protocol written down, and a stress test |
| F5 | Major, checked | S1: the `fd_owner` registry duplicates `rt_fd_fam` (0.17), which marks sockets by family, and a list of what to refuse fails open | A GPU family in the existing table; descriptors never returned as `Int`; the poll builtins filter by family |
| F6 | Major, checked | S1: nothing enforces "shared memory only through these operations"; the display writers already use plain copies on shared mappings | Addresses stay inside one runtime file that hands out handles, a source check on it, and the display writers converted in S1 |
| F7 | Major, checked | **In the released runtime:** `shm_unlock`, `fdq_unlock` and `orphan_unlock` release a lock with a plain store. ARM may let writes made under the lock land after it. `fx_unlock`'s contended path has the same store. Not reproduced: no ARM machine here | Release stores in all four, as a fix of its own. Arenas are copied outside any lock |
| F8 | Major | S1: no rule for misaligned atomics (ARM can fault), nor whether shared mappings count against the memory budget | Abort on a misaligned address; charge the mappings |
| F9 | Major, checked | §8.1: a process forked before `main` was tried for devices and removed (`PLAN-device-access.md`): its `/proc` was readable and a tracer could forge replies. `hs_auth` expects the parent to be the program, not a launcher | Non-dumpable first, Yama in secret mode, a three-party handshake; ordered after the device and native host hooks |
| F10 | Major | §8.2: "`ioctl` on any descriptor" includes an inherited terminal (`TIOCSTI` types into the user's shell) and, on Android, binder. `/dev/dri/*` includes the mode-setting node | `/dev/null` on 0-2, `close_range`, only DRM, sync-file and dma-buf requests, only `renderD*` |
| F11 | Major, checked | §8.2: phase B kills on `open*` and `memfd_create`, which lavapipe and C libraries call lazily, against the plan's own rule for unseen paths; `ftruncate` refused gives lavapipe a `SIGBUS` | Allow `ftruncate`; `EPERM` for the others (Landlock already refuses the paths) |
| F12 | Major, checked | §3, §10.1: using an arena after `submit` is not refused by an existing rule. The checker tracks handles moved into spawns, and only `File` | Consuming calls become compiler work in P4; until then a generation check at run time |
| F13 | Major, checked | §3, §10.1: a `with` block releases nothing when an abort is caught in a spawn, so a host and its work would outlive the scope | A list of open devices per job, closed when the job ends or unwinds, as spawned jobs have |
| F14 | Major | §11: G1 is unsound. Software Vulkan draws on the same cores it measures, a difference of two p99s is not a p99, and pinned cores hide a laptop's idle and frequency behaviour | Time each boundary step; paired per-frame differences; pinned and free runs; an early run on the ThinkPad before P5 |
| F15 | Major, checked | §8A: Landlock is off in Android's common kernel config before 6.12, and an app cannot execute a memfd | As §8A.1; A0 on the phone decides. Until then no claim of file confinement on Android |
| F16 | Major | §8A.2, D7: a window, touch and audio on Android need foreign calls that are not Vulkan. D7 forbids them, so no Android game is possible under it | A shell process with its own short descriptor list (D7, §8A.2) |
| F17 | Major, checked | §4 "Bulk copies" covers byte lists only. Phenom's columns are `List(Float(32))` and `List(Int(32))` | `shm_put_words` for the packed lists of `PLAN-packed-words.md`: one copy, no conversion |
| F18 | Major | No phase shows a frame or compiles a shader, and phase A makes every pipeline before lockdown. A game makes pipelines while it runs | A presentation plan and a shader plan before the final go; prove on each driver that a pipeline can be made after phase B |
| F19 | Minor, checked | §10.3: E0295-E0299, E0301 and E0302 are taken by other checks since | New numbers |
| F20 | Minor | `vm.memfd_noexec=1` needs `MFD_EXEC`; a failed `TSYNC` returns a positive number; the runtime now has a `SIGSEGV` handler the hosted target must keep; validation layers need files phase A refuses, so CI runs twice (layers unconfined, then confined without them) | As stated |

Found sound: racing plain loads really are the problem §4 says; sealing
stops truncation, also through `/proc/self/fd`; the program maps only
memory it checked; decoding private copies; Landlock before the driver's
threads, then `TSYNC`.

Not verified by anyone: real AMD, Mali or NVIDIA hardware.
