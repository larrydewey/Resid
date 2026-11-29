#!/usr/bin/env python3
"""Generates tests/ml/vectors/bert/ for bertprobe.resid.

    python3 tests/ml/gen_bert.py [--vocab DIR] [--model DIR NAME ...]

Always: two BERT models with random weights (tiny dimensions, every tensor
of the real layout; one mean-pooled with f16 embeddings and mixed f16 /
q8_0 / bf16 / f32 matrices, one CLS-pooled with q8_0 embeddings), and for
a set of texts their token ids (Hugging Face `tokenizers`, the tokenizer
transformers runs, over the same tiny vocabulary) and the float64 numpy
reference's last hidden layer, pooled vector and embedding (bert_ref.py),
computed from the weights as stored, so both sides start from the same
numbers.

--vocab DIR: DIR/vocab.txt (the uncased BERT vocabulary, Apache-2.0, from
google-research/bert, as all-MiniLM-L6-v2 and bge-small-en-v1.5 ship it)
is copied to vectors/bert/vocab.txt, and a few hundred texts -- written
ones and random strings drawn from many scripts, marks, symbols and
controls -- go to token_texts.txt with their ids from `tokenizers` in
tokens.txt.

--model DIR NAME: a real sentence-transformers model. The texts in
model_texts.txt (24 of them, one cut at the model's max_seq_length) get
their ids and embeddings in NAME.ref, from sentence-transformers when it is
installed, else from bert_ref.py. When both are available they are
compared and the smallest cosine printed. The weights are not written:
run.sh compares a converted model (RESID_BERT_MODELS) with NAME.ref.

Needs numpy and tokenizers; sentence-transformers and torch optionally.
"""
import argparse
import json
import os
import random
import shutil
import struct
import sys

import numpy as np
from tokenizers import Tokenizer, models, normalizers, pre_tokenizers

from gguf_writer import gguf_bytes, T_U32, T_F32, T_BOOL, T_STR, T_ARR
import bert_ref as R

HERE = os.path.dirname(os.path.abspath(__file__))
D = os.path.join(HERE, "vectors", "bert")
os.makedirs(D, exist_ok=True)
sys.path.insert(0, os.path.join(HERE, "..", "..", "tools", "ml"))
import bert_to_gguf as C  # noqa: E402


def hf_tokenizer(vocab, max_len):
    t = Tokenizer(models.WordPiece({w: i for i, w in enumerate(vocab)}, unk_token="[UNK]", max_input_chars_per_word=100))
    t.normalizer = normalizers.BertNormalizer(clean_text=True, handle_chinese_chars=True, strip_accents=None, lowercase=True)
    t.pre_tokenizer = pre_tokenizers.BertPreTokenizer()
    t.enable_truncation(max_len)
    return t


def ids_of(tok, vocab, text):
    """[CLS] wordpieces [SEP], cut as sentence-transformers cuts."""
    pieces = tok.encode(text, add_special_tokens=False).ids
    return [vocab.index("[CLS]")] + pieces[:tok.truncation["max_length"] - 2] + [vocab.index("[SEP]")]


def line(k, a):
    return k + " " + " ".join(repr(float(x)) for x in np.asarray(a).reshape(-1))


def ints(k, xs):
    return k + " " + " ".join(str(x) for x in xs)


# ─── tiny random models ─────────────────────────────────────────────
TINY_WORDS = ["the", "cat", "sat", "on", "mat", "journal", "today", "i", "felt", "happy", "sad", "walk", "park",
              "cafe", "naive", "rain", "sun", "##s", "##ing", "##ed", "##ly", "un", "##want", "##able", "東", "京"]
TINY_VOCAB = (["[PAD]", "[UNK]", "[CLS]", "[SEP]", "[MASK]"] + list("abcdefghijklmnopqrstuvwxyz0123456789")
              + ["##" + c for c in "abcdefghijklmnopqrstuvwxyz0123456789"] + list(".,!?'-:;()\"") + TINY_WORDS)
TINY_TEXTS = ["The cat sat on the mat.", "Today I felt happy, walking in the park!", "Naïve café: unwantable rain?",
              "東京 sun", "xyzzy unknownword", "a", "", "It rained (heavily) and I walked; then the sun came out again.",
              "SHOUTING TEXT, in capitals!!!", "numbers 12 345 and 6789"]
HP = dict(n_ctx=32, d=32, heads=4, layers=2, ff=64, types=2, max_seq=16, eps=1e-12)
rng = np.random.default_rng(20261129)


def f16(x):
    return x.astype(np.float16).astype(np.float64)


def bf16(x):
    u = x.astype(np.float32).view(np.uint32)
    u = ((u + 0x7FFF + ((u >> 16) & 1)) >> 16).astype(np.uint16)  # round to nearest even
    return u, (u.astype(np.uint32) << 16).view(np.float32).astype(np.float64)


