# Resid v0.17.1

From v0.17.0. Fixes values that changed when they should not, one of them a memory-safety bug, and constraint types that were not checked. It also brings what was merged since: work shared between threads, channels, packed 32-bit lists, the GPU host's first parts and the Hafen target.

**Update if you use v0.5.0 to v0.17.0.** The first item below is a use of dead stack memory in ordinary code.

## Security and correctness

- **A record could be returned from a dead stack frame** (v0.5.0 to v0.17.0; memory unsafe). A record that is only read lives in its function's frame. Ownership could rebuild such a record in place and return it, so the caller read a frame that was gone: `Pt q = bump(Pt { .x = k, .y = k + 1 }, k); return bump(q, k + 1);`. It is made on the heap now.
- **A rebuilt record could keep an old value** (v0.5.0 to v0.17.0; wrong values). `Pen { .x = p.sx, .sx = p.sx }`, which gives one field another field's value, could leave `.x` as it was.
- **A constraint type was not checked everywhere.** With `type Tier = Int where value >= 1 && value <= 7`, a function returning `Tier` could return 9, and so could a `Tier` bound inside the value of an `if` or a `match`. Every place that makes a Tier checks it now.
- **An immutable list could change** (v0.15.0 to v0.17.0; wrong values) when a call's result took a second name and was then updated through one of them.
- **An immutable record could change** (v0.5.0 to v0.17.0; wrong values) when a value holding it twice was passed on without a name.
- **A spawn could read the next step's record** (wrong values) when the spawn named only a field of it (`x.xs`). Seen after v0.17.0 only; the test for it passes on every release.
- **Locks and job results on ARM** (v0.17.0). Seven runtime locks were released, and a job's end was read, without the ordering AArch64 needs. Found by reading; never seen to fail, and not run on ARM hardware. x86-64 is not affected.
- **`{{` in one f-string and `}}` in a later one** compiled and printed the code between them.

## Language

- **A plain value is accepted wherever a constraint type is wanted**, and the rule is checked there: arguments, returned values, record fields, list items, payloads, `push`, `insert`, `with`. A value the compiler knows is refused with E0301; any other is checked at run time, and the program aborts if the rule does not hold.
- **A `Tier` works as an `Int` everywhere**, and so does a `List(Tier)` as a `List(Int)`. The reverse, a whole `List(Int)` as a `List(Tier)`, is refused: build it item by item.
- **A plain alias is the type it names** in every call (`type Id = Int`).
- A generic function can be a behavior at one concrete type (`Show(Box(Int)) = shown`), and an instance may need itself.
- The name of a function without type parameters is a value.
- A record field may have the name of a private function of its module.

## New

- **`lib/par.resid`: several threads on one list.** `par_rows` runs a function over pieces of a list of numbers, or of a record of such lists, and writes them back in place. The answer does not depend on the number of threads.
- **`lib/chan.resid`: channels between spawn regions**, one sender and one receiver, under the new capability `channel`.
- **Lists handed to spawn regions without a copy**, lent to them, and handed back.
- **`List(Int(32))` and `List(Float(32))` take 4 bytes an element**, the layout a GPU buffer has.
- **`--target x86_64-hafen` and `lib/hafen.resid`**: programs and drivers for the Hafen microkernel.
- **`--target x86_64-linux-hosted`, `lib/gpu.resid` and the GPU host.** A program can open a device, share memory with the host and submit commands. The host checks commands but does not run them yet, so nothing is drawn.

## Speed

- A list its function owns gets shorter in place (`xs = xs[..n]`).
- Functions of a module imported with `@requires()` pay for a capability check only when something in them could ask for one.
- Loops over a record's columns run without a check at each item.

## Known limits

- A constraint type's check costs a comparison at each place that makes one.
- `par_rows` is slower than a plain loop when the work for each row is light.

## Tests

Run on a Linux x86-64 container with the release compiler, which was built from a reseed to a byte-identical fixed point:

- All pass: runtime 143, crypto 21,930, ct 108 (constant time under valgrind), tls 266, attest 95, provenance 70, reduce 29, http 6, labels 15, lsp 20, foreign 30, regex 2,000 cases, ml 1,949, gpu 72, hafen 60, par 47, chan 20, ledger 27, and every complete example in the documentation.
- The ownership fuzz compares each random program's default build with one without ownership and reuse: 1,200 programs plain, 800 with threads, 400 without, and 1,000 over records, lent lists and `par_rows`. No difference.
- With failures, the same ones as before this work: conformance 1,066 pass and 9 fail, device 62 and 20 (7 skipped), own 32 and 1, graph 1,512 and 1, pkg 130 and 1, devgen 17 and 1. The container has no Yama `ptrace_scope`, which device hosts need, and no IPv6 loopback, and its system headers differ from the pinned ones.
- **Not run**: real ARM hardware (qemu only), SPDM against spdm-emu, and a kernel with Yama.

## Bootstrap

`build/boot/seed.ll`, the four runtime files and `stage2.bin` are reseeded; `./boot.sh` reaches its fixed point.

# Resid v0.17.0

From v0.16.0. Constant-time modular arithmetic for secret big integers, constant-time Paillier built on it, and a compiler fix that keeps wide multiplications from swamping code generation.

## What's new

- **`lib/ctmont.resid`: constant-time modular arithmetic.** It works on `Secret(UInt(1024))`, `Secret(UInt(2048))` and `Secret(UInt(4096))` words, written once over the `CtmWord(W, D, P, L)` behavior.
  - Montgomery contexts for secret or public odd moduli.
  - Montgomery multiplication: one wide product at 1024 and 2048 bits; at 4096 bits, CIOS over two 2048-bit limbs.
  - Exponentiation for secret exponents with a fixed window (4 bits up to 512-bit exponents, 5 beyond). The table is read with a full masked scan, and the exponent is always read over its declared width.
  - A window for public exponents.
  - Add, subtract, reduce, double-width reduce, and inverse mod 2^k.

  Nothing in it branches on a secret or indexes memory by one.
- **`lib/cggmp_secret_paillier.resid`: constant-time Paillier, rewritten over ctmont, for 2048-bit N.**
  - Encryption under any key.
  - Encryption and decryption under one's own key by CRT mod p² and q².
  - λ decryption, kept for comparison.
  - Homomorphic sum and scaling.

  It never declassifies.
- **Speed.** Figures are per call on the development laptop; `bench/ctmont/` has both programs and the full tables.

  | Operation | v0.16.0 | v0.17.0 |
  |---|---:|---:|
  | Modexp 4096 / 2048, variable time (`bignum`) | 26.9 ms | — |
  | Modexp 4096 / 2048, constant time (old masked ladder) | 59.5 ms | — |
  | Modexp 4096 / 2048, constant time (`ctmont`) | — | 20.9 ms |
  | Paillier decryption, variable time | 27.0 ms | — |
  | Paillier decryption, constant time (CRT) | — | 5.2 ms |
  | Paillier encryption under own key, constant time (CRT) | — | 9.5 ms |
