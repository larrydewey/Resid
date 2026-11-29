#!/usr/bin/env python3
"""Convert a whisper.cpp model (ggml-*.bin, its pre-GGUF "ggml" format) to
GGUF for lib/whisper.resid.

    tools/ml/whisper_to_gguf.py ggml-tiny.en.bin whisper-tiny.en.gguf

The input layout (whisper.cpp's models/convert-pt-to-ggml.py): magic
0x67676d6c, eleven i32 hyperparameters, the mel filterbank (n_mel, n_fft,
f32 values), the vocabulary (count, then length-prefixed byte strings),
then tensors until the end (n_dims, name length, type, ne0.., name, data;
type 0 f32, 1 f16). The output keeps every tensor as it is (same type,
same ggml dimension order), stores the filterbank as the f32 tensor
`mel_filters` [n_mel, n_fft] and the vocabulary as two arrays,
`whisper.vocab.bytes` (u8, every token's bytes back to back) and
`whisper.vocab.lengths` (u32), since tokens are bytes, not always UTF-8.
Only the standard library is used.
"""
import struct
import sys

sys.path.insert(0, __import__("os").path.join(__import__("os").path.dirname(__import__("os").path.abspath(__file__)), "..", "..", "tests", "ml"))
from gguf_writer import gguf_bytes, T_U8, T_U32, T_STR, T_ARR  # noqa: E402

HP = ["n_vocab", "n_audio_ctx", "n_audio_state", "n_audio_head", "n_audio_layer",
      "n_text_ctx", "n_text_state", "n_text_head", "n_text_layer", "n_mels", "ftype"]


def main(src, dst):
    b = open(src, "rb").read()
    p = 0

    def take(n):
        nonlocal p
        if p + n > len(b):
            raise SystemExit(f"truncated at {p}")
        r = b[p:p + n]
        p += n
        return r

    if struct.unpack("<I", take(4))[0] != 0x67676d6c:
        raise SystemExit("not a whisper.cpp ggml file")
    hp = dict(zip(HP, struct.unpack("<11i", take(44))))
    n_mel, n_fft = struct.unpack("<ii", take(8))
    filt = take(4 * n_mel * n_fft)
    nv = struct.unpack("<i", take(4))[0]
    toks = []
    for _ in range(nv):
        n = struct.unpack("<I", take(4))[0]
        toks.append(take(n))
    tensors = [("mel_filters", [n_fft, n_mel], 0, filt)]
    while p < len(b):
        nd, nl, tt = struct.unpack("<iii", take(12))
        ne = list(struct.unpack(f"<{nd}i", take(4 * nd)))
        name = take(nl).decode()
        n = 1
        for d in ne:
            n *= d
        size = {0: 4, 1: 2}[tt]
        tensors.append((name, ne, tt, take(n * size)))
    kvs = [("general.architecture", T_STR, "whisper"),
           ("general.name", T_STR, src.rsplit("/", 1)[-1])]
    for k in HP:
        kvs.append((f"whisper.{k}", T_U32, hp[k]))
    kvs.append(("whisper.vocab.bytes", T_ARR, (T_U8, list(b"".join(toks)))))
    kvs.append(("whisper.vocab.lengths", T_ARR, (T_U32, [len(t) for t in toks])))
    open(dst, "wb").write(gguf_bytes(kvs, tensors))
    print(f"{dst}: {len(tensors)} tensors, vocab {nv}, " + ", ".join(f"{k}={hp[k]}" for k in HP))


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
