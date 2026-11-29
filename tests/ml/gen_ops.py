#!/usr/bin/env python3
"""Generates tests/ml/vectors/ops.txt: every lib/tensor.resid operation
and lib/fmath.resid function against numpy / Python's math module.

The expected values come from numpy (float64) and math, never from lib/;
tests/ml/opsprobe.resid reads the file and compares. Shapes are chosen
around the eight-lane blocks (lengths 1, 7, 8, 9, 13, 64, 67, ...) and the
two-row and eight-row tiles of the matrix product.

    python3 tests/ml/gen_ops.py

Format, one case per block:
    case NAME OP
    p K V            an integer parameter (any number, in order)
    t D1,D2,..  v..  an input tensor: its shape, then its values row-major
    want D1,.. v..   the expected tensor
    end
and one line per scalar check:
    f FN X Y WANT    fmath function FN at X (Y for two-argument ones)
    bits FN X WANT   an integer result (f16_bits, f32_bits, ...)
"""
import math
import os
import struct

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
rng = np.random.default_rng(20261128)
out = []


def fmt(a):
    return " ".join(repr(float(x)) for x in np.asarray(a, dtype=np.float64).reshape(-1))


def shp(a):
    s = np.asarray(a).shape
    return ",".join(str(d) for d in s) if s else ""


def case(name, op, params, ins, want):
    out.append(f"case {name} {op}")
    for k, v in params:
        out.append(f"p {k} {v}")
    for t in ins:
        out.append(f"t {shp(t)} {fmt(t)}")
    out.append(f"want {shp(want)} {fmt(want)}")
    out.append("end")


def R(*s):
    return rng.standard_normal(s)


erf = np.vectorize(math.erf)
erfc = np.vectorize(math.erfc)


def gelu(x):
    return np.where(x >= 0, 0.5 * x * (1 + erf(x / math.sqrt(2))), 0.5 * x * erfc(-x / math.sqrt(2)))


def gelu_tanh(x):
    return 0.5 * x * (1 + np.tanh(math.sqrt(2 / math.pi) * (x + 0.044715 * x ** 3)))


def softmax(x):
    e = np.exp(x - x.max(-1, keepdims=True))
    return e / e.sum(-1, keepdims=True)


def causal_softmax(x, off):
    T, S = x.shape[-2], x.shape[-1]
    mask = np.arange(S)[None, :] > (np.arange(T)[:, None] + off)
    return softmax(np.where(mask, -np.inf, x))


def layernorm(x, g, b, eps=1e-5):
    m = x.mean(-1, keepdims=True)
    v = ((x - m) ** 2).mean(-1, keepdims=True)
    return (x - m) / np.sqrt(v + eps) * g + b


def conv1d(x, w, b, stride, pad):
    cin, L = x.shape
    cout, _, K = w.shape
    xp = np.pad(x, ((0, 0), (pad, pad)))
    lout = (L + 2 * pad - K) // stride + 1
    y = np.zeros((cout, lout))
    for o in range(lout):
        y[:, o] = np.einsum("ock,ck->o", w, xp[:, o * stride:o * stride + K])
    return y + (b[:, None] if b is not None else 0)


def attention(q, k, v, causal):
    s = q @ k.T / math.sqrt(q.shape[1])
    p = causal_softmax(s, k.shape[0] - q.shape[0]) if causal else softmax(s)
    return p @ v


# ── matrix products ──────────────────────────────────────────────────
for (m, kk, n) in [(1, 1, 1), (1, 8, 8), (2, 7, 9), (3, 13, 17), (5, 64, 33), (16, 67, 23), (33, 40, 65), (2, 300, 3)]:
    x, w, b = R(m, kk), R(n, kk), R(n)
    for th in (1, 3):
        case(f"linear_{m}x{kk}x{n}_t{th}", "linear", [("threads", th)], [x, w, b], x @ w.T + b)
    case(f"linear_nobias_{m}x{kk}x{n}", "linear_nobias", [("threads", 2)], [x, w], x @ w.T)
for (m, kk, n, th) in [(1, 40, 300, 3), (3, 17, 777, 4), (15, 8, 200, 2)]:
    # Few rows, many columns: the product splits the columns.
    x, w, b = R(m, kk), R(n, kk), R(n)
    case(f"linear_cols_{m}x{kk}x{n}_t{th}", "linear", [("threads", th)], [x, w, b], x @ w.T + b)
