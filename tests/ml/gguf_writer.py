"""A small GGUF (v3) writer for the tests in this directory.

Independent of lib/gguf.resid: it follows the format description in ggml's
docs/gguf.md (header, typed key/value metadata, tensor descriptions,
tensor data aligned to `general.alignment`, default 32). Values are given
as (type_code, value) pairs; tensors as (name, numpy array, ggml_type)
with data already encoded by the caller when the type is quantized.
"""
import struct

T_U8, T_I8, T_U16, T_I16, T_U32, T_I32, T_F32, T_BOOL, T_STR, T_ARR, T_U64, T_I64, T_F64 = range(13)
_FMT = {T_U8: "<B", T_I8: "<b", T_U16: "<H", T_I16: "<h", T_U32: "<I", T_I32: "<i",
        T_F32: "<f", T_BOOL: "<?", T_U64: "<Q", T_I64: "<q", T_F64: "<d"}


def _str(s):
    b = s.encode("utf-8") if isinstance(s, str) else bytes(s)
    return struct.pack("<Q", len(b)) + b


def _val(t, v):
    if t == T_STR:
        return _str(v)
    if t == T_ARR:
        et, items = v
        out = struct.pack("<IQ", et, len(items))
        for x in items:
            out += _val(et, x)
        return out
    return struct.pack(_FMT[t], v)


def gguf_bytes(kvs, tensors, alignment=32, version=3):
    """kvs: list of (key, type, value); tensors: list of (name, dims_ne0_first,
    ggml_type, raw_data_bytes). Returns the file as bytes."""
    out = bytearray(b"GGUF" + struct.pack("<IQQ", version, len(tensors), len(kvs)))
    for k, t, v in kvs:
        out += _str(k) + struct.pack("<I", t) + _val(t, v)
    off = 0
    offs = []
    for name, dims, gt, data in tensors:
        offs.append(off)
        off += len(data)
        off = (off + alignment - 1) // alignment * alignment
    for (name, dims, gt, data), o in zip(tensors, offs):
        out += _str(name) + struct.pack("<I", len(dims)) + b"".join(struct.pack("<Q", d) for d in dims)
        out += struct.pack("<IQ", gt, o)
    out += b"\0" * ((-len(out)) % alignment)
    base = len(out)
    for (name, dims, gt, data), o in zip(tensors, offs):
        out += b"\0" * (base + o - len(out))
        out += data
    out += b"\0" * ((-len(out)) % alignment)
    return bytes(out)
