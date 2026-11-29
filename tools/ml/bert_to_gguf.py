#!/usr/bin/env python3
"""Convert a Hugging Face BERT model (a sentence-transformers or
transformers directory: config.json, model.safetensors, vocab.txt) to GGUF
for lib/bert.resid.

    tools/ml/bert_to_gguf.py DIR OUT.gguf [--type f32|f16|q8_0] [--license SPDX] [--source URL]

The output follows llama.cpp's BERT layout, so either program reads the
other's files: `general.architecture` "bert"; hyperparameters under
`bert.*` (context_length, embedding_length, feed_forward_length,
block_count, attention.head_count, attention.layer_norm_epsilon,
attention.causal, pooling_type: 1 mean, 2 CLS, from 1_Pooling/config.json);
the vocabulary as `tokenizer.ggml.tokens` in llama.cpp's phantom-space
form (U+2581 before a token that starts a word, "##" dropped from a
continuation, bracketed specials as they are) with token types and the
special ids; and the tensors renamed (embeddings.word_embeddings ->
token_embd, encoder.layer.N.attention.self.query -> blk.N.attn_q, ...).
Two keys are this converter's own: `bert.max_seq_length`
(sentence_bert_config.json's max_seq_length, the longest input
sentence-transformers feeds the model) and `bert.tokenizer.lowercase`
(tokenizer_config.json's do_lower_case). The licence and source, when
given, go in `general.license` and `general.source.url`.

--type sets how weight matrices are stored (embeddings included): f32 (the
default, exact), f16, or q8_0 (ggml's blocks of 32, for matrices whose
rows are whole blocks). Biases and norms stay f32. The pooler is dropped
(sentence-transformers does not use it). Needs numpy; safetensors files
are read directly (F32, F16 and BF16 tensors).
"""
import argparse
import json
import os
import struct
import sys

import numpy as np

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "tests", "ml"))
from gguf_writer import gguf_bytes, T_U32, T_I32, T_F32, T_BOOL, T_STR, T_ARR  # noqa: E402


def read_safetensors(path):
    """name -> float32 numpy array, from a .safetensors file."""
    b = open(path, "rb").read()
    n = struct.unpack("<Q", b[:8])[0]
    head = json.loads(b[8:8 + n])
    base = 8 + n
    out = {}
    for name, info in head.items():
        if name == "__metadata__":
            continue
        s, e = info["data_offsets"]
        raw = b[base + s:base + e]
        dt = info["dtype"]
        if dt == "F32":
            a = np.frombuffer(raw, "<f4")
        elif dt == "F16":
            a = np.frombuffer(raw, "<f2").astype(np.float32)
        elif dt == "BF16":
            a = (np.frombuffer(raw, "<u2").astype(np.uint32) << 16).view(np.float32)
        else:
            continue  # position_ids (I64) and the like
        out[name] = a.reshape(info["shape"]).astype(np.float32)
    return out


def q8_0(x):
    """ggml q8_0 blocks of a float32 matrix whose rows are whole blocks:
    per 32 values an f16 scale d = max|x| / 127 and int8 round(x / d),
    rounding half away from zero in float32 as ggml's reference does."""
    blk = x.astype(np.float32).reshape(-1, 32)
    d = (np.abs(blk).max(axis=1) / np.float32(127.0)).astype(np.float32)
    idd = np.where(d == 0, np.float32(0.0), np.float32(1.0) / np.where(d == 0, np.float32(1.0), d)).astype(np.float32)
    v = (blk * idd[:, None]).astype(np.float32)
    q = np.clip(np.sign(v) * np.floor(np.abs(v) + np.float32(0.5)), -128, 127).astype(np.int8)
    rec = np.zeros(len(blk), dtype=[("d", "<f2"), ("q", "i1", 32)])
    rec["d"] = d.astype(np.float16)
    rec["q"] = q
    return rec.tobytes()


def tensor_entry(name, a, kind):
    """(name, ggml dims, type, bytes) for a numpy array (numpy order)."""
    dims = list(reversed(a.shape))
    if a.ndim == 2 and kind == "q8_0" and a.shape[1] % 32 == 0:
        return (name, dims, 8, q8_0(a))
    if a.ndim == 2 and kind == "f16":
        return (name, dims, 1, a.astype("<f2").tobytes())
    return (name, dims, 0, a.astype("<f4").tobytes())


def rename(n):
    for p in ("bert.", "model."):
        if n.startswith(p):
            n = n[len(p):]
    fixed = {
        "embeddings.word_embeddings.weight": "token_embd.weight",
        "embeddings.token_type_embeddings.weight": "token_types.weight",
        "embeddings.position_embeddings.weight": "position_embd.weight",
        "embeddings.LayerNorm.weight": "token_embd_norm.weight",
        "embeddings.LayerNorm.bias": "token_embd_norm.bias",
    }
    if n in fixed:
        return fixed[n]
    if not n.startswith("encoder.layer."):
        return None
    rest = n[len("encoder.layer."):]
    i, sub = rest.split(".", 1)
    parts = {
        "attention.self.query": "attn_q", "attention.self.key": "attn_k", "attention.self.value": "attn_v",
        "attention.output.dense": "attn_output", "attention.output.LayerNorm": "attn_output_norm",
        "intermediate.dense": "ffn_up", "output.dense": "ffn_down", "output.LayerNorm": "layer_output_norm",
    }
    for k, v in parts.items():
        if sub.startswith(k + "."):
            return f"blk.{i}.{v}.{sub[len(k) + 1:]}"
    return None