x3 = R(2, 3, 13)
w3 = R(11, 13)
case("linear_3d_input", "linear_nobias", [("threads", 1)], [x3, w3], x3 @ w3.T)
for (m, kk, n) in [(4, 9, 5), (17, 16, 31), (40, 33, 8)]:
    a, bb = R(m, kk), R(kk, n)
    case(f"matmul_{m}x{kk}x{n}", "matmul", [("threads", 2)], [a, bb], a @ bb)
for (t, s, d) in [(1, 1, 8), (3, 9, 16), (9, 17, 13), (20, 41, 64), (2, 70, 72)]:
    p, v = softmax(R(t, s)), R(s, d)
    case(f"matmul_pv_{t}x{s}x{d}", "matmul_pv", [], [p, v], p @ v)

# ── elementwise ──────────────────────────────────────────────────────
for shape in [(7,), (3, 9), (2, 3, 17), (1, 64)]:
    a, b = R(*shape), R(*shape)
    nm = "x".join(map(str, shape))
    case(f"add_{nm}", "add", [], [a, b], a + b)
    case(f"sub_{nm}", "sub", [], [a, b], a - b)
    case(f"mul_{nm}", "mul", [], [a, b], a * b)
    r = R(shape[-1])
    case(f"add_row_{nm}", "add", [], [a, r], a + r)
    case(f"mul_row_{nm}", "mul", [], [a, r], a * r)
    x = R(*shape) * 3
    case(f"gelu_{nm}", "gelu", [], [x], gelu(x))
    case(f"gelu_tanh_{nm}", "gelu_tanh", [], [x], gelu_tanh(x))
    case(f"tanh_{nm}", "tanh", [], [x], np.tanh(x))
    case(f"exp_{nm}", "exp", [], [x], np.exp(x))
    case(f"relu_{nm}", "relu", [], [x], np.maximum(x, 0))
    case(f"silu_{nm}", "silu", [], [x], x / (1 + np.exp(-x)))
    case(f"scale_{nm}", "scale", [("num", 3), ("den", 7)], [x], x * (3 / 7))
xg = np.concatenate([np.linspace(-12, 12, 97), np.array([-40.0, -9.5, -6.1, -4.25, 0.0, 1e-9, -1e-9, 4.25, 30.0])])
case("gelu_wide", "gelu", [], [xg], gelu(xg))
case("tanh_wide", "tanh", [], [xg], np.tanh(xg))
case("exp_wide", "exp", [], [np.linspace(-700, 700, 41)], np.exp(np.linspace(-700, 700, 41)))

# ── rows: softmax, layer norm, argmax ───────────────────────────────
for shape in [(1, 1), (3, 7), (4, 8), (5, 9), (2, 3, 33), (6, 129)]:
    x = R(*shape) * 4
    nm = "x".join(map(str, shape))
    case(f"softmax_{nm}", "softmax", [], [x], softmax(x))
    g, b = R(shape[-1]), R(shape[-1])
    case(f"layernorm_{nm}", "layernorm", [], [x, g, b], layernorm(x, g, b))
for (t, s, off) in [(4, 4, 0), (1, 9, 8), (3, 11, 8), (5, 17, 2), (9, 9, 0)]:
    x = R(t, s)
    case(f"softmax_causal_{t}x{s}_off{off}", "softmax_causal", [("offset", off)], [x], causal_softmax(x, off))
x = R(2, 4, 6)
case("softmax_causal_3d", "softmax_causal", [("offset", 2)], [x], causal_softmax(x, 2))

# ── shapes: transpose, permute, embedding, rows ─────────────────────
for (r, c) in [(1, 1), (3, 9), (8, 8), (17, 5), (2, 70)]:
    a = R(r, c)
    case(f"transpose_{r}x{c}", "transpose", [], [a], a.T)
for shape, perm in [((2, 3, 5), (1, 0, 2)), ((2, 3, 5), (2, 1, 0)), ((3, 4, 9), (0, 2, 1)), ((2, 3, 4, 5), (0, 2, 1, 3)), ((2, 3, 4, 5), (3, 1, 2, 0))]:
    a = R(*shape)
    case("permute_" + "x".join(map(str, shape)) + "_" + "".join(map(str, perm)), "permute",
         [(f"d{i}", p) for i, p in enumerate(perm)], [a], np.transpose(a, perm))
tab = R(11, 13)
ids = [3, 0, 10, 3, 7]
case("embedding", "embedding", [(f"id{i}", v) for i, v in enumerate(ids)], [tab], tab[ids])
a = R(2, 3, 9)
case("reshape_2x3x9_to_6x9", "reshape", [("d0", 6), ("d1", 9)], [a], a.reshape(6, 9))
case("reshape_2x3x9_to_3x18", "reshape", [("d0", 3), ("d1", 18)], [a], a.reshape(3, 18))
case("reshape_2x3x9_to_54", "reshape", [("d0", 54)], [a], a.reshape(54))