def q8(x):
    raw = C.q8_0(x)
    rec = np.frombuffer(raw, dtype=[("d", "<f2"), ("q", "i1", 32)])
    val = (rec["d"].astype(np.float64)[:, None] * rec["q"].astype(np.float64)).reshape(x.shape)
    return raw, val


def tiny_model(name, pooling, emb_kind, kinds):
    """Writes vectors/bert/NAME.gguf; returns the weights as stored."""
    d, ff = HP["d"], HP["ff"]
    tensors, W = [], {}

    def add(n, shape, kind, scale=0.3, offset=0.0):
        x = rng.standard_normal(shape) * scale + offset
        if kind == "f16":
            raw, val, gt = x.astype("<f2").tobytes(), f16(x), 1
        elif kind == "q8":
            raw, val = q8(x)
            gt = 8
        elif kind == "bf16":
            u, val = bf16(x)
            raw, gt = u.astype("<u2").tobytes(), 30
        else:
            raw, val, gt = x.astype("<f4").tobytes(), x.astype(np.float32).astype(np.float64), 0
        tensors.append((n, list(reversed(shape)), gt, raw))
        W[n] = val

    add("token_embd.weight", (len(TINY_VOCAB), d), emb_kind, 1.0)
    add("position_embd.weight", (HP["n_ctx"], d), "f32", 0.5)
    add("token_types.weight", (HP["types"], d), "f32", 0.5)
    add("token_embd_norm.weight", (d,), "f32", 0.2, 1.0)
    add("token_embd_norm.bias", (d,), "f32", 0.1)
    for i in range(HP["layers"]):
        p = f"blk.{i}."
        for j, (n, rows, cols) in enumerate([("attn_q", d, d), ("attn_k", d, d), ("attn_v", d, d), ("attn_output", d, d),
                                              ("ffn_up", ff, d), ("ffn_down", d, ff)]):
            add(p + n + ".weight", (rows, cols), kinds[(i + j) % len(kinds)])
            add(p + n + ".bias", (rows,), "f32", 0.1)
        for n in ["attn_output_norm", "layer_output_norm"]:
            add(p + n + ".weight", (d,), "f32", 0.2, 1.0)
            add(p + n + ".bias", (d,), "f32", 0.1)
    kvs = [("general.architecture", T_STR, "bert"), ("general.name", T_STR, name),
           ("bert.context_length", T_U32, HP["n_ctx"]), ("bert.embedding_length", T_U32, d),
           ("bert.feed_forward_length", T_U32, ff), ("bert.block_count", T_U32, HP["layers"]),
           ("bert.attention.head_count", T_U32, HP["heads"]),
           ("bert.attention.layer_norm_epsilon", T_F32, HP["eps"]), ("bert.attention.causal", T_BOOL, False),
           ("bert.pooling_type", T_U32, pooling), ("bert.max_seq_length", T_U32, HP["max_seq"]),
           ("bert.tokenizer.lowercase", T_BOOL, True), ("tokenizer.ggml.model", T_STR, "bert"),
           ("tokenizer.ggml.tokens", T_ARR, (T_STR, [C.phantom(t) for t in TINY_VOCAB])),
           ("tokenizer.ggml.unknown_token_id", T_U32, 1), ("tokenizer.ggml.seperator_token_id", T_U32, 3),
           ("tokenizer.ggml.padding_token_id", T_U32, 0), ("tokenizer.ggml.cls_token_id", T_U32, 2)]
    open(os.path.join(D, name + ".gguf"), "wb").write(gguf_bytes(kvs, tensors))
    return W


def tiny():
    tok = hf_tokenizer(TINY_VOCAB, 10 ** 6)
    tok.no_truncation()
    eps32 = float(np.float32(HP["eps"]))
    out = []
    for name, pooling, emb, kinds in [("tiny_mean", 1, "f16", ["f16", "q8", "bf16", "f32"]), ("tiny_cls", 2, "q8", ["f32"])]:
        W = tiny_model(name, pooling, emb, kinds)
        hp = dict(eps=eps32, n_head=HP["heads"], n_layer=HP["layers"], pooling=pooling)
        out.append(f"model {name}")
        for t in TINY_TEXTS:
            pieces = tok.encode(t, add_special_tokens=False).ids
            ids = [2] + pieces[:HP["max_seq"] - 2] + [3]
            h = R.hidden(ids, W, hp)
            out += [ints("ids", ids), line("hidden", h), line("pooled", R.pool(h, pooling)), line("emb", R.embed(ids, W, hp))]
    with open(os.path.join(D, "tiny_reference.txt"), "w") as f:
        f.write("\n".join(out) + "\n")
    with open(os.path.join(D, "tiny_texts.txt"), "w") as f:
        f.write("\n".join(TINY_TEXTS) + "\n")
    print(f"tiny_mean.gguf, tiny_cls.gguf: {len(TINY_TEXTS)} texts each")


