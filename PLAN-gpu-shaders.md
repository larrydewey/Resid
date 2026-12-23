# Plan: Resid functions as shaders

**Status (2026-12-23): nothing built. The owner chose our own SPIR-V
pass and reported faults (§7).**
That shaders are Resid functions is settled (Phenom `DESIGN.md` §14.2). This
says how, and where that section turns out to be wrong.

## 1. How SPIR-V is made

**Written by our own compiler from the reduced graph**, in a new pass
(`compiler/spirv.resid`), not by LLVM.

LLVM 22 has a SPIR-V backend, so it was tried first, with `llc` on small
hand-written compute shaders, checked by `spirv-val`:

| Shader | Result |
|---|---|
| Read a buffer, write a buffer | Valid |
| A loop; a loop with an early exit | Valid, at `-O0` and `-O2` |
| A record as a value (`insertvalue`, `select`) | `llc` aborts: "Broken function found" |
| Addition with an overflow check (`llvm.sadd.with.overflow`) | `llc` aborts: "cannot select" |

The last two are ordinary Resid. They could be rewritten around, but the
backend would stay a large part we do not control, whose output we would pin
and trust. SPIR-V wants structured loops and branches, which is what Resid's
graph already has and LLVM IR has lost. The pass is small, it makes the same
bytes on every machine, and `resid-ddc` can check it like the rest. The cost:
no optimizer. The drivers bring their own.

## 2. The language

| Allowed | Not allowed |
|---|---|
| `Float(32)`, `Int(32)`, `UInt(32)`, `Bool`, `Vec` of 2, 3 and 4 of them, records and fixed lists of these | `Int`, `Float` (64-bit), strings, lists, maps, sums with payloads |
| Pure functions, generics after instantiation, `match` on plain enums, `if` | Recursion, closures as values, `spawn`, providers, anything with `@requires` |
| `for` over a range whose length is a constant or capped by one (`min(n, 64)`) | `while`, and tail calls as loops |

`Vec` has no width 3 today (2, 4, 8, ..); it gains one. Matrices are records
of columns in `lib/shader.resid`, not a new type.

Anything else is **E0316**, naming the line and the reason, on the whole tree
of functions a shader calls.

```resid
type Skin = { Mat4 view_proj; Float(32) glow; };
type Vary = { @position Vec(Float(32), 4) at; Vec(Float(32), 2) uv; };

@vertex
Vary cloth_v(Skin s, View(Vertex) vs, UInt(32) i) { ... }

@fragment
Vec(Float(32), 4) cloth_f(Skin s, Vary v, Texture(4) color, Sampler smp) { ... }

@compute(64)
Cull cull(Frustum f, View(Bounds) b, UInt(32) i) { ... }     // one result per i
```

- A compute shader **returns** the element for its index. It cannot write
  anywhere else, so two invocations cannot race. Appending to a list (what
  culling needs) and atomics come as named operations with that meaning, not
  as writes.
- Sampling, derivatives, `discard` and interpolation are functions of
  `lib/shader.resid`. Derivatives and `discard` are fragment-only (**E0317**).
- Of Veilmark's shaders (about 1,360 lines) 7 uses are `discard`, 16 are
  derivatives, about 70 are texture reads and none is a loop (counted by a text
  search). The rest
  is arithmetic. The subset covers it, apart from reading the screen's own
  colour or depth, which is a pass here.

## 3. Safety

| Hazard | Answer |
|---|---|
| Reading outside a buffer | Each index is checked and gives zero, unless the reducer proves it is inside. `robustBufferAccess2` stays required below that |
| Wrong texture by index | The same check on the texture table, and always marked non-uniform |
| Endless loop | Every loop has a constant cap. A long job is still possible, and ends by the host's deadline |
| Uninitialized values | None exist in Resid; workgroup memory is not offered |
| Layout disagreement | One function computes the offsets, used by the shader pass and by the packing of the program's columns. A test compares both with the offsets `spirv-val` accepts |
| Secrets | `Secret(T)` is not in the subset. A GPU gives no constant-time promise |

**Whole-number overflow.** On the CPU `+` on `Int(32)` aborts when it
overflows. A GPU cannot abort. Proposed: the invocation gives zero, sets a
flag, and the program's `wait` returns `ShaderFault(shader, line)`. No wrong
number passes for a right one. `wrapping_add` costs nothing extra. Division by
zero is the same. What the check costs is not known; X2 measures it. If it is
more than 5% of a real pass, it comes back to the owner.

**What a shader is trusted for.** `DESIGN.md` says the host accepts only
SPIR-V "pinned by hash". A hash sent by the same program proves nothing, so it
is replaced by this:

1. A `Shader` value is made only by the compiler. No function turns bytes into
   one (**E0318**).
2. The launcher takes the table of all shaders from the program's read-only
   data when the host starts, before the program's `main`. The host refuses
   any module that is not in it, so a program taken over later cannot add one.
3. The host reads each module with its own strict reader: only the
   capabilities, instructions and decorations this compiler writes. It does
   not trust that the table is well made.

A driver's shader compiler is a large thing to feed. It runs inside the
confined host, and that is what the host is for.

## 4. Pipelines while a game runs

Pipelines are made at start, from a list the compiler builds, behind the
loading picture. There is no cache on disk (§10.2 of the host's plan), so
**every start pays for all of them.** Phenom's fixed surface kinds keep the
number to hundreds, not thousands. X3 measures it on the ThinkPad; more than
10 seconds means designing a verified cache.

## 5. The same function on the CPU

A shader is a Resid function, so a test calls it. That gives what no engine's
shader language has: unit tests without a GPU, and a fuzz test that makes
random shaders in the subset, runs them on both, and compares: whole numbers
exactly, basic floats to the accuracy Vulkan promises.

Floats may differ in the last bits between cards, and between GPU and CPU. So
nothing a shader makes may go back into the simulation.

## 6. Phases

| Phase | Work | Done when | Where |
|---|---|---|---|
| **X1 Compute** | The pass, the subset check, buffers, loops, layout, E0316, E0318, the strict reader | 20 hand-written shaders and 10,000 random ones agree on CPU and lavapipe; every module passes `spirv-val`; 1,000 damaged modules are refused by the reader | Cloud |
| **X2 Faults and drawing** | The fault flag and its price, vertex and fragment, textures, E0317 | An offscreen textured scene matches; the price is written down | Cloud |
| **X3 Real ones** | Three of Veilmark's hardest ported: terrain, water, skin | Pictures side by side with Godot's; time to make all pipelines | ThinkPad |

X1's compiler half, the subset check, the pass and the CPU side, does not
need P5. Running shaders on the GPU does.

## 7. Decided by the owner, and open

1. **Our own SPIR-V pass**, not LLVM's. Decided 2026-12-23.
2. **Overflow is a reported fault**, not a silent wrap; above 5% of a real
   pass it comes back. Decided 2026-12-23.
3. **Compute shaders return their element** rather than write to buffers.
   Proposed, open. It is what makes races impossible, and it means some known
   algorithms have to be written differently.