- **`SECRET-AUDIT.md`** lists every secret operation in the CGGMP code: whether its base, exponent and modulus are secret or public, and which constant-time function carries it. It also lists the oracle's variable-time hazards and how each is to be removed. The CGGMP protocol itself still runs on the public, variable-time oracle; moving it onto these functions comes next.

## Compiler

- **Wide multiplications stay out of line.** A function containing an integer multiply of 2048 bits or more is now compiled `noinline`.
  - Why: LLVM's inliner counted such a multiply as one instruction, but code generation expands it into thousands. Inlined copies took one test file to over 500 s and 5 GB in the link; it now builds in 5 s.
  - The driver's small-function inlining leaves these functions alone.
  - No syntax changes: `@noinline` stays internal to the runtime.
  - As a side effect, `bignum.resid`'s exponentiation is about 20% faster at 1024 and 2048 bits.

## Tests

- `tests/crypto` adds `ctmont_test` and `cggmp_secret_paillier_test`. Both compare against Python's `int`/`pow` at every width and on real 2048-bit keys.
- `tests/ct` adds `ctmontprobe.resid`, which reaches every new secret function under memcheck: 108 cases pass, with no new waivers.
- The conformance suite adds `wide_mul_noinline`.
- All release suites pass on the desktop: conformance 1021, crypto 21 930, ct 108, graph 1441, runtime 132, tls 276, attest 95, ml 1949, pkg 132, device 86 (3 hardware cases skipped), provenance 79, and the rest. spdm is skipped without its emulator. Symbolon's agent and Pylon's pylond compile and sign with this compiler.

## Bootstrap

`build/boot/seed.ll` and `stage2.bin` are reseeded; `./boot.sh` reaches its fixed point.

# Resid v0.16.0

From v0.15.1. Three sets of fixes: aliases (RB-46), Files and spawn regions, and spawns in loops and under a memory budget (`RESID_MEM_LIMIT`, spec §19), which also fixes v0.15.0's spawn regression.

## Security

- **Aliases are the types they name** (RB-46). A call returning an alias of a scalar (`type Pin = Int`, or of Float, Bool, UInt(8), Int(256)) was compiled returning a pointer while its function returned the scalar, so a format hole, list slot or `to_string` read the integer as an address: an out-of-bounds read of the heap, present from v0.1.0 to v0.15.1. Every alias, of any type, is now compiled as the type it names.
- **An alias of a secret or a File is the secret or the File** (RB-46). `type SK = Secret(Int)` could be shown, compared, hashed, used as a Map key or Set element, or returned from a spawn region, and `type Fh = File` escaped the File rules, because the checker recognized both by their type text. Aliases are resolved before checking.
- **A File a spawn captures moves into its job** (spec §19). When the spawn starts, every File it captures, directly or inside any value, becomes the job's, whatever name or copy the spawning code reached it through; the spawning code's copies stop with "this File was moved into a spawn region" if used. A refused start keeps its Files moved: they are not handed to the next spawn.
- **Spawn results and Files.** A spawn region's result may not reach a File at any depth, nor return a closure that may capture one.
- **`close` is a write.** Code under `filesystem(readonly)` cannot close a File, since closing ends it for every copy. A `with` under a read-only grant may bind only a File it opens itself.
- **Failed reads are reported, not hidden.** A read that fails no longer looks like the end of the file and no longer closes the File: `filesystem.read_failed(f)` says whether a read through any copy failed. Whole-file reads (`read_all`, `read_bytes`, `read_range`, `sha256(path)`) fail whole instead of returning, or hashing, the part read before an I/O error; a regular file that ends before its size fails too.
- **A running spawn's captures are never rewritten under it.** A record a spawn captured could be rebuilt in place by the code that started it (the next step of a loop, or the caller) while the job still read it, so the job saw another step's or request's values: from v0.5.0 to v0.15.1. A value a spawn may read is now never written in place until it is joined.

## Language changes

