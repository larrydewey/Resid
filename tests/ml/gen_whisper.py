#!/usr/bin/env python3
"""Generates tests/ml/vectors/whisper/: a Whisper model with random weights
(tiny dimensions, every tensor of the real layout), a WAV file, and the
float64 numpy reference's mel spectrogram, encoder output, first-step
logits and greedy tokens (whisper_ref.py), for whisperprobe.resid.

Matrices are stored as f16 (as whisper.cpp stores them) and two as q8_0;
the reference computes with the decoded values, so both sides start from
the same numbers. Also written: the Slaney mel filterbank for 80 and 16
mels (a numpy port of librosa.filters.mel) for whisper_mel_filters.

    python3 tests/ml/gen_whisper.py
"""
import math
import os
import struct

import numpy as np

from gguf_writer import gguf_bytes, T_U8, T_U32, T_STR, T_ARR
import whisper_ref as R

HERE = os.path.dirname(os.path.abspath(__file__))
D = os.path.join(HERE, "vectors", "whisper")
os.makedirs(D, exist_ok=True)
rng = np.random.default_rng(20261129)


def mel_filters(sr, n_fft, n_mels):
    """librosa.filters.mel(sr, n_fft, n_mels, htk=False, norm="slaney")."""
    f_sp, min_log_hz, min_log_mel, logstep = 200.0 / 3, 1000.0, 15.0, math.log(6.4) / 27.0

    def hz_to_mel(f):
        return f / f_sp if f < min_log_hz else min_log_mel + math.log(f / min_log_hz) / logstep

    def mel_to_hz(m):
        return f_sp * m if m < min_log_mel else min_log_hz * math.exp(logstep * (m - min_log_mel))
    fft = np.linspace(0, sr / 2, 1 + n_fft // 2)
    mels = np.linspace(hz_to_mel(0.0), hz_to_mel(sr / 2), n_mels + 2)
    mf = np.array([mel_to_hz(m) for m in mels])
    fdiff = np.diff(mf)
    ramps = mf[:, None] - fft[None, :]
    w = np.zeros((n_mels, len(fft)))
    for i in range(n_mels):
        w[i] = np.maximum(0, np.minimum(-ramps[i] / fdiff[i], ramps[i + 2] / fdiff[i + 1]))
    return w * (2.0 / (mf[2:n_mels + 2] - mf[:n_mels]))[:, None]


HP = dict(n_vocab=64, n_audio_ctx=24, n_audio_state=32, n_audio_head=2, n_audio_layer=2, n_text_ctx=16,
          n_text_state=32, n_text_head=2, n_text_layer=2, n_mels=16, ftype=1)
d, nm = HP["n_audio_state"], HP["n_mels"]
tensors, W = [], {}


def q8(x):
    out, vals = b"", []
    for blk in x.reshape(-1, 32):
        dd = np.abs(blk).max() / 127.0
        idd = 0.0 if dd == 0 else 1.0 / dd
        q = np.clip(np.sign(blk * idd) * np.floor(np.abs(blk * idd) + 0.5), -128, 127).astype(np.int8)
        d16 = np.array([dd], dtype=np.float16)
        out += d16.tobytes() + q.tobytes()
        vals.append(float(d16[0]) * q.astype(np.float64))
    return out, np.concatenate(vals).reshape(x.shape)


def add(name, shape, kind, scale=0.3):
    x = rng.standard_normal(shape) * scale
    if kind == "f32":
        raw, val, gt = x.astype("<f4").tobytes(), x.astype(np.float32).astype(np.float64), 0
    elif kind == "f16":
        raw, val, gt = x.astype("<f2").tobytes(), x.astype(np.float16).astype(np.float64), 1
    else:
        raw, val = q8(x)
        gt = 8
    tensors.append((name, list(reversed(shape)), gt, raw))
    W[name] = val


filt = mel_filters(16000, 400, nm)
tensors.append(("mel_filters", [201, nm], 0, filt.astype("<f4").tobytes()))
W["mel_filters"] = filt.astype(np.float32).astype(np.float64)
add("encoder.conv1.weight", (d, nm, 3), "f16")
add("encoder.conv1.bias", (d, 1), "f32")
add("encoder.conv2.weight", (d, d, 3), "f16")
add("encoder.conv2.bias", (d, 1), "f32")
add("encoder.positional_embedding", (HP["n_audio_ctx"], d), "f32")
add("decoder.token_embedding.weight", (HP["n_vocab"], d), "f16", 1.0)
add("decoder.positional_embedding", (HP["n_text_ctx"], d), "f32")


def attn(p, cross_q8=False):
    for k in ["query", "key", "value", "out"]:
        add(p + k + ".weight", (d, d), "q8" if (cross_q8 and k in ("query", "out")) else "f16")
        if k != "key":
            add(p + k + ".bias", (d,), "f32")


def ln(p):
    add(p + ".weight", (d,), "f32", 0.2)
    W[p + ".weight"] += 1.0
    tensors[-1] = (tensors[-1][0], tensors[-1][1], 0, W[p + ".weight"].astype("<f4").tobytes())
    W[p + ".weight"] = W[p + ".weight"].astype(np.float32).astype(np.float64)
    add(p + ".bias", (d,), "f32", 0.1)


for side, n in [("encoder", HP["n_audio_layer"]), ("decoder", HP["n_text_layer"])]:
    for i in range(n):
        p = f"{side}.blocks.{i}."
        ln(p + "attn_ln")
        attn(p + "attn.")
        if side == "decoder":
            ln(p + "cross_attn_ln")
            attn(p + "cross_attn.", cross_q8=(i == 1))
        ln(p + "mlp_ln")
        add(p + "mlp.0.weight", (4 * d, d), "f16")
        add(p + "mlp.0.bias", (4 * d,), "f32")
        add(p + "mlp.2.weight", (d, 4 * d), "f16")
        add(p + "mlp.2.bias", (d,), "f32")
ln("encoder.ln_post")
ln("decoder.ln")
vocab = [bytes([97 + (i % 26)]) * (1 + i % 3) for i in range(60)]
kvs = [("general.architecture", T_STR, "whisper")] + [(f"whisper.{k}", T_U32, v) for k, v in HP.items()]
kvs += [("whisper.vocab.bytes", T_ARR, (T_U8, list(b"".join(vocab)))), ("whisper.vocab.lengths", T_ARR, (T_U32, [len(v) for v in vocab]))]
open(os.path.join(D, "tiny_random.gguf"), "wb").write(gguf_bytes(kvs, tensors))

# Audio: 7680 samples (0.48 s: 48 frames, 24 encoder positions), a chirp
# plus noise, as 16-bit PCM in a WAV file with an extra chunk before data.
n = 2 * HP["n_audio_ctx"] * 160
t = np.arange(n) / 16000
pcm = np.clip(0.3 * np.sin(2 * np.pi * (200 + 2000 * t) * t) + 0.05 * rng.standard_normal(n), -1, 1)
pcm16 = (pcm * 32767).astype("<i2")
data = pcm16.tobytes()
fmt = struct.pack("<HHIIHH", 1, 1, 16000, 32000, 2, 16)
wav = b"RIFF" + struct.pack("<I", 4 + 8 + 16 + 8 + 4 + 8 + len(data)) + b"WAVE" + b"fmt " + struct.pack("<I", 16) + fmt
wav += b"LIST" + struct.pack("<I", 4) + b"INFO" + b"data" + struct.pack("<I", len(data)) + data
open(os.path.join(D, "chirp.wav"), "wb").write(wav)
audio = pcm16.astype(np.float64) / 32768.0

hp = {k: v for k, v in HP.items()}
mel = R.log_mel(audio, W["mel_filters"], n_samples=n)
xa = R.encode(mel, W, hp)
caches = [dict() for _ in range(hp["n_text_layer"])]
lg0 = R.decode_step([61, 62], 0, xa, W, hp, caches)[-1]
toks, steps = R.greedy(xa, W, hp, [61, 62], 60, 61, 10, blank=5)


def line(k, a):
    return k + " " + " ".join(repr(float(x)) for x in np.asarray(a).reshape(-1))


with open(os.path.join(D, "reference.txt"), "w") as f:
    f.write(line("mel", mel) + "\n")
    f.write(line("enc", xa) + "\n")
    f.write(line("logits0", lg0) + "\n")
    f.write("tokens " + " ".join(str(x) for x in toks) + "\n")
    f.write(line("filters80", mel_filters(16000, 400, 80)) + "\n")
    f.write(line("filters16", filt) + "\n")
print(f"tiny_random.gguf: {len(tensors)} tensors; greedy tokens {toks}")