# ── convolution ──────────────────────────────────────────────────────
for (cin, L, cout, K, stride, pad) in [(1, 5, 1, 1, 1, 0), (3, 10, 4, 3, 1, 1), (5, 16, 9, 3, 2, 1), (8, 13, 3, 5, 1, 2), (9, 20, 16, 3, 2, 0)]:
    x, w, b = R(cin, L), R(cout, cin, K), R(cout)
    nm = f"{cin}x{L}_{cout}k{K}s{stride}p{pad}"
    case(f"conv1d_{nm}", "conv1d", [("stride", stride), ("pad", pad)], [x, w, b], conv1d(x, w, b, stride, pad))
    case(f"conv1d_tc_{nm}", "conv1d_tc", [("stride", stride), ("pad", pad)], [x.T, w, b], conv1d(x, w, b, stride, pad).T)

# ── attention ────────────────────────────────────────────────────────
for (t, s, d, causal) in [(1, 1, 8, 0), (4, 4, 8, 1), (3, 10, 16, 1), (7, 7, 16, 0), (1, 13, 64, 1), (12, 30, 64, 0)]:
    q, k, v = R(t, d), R(s, d), R(s, d)
    case(f"attention_{t}x{s}x{d}_c{causal}", "attention", [("causal", causal)], [q, k, v], attention(q, k, v, causal))
for (t, s, heads, dh, causal) in [(3, 3, 2, 8, 1), (5, 9, 3, 16, 0), (1, 6, 4, 8, 1), (10, 10, 2, 24, 1)]:
    D = heads * dh
    q, k, v = R(t, D), R(s, D), R(s, D)
    want = np.concatenate([attention(q[:, h * dh:(h + 1) * dh], k[:, h * dh:(h + 1) * dh], v[:, h * dh:(h + 1) * dh], causal)
                           for h in range(heads)], axis=1)
    case(f"mha_{t}x{s}_h{heads}x{dh}_c{causal}", "mha", [("heads", heads), ("causal", causal)], [q, k, v], want)

# ── q8_0 (ggml's quantize_row_q8_0_ref) ─────────────────────────────
for n, (scale, rows) in enumerate([(1.0, 1), (0.01, 2), (300.0, 3)]):
    x = R(rows, 64) * scale
    if n == 0:
        x[0, :32] = 0.0  # an all-zero block
    blocks = x.reshape(-1, 32)
    amax = np.abs(blocks).max(1)
    d0 = amax / 127.0
    d = d0.astype(np.float16).astype(np.float64)
    # ggml: the inverse of the unrounded scale, the stored scale rounded to f16.
    idd = np.where(d0 == 0, 0.0, 1.0 / np.where(d0 == 0, 1, d0))
    q = np.clip(np.sign(blocks * idd[:, None]) * np.floor(np.abs(blocks * idd[:, None]) + 0.5), -128, 127)
    case(f"q8_roundtrip_{n}", "q8", [], [x], (q * d[:, None]).reshape(x.shape))

# ── products with packed q8_0 weights (quantized by lib, ggml's rule) ──
def q8_dq(w):
    blocks = w.reshape(-1, 32)
    d0 = np.abs(blocks).max(1) / 127.0
    d = d0.astype(np.float16).astype(np.float64)
    idd = np.where(d0 == 0, 0.0, 1.0 / np.where(d0 == 0, 1, d0))
    q = np.clip(np.sign(blocks * idd[:, None]) * np.floor(np.abs(blocks * idd[:, None]) + 0.5), -128, 127)
    return (q * d[:, None]).reshape(w.shape)


for (m, kk, n, th) in [(1, 32, 5, 1), (3, 64, 17, 1), (40, 96, 70, 3), (2, 32, 300, 2)]:
    x, w, b = R(m, kk), R(n, kk), R(n)
    case(f"linear_q8_{m}x{kk}x{n}_t{th}", "linear_q8", [("threads", th)], [x, w, b], x @ q8_dq(w).T + b)