- **E0266**: no alias, and no type holding one (`List(Pin)`), takes a behavior instance (`Eq`, `Ord`, `Hash`, `Show`, `Serialize`, or a program's own). Declare a record (`type Card = { Raw inner; }`) to give a type its own. A type declared twice is refused (E0001).
- **E0255**: a constraint type holding a secret or a File is refused.
- **`filesystem.read_failed(File)`**: new.
- A spawn region may not capture a File inside a list, map, Option, Result or sum (keep it in a record, a variable or a plain list).

## Fixes

- **Spawns in loops** (v0.15.0's regression). A self-recursive function or loop that starts a spawn and does not read it at once no longer joins it at each step: its jobs run on, as before v0.15.0.
- **Scoped calls.** A call returning a scalar frees what it allocated when it returns (three Argon2 stretches in one expression held 3.6 GB, now 1 GB), and each `residc test` test runs in a scope of its own.
- **Wide integers.** Maps and sets keyed by integers wider than 64 bits store and look up the whole key; closures capture integers of every width.
- **Memory budget.** A tail-loop region's allocations of more than 64 KB stop at the budget less its parent's reserve (an eighth, 4 MB at least) on every try. Before, a first try could go into half of the reserve, which only allocations of 64 KB or less may use, while one that had to wait stopped at the reserve.
- **Memory budget.** The jobs a tail-loop job starts, and the jobs those start, are held to the same limit as the tail-loop job: they leave the program's last eighth of the budget to the loop that started them, and wait for room as the tail-loop job does. Before, they could take that eighth, and the loop waited until they let it go.
- **Memory budget.** A thread waiting for a job while it keeps cached memory sleeps until the job ends or something waits for memory. Before, it woke every 10 ms: 300 such threads used 7.3 s of system time in 5 s.
- **Memory budget.** Starting a job from inside a tail-loop job, or from any job it started, waits for room as that job's other allocations do. Before, such a start failed at once whenever it needed a new page past the limit: under load, about one child in twelve came back as `Err(RegionError)` though room came back moments later.
- **Memory budget.** Before memory is refused without waiting (a start refused because room is short, an allocation in a job that may not wait), threads waiting for a job are asked to give back the free memory they keep, and the memory is tried again: a wait of at most 10 ms for those threads, never for room or a job, and only when what they keep could make up what is missing (otherwise the refusal comes at once). Before, a loop job's starts could be refused, and a job could fail, while that memory sat unused in a waiting thread.
- **Memory budget.** An allocation that is refused no longer counts against the budget while it is being refused. Before, a refused 100 MB allocation made the budget look 100 MB fuller for a moment, and jobs that could not wait failed with it: under a 64 MB budget, all 8 fork-join jobs failed while another job's 100 MB allocations were refused.

## Known limits

- **Memory budget: refused starts.** A program starting very many jobs near its budget may see some starts refused while the machine is busy (`Err(RegionError)` with a note); jobs that start do not fail from it. A refused start may first wait up to 10 ms for threads waiting for a job to give back the free memory they keep, never for room or a job.
- **Memory budget: cache churn.** When another thread's allocations keep being refused, each refused allocation asks threads waiting for a job to give back their cached memory. Under a stream of refusals that never fit (a 100 MB request against a 64 MB budget, back to back), fork-join jobs that join often keep refilling from the system: about half their throughput, and several times the system time, in that test. Real programs rarely refuse that often.
- **Memory budget: older waiters behind a repeated refusal.** When nothing can give memory back, the newest waiting loop job gives up at once and the older ones keep waiting. If that newest one is a loop job's start that is refused and the job then starts another, the jobs already running that wait for memory are never the newest: each waits its full 10 s and fails. Seen with a loop job starting thousands of jobs in a deep recursion under a tight budget (about 25 s, where the loop job used to fail in under 2 s).
- **Copying captures.** A loop job that captures large values copies them into a region of its own. With no budget, a program doing this in a hot loop (the `cost3` benchmark) runs about twice as long as on v0.15.0.
- **File boxes.** A File's 48-byte box stays allocated until the program exits (descriptors are freed on close).

## Bootstrap

`build/boot/seed.ll` and `stage2.bin` are reseeded; `./boot.sh` reaches its fixed point.


# Resid v0.15.1

From v0.15.0. A security hotfix for RESID-2026-004: a secret held inside a list, option, map, record, sum or alias could be shown, used as a key or carried out of a spawn region. The disclosure is present from v0.3.0 to v0.15.0. There are no other changes.

## Security

- **Secrets in containers and records** (RESID-2026-004). The checker knew a secret by the text of its type, so a secret one level down was not seen.
  - A Set element or Map key holding a secret was allowed. A `Set` of records holding one secret byte each, asked for membership, recovered the bytes one at a time without `declassify` (from v0.3.0).
  - `f"{xs}"` and `serialize` printed the secret fields of a `List(Login)`, an `Option(Login)` or a `Map(Str, Login)`.
  - A spawn region could return a record or option holding a secret or a File, or a closure that captured one.
  - A record's own `Show` that named a generic function (`Show(Login) = show_ser`, with `show_ser` serializing its argument) was checked only at the build, so `--profile check` said ok.
  - A program whose only secrets came from `ct_nonzero` or `ct_select` skipped the checks.

  Whether a type holds a secret is now decided by its structure: every container, record field, sum payload, alias and generic argument is followed, and the error names the path (`List(Login) -> Login.pass: Secret(Str)`).

## Programs that may now be refused

These programs compiled on v0.15.0 and are refused on v0.15.1. Each refusal is a place where a secret could be read.

- **E0253**: a `Map` key or `Set` element that holds a secret at any depth, written or inferred (`Set(Login)`, `Map(List(Secret(UInt(8))), Int)`). Key by a public value and keep the secret in the value: `Map(Str, Login)` is fine.
- **E0256**: showing or serializing a value that holds a secret at any depth, and the `expect` matchers on one. A record with its own `Show` is still shown by it, inside a `List`, `Option` or `Map` too.
- **E0257**: `Show`, `Serialize`, `Hash`, `Eq` or `Ord` asked of a type that holds a secret. A declared instance that names a generic function is now checked where it is declared.
- **E0255**: a spawn region's result that holds a secret at any depth.
- **Spawn closures.** A closure's captures are not in its type. When a region's result can hold a closure, no lambda it may return (in its body, or in a function it calls or names, transitively) may capture a variable whose type reaches a secret (E0255) or a File, or is a type parameter. A closure made outside the region and returned from it, or a call of a behavior verb, is refused, because its captures cannot be known. Make the closure after the join, from the values the region returns.
- A spawn region's result may not hold a File at any depth (before, only a bare `File` was refused).
- A secret made by a builtin the checker does not know stops the compile instead of turning the checks off.

## Known issue

v0.15.0's spawn regression is still present: in a self-recursive function or a loop whose body starts a spawn and never reads it, the spawn is joined at each step, so the steps no longer overlap. It is not a security issue and is fixed in the next release.

## Bootstrap

`build/boot/seed.ll` and `stage2.bin` are reseeded; `./boot.sh` reaches its fixed point.

# Resid v0.15.0

Changes since v0.14.0. Programs drive PCI devices through typed register blocks, sessions, DMA and drivers that run in the device host. There is a CPU ML runtime (Whisper, BERT embeddings and an HNSW index; the index's deletion rules are for Hythe), and there is post-quantum cryptography: a hybrid TLS key exchange, category 5 primitives for Hythe, and ML-DSA, ristretto255 and Merkle logs for the datastore work. Two red-team rounds and memory reports from BurrowDB and inkwarren drove the security fixes and most of the memory work. Symbolon asked for the public name lookup and the descriptors a child inherits, and Pylon for listening while confined.

## New

- **Packed word types and register blocks.** A record marked `@word(N)` (N of 8, 16, 32 or 64) fits in one word, with `t_word` / `t_from_word` written by the compiler. A field's type says who owns it: `DeviceOwned(T)`, `DriverOwned(T)` or `DeviceLatch(Bool)` (E0295-E0297). A record of words marked `@registers(size = N)` with `@at(offset)` per register is a register block with typed `Reg(T)` handles (E0298 for overlap, bounds or a bad handle).
- **Register access.**
  - `device.mmio` makes one load or store in a PCI function's sysfs resource or a file under /dev/shm. `device.mmio_pci` names the function by address and checks its vendor and device ids, `device.pci_list` lists functions (`lib/dev/pci.resid`), and `device.mmio_win` takes a block whose place is known only at run time (`lib/dev/virtio_pci.resid`).
  - A block that names its descriptors gets `t_read_r`, `t_write_r` and, for a `@clears_on_read` word, `t_take_r`. A read needs only `device(readonly)`.
- **Device sessions.** A session keeps one device host alive for a block's window (a host per access costs about 2 ms). It is opened only by the scope a block generates (`t_session`, `t_session_ro`), and `@device` puts several blocks in one session. Batches (`device_batch`) carry up to 256 operations in one message: a disk sector read takes 1.4 ms as one batch against 6.9 ms as 22 messages.
- **DMA and interrupts.** A session can reach its function through VFIO and give the device memory through the IOMMU (`device.dma_open`, `dma_read`, `dma_write`, `@device(dma = d)`). `dma_wait` sleeps for the device's MSI-X vector 0.
- **Drivers in the host.** `@device(dma = d, driver = f)` runs `Int f(TSession)` inside the session's host, after its filter. The driver holds no capability but its device (E0219). Its loads and stores are direct: 3.1 ns against 28 us as a message. `request = T, reply = U` give typed messages (`dev_ask`, `dev_next`, `dev_answer`, with `DevMalformed` for bytes that are no request).
- **ML runtime.**
  - `lib/fmath.resid`: exp, log, pow, trigonometric functions, tanh, erf, GELU, SiLU and others in pure Resid, with eight-lane forms.
  - `lib/tensor.resid`: dense CPU tensors with a blocked, threaded matrix product, softmax, layer norm, conv1d, and attention with a key/value cache. q8_0 weights stay packed through the matrix product (about 1.06 bytes a weight instead of 9). f16 and f32 tensors decode straight into blocks. `WMat` and `gguf_rows` share weight matrices and embedding rows between models.
  - `lib/gguf.resid`: a total GGUF v2/v3 reader that checks every offset and length.
  - `lib/whisper.resid`: Whisper speech recognition (log-mel front end, encoder, greedy decoder). With `tools/ml/whisper_to_gguf.py`, tiny.en, tiny and base.en transcribe whisper.cpp's JFK sample. `examples/whisper_transcribe.resid` transcribes a WAV file.
  - `lib/bert.resid` and `lib/bert_unicode.resid`: BERT sentence embeddings (such as all-MiniLM-L6-v2 and bge-small-en-v1.5). The WordPiece tokenizer matches Hugging Face's character for character. Texts can be embedded in batches and over threads, with identical results either way. `tools/ml/bert_to_gguf.py` converts a model.
  - `lib/hnsw.resid`: an HNSW index for semantic search over unit vectors. The same input always builds the same index. A deleted vector cannot be read back from the encoding, and a rebuild gives exactly the index built without it. The decoder accepts only the canonical encoding. A 100,000-vector build takes 1.1 ms an insert. `examples/semantic_search.resid` indexes a file's lines with a BERT model.
- **Post-quantum TLS.** The TLS 1.3 client and server negotiate `X25519MLKEM768` (0x11EC, draft-ietf-tls-ecdhe-mlkem), with x25519 as the fallback.
  - The client offers the hybrid, x25519 and secp256r1, with a share for each (`tls_client_cfg_groups`; `tlsclient_group` reports the group used).
  - The server prefers the hybrid. `tls_cfg_groups` sets its order, and a list holding only the hybrid serves post-quantum clients only.
  - HelloRetryRequest works in both directions, in the blocking handshake and the event loop. The server refuses malformed shares with illegal_parameter.
  - Interoperates with openssl 3.5 and later. SECURITY.md has rows for the client and the server.
- **Post-quantum primitives for Hythe.** ML-KEM-1024 alongside ML-KEM-768 in `lib/mlkem.resid` (the ML-KEM-768 API is unchanged), HMAC-SHA3-256 and HKDF-SHA3-256 (`lib/sha3kdf.resid`), and `lib/pqhybrid.resid`: an X-Wing KEM over ML-KEM-1024 and X25519, and a composite ML-DSA-87 + Ed25519 signature that is valid only when both halves verify.
- **Datastore cryptography.**
  - `lib/merkle.resid`: RFC 9162 Merkle transparency logs (inclusion and consistency proofs), C2SP signed-note checkpoints and witness cosignatures.
  - `lib/ristretto255g.resid`: ristretto255 (RFC 9496) and Pedersen commitments, with strict canonical decoding.
  - `lib/mldsa.resid`: ML-DSA (FIPS 204) at all three parameter sets, with hedged and deterministic signing on secret keys.
- **File modes and locks** (for BurrowDB). `filesystem.create(path, mode)`, `create_new(path, mode)`, `set_mode`, `try_lock` / `unlock` (flock), and `open_rw` (the File a database locks). `create(path, mode)` and `open_rw` refuse a symbolic link in any path component, a FIFO, a device, a hard link and another user's file. `lib/filelock.resid` wraps the lock as a `Result`. All of these are write verbs.
- **Public name lookup** (for Symbolon). `resid_tcp_resolve` and `lib/net.resid`'s `net_resolve`, `net_connect_addr` and `net_addr_is_public` (the RFC 6890 registries, with every IPv6 form that embeds an IPv4 address judged by that address) let a program check every address and dial the one it checked. The lookup now keeps every answer, up to 16 per family. A lookup and its connect share one 30 s budget.
- **`process.run_with_fds(cmd, fds)`** (for Symbolon): `process.run` where the listed TCP or `resid_unix_*` descriptors stay open in that one child.
- **`resid_sandbox_confine_listening`** (for Pylon): the same confinement as `resid_sandbox_confine`, but leaving TCP bind possible.
- **`secret_str_splice(s, at, del, ins)`** edits a `Secret(Str)` without the declassify grant, so a password field no longer needs `@requires(declassify)`.
- **Memory regions.**
  - Loop regions now also cover for and while loops, loops whose body spawns, loops that return a sum, and tail loops that carry a changing `Str`.
  - Loop generations: after the first compaction, a compaction moves only what is new.
  - Each spawned job runs in a region of its own, and its memory is given back at the join.
  - `RESID_MEM_LIMIT` charges every heap and region byte when it is handed out. A refusal inside a spawn becomes that spawn's `Err(RegionError)`.
- **Stack overflows are reported.** A thread that overruns its stack prints "resid: abort: stack overflow" and exits 121 instead of dying of SIGSEGV. `residc test` runs tests on main's stack, as a normal build does (RB-30).
- **Builtins:** `resid_bytes_find`, `resid_bytes_append_str` and `resid_str_from_bytes` (strings to bytes and back in one copy), and CRC-32C by the CPU's instruction (`resid_raw_crc32c`, used by `resid_crc32c` where SSE4.2 or the Arm CRC extension is present).
- **New diagnostics:** E0212 for a lambda or spawn capturing a running spawn region; E0222 for a declared type with any built-in type's name; E0299 for a redeclared `RegionError` or `SourceLoc`; E0302 for a function, map, set, builder or fixed-capacity list as a map key. `concat` and for-loop variables now check element types.
- **Faster.** Substring search (`str_index_of`, `str_contains`, `str_count`, `str_replace`, `str_split`, `resid_bytes_find`) is linear in the worst case (two-way search): RB-29's case went from 6 s to under 40 ms. The CBOR encoder writes packed bytes: `to_cbor` of 1 MB went from 253 MB and 0.32 s to 28 MB and 0.04 s.

## Security

- **Device access** (red team).
  - A `CtapHid` literal outside `lib/dev/` is E0260 (F1).
  - Session, DMA and driver handles can no longer be forged (DH-1), and sessions get random keys.
  - A driver message through the read entry is refused (DH-2), and a negative resource number is refused (DRV-1).
  - A dependency that acts on a session counts against its `devices` bound (F2).
  - An MMIO store outside VFIO needs a function that no other driver holds and that has bus mastering off (DH-3).
  - SECURITY.md has a "Hardware access" section (DH-4).
- **Network and TLS.**
  - IPv6 literals around `::` are read as written: `2001:db8::1` was read as `2001:db8:1::`.
  - A host is canonicalised before name constraints are checked.
  - A leaf with a keyUsage must allow digitalSignature.
  - A CRL's extensions decide whether it is used: a delta or partitioned CRL no longer counts as covering every certificate.
  - The HTTP server refuses a second Host and whitespace before a chunk size.
  - Caller data never writes a header line of its own (RB-6).
- **Supply chain.**
  - A dependency's name or root can no longer inject depmap lines (SC-1).
  - A bare import resolves through the depmap before a file beside the importer (SC-2).
  - `residc verify` reports the compiler hash as attestation, and records `-rt` files (SC-3).
  - A dependency's root stays inside its package (SC-4).
- **Capabilities and sandbox.**
  - A spawn runs under the sandbox frames that started it.
  - Display verbs reach only sockets the display made.
  - Every descriptor the runtime makes is close-on-exec.
  - Confining is a write of `process` (PK-3), and a confined program reaches no Unix socket, other process or terminal input (PK-4).
  - The run-time guard takes its write verbs from the compile-time list. Before this, `filesystem.remove`, `rename`, `sync` and `truncate`, and the debugger and pty builtins, passed under a read-only frame.
- **Memory safety in compiled code.**
  - Map keys are hashed and compared by their type, not as raw words. Records, sums, Options, Results, Decs and Bytes are now keys compared by value.
  - Movers are chosen by the type's shape, not by a prefix of its text. This affected containers of closures, closures whose result is a constructor, user types named like built-ins, and boxed Float keys.
  - A builder bound outside a while loop cannot be used in its condition (E0403).
  - Guards were added against rebuilding a record in place while something still holds it.
  - Name-matched rewrites stop when a pattern rebinds a name. A fused map-of-lists push could otherwise read and write arbitrary memory.
  - The checker recognises built-in types by their whole spelling (RB-44).
  - A fill that is not owned returns a frozen copy.
  - The CBOR encoder refuses bytes outside 0..255 and code points that are not scalar values.
  - `secret_str_splice` writes malformed characters as U+FFFD, so `.len()` reveals nothing about the secret's bytes.
- **CGGMP.**
  - A blind peer sends sigma only after the designated party's verdict: together with an abort's openings, it gave away the peer's key share.
  - mod, fac and prm proofs require a 2048-bit modulus.
  - Re-share announcements and dealers are checked.
  - Rejection sampling is masked to the modulus's bit length, and every random stream is sized so that running out is negligible (RB-13). `cg_unit` no longer falls back to the nonce 1, and a Paillier ciphertext that is 1 mod N is refused.
  - Peer values with a leading zero limb are refused, and the sender is blamed.
  - Proof responses are bounded before any exponentiation: a 1 MB field cost a verifier about 85 s.
- **Datastore crypto** (red-team rounds 1-4).
  - `pc_open` and `pc_open_vec` accept only canonical openings, take the expected count, and do not overflow on a huge count.
  - Notes are checked on the bytes they arrived as, through the byte entry points.
  - Key names and origins follow the signed-note rules. Keys are identified by name and ID, and witnesses are counted by name.
  - A cosignature covers the checkpoint's extension lines. This breaks compatibility with older cosignatures.
  - ML-DSA signing reveals one bit per rejected try. It refuses a message, context or mu that is not bytes. `md_hint_unpack` checks its input.

## Fixes

- **Memory budget.** A large allocation is refused before it is touched (RB-19: a 1 GB `str_replace` reached 977 MB under a 100 MB limit). Large blocks are charged by the pages they cover, and region pages and slabs as they fill. Workers give their caches back after each job, and a refused large object's page is freed with its region.
- **Spawns.** A depth-0 spawn's result moves to the heap, so the spawn's region is no longer leaked; before, spawns failed from about the 262,144th on. A spawn the budget refuses returns `Err`, and aborts leak nothing. Joins allocate nothing, and abort messages are cut at a character. A spawn's result page comes from the spawning thread's cache, so a spawn no longer costs an madvise.
- **Leaks in loops.**
  - `str_repeat` allocated from no region.
  - A helper that formats with an f-string, concatenates in brackets, uses a list's `with`, slices, or does Dec arithmetic is no longer taken for allocation-free.
  - A list literal in a for, while or spawn body no longer grows the stack each step (SIGSEGV within a few million steps).
- **Lists.**
  - An owned update thaws a frozen list after a copy's worth of path copies. Each list keeps its own thaw debt, and owned appends and grows charge it.
  - A list frozen every few updates stays persistent.
  - `xs.grow` shares its buffer's tip. An owned grow makes a transient, and grows reserve exactly what they need. A transient's full buffer grows where it lies.
  - Lists sharing a buffer move as one copy (RB-31).
  - Fewer needless freezes: a local a late read keeps (RB-35), anonymous chains, and lists in sum payloads (RB-37).
  - Boxes and closures in settling moves are forwarded by destination (a bus error).
- **Ownership and lowering.**
  - A record of scalars read from a parameter no longer makes the caller's record shared (13.8 GB in resid-gui's raster ops).
  - A record that reaches itself through nested lists moves every field.
- **Key analysis (E0270).** A summary that cycles between states is frozen at their meet. The rounds stop at 100 with a warning. BurrowDB's SQL evaluator went from running out at 3000 MB to settling at 250 MB (RB-18).
- **Checker.** A builtin method named like a user function no longer triggers E0219 in programs with generics.
- **Tests.**
  - `expect` matchers compare composite values by their typed text. Before, every composite `toEqual` passed. Matchers refuse secrets (E0255).
  - A test block right after a record type now runs.
- **Compiler.** The compiler no longer reads a file name its arena freed. `RESID_UNMAP_FREED=1` unmaps freed big blocks at once, so a read after free faults.

## Tests

- New `tests/ml`, built on committed vectors:
  - `opsprobe`: tensor and fmath against numpy and Python's math.
  - `ggufprobe`: valid and malformed GGUF files, a mutation fuzz and every truncation. The fuzz found an overflow in the tensor size computation, fixed.
  - `whisperprobe`: a random-weight Whisper against a float64 numpy one.
  - `bertprobe`: tokenizer ids against the tokenizers library, threads and batching to the bit, and a loader fuzz.
  - `hnswprobe`: recall, deletion, rebuild, round trip and decoder fuzz.
  - Real models are optional: `RESID_WHISPER_GGUF` / `RESID_WHISPER_WAV` and `RESID_BERT_MODELS`.
- New constant-time cases under valgrind: `tls-hybrid-secret`, `tls-hrr-secret`, `tls-client-draw`, `mlkem1024`, `sha3kdf`, `pqhybrid`, `r255-secret`, `mldsa-secret`, `mldsa-secret-entry`. `secretprobe` had answered "unknown case" for `mlkem1024`, `sha3kdf` and `pqhybrid`, so the valgrind comparison passed without running them (dd993551). They run now, and the pqhybrid case's output starts with its name, so the harness counts it as passed.
- `tests/tls`: `pqprobe` (every refusal), `pqsock` (loopback sockets), and interop against openssl `s_server` and `s_client`, skipped when openssl lacks the group.
- `tests/crypto`:
  - Vectors: Merkle logs from golang.org/x/mod, ristretto255 from libsodium plus RFC 9496's invalid encodings, ML-DSA from NIST ACVP and OpenSSL, ML-KEM-1024 against OpenSSL, and SHA3 HMAC/HKDF and the hybrids against Python references.
  - New fuzz kinds: `note`, `r255`, `mldsasig`, `mldsapk`, `mldsahint`.
  - Red-team cases for Merkle, ristretto255 and ML-DSA, and CGGMP cases for modulus size, draws, normal form, response bounds and the blind flow.
- `tests/device`: `virtio_vm.sh` (opt-in) boots QEMU and drives a virtio entropy device, disk and network device from Resid, including drivers running in their host. `tests/runtime` adds `device_mmio.c`, `device_pci.c` and `device_session.c`.
- `tests/runtime/mem` holds the memory fixes under `RESID_MEM_LIMIT`. Some also run under `RESID_UNMAP_FREED=1`, and `RESID_FAULT` injects budget refusals. `resolve_hosts` tests the name lookup against /etc/hosts and a fake DNS server in a namespace. `tests/runtime/overflow` covers stack overflows.
- New conformance areas: packed words and register blocks, map key kinds, loop region escapes, spawn result regions, list aliasing after grow and fill, `str_search` (6,600 random cases against a naive search), test-mode tail calls a million deep, file modes and locks, `net_resolve` and `net_addr_public`, `secret_str_splice`, and the capability guard (`lambda_caps_*`).
- `tests/pkg`, `tests/provenance` and `tests/http` gain the supply-chain and header-injection cases.
- Suites run on the release machine with the release compiler:
  - conformance 855, crypto 21,917 (58 vector files), ct 105 (constant time under valgrind, with the negative control caught), ml 1,949 (47 GGUF files; real models not given), provenance 79, reduce 29, tls 276;
  - the ct coverage gate reaches 450 of 545 secret library functions, and `tests/ct/uncovered.txt` lists 78 with a reason. It fails on 17 `lib/dev/` device-engine and session functions from the device work, which no case reaches and the list does not name; master fails on the same 17. The valgrind cases were run past the gate;
  - `tools/check_doc_comments.py` finds 11 undocumented declarations, the same 11 as master, and `tools/attest/verify_pins.py` finds the pins current.

# Resid v0.5.1

From v0.5.0. A security release: two red-team passes over every claim in
`SECURITY.md`, each finding fixed with a test, plus two runtime and
library fixes.

## Security

High:
- **TLS chain**: name constraints, pathLenConstraint, unknown critical
  extensions and the leaf's serverAuth EKU are enforced; a wildcard
  matches only `*.`.
- **Native artifacts**: references to another module's `native.<m>.*`
  symbols, text after a body's closing brace, and prologue/prefix data are
  refused.
- **Ed25519**: small-order public keys and R are refused (a fixed forgery
  verified for every message).
- **CoRIM**: a register-map reference must name every evidence register,
  so a PCR0-only reference no longer covers a whole TPM/Nitro quote.
- **Capabilities**: an f-string's user `Show` impl is charged to the
  caller; a manifest dependency declared unbounded first no longer drops a
  later ceiling.
- **Package index freshness**: the signed index carries `@serial` and
  `@expires` (30 days). `resid-manifest` refuses an index without them, an
  expired one, or one whose serial is below the highest seen for that key
  and registry. `resid-pkg index refresh` re-signs with a new expiry.
- **Package cache**: a dependency is re-extracted from the verified
  archive on every resolve, and a cache file the archive does not hold is
  refused.
- **Runtime internals (E0220)**: a path escaping through `../` into
  another tree's `compiler/` or `runtime/rt/` no longer counts as
  internal, and `--runtime-internals` refuses an entry with `../`.
- **Known secrets (E0250)**: found without the reducer (`--no-reduce`,
  `--reduce-budget 0`) and through wrapper functions; `@fixed_secrets`
  opts a test out, accepted only under `tests/` or in a `*_test.resid`
  file.

Medium:
- **HTTP**: bare LF in chunk-size and trailer lines, Transfer-Encoding on
  HTTP/1.0 are refused.
- **Provenance verify**: write effects under a read-only grant are caught.
- **Packages**: a sealed archive names dependencies only by version; an
  upload cannot replace an archive whose hash file is missing.
- **Sandbox and spawn lists** get `@requires`' spelling checks (E0213).
- **Crypto**: Ed25519 seed length, HPKE IKM length, no SHA-1 message hash
  in ECDSA/PSS, RSA exponent at most 32 bits, `ecdsa_low_s` on s >= n.
  HPKE `hpke_at_seq` refuses a sequence below the context's and seal/open
  stop at the maximum sequence; AES-GCM refuses plaintext past 2^36 - 32
  bytes.
- **Codegen**: -0.0 folds to -0.0; a user function named like a libc/libm
  function gets `no-builtin-<name>`; `List.contains` on a `UInt(64)` list
  under `--no-reduce` is fixed.

## Fixes

- **Runtime**: `realloc` copies when `mremap` refuses to grow a big block
  (it returned 0 and the caller aborted); a secret-mode `mlock2` refusal is
  counted (`resid_secret_unlocked`) and locking is documented as best
  effort; the LSP's output capture falls back when `memfd_create` fails.
- **bignum**: the Miller-Rabin witness test calls `bn_modexp` directly
  instead of building a Montgomery context per candidate (about 80 MB kept
  alive per 1024-bit prime).

## Bootstrap

`build/boot/seed.ll`, `stage2.bin` and `rt.ll` are reseeded; `./boot.sh`
reaches its fixed point. Suites: conformance 642, graph 1038, crypto
13822, tls 158, pkg 123, attest 95, provenance 76, reduce 29, runtime 26,
lsp 20, http 3.

# Resid v0.5.0

From v0.4.0. Static ownership is on by default, AWFY runs faster across
the board, the GUI runtime landed, and a red-team pass hardened the
runtime, the standard library and the ownership analysis.

## Highlights

- **Static ownership inference** (`PLAN-ownership-ir.md`, `compiler/own.resid`).
  The graph IR infers which records, lists and maps a function owns and
  rebuilds them in place: owned instances routed per call site, hoisted
  field reads, lists of lists and one-element appends updated in place.
  There is no user-visible ownership syntax. It is on by default;
  `--no-ownership` turns it off. A differential fuzzer (`tests/own/`)
  checks it against a copy-everything reference, and the soundness bugs
  it found are fixed (write attribution through callees, a record held
  twice, liveness in an `if` with no `else`, fixed-capacity fields).
- **AWFY performance** (`PLAN-awfy-lead.md`, `PLAN-awfy-close.md`): typed
  flat storage (raw scalar list slots, plain records inline in lists, raw
  payloads in declared sums), loop versioning with range facts, element
  counts for inline-record lists, local-exec TLS, small-function inlining
  and in-place list-record writes. Against f57dca3c the last batch alone
  took Json -31%, Towers -26% and Richards -20% instructions.
- **GUI runtime**: display builtins for `../resid-gui` (Wayland and X11)
  under the `display` family: Unix sockets, descriptor passing, shared
  memory through a handle table, X11 cookies, a spawn stack for large
  values.
- **Cryptography**: secret Paillier to 2048-bit N, CGGMP re-share, tweak,
  blind tweak and delivery, TPM application keys.

## Security hardening

A red-team pass over the GUI path and everything it reaches:

- **Display transport** (`runtime/rt/unix.resid`): shared-memory handles
  are generation-tagged table indices, never addresses, so forged, stale
  and wild handles are refused; every bound check is overflow-free; the
  display verbs accept only Unix sockets and send only a live mapping's
  descriptor; the X11 cookie file must be a regular file of at most 1 MB.
- **Network** (`runtime/rt/net.resid`): the TCP verbs accept only
  AF_INET/AF_INET6 sockets; descriptors past the deadline table are
  handled instead of indexed.
- **Runtime arithmetic and sizes**: `checked_*` abort on overflow,
  `saturating_mul` handles -1 and the minimum, list sums are checked,
  list/map growth, `str_repeat`, region and allocator sizes are capped,
  and invalid code points encode as U+FFFD.
- **Concurrency**: stdin, raw-mode and handle locks no longer spin
  across blocking reads.
- **Constant time**: the NIST P-curve exponentiations take the public
  exponent as 32-bit words, since clang turned a wide-shift bit test into
  a branch over reused secret stack bytes (`tests/ct` caught it).
- **HTTP server** (`lib/httpserv.resid`): control characters and bare
  CR/LF in the request line and headers are 400, chunk count and trailers
  are capped, percent-decoding is strict, and an oversized
  Content-Length is 413.
- **readline** strips control sequences from prompts and candidates;
  **zone** offsets are clamped.
- **Ownership**: values held inside constructors and holder types keep
  their aliases (a miscompile that let an in-place update reach a second
  holder); sums that reach no record, list or map are exempt, which keeps
  AWFY Towers at its earlier cost.

`SECURITY.md` records each of these.

## Docs

Every standard-library declaration the doc checker found bare is
documented; `//@ serial` markers sit above their `///` blocks.

## Bootstrap

`build/boot/seed.ll`, `stage2.bin`, `rt.ll` and `rt-aarch64.ll` are
reseeded; `./boot.sh` reaches its fixed point. Suites: conformance 627,
graph 1023, crypto 13843, ct 80, tls 145, pkg 109, attest 95,
provenance 76, own 25 and the rest green.

# Resid v0.4.0

From v0.3.0. The standard library is documented in the source, and its API
reference is generated from that documentation.

## Highlights

- **One attestation API for every platform.** A program no longer names
  the platform it attests on or verifies. The attester calls
  `attest(challenge)` (`lib/attester.resid`), which finds the kernel's
  TSM report (SEV-SNP, TDX, CCA), the Nitro Secure Module or the TPM and
  returns an evidence envelope: a RATS CMW (`lib/cmw.resid`,
  `lib/evidence.resid`) carrying the evidence and any collateral. The
  verifier calls `verify_evidence(evidence, challenge, binding, trust,
  time)` and `appraise_evidence(verified, policy)`
  (`lib/verify/verifier.resid`), which read the platform from the
  envelope and match it once to the platform's instance of the
  `PlatformVerifier` behavior. What every verification shares is written
  once (`lib/verify/claims.resid`): normalized `Claims` (slot-named
  measurements, named claims, the host's choices kept apart), one
  `Policy` (measurements, required claims, allowances), trust sets made
  by `@trust` functions (`vendor_roots()`: AMD, Intel, AWS and NVIDIA),
  and bindings (`bind_fresh`, `bind_key`, `bind_channel`, `bind_device`).
  The compiler reads trust sets and bindings for `@decides`: `accept` may
  name a trust set, `require` holds only for a gate that surely rests on
  the anchor, and an unseen trust set or binding is refused. The
  per-platform entry points (`snp_verify_key_bound`, `tdx_appraise`, ...;
  about fifty) are gone from the public API; the platform modules are
  internal. Features only one platform has stay with it: the SEV-SNP
  sealing key, TPM AK activation and NV counters, SPDM sessions.
- **Serialization in the standard library.** The resid-serial framework
  (`lib/serial.resid`, `serial_value.resid`, `serial_seq.resid`) and
  resid-cbor (`lib/cbor.resid` and its helpers) are vendored, with
  `cbor_well_formed` to bound untrusted input before decoding. New pages:
  Serialization and Formats (JSON, MessagePack, BSON, TOML and YAML as
  packages).

- **Doc comments on the whole standard library.** Every declaration a
  program can import from `lib/`, `lib/dev/` and `lib/verify/` (2,737: each
  `pub` function, and every `type` and `behavior`, which are visible
  without `pub`) has a `///` comment directly above it and its
  annotations, and each module's header comment is its overview. The
  generators keep their output in the same shape (`tools/gen_nistp.py`,
  `tools/resid-devgen`, `tools/attest/gen_*_anchors.py`).
  `tools/check_doc_comments.py` fails when a declaration has none.
- **A generated API reference.** resid-book reads the source named by
  `api = "../lib"` in `website/book.toml` and serves a page per module
  under `/api/`: the overview, then each type, behavior and function with
  its annotations, its declaration as written, its documentation and a
  link to its line on GitHub, plus an index by module and by capability
  family. The pages are searched and exported like the hand-written ones.

## Fixes

- **Compile time**: a program reaching the attestation verifiers took
  minutes to compile, and the compiler's own build almost five. The
  resolver copied all its state at every node (its loops carried a
  growing list), instantiation re-checked the whole program each round,
  and several lookups scanned every node. Each declaration now resolves
  on its own, a round after the first checks only the copies the previous
  round made (instantiation still ends on a full round), and the lookups
  are indexed; the link generates code in 8 partitions. An attestation
  case compiles in under 3s (was over 7 min), the self-compile in 34s.
- **Name hygiene**: a program function named like a builtin (`u64`,
  `str_len`, ...) also captured the standard library's calls of that
  builtin. The program's files now spell such a function privately, so
  library code keeps the builtin (`imp_hygiene`).
- **`@trust` naming the wrong kind of function** was reported as a type
  mismatch; it is E0282 again, checked before type checking.
- **`?` on a match over a declared sum** whose arms are `Ok` and `Err`
  failed in code generation ("cannot unwrap Result(_, E)") although it
  type-checked: the match took the last arm's type. Its arms' types are
  now unified (`lw_arms_g` in `compiler/lower.resid`).
- **Field origins could be laundered**: a second `@layout_origins`
  declaration for a type replaced the first, so a program could re-declare
  a host-chosen field of signed evidence as measured. Origins now only
  ever get stricter (`lb_field_origins`).
- **A VLEK's certificate was not told from a VCEK's**: under a VLEK root a
  leaf must now name its cloud service provider (CSP_ID).
- **The configfs TSM report could not carry an issued challenge record**:
  its engine now fills the 64-byte slot from a `Challenge` and binds the
  record to the outblob, as the ioctl engines do.

Writing the documentation meant reading every function, which turned up
these:

- **HPACK's dynamic table kept only its newest entry** (`lib/h2.resid`):
  `lst_join_loop` and `h2_scat_acc` recursed on the list they started
  with, so `hp_insert`, `h2_join` and `bv_join` dropped what they
  appended, and a header block naming an older dynamic entry decoded to
  nothing. Static entries 1 and below were taken to carry values, and an
  entry without one decoded with its own name as its value. RFC 7541
  C.3.3 is now in `h2_hpack_in_resid`.
- **An OCSP response was only read for its first answer**
  (`lib/certverify.resid`): the search for a certificate's SingleResponse
  started at the `responses` list rather than inside it, so a certificate
  answered second came back as no answer. `tests/tls` has a two-answer
  response (`ocsp-two.der`).
- **CRLs in PEM were never loaded** (`lib/chain.resid`): the PEM reader
  knew only `CERTIFICATE` blocks, so `trust_store_crls_from_pem_file` and a
  PEM `crls` path added nothing. `X509 CRL` blocks are read now, and
  `tests/tls` revokes through `crl.pem`.
- **POSIX TZ rules were wrong south of the equator, and for `Jn`**
  (`lib/zone.resid`): daylight saving was taken to run from the earlier
  transition to the later, which inverts a rule whose start comes after its
  end (`AEST-10AEDT,M10.1.0,M4.1.0/3`), and `Jn` days were counted from 1
  March instead of 1 January. Five declarations read `pub pub`.
- **DER lengths of 128 and more were encoded one octet short**
  (`der_long_len`, which built `[128]`, the indefinite-length marker, for
  200), and **OIDs with a first arc of 2 and a second of 40 or more** read
  their second arc 40 too high (`der_oid_str`), and could not span octets.
- **HKDF-Expand with SHA-256 accepted lengths past 255 blocks**
  (`hkdf_expand`), whose block counter then no longer fit a byte; it now
  returns nothing, as `hkdf_with` already did.

# Resid v0.3.0

From v0.2.0 to the merge of `attest-complete` into master. Each item's
guarantees, with the tests that check them, are in `SECURITY.md`.

## Highlights

- **Secret values** (`Secret(T)`, spec §48, `PLAN-secret-type.md`): a
  type the checker keeps out of conditions, indices, comparisons and
  provider arguments; `declassify(x, "reason")` under the `declassify`
  capability is the only way out. SHA-2, HMAC/HKDF, AES-GCM,
  ChaCha20-Poly1305, X25519, P-256/P-384, Ed25519, HPKE and the TLS 1.3 key
  schedule and records are one generic implementation each, checked at
  secret types. A secret-mode allocator zeroes pages and leaves no core
  dump. `tests/ct` runs every case under valgrind, and a coverage gate
  fails when a library function on secrets has no case.
- **Device access** (spec §49, `PLAN-device-access.md`): the `device`
  provider reaches kernel devices only through descriptors in `lib/dev/`.
  The compiler checks each descriptor, and each call runs in a fresh,
  seccomp-confined host process. The ioctl descriptors are generated from
  the kernel's uapi headers. Modules: SEV-SNP guest reports, extended
  reports and derived keys, TDX reports, the Nitro Secure Module, the
  configfs TSM report (SNP, TDX, CCA), TPM 2.0 and the PCI TSM.
  Manifests bound a dependency's devices.
- **Integrity labels** (`PLAN-labels.md`, phases 1-3): every value is
  Internal or External; `resid-why --label` explains a label. Keys must
  hold unpredictable bytes (E0270), and an AEAD nonce may not be a
  constant under a reused key (E0279); both are warnings for now. Outside
  data may not reach what a decision decides (E0286).
- **Attestation** (`PLAN-attestation.md`, A1-A4): `lib/verify/` turns
  evidence into `Verified(T)`. It covers SEV-SNP (VCEK and VLEK, AMD
  CRLs), TDX (with Intel's collateral), AWS Nitro, Arm CCA, TPM 2.0
  quotes and NV counters, and SPDM devices. SNP, TDX, Nitro, CCA and TPM
  evidence can be bound to a device's SPDM session.
- **SPDM 1.0-1.3, whole** (DSP0274, DSP0277): verifiers for measurements,
  CHALLENGE and KEY_EXCHANGE at every version, under NVIDIA's Device
  Identity CA or any vendor's device root, with every implemented
  algorithm (ECDSA P-256/P-384/P-521, RSASSA and RSAPSS 2048-4096,
  Ed25519; SHA-256/384/512) and OCSP for every certificate below the
  anchor (NVIDIA's real H100 chain and OCSP answers verify). A whole
  requester (`lib/spdm_requester.resid`): negotiation with the 1.2 opaque
  format and multi-key, certificates, CHALLENGE with basic mutual
  authentication, measurements, sessions with mutual authentication
  (encapsulated or not), PSK, heartbeat, key update, chunking both ways,
  over MCTP, PCI DOE and TCP (`lib/spdm_transport.resid`), interoperating
  with DMTF's spdm-emu in 22 configurations (`tests/spdm/run.sh`).
- **TPM attestation keys by credential activation**: an AK proven to live
  in a TPM a manufacturer certified, by TPM2_ActivateCredential against
  its EK, under the 46 EK roots of Microsoft's TrustedTpm.cab (generated
  anchors), with the EK chain's CRLs required. TPM2_MakeCredential in
  Resid (`lib/tpm_credential.resid`, RSA and ECC EKs) is checked against
  the IBM TPM simulator; the device side runs as one chain of commands on
  one open file (`device.transact_chain`).
- **CoRIM, whole** (draft-ietf-rats-corim): every triple (reference,
  endorsed, identity, attest-key, conditional endorsement and series),
  every measurement value and key type, and the appraisal of §9 over each
  platform's claims; endorsed appraisals for all six platforms, endorsed
  keys for CCA, TPM and SPDM devices. `@anchor`, `@policy` and `@decides` let the compiler
  check every release: whose word the evidence rests on, which policy
  appraised it, that it is fresh, and that the secret is sealed to the
  attested key or channel (E0280-E0294). Other parts: HPKE releases,
  sealing to the measurement with rollback protection, EAR results, a
  device transcript, and a pinned verify closure (E0290).
- **AArch64** — `--target aarch64` cross-compiles to AArch64 Linux and
  Android, with hardware AES, GHASH and SHA.
- **Compile-time reduction** — a separate evaluator for known calls (3-7x
  faster), work-counting budgets, closures, builders, sum types and
  integers to 2^1023 at compile time.
- **Native modules** (`@link`, spec §47) run confined per call, and the
  `display` capability adds a Unix window-server transport.
- **Cryptography** — P-384, SHA-384, RSA verification and RSAES-OAEP
  encryption, P-521 ECDSA verification (Wycheproof), HPKE, COSE (ES512
  too), strict X.509 parsing fuzzed by mutation, SHA-256/512 on the CPU's
  SHA instructions. OCSP responses past their nextUpdate are now refused.
- **PCI devices**: a PCI function's sysfs attributes (identity, DOE
  features, TSM connection) by a typed address, `device.read_pci_attr`.

## Fixes

- The CBOR readers (`lib/cose.resid`, `lib/cosesig.resid`) no longer
  overflow on a length or count near 2^63 (found by the new fuzz cases).
- `ocsp_sr_next_update` never found a SingleResponse's nextUpdate, so an
  OCSP answer past it was accepted (TLS and device chains); it reads the
  [0] after thisUpdate now.

## Tooling

- The language server completes annotations after `@` and the secret
  builtins.
- `tools/resid-devgen` generates device descriptors and checks them
  across pinned kernels.
- `residc verify` lists a binary's anchors, policies and decisions from its
  provenance record.

## Tests

Self-hosted suites: conformance (573), graph (924), attestation (78),
constant time (72 cases), TLS (140), cryptography (13,843 checks),
packages (109), provenance (76), devices (61, with the IBM TPM
simulator), SPDM interoperability (22, with DMTF's spdm-emu), runtime
(24), reduce (29), device generator (18), labels (13), LSP (20), HTTP (3)
and ledger (27). `./boot.sh` reaches a byte-identical self-compile fixed
point from the committed seed.