# ─── the real vocabulary's tokens ───────────────────────────────────
WRITTEN = [
    "Hello, World!", "Naïve café's tokenization isn't un-want-able: 東京 한국어 🙂 straße İstanbul",
    "I woke up at 6:45am, made coffee (two cups!) and wrote three pages.",
    "Résumé, façade, jalapeño, crème brûlée, Ångström, Øresund, Æsir, œuvre.",
    "ΑΒΓΔ αβγδ — Ελληνικά; Русский текст, Ёжик в тумане.", "مرحبا بالعالم", "नमस्ते दुनिया", "สวัสดีชาวโลก",
    "日本語のテキストと漢字、ひらがな、カタカナ。", "中文标点：你好，世界！", "emoji 🎉🎉 party 👩‍👩‍👧 family 🏳️‍🌈 flag",
    "tabs\tand  multiple   spaces", "trailing space ", " leading space", "a" * 120, "supercalifragilisticexpialidocious",
    "$100.00 + 50% = ?? #hashtag @mention http://example.com/path?q=1&r=2", "e-mail: someone@example.org",
    "“curly quotes” and ‘single’ and «guillemets» and „low“", "ﬁ ligature ﬀ ﬃ and ½ ¼ ² ³ ™ ℃ Ⅻ",
    "ＦＵＬＬＷＩＤＴＨ ｌｅｔｔｅｒｓ １２３", "zero​width‌joiner‍test﻿bom", "soft­hyphen",
    "control\u0007bell\u001bescape\u007fdel", "replacement � char", "private  use", "Ǆǅǆ ǈ ǋ ẞ ß ŉ İı",
    "café (combining acute) vs café (precomposed)", "ạ̈ two marks", "　ideographic　space",
    "line separator paragraph", "nbsp here", "Москва 2026 г.", "It's 3 o'clock... isn't it?!",
    "UPPER lower MiXeD", "x" * 101, "ab" * 60, "don't stop—won't stop–can't stop", "…ellipsis…", "§¶†‡•",
    "𝔘𝔫𝔦𝔠𝔬𝔡𝔢 math letters 𝐀𝐁𝐂", "Hangul jamo ᄀᄁᄂ and compat ㄱㄴㄷ", "Thai ไทย and Lao ລາວ",
    "\U0001F970 newer emoji \U0001FAE0", "CJK ext B 𠀀𠀁 and compat 豈更", "Ꭰ Cherokee ꭰ", "Ⓐⓑⓒ ⑴⑵",
]


def random_texts(n, seed):
    rnd = random.Random(seed)
    blocks = [(0x20, 0x7E), (0xA0, 0x24F), (0x250, 0x36F), (0x370, 0x52F), (0x590, 0x6FF), (0x900, 0xDFF),
              (0xE00, 0xEFF), (0x1100, 0x11FF), (0x1E00, 0x1FFF), (0x2000, 0x2BFF), (0x2E80, 0x33FF), (0x3400, 0x4DBF),
              (0x4E00, 0x9FFF), (0xA000, 0xA4CF), (0xAC00, 0xD7A3), (0xF900, 0xFFFD), (0x10000, 0x1013F),
              (0x1D400, 0x1D7FF), (0x1F000, 0x1FAFF), (0x20000, 0x2A6DF), (0x2F800, 0x2FA1F), (0xE0000, 0xE007F),
              (0x1, 0x1F), (0x7F, 0x9F)]
    out = []
    for _ in range(n):
        k = rnd.randint(1, 40)
        cs = []
        for _ in range(k):
            lo, hi = blocks[rnd.randrange(len(blocks))]
            c = rnd.randint(lo, hi)
            if c in (0x0A, 0x0D) or 0xD800 <= c <= 0xDFFF:
                c = 0x20
            cs.append(chr(c))
            if rnd.random() < 0.3:
                cs.append(" ")
        out.append("".join(cs))
    return out


def vocab_tokens(d):
    vocab = [v.rstrip("\r") for v in open(os.path.join(d, "vocab.txt"), encoding="utf-8").read().split("\n")]
    if vocab[-1] == "":
        vocab = vocab[:-1]
    shutil.copyfile(os.path.join(d, "vocab.txt"), os.path.join(D, "vocab.txt"))
    tok = hf_tokenizer(vocab, 512)
    texts = WRITTEN + random_texts(400, 2026)
    with open(os.path.join(D, "token_texts.txt"), "w", encoding="utf-8") as f:
        f.write("\n".join(texts) + "\n")
    with open(os.path.join(D, "tokens.txt"), "w") as f:
        for t in texts:
            f.write(ints("ids", ids_of(tok, vocab, t)) + "\n")
    print(f"vocab.txt ({len(vocab)} tokens), {len(texts)} token texts")