def phantom(tok):
    if tok.startswith("[") and tok.endswith("]"):
        return tok
    if tok.startswith("##"):
        return tok[2:]
    return "▁" + tok


def jload(d, name, default=None):
    p = os.path.join(d, name)
    return json.load(open(p)) if os.path.exists(p) else default


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("dir")
    ap.add_argument("out")
    ap.add_argument("--type", default="f32", choices=["f32", "f16", "q8_0"])
    ap.add_argument("--license")
    ap.add_argument("--source")
    a = ap.parse_args()
    cfg = jload(a.dir, "config.json")
    if cfg is None or cfg.get("model_type") not in ("bert", None):
        sys.exit("not a BERT model (config.json model_type)")
    pool = jload(a.dir, "1_Pooling/config.json", {"pooling_mode_mean_tokens": True})
    if pool.get("pooling_mode_cls_token"):
        pooling = 2
    elif pool.get("pooling_mode_mean_tokens"):
        pooling = 1
    else:
        sys.exit("pooling: only mean and CLS pooling are supported")
    st = jload(a.dir, "sentence_bert_config.json", {})
    tcfg = jload(a.dir, "tokenizer_config.json", {})
    max_seq = min(int(st.get("max_seq_length", cfg["max_position_embeddings"])), cfg["max_position_embeddings"])
    lower = bool(tcfg.get("do_lower_case", True))
    vocab = open(os.path.join(a.dir, "vocab.txt"), encoding="utf-8").read().split("\n")
    if vocab and vocab[-1] == "":
        vocab = vocab[:-1]
    vocab = [v.rstrip("\r") for v in vocab]
    ids = {t: i for i, t in enumerate(vocab)}
    W = read_safetensors(os.path.join(a.dir, "model.safetensors"))
    tensors = []
    for n in sorted(W, key=lambda k: (rename(k) or "", k)):
        g = rename(n)
        if g is None:
            continue
        tensors.append(tensor_entry(g, W[n], a.type))
    want = {"token_embd.weight", "token_types.weight", "position_embd.weight", "token_embd_norm.weight"}
    if not want <= {t[0] for t in tensors}:
        sys.exit(f"missing tensors: {sorted(want - {t[0] for t in tensors})}")
    if len(vocab) != W[[k for k in W if k.endswith("word_embeddings.weight")][0]].shape[0]:
        sys.exit("vocab.txt and the word embeddings disagree on the vocabulary size")
    ttype = [3 if (t.startswith("[") and t.endswith("]") and t in ("[CLS]", "[SEP]", "[PAD]", "[MASK]")) else (2 if t == "[UNK]" else 1) for t in vocab]
    kvs = [("general.architecture", T_STR, "bert"),
           ("general.name", T_STR, os.path.basename(os.path.normpath(a.dir)))]
    if a.license:
        kvs.append(("general.license", T_STR, a.license))
    if a.source:
        kvs.append(("general.source.url", T_STR, a.source))
    kvs += [("bert.context_length", T_U32, cfg["max_position_embeddings"]),
            ("bert.embedding_length", T_U32, cfg["hidden_size"]),
            ("bert.feed_forward_length", T_U32, cfg["intermediate_size"]),
            ("bert.block_count", T_U32, cfg["num_hidden_layers"]),
            ("bert.attention.head_count", T_U32, cfg["num_attention_heads"]),
            ("bert.attention.layer_norm_epsilon", T_F32, float(cfg.get("layer_norm_eps", 1e-12))),
            ("bert.attention.causal", T_BOOL, False),
            ("bert.pooling_type", T_U32, pooling),
            ("bert.max_seq_length", T_U32, max_seq),
            ("bert.tokenizer.lowercase", T_BOOL, lower),
            ("tokenizer.ggml.model", T_STR, "bert"),
            ("tokenizer.ggml.tokens", T_ARR, (T_STR, [phantom(t) for t in vocab])),
            ("tokenizer.ggml.token_type", T_ARR, (T_I32, ttype)),
            ("tokenizer.ggml.token_type_count", T_U32, cfg.get("type_vocab_size", 2))]
    for key, tok in [("unknown", "[UNK]"), ("seperator", "[SEP]"), ("padding", "[PAD]"), ("cls", "[CLS]"), ("mask", "[MASK]")]:
        if tok in ids:
            kvs.append((f"tokenizer.ggml.{key}_token_id", T_U32, ids[tok]))
    open(a.out, "wb").write(gguf_bytes(kvs, tensors))
    print(f"{a.out}: {len(tensors)} tensors ({a.type}), vocab {len(vocab)}, {cfg['num_hidden_layers']} layers, "
          f"d={cfg['hidden_size']}, pooling {'cls' if pooling == 2 else 'mean'}, max_seq {max_seq}")


if __name__ == "__main__":
    main()
