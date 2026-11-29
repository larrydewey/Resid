"""A float64 numpy reimplementation of a BERT sentence encoder (Hugging
Face transformers' BertModel, then sentence-transformers' Pooling and
Normalize) for checking lib/bert.resid.

Weights come as a dict in lib/bert.resid's (llama.cpp's) names, numpy
arrays in PyTorch's shapes: token_embd.weight [V, D], position_embd.weight,
token_types.weight, token_embd_norm.{weight,bias}, and per layer
blk.N.{attn_q, attn_k, attn_v, attn_output, ffn_up, ffn_down}.{weight,bias}
and blk.N.{attn_output_norm, layer_output_norm}.{weight,bias}.
"""
import math

import numpy as np

_erf = np.vectorize(math.erf)


def gelu(x):
    """The exact GELU (transformers' "gelu"): x / 2 (1 + erf(x / sqrt 2))."""
    return 0.5 * x * (1.0 + _erf(x / math.sqrt(2.0)))


def layernorm(x, g, b, eps):
    m = x.mean(-1, keepdims=True)
    v = ((x - m) ** 2).mean(-1, keepdims=True)
    return (x - m) / np.sqrt(v + eps) * g + b


def softmax(x):
    e = np.exp(x - x.max(-1, keepdims=True))
    return e / e.sum(-1, keepdims=True)


def hidden(ids, W, hp):
    """The last layer's token vectors [T, D] for input ids (one text, no
    padding, token type 0)."""
    T = len(ids)
    x = W["token_embd.weight"][ids] + W["position_embd.weight"][:T] + W["token_types.weight"][0]
    x = layernorm(x, W["token_embd_norm.weight"], W["token_embd_norm.bias"], hp["eps"])
    H = hp["n_head"]
    D = x.shape[1]
    dh = D // H
    for i in range(hp["n_layer"]):
        p = f"blk.{i}."

        def lin(a, n):
            return a @ W[p + n + ".weight"].T + W[p + n + ".bias"]
        q, k, v = lin(x, "attn_q"), lin(x, "attn_k"), lin(x, "attn_v")
        heads = []
        for h in range(H):
            s = slice(h * dh, (h + 1) * dh)
            a = softmax(q[:, s] @ k[:, s].T / math.sqrt(dh))
            heads.append(a @ v[:, s])
        att = lin(np.concatenate(heads, axis=1), "attn_output")
        x = layernorm(x + att, W[p + "attn_output_norm.weight"], W[p + "attn_output_norm.bias"], hp["eps"])
        f = lin(gelu(lin(x, "ffn_up")), "ffn_down")
        x = layernorm(x + f, W[p + "layer_output_norm.weight"], W[p + "layer_output_norm.bias"], hp["eps"])
    return x


def pool(h, pooling):
    """Mean of the token vectors (1) or the [CLS] vector (2)."""
    return h[0] if pooling == 2 else h.mean(axis=0)


def normalize(v):
    """sentence-transformers' Normalize (torch's F.normalize, eps 1e-12)."""
    return v / max(np.sqrt((v * v).sum()), 1e-12)


def embed(ids, W, hp):
    return normalize(pool(hidden(ids, W, hp), hp["pooling"]))
