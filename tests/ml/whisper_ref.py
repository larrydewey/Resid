"""A float64 numpy reimplementation of Whisper (OpenAI's model.py and
audio.py) for checking lib/whisper.resid: the log-mel front end, the
encoder, the decoder with a key/value cache, and greedy decoding.

Weights come as a dict name -> numpy array in PyTorch's shapes (numpy
order), as GGUF stores them after reversing ggml's dimension order.
"""
import math
import numpy as np

SAMPLE_RATE, N_FFT, HOP, CHUNK = 16000, 400, 160, 30


def gelu(x):
    erf = np.vectorize(math.erf)
    return 0.5 * x * (1.0 + erf(x / math.sqrt(2.0)))


def layernorm(x, g, b, eps=1e-5):
    m = x.mean(-1, keepdims=True)
    v = ((x - m) ** 2).mean(-1, keepdims=True)
    return (x - m) / np.sqrt(v + eps) * g + b


def softmax(x):
    e = np.exp(x - x.max(-1, keepdims=True))
    return e / e.sum(-1, keepdims=True)


def log_mel(audio, filters, n_samples=None):
    """audio float64 at 16 kHz -> [frames, n_mel] (time-major), OpenAI's
    log_mel_spectrogram after pad_or_trim to n_samples (default 30 s)."""
    n = n_samples or SAMPLE_RATE * CHUNK
    a = np.zeros(n)
    a[:min(n, len(audio))] = audio[:n]
    win = 0.5 - 0.5 * np.cos(2 * np.pi * np.arange(N_FFT) / N_FFT)  # periodic Hann
    pad = np.pad(a, (N_FFT // 2, N_FFT // 2), mode="reflect")
    nfr = 1 + (len(pad) - N_FFT) // HOP
    fr = np.stack([pad[i * HOP:i * HOP + N_FFT] * win for i in range(nfr)])
    k = np.arange(N_FFT // 2 + 1)[:, None] * np.arange(N_FFT)[None, :]
    # The DFT as a product with the cos/sin matrix (as lib/whisper.resid
    # computes it), angles reduced exactly modulo N.
    ang = 2 * np.pi * ((k % N_FFT) / N_FFT)
    re = fr @ np.cos(ang).T
    im = fr @ (-np.sin(ang)).T
    mag = (re ** 2 + im ** 2)[:-1]
    mel = mag @ filters.T
    lg = np.log10(np.maximum(mel, 1e-10))
    lg = np.maximum(lg, lg.max() - 8.0)
    return (lg + 4.0) / 4.0


def conv1d_tc(x, w, b, stride, pad):
    """x [L, Cin] time-major, w [Cout, Cin, K] -> [Lout, Cout]."""
    L, cin = x.shape
    cout, _, K = w.shape
    xp = np.zeros((L + 2 * pad, cin))
    xp[pad:pad + L] = x
    lout = (L + 2 * pad - K) // stride + 1
    cols = np.stack([xp[o * stride:o * stride + K].T.reshape(-1) for o in range(lout)])  # [lout, cin*K]
    return cols @ w.reshape(cout, cin * K).T + b


def mha(x, xa, W, p, heads, causal, cache=None):
    q = x @ W[p + "query.weight"].T + W[p + "query.bias"]
    src = x if xa is None else xa
    k = src @ W[p + "key.weight"].T
    v = src @ W[p + "value.weight"].T + W[p + "value.bias"]
    if cache is not None:
        if xa is None:
            if "k" in cache:
                k = np.concatenate([cache["k"], k]); v = np.concatenate([cache["v"], v])
            cache["k"], cache["v"] = k, v
        else:
            if "k" in cache:
                k, v = cache["k"], cache["v"]
            cache["k"], cache["v"] = k, v
    T, D = q.shape
    S = k.shape[0]
    dh = D // heads
    out = np.zeros((T, D))
    for h in range(heads):
        sl = slice(h * dh, (h + 1) * dh)
        s = q[:, sl] @ k[:, sl].T / math.sqrt(dh)
        if causal:
            off = S - T
            mask = np.arange(S)[None, :] > (np.arange(T)[:, None] + off)
            s = np.where(mask, -np.inf, s)
        out[:, sl] = softmax(s) @ v[:, sl]
    return out @ W[p + "out.weight"].T + W[p + "out.bias"]


def block(x, W, p, heads, xa=None, causal=False, cache=None):
    x = x + mha(layernorm(x, W[p + "attn_ln.weight"], W[p + "attn_ln.bias"]), None, W, p + "attn.", heads, causal,
                None if cache is None else cache.setdefault("self", {}))
    if xa is not None:
        x = x + mha(layernorm(x, W[p + "cross_attn_ln.weight"], W[p + "cross_attn_ln.bias"]), xa, W, p + "cross_attn.",
                    heads, False, None if cache is None else cache.setdefault("cross", {}))
    h = layernorm(x, W[p + "mlp_ln.weight"], W[p + "mlp_ln.bias"])
    h = gelu(h @ W[p + "mlp.0.weight"].T + W[p + "mlp.0.bias"])
    return x + h @ W[p + "mlp.2.weight"].T + W[p + "mlp.2.bias"]


def encode(mel_tc, W, hp):
    x = gelu(conv1d_tc(mel_tc, W["encoder.conv1.weight"], W["encoder.conv1.bias"].reshape(-1), 1, 1))
    x = gelu(conv1d_tc(x, W["encoder.conv2.weight"], W["encoder.conv2.bias"].reshape(-1), 2, 1))
    x = x + W["encoder.positional_embedding"][:x.shape[0]]
    for i in range(hp["n_audio_layer"]):
        x = block(x, W, f"encoder.blocks.{i}.", hp["n_audio_head"])
    return layernorm(x, W["encoder.ln_post.weight"], W["encoder.ln_post.bias"])


def decode_step(tokens, offset, xa, W, hp, caches):
    x = W["decoder.token_embedding.weight"][tokens] + W["decoder.positional_embedding"][offset:offset + len(tokens)]
    for i in range(hp["n_text_layer"]):
        x = block(x, W, f"decoder.blocks.{i}.", hp["n_text_head"], xa=xa, causal=True, cache=caches[i])
    x = layernorm(x, W["decoder.ln.weight"], W["decoder.ln.bias"])
    return x @ W["decoder.token_embedding.weight"].T


def greedy(xa, W, hp, prompt, eot, n_text, max_tokens, blank=None):
    """Greedy decoding: argmax over the text tokens [0, n_text) (eot among
    them); the first step also suppresses `blank` and eot."""
    caches = [dict() for _ in range(hp["n_text_layer"])]
    logits = decode_step(prompt, 0, xa, W, hp, caches)
    out, steps = [], []
    pos = len(prompt)
    while True:
        lg = logits[-1][:n_text].copy()
        if not out:
            for t in ([blank] if blank is not None else []) + [eot]:
                if t < n_text:
                    lg[t] = -np.inf
        t = int(np.argmax(lg))
        steps.append(lg)
        if t == eot or len(out) >= max_tokens or pos >= hp["n_text_ctx"]:
            return out, steps
        out.append(t)
        logits = decode_step([t], pos, xa, W, hp, caches)
        pos += 1


def gguf_read(path):
    """A minimal GGUF reader (f32/f16 tensors) -> (meta dict, tensors dict)."""
    import struct
    b = open(path, "rb").read()
    assert b[:4] == b"GGUF"
    ver, nt, nkv = struct.unpack("<IQQ", b[4:24])
    p = 24

    def s():
        nonlocal p
        n = struct.unpack("<Q", b[p:p + 8])[0]; p += 8
        r = b[p:p + n]; p += n
        return r.decode("utf-8")
    F = {0: "<B", 1: "<b", 2: "<H", 3: "<h", 4: "<I", 5: "<i", 6: "<f", 7: "<?", 10: "<Q", 11: "<q", 12: "<d"}

    def val(t):
        nonlocal p
        if t == 8:
            return s()
        if t == 9:
            et, n = struct.unpack("<IQ", b[p:p + 12]); p += 12
            if et in F and et != 8:
                sz = struct.calcsize(F[et])
                r = list(struct.unpack("<" + F[et][1] * n, b[p:p + n * sz])); p += n * sz
                return r
            return [val(et) for _ in range(n)]
        v = struct.unpack(F[t], b[p:p + struct.calcsize(F[t])])[0]; p += struct.calcsize(F[t])
        return v
    meta = {}
    for _ in range(nkv):
        k = s(); t = struct.unpack("<I", b[p:p + 4])[0]; p += 4
        meta[k] = val(t)
    infos = []
    for _ in range(nt):
        name = s(); nd = struct.unpack("<I", b[p:p + 4])[0]; p += 4
        dims = struct.unpack(f"<{nd}Q", b[p:p + 8 * nd]); p += 8 * nd
        gt, off = struct.unpack("<IQ", b[p:p + 12]); p += 12
        infos.append((name, dims, gt, off))
    al = meta.get("general.alignment", 32)
    ds = (p + al - 1) // al * al
    T = {}
    for name, dims, gt, off in infos:
        n = int(np.prod(dims))
        dt = {0: np.float32, 1: np.float16}[gt]
        a = np.frombuffer(b, dtype=dt, count=n, offset=ds + off).astype(np.float64)
        T[name] = a.reshape(tuple(reversed(dims)))
    return meta, T


def wav_read(path):
    """The samples of a PCM 16-bit mono WAV file as float64 in [-1, 1)."""
    import struct
    b = open(path, "rb").read()
    assert b[:4] == b"RIFF" and b[8:12] == b"WAVE"
    p = 12
    while p + 8 <= len(b):
        cid, n = b[p:p + 4], struct.unpack("<I", b[p + 4:p + 8])[0]
        if cid == b"data":
            return np.frombuffer(b[p + 8:p + 8 + n], dtype="<i2").astype(np.float64) / 32768.0
        p += 8 + n + n % 2
    raise ValueError("no data chunk")