# ─── real models ────────────────────────────────────────────────────
MODEL_TEXTS = [
    "This is an example sentence", "Each sentence is converted",
    "I went for a long walk by the river this morning and felt calm.",
    "Work was stressful today; the deadline moved up again.", "My sister called from Lisbon — she's moving back in June!",
    "Grocery list: eggs, milk, bread, coffee, and apples.", "I can't stop thinking about the argument we had last night.",
    "The kids built a snowman in the garden and named it Gerald.", "Dentist appointment at 3:30pm on Tuesday.",
    "Feeling anxious about the job interview tomorrow.", "We celebrated Mom's 70th birthday with a big family dinner.",
    "Read two chapters of 'The Remains of the Day' before bed.", "Ran 10 km in 52 minutes, a new personal best!",
    "The cat knocked a glass off the table again.", "Thinking about switching careers into teaching.",
    "Rainy Sunday: soup, blankets, and an old movie.", "Café au lait et croissants à Paris, c'était magnifique.",
    "Meeting notes: Q3 roadmap, hiring two engineers, budget review.", "東京への旅行はとても楽しかった。",
    "I miss my grandfather; today would have been his birthday.", "A quick brown fox jumps over the lazy dog.",
    "How do I reset my password?", "", " ".join(["The long entry goes on and on about the day, the weather, the people "
                                                  "I met and the things I worried about."] * 30),
]


def st_embed(d, texts):
    try:
        from sentence_transformers import SentenceTransformer
    except ImportError:
        return None
    m = SentenceTransformer(d, device="cpu")
    return m.encode(texts, normalize_embeddings=True, convert_to_numpy=True).astype(np.float64), m


def real_model(d, name):
    cfg = json.load(open(os.path.join(d, "config.json")))
    pool = C.jload(d, "1_Pooling/config.json", {})
    st = C.jload(d, "sentence_bert_config.json", {})
    pooling = 2 if pool.get("pooling_mode_cls_token") else 1
    max_seq = min(int(st.get("max_seq_length", cfg["max_position_embeddings"])), cfg["max_position_embeddings"])
    vocab = [v.rstrip("\r") for v in open(os.path.join(d, "vocab.txt"), encoding="utf-8").read().split("\n")]
    if vocab[-1] == "":
        vocab = vocab[:-1]
    tok = hf_tokenizer(vocab, max_seq)
    raw = C.read_safetensors(os.path.join(d, "model.safetensors"))
    W = {C.rename(k): v.astype(np.float64) for k, v in raw.items() if C.rename(k)}
    hp = dict(eps=float(np.float32(cfg.get("layer_norm_eps", 1e-12))), n_head=cfg["num_attention_heads"],
              n_layer=cfg["num_hidden_layers"], pooling=pooling)
    ids = [ids_of(tok, vocab, t) for t in MODEL_TEXTS]
    mine = np.stack([R.embed(i, W, hp) for i in ids])
    got = st_embed(d, MODEL_TEXTS)
    if got is not None:
        ref, m = got
        stids = [m.tokenizer(t, truncation=True, max_length=max_seq)["input_ids"] for t in MODEL_TEXTS]
        if stids != ids:
            sys.exit("the token ids differ from sentence-transformers'")
        cos = (ref * mine).sum(1) / np.linalg.norm(ref, axis=1) / np.linalg.norm(mine, axis=1)
        print(f"{name}: numpy reference against sentence-transformers: min cosine {cos.min():.12f}")
        src = "sentence-transformers"
    else:
        ref, src = mine, "bert_ref.py"
    with open(os.path.join(D, "model_texts.txt"), "w", encoding="utf-8") as f:
        f.write("\n".join(MODEL_TEXTS) + "\n")
    with open(os.path.join(D, name + ".ref"), "w") as f:
        f.write(f"# {name}: {len(MODEL_TEXTS)} texts, embeddings from {src}\n")
        for i, e in zip(ids, ref):
            f.write(ints("ids", i) + "\n" + line("emb", e) + "\n")
    print(f"{name}.ref: {len(MODEL_TEXTS)} texts ({src}), longest {max(len(i) for i in ids)} tokens")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--vocab")
    ap.add_argument("--model", nargs=2, action="append", default=[])
    a = ap.parse_args()
    tiny()
    if a.vocab:
        vocab_tokens(a.vocab)
    for d, name in a.model:
        real_model(d, name)


if __name__ == "__main__":
    main()