# ── fmath, scalar checks ─────────────────────────────────────────────
def mf(fn, x, y=0.0):
    try:
        if fn == "pow":
            return math.pow(x, y)
        if fn == "ldexp":
            return math.ldexp(x, int(y))
        if fn == "fmod":
            return math.fmod(x, y)
        return {"exp": math.exp, "expm1": math.expm1, "log": math.log, "log1p": math.log1p, "log2": math.log2,
                "log10": math.log10, "sin": math.sin, "cos": math.cos, "tanh": math.tanh, "erf": math.erf,
                "erfc": math.erfc, "floor": math.floor, "ceil": math.ceil, "round": lambda v: float(math.floor(abs(v) + 0.5)) * (1 if v >= 0 else -1),
                "rint": lambda v: float(round(v)), "trunc": math.trunc}[fn](x)
    except OverflowError:
        return math.inf
    except ValueError:
        # C99 Annex F: log(0) and log1p(-1) are -inf, other domain errors NaN.
        pole = (fn.startswith("log") and x == 0) or (fn == "log1p" and x == -1)
        return -math.inf if pole else math.nan


fr = np.random.default_rng(7)
for fn in ["exp", "expm1", "log", "log1p", "log2", "log10", "sin", "cos", "tanh", "erf", "erfc", "floor", "ceil", "round", "rint", "trunc"]:
    xs = [0.0, 1.0, -1.0, 0.5, -0.5, 2.5, -2.5, 3.5, 1e-300, 5e-324, 1e-10, 0.25, 0.7, 3.0, 6.0, -6.0, 27.0, 100.0, -100.0, 709.0, -745.0]
    xs += list(fr.uniform(-10, 10, 25)) + list(np.exp(fr.uniform(-700, 700, 15)) * fr.choice([-1, 1], 15))
    xs += list(fr.uniform(-1, 1, 10) * 10.0 ** fr.uniform(-6, 0, 10))
    for x in xs:
        if fn.startswith("log") and x < 0 and fn != "log1p":
            continue
        if fn == "log1p" and x < -1:
            continue
        if fn in ("sin", "cos") and abs(x) > 1e5:
            continue
        out.append(f"f {fn} {float(x)!r} 0.0 {float(mf(fn, float(x)))!r}")
for x, y in list(zip(fr.uniform(0, 10, 30), fr.uniform(-20, 20, 30))) + [(2.0, 10.0), (-2.0, 3.0), (-2.0, 2.0), (0.0, 2.0), (10.0, 0.5)]:
    out.append(f"f pow {float(x)!r} {float(y)!r} {float(mf('pow', float(x), float(y)))!r}")
for x, k in [(1.0, -1074), (1.5, -1073), (1.0, -1022), (0.75, 1024), (1.0, 1023), (3.0, -1080), (1.0, 2000)]:
    out.append(f"f ldexp {x!r} {float(k)!r} {mf('ldexp', x, k)!r}")
for x, y in [(10.0, 3.0), (-10.0, 3.0), (5.5, 1.25), (1e300, 7.0), (3.0, 10.0)]:
    out.append(f"f fmod {x!r} {y!r} {mf('fmod', x, y)!r}")
specials = [0.0, -0.0, 1.0, -1.0, 65504.0, 65520.0, 1e-8, 6.0e-8, 2.98e-8, 1e10, 0.1, 1 / 3, 5.960464477539063e-08, 2.9802322387695312e-08,
            math.inf, -math.inf, 3.4028234663852886e+38, 3.4028235677973366e+38, 1e-45, 7e-46, 1.401298464324817e-45]
specials += list(fr.standard_normal(30) * 10.0 ** fr.uniform(-6, 6, 30))
for x in specials:
    with np.errstate(over="ignore"):
        h = int(np.array([x]).astype(np.float16).view(np.uint16)[0])
        s = int(np.array([x]).astype(np.float32).view(np.uint32)[0])
    out.append(f"bits f16_bits {float(x)!r} {h}")
    out.append(f"bits f32_bits {float(x)!r} {s}")
for u in [0, 1, 1023, 1024, 15360, 31743, 31744, 32768, 33792, 64512, 65535, 0x3555]:
    out.append(f"f f16_from_bits {float(u)!r} 0.0 {float(np.array([u], dtype=np.uint16).view(np.float16)[0])!r}")
for u in [0, 1, 0x3f800000, 0x7f7fffff, 0x7f800000, 0x80000001, 0x00800000, 0x3eaaaaab]:
    out.append(f"f f32_from_bits {float(u)!r} 0.0 {float(np.array([u], dtype=np.uint32).view(np.float32)[0])!r}")

os.makedirs(os.path.join(HERE, "vectors"), exist_ok=True)
with open(os.path.join(HERE, "vectors", "ops.txt"), "w") as f:
    f.write("\n".join(out) + "\n")
print(f"ops.txt: {sum(1 for l in out if l.startswith('case '))} tensor cases, {sum(1 for l in out if l[:2] in ('f ', 'bi'))} scalar checks")
