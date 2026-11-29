#!/usr/bin/env python3
"""Generates tests/ml/vectors/gguf/: GGUF files for lib/gguf.resid, each
with a `.want` file saying what the reader must report.

Valid files (every metadata type, nested arrays, multi-byte UTF-8, f32,
f16, bf16, f64 and q8_0 tensors, alignments 32 and 64, versions 2 and 3)
are written by gguf_writer.py, an independent writer; their `.want` lists
the version, keys, tensor descriptions and the decoded values (numpy's
own conversions of the stored bytes). Malformed files each break one rule
of the format; their `.want` is `err` and a phrase of the expected error.

    python3 tests/ml/gen_gguf.py
"""
import os
import struct

import numpy as np

from gguf_writer import (gguf_bytes, T_U8, T_I8, T_U16, T_I16, T_U32, T_I32, T_F32, T_BOOL, T_STR, T_ARR,
                         T_U64, T_I64, T_F64)

HERE = os.path.dirname(os.path.abspath(__file__))
D = os.path.join(HERE, "vectors", "gguf")
os.makedirs(D, exist_ok=True)
for f in os.listdir(D):
    os.remove(os.path.join(D, f))
rng = np.random.default_rng(42)


def hexs(s):
    return s.encode("utf-8").hex() or "-"


def r(x):
    return repr(float(x))


def want_value(t, v):
    if t == T_STR:
        return "s " + hexs(v)
    if t in (T_F32, T_F64):
        return "f " + r(np.float32(v) if t == T_F32 else v)
    if t == T_BOOL:
        return "b " + ("1" if v else "0")
    if t == T_ARR:
        et, items = v
        if et == T_ARR:
            return f"a {et} {len(items)}"
        return f"a {et} {len(items)} " + " ".join(want_value(et, x).split(" ", 1)[1] for x in items)
    return f"i {v}"


def q8_bytes(x):
    out = b""
    for blk in x.reshape(-1, 32):
        amax = np.abs(blk).max()
        d = amax / 127.0
        idd = 0.0 if d == 0 else 1.0 / d
        q = np.clip(np.sign(blk * idd) * np.floor(np.abs(blk * idd) + 0.5), -128, 127).astype(np.int8)
        out += np.array([d], dtype=np.float16).tobytes() + q.tobytes()
    return out


def q8_values(b):
    vals = []
    for i in range(0, len(b), 34):
        d = float(np.frombuffer(b[i:i + 2], dtype=np.float16)[0])
        vals += [d * float(q) for q in np.frombuffer(b[i + 2:i + 34], dtype=np.int8)]
    return vals


