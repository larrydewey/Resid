# Plan: lists packed at four bytes an element

`List(Int(32))` and `List(Float(32))` take 8 bytes an element today. This
stores them at 4, in one contiguous run of little-endian words: what a GPU
buffer (std430 `int[]` / `float[]`), a vertex stream or a file wants, so a
column can be copied to shared memory with one copy and no conversion.
Follows `PLAN-packed-bytes.md` (the `List(UInt(8))` work). Branched from
`claude/thread-handover`: packed lists must be handed to spawn regions,
lent and handed back as other lists of numbers are.

## Decisions

| | Decision | Why |
|---|---|---|
| W1 | Type words **6** (`Int(32)`) and **7** (`Float(32)`) | Both are free, and `raw_kind` already takes 1..7 as slots that hold values, never pointers |
| W2 | Root is a flat buffer `{used, cap, kept, elems}`, counts in elements, `cap` even; never a trie | A GPU and a `memcpy` need one run. The cost is the byte lists': an update that is *not* owned copies the whole list, where a large list of 8-byte slots copies a path |
| W3 | An element's *word* stays what it is for an 8-byte slot: the sign-extended integer, or the bits of the `Float` it widens to | Every generic reader (show, sort, hash, compare, sums) keeps working from `resid_list_get_k` and `resid_list_to_array`; only storage narrows |
| W4 | `Secret(Int(32))` and `Secret(Float(32))` pack too | A secret has its declassified type's representation (`lst_raw`), and `declassify` of a list does not copy it. ML-DSA's secret coefficients are such lists, so `tests/ct` covers the new paths |
| W5 | `UInt(32)` is **not** packed here | Not asked for, and it is SHA-256's and ChaCha20's word: a change to every hash. Storage would be the same (a third kind), so it can follow |
| W6 | Compiler entries are per type: `resid_i4_*`, `resid_f4_*` | The element type is known statically; one entry for both would branch on the kind at every element |
| W7 | A NaN's payload may change on a read and write | It does today (a slot holds a `Float`); copies of whole lists keep every bit |

## Runtime

New `runtime/rt/wordlist.resid`: the hot entries (get, view, owned set,
owned push, builder push) for the two types, and the shared slow paths,
with the element's kind passed in wherever a list may be empty or made of
8-byte slots (a byte list guesses its kind from the list; two kinds cannot).

New primitives `resid_raw_loadf32(p)` (the word of the `float` at p) and
`resid_raw_storef32(p, word)`, compiler-only like the others. A primitive
the old seed does not know takes a two-step reseed: the compiler first,
then the runtime that uses it.

Every place that reads slots checks the type word. The dangerous ones test
`lraw(l) && lflat(l)` and then load 8 bytes: a missed one reads past the
buffer. Known: `append_core`, `list_at`'s callers, `rawify`, `to_array`,
`concat`, `concat_own`, `push_k`, `push_own`, `slice`, `set`, `set2`,
`fill`, `grow`, `grow_o`, `vlen`, `contains_int`, `scalar_at`,
`map_list_push`, `list_move`, `lst_plain`, `listbuf_finish`,
`slot_box`, the socket sender (`flat_bytes`), `put32_into`, the secret
wipe in `device.resid`, and `rt_list_take`.

`resid_disp_shm_put32` copies a packed list with one `memcpy`.

## Compiler

- **Routing** (`codegen.resid`: `lst_kind`, `lst_packed`): index, `for`,
  owned `with`, push, builder push. Everything else passes the type word.
- **Loop rewrites** (`lower.resid`): list views (`lsv_*`), versioned loops
  (`ol_*`), builder loops (`bv_*`) and paired writes (`sw2_*`) learn the
  two kinds. Without them a packed loop would be slower than today's.
- **Jobs** (`lw_job_list`, `lw_job_lendable`): packed words are handed
  over, lent and handed back.

## Safety

- Unproven means copied, as now: only a transient list is written in place.
- The accessors keep their type-word test, so a list of another
  representation is read correctly, only slower.
- **Assertion runtime**: a build whose 8-byte paths abort on type words
  4..7, run over the conformance suite and the fuzzers, to find a missed
  route.
- **Differential**: the fuzzer's programs with `Int(32)` and `Float(32)`
  elements, against `--no-ownership --no-reuse`, plain, `-j` and `-J`; and
  one program per list operation, compared with the unpacked compiler.

## Measurements

Before (`claude/thread-handover`, which this is built on) and after, on an
otherwise idle 4-core cloud machine, runs interleaved, the best of nine.
1,000,000 elements; milliseconds.

| | `Int(32)` before | after | | `Float(32)` before | after | |
|---|---:|---:|---:|---:|---:|---:|
| build | 9.8 | 5.8 | 1.7x | 5.3 | 3.3 | 1.6x |
| sum, 10 times | 7.0 | 6.3 | 1.1x | 23.8 | 13.6 | 1.8x |
| update every element, 10 times | 7.2 | 2.7 | 2.7x | 7.7 | 3.2 | 2.4x |
| the same in regions, handed over and back | 6.4 | 3.5 | 1.8x | 6.6 | 3.5 | 1.9x |

- **Peak memory** of a program that builds and sums 16,000,000 `Float(32)`:
  264 MB before, 136 MB after.
- **Into shared memory** (`resid_disp_shm_put32`): a packed list of 1,000,000
  in about 0.35 ms, a `List(Float)` (8-byte slots, converted) in 0.7 ms.
- **ML-DSA-65** (its secret polynomials are such lists), best of 12: key
  generation 1.20 to 0.94 ms, signing 2.12 to 1.96, verifying 0.63 to 0.59.
  Medians moved less than the spread between runs.
- **`List(Int)` and `List(Float)`** in the first table's program: from 0.91x
  to 1.18x, in both directions, so within noise. The IR of the AWFY harness
  is the same but for declarations.

Not measured: ARM.

## Order

1. Primitives and the reseed that knows them.
2. Runtime and routing together, with the conformance cases.
3. Loop rewrites, measured.
4. Jobs, fuzzing, the assertion runtime, the full suites, reseed.