def tensor(name, shape, gt):
    """(name, ggml dims, type, bytes) and the decoded values (or None)."""
    x = rng.standard_normal(shape) * 3
    dims = list(reversed(shape))
    if gt == 0:
        raw = x.astype("<f4").tobytes(); vals = x.astype(np.float32).astype(np.float64).reshape(-1)
    elif gt == 1:
        raw = x.astype("<f2").tobytes(); vals = x.astype(np.float16).astype(np.float64).reshape(-1)
    elif gt == 28:
        raw = x.astype("<f8").tobytes(); vals = x.reshape(-1)
    elif gt == 30:
        u = (x.astype("<f4").view("<u4") >> 16).astype("<u2")
        raw = u.tobytes(); vals = (u.astype("<u4") << 16).view("<f4").astype(np.float64)
    elif gt == 8:
        raw = q8_bytes(x); vals = np.array(q8_values(raw))
    elif gt == 2:  # q4_0: parses, decoding is refused
        raw = bytes(rng.integers(0, 256, x.size // 32 * 18, dtype=np.uint8)); vals = None
    return (name, dims, gt, raw), vals


def write(name, data, want):
    open(os.path.join(D, name + ".gguf"), "wb").write(data)
    open(os.path.join(D, name + ".want"), "w").write(want + "\n")


def valid(name, kvs, specs, alignment=32, version=3):
    ts, vals = [], []
    for nm, shape, gt in specs:
        t, v = tensor(nm, shape, gt)
        ts.append(t); vals.append(v)
    if alignment != 32:
        kvs = kvs + [("general.alignment", T_U32, alignment)]
    data = gguf_bytes(kvs, ts, alignment=alignment, version=version)
    lines = ["ok", f"version {version}", f"keys {len(kvs)}"]
    for k, t, v in kvs:
        lines.append(f"key {hexs(k)} {t} {want_value(t, v)}")
    lines.append(f"tensors {len(ts)}")
    for (nm, dims, gt, raw), v in zip(ts, vals):
        lines.append(f"tensor {hexs(nm)} {gt} {len(raw)} " + ",".join(map(str, dims)))
        lines.append("values " + (" ".join(r(x) for x in v) if v is not None else "refused"))
    write(name, data, "\n".join(lines))
    return data


meta = [("general.architecture", T_STR, "test"), ("general.name", T_STR, "Résidu ∑ 🚀"),
        ("t.u8", T_U8, 255), ("t.i8", T_I8, -128), ("t.u16", T_U16, 65535), ("t.i16", T_I16, -32768),
        ("t.u32", T_U32, 4294967295), ("t.i32", T_I32, -2147483648), ("t.f32", T_F32, 0.1),
        ("t.bool", T_BOOL, True), ("t.u64", T_U64, 2 ** 63 - 1), ("t.i64", T_I64, -2 ** 63), ("t.f64", T_F64, -1.5e-300),
        ("t.empty", T_STR, ""),
        ("t.arr.u8", T_ARR, (T_U8, [0, 1, 254, 255])), ("t.arr.i32", T_ARR, (T_I32, [-5, 7, 2 ** 31 - 1])),
        ("t.arr.f32", T_ARR, (T_F32, [1.0, -0.25, 3.0e38])), ("t.arr.str", T_ARR, (T_STR, ["a", "", "ü", "tokens"])),
        ("t.arr.bool", T_ARR, (T_BOOL, [True, False, True])), ("t.arr.empty", T_ARR, (T_I64, [])),
        ("t.arr.nested", T_ARR, (T_ARR, [(T_U8, [1, 2]), (T_STR, ["x"])]))]
base = valid("valid_all_types", meta, [("w.f32", (3, 5), 0), ("w.f16", (2, 9), 1), ("w.bf16", (4,), 30),
                                       ("w.f64", (2, 2, 3), 28), ("w.q8", (2, 64), 8), ("w.q4", (1, 32), 2)])
valid("valid_align64_v2", [("general.architecture", T_STR, "x")], [("a", (7,), 0), ("b", (3, 3), 1)], alignment=64, version=2)
valid("valid_no_tensors", [("k", T_U32, 1)], [])
valid("valid_empty", [], [])
valid("valid_4d", [], [("t4", (2, 1, 3, 2), 0), ("zero", (0, 4), 0)])


def bad(name, data, phrase):
    write(name, data, "err " + phrase)


def hdr(nt, nkv, version=3):
    return b"GGUF" + struct.pack("<IQQ", version, nt, nkv)


def s(x):
    b = x if isinstance(x, bytes) else x.encode()
    return struct.pack("<Q", len(b)) + b


ok1 = gguf_bytes([("a", T_U32, 1)], [("t", [4], 0, b"\0" * 16)])
bad("bad_too_short", b"GGUF" + b"\0" * 10, "too short")
bad("bad_magic", b"GGUG" + ok1[4:], "bad magic")
bad("bad_version_1", ok1[:4] + struct.pack("<I", 1) + ok1[8:], "unsupported version")
bad("bad_version_4", ok1[:4] + struct.pack("<I", 4) + ok1[8:], "unsupported version")
bad("bad_kv_count", hdr(0, 2 ** 40) + b"\0" * 40, "keys cannot fit")
bad("bad_kv_count_64", hdr(0, 2 ** 64 - 1) + b"\0" * 40, "63 bits")
bad("bad_tensor_count", hdr(2 ** 30, 0) + b"\0" * 40, "tensors cannot fit")
bad("bad_key_length", hdr(0, 1) + struct.pack("<Q", 10 ** 9) + b"abc" + b"\0" * 8, "runs past the end")
bad("bad_key_utf8", hdr(0, 1) + s(b"\xc3\x28") + struct.pack("<IB", T_U8, 1), "not UTF-8")
bad("bad_key_overlong", hdr(0, 1) + s(b"\xc0\xaf") + struct.pack("<IB", T_U8, 1), "not UTF-8")
bad("bad_key_surrogate", hdr(0, 1) + s(b"\xed\xa0\x80") + struct.pack("<IB", T_U8, 1), "not UTF-8")
bad("bad_key_truncated_utf8", hdr(0, 1) + s(b"ab\xe2\x82") + struct.pack("<IB", T_U8, 1), "not UTF-8")
bad("bad_string_nul", hdr(0, 1) + s("k") + struct.pack("<I", T_STR) + s(b"a\0b"), "without NUL")
bad("bad_duplicate_key", hdr(0, 2) + s("k") + struct.pack("<IB", T_U8, 1) + s("k") + struct.pack("<IB", T_U8, 2) + b"\0" * 8, "duplicate key")
bad("bad_value_type", hdr(0, 1) + s("k") + struct.pack("<IB", 13, 0) + b"\0" * 8, "unknown value type")
bad("bad_value_truncated", hdr(0, 1) + s("k") + struct.pack("<I", T_U64) + b"\1\2", "runs past the end")
bad("bad_bool", hdr(0, 1) + s("k") + struct.pack("<IB", T_BOOL, 2) + b"\0" * 8, "bool at")
bad("bad_bool_array", hdr(0, 1) + s("k") + struct.pack("<IIQ", T_ARR, T_BOOL, 2) + b"\1\3" + b"\0" * 8, "bool array")
bad("bad_array_count", hdr(0, 1) + s("k") + struct.pack("<IIQ", T_ARR, T_U32, 2 ** 40) + b"\0" * 16, "runs past the end")
bad("bad_array_type", hdr(0, 1) + s("k") + struct.pack("<IIQ", T_ARR, 77, 1) + b"\0" * 16, "unknown array element type")
nest = struct.pack("<I", T_ARR)
for _ in range(9):
    nest += struct.pack("<IQ", T_ARR, 1)
nest += struct.pack("<IQ", T_U8, 0)
bad("bad_nested_depth", hdr(0, 1) + s("k") + nest + b"\0" * 8, "nested more than 8")
bad("bad_u64_value", hdr(0, 1) + s("k") + struct.pack("<IQ", T_U64, 2 ** 63) + b"\0" * 8, "63 bits")
bad("bad_u64_array", hdr(0, 1) + s("k") + struct.pack("<IIQQ", T_ARR, T_U64, 1, 2 ** 64 - 1) + b"\0" * 8, "63 bits")
bad("bad_alignment_value", gguf_bytes([("general.alignment", T_U32, 48)], []), "power of two")
bad("bad_alignment_zero", gguf_bytes([("general.alignment", T_U32, 0)], []), "power of two")
bad("bad_alignment_type", gguf_bytes([("general.alignment", T_U64, 32)], []), "not a u32")


def tinfo(name, dims, gt, off):
    return s(name) + struct.pack("<I", len(dims)) + b"".join(struct.pack("<Q", d) for d in dims) + struct.pack("<IQ", gt, off)


def tfile(infos, data=b"\0" * 256):
    b = hdr(len(infos), 0) + b"".join(infos)
    b += b"\0" * ((-len(b)) % 32)
    return b + data


bad("bad_tensor_name_long", tfile([tinfo("n" * 64, [4], 0, 0)]), "longer than 63")
bad("bad_tensor_dims_0", tfile([tinfo("t", [], 0, 0)]), "dimensions")
bad("bad_tensor_dims_5", tfile([tinfo("t", [1, 1, 1, 1, 1], 0, 0)]), "dimensions")
bad("bad_tensor_type", tfile([tinfo("t", [4], 4, 0)]), "unknown ggml type")
bad("bad_tensor_type_big", tfile([tinfo("t", [4], 1000, 0)]), "unknown ggml type")
bad("bad_tensor_block", tfile([tinfo("t", [33, 2], 8, 0)]), "block size")
bad("bad_tensor_overflow", tfile([tinfo("t", [2 ** 31, 2 ** 31, 4], 0, 0)]), "2^62")
bad("bad_tensor_dim_64", tfile([tinfo("t", [2 ** 63], 0, 0)]), "63 bits")
bad("bad_tensor_offset_gap", tfile([tinfo("a", [4], 0, 0), tinfo("b", [4], 0, 64)]), "expected")
bad("bad_tensor_offset_overlap", tfile([tinfo("a", [16], 0, 0), tinfo("b", [4], 0, 32)]), "expected")
bad("bad_tensor_offset_first", tfile([tinfo("a", [4], 0, 32)]), "expected")
bad("bad_tensor_duplicate", tfile([tinfo("a", [8], 0, 0), tinfo("a", [8], 0, 32)]), "duplicate tensor name")
bad("bad_tensor_data_short", tfile([tinfo("a", [100], 0, 0)], data=b"\0" * 380), "data section needs")
bad("bad_tensor_data_huge", tfile([tinfo("a", [2 ** 40], 0, 0)]), "do not fit in the file")
bad("bad_tensor_info_truncated", (hdr(1, 0) + s("t") + struct.pack("<I", 2) + struct.pack("<Q", 4)), "cannot fit")
bad("bad_tensor_info_cut", hdr(1, 0) + s("t") + struct.pack("<I", 4) + struct.pack("<QQQ", 4, 1, 1) + b"\0" * 4, "runs past the end")
print(f"{len([f for f in os.listdir(D) if f.endswith('.gguf')])} files in {D}")
