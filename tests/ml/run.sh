#!/usr/bin/env bash
# The ML runtime: lib/tensor.resid and lib/fmath.resid against numpy and
# Python's math (vectors/ops.txt, gen_ops.py), lib/gguf.resid against
# valid and malformed GGUF files (vectors/gguf, gen_gguf.py) plus a
# mutation fuzz and every truncation, and lib/whisper.resid on a random
# model against a float64 numpy Whisper (vectors/whisper, gen_whisper.py,
# whisper_ref.py), and lib/bert.resid: two random BERT models against a
# float64 numpy BERT (vectors/bert, gen_bert.py, bert_ref.py), the
# uncased vocabulary's token ids for 447 texts against Hugging Face
# tokenizers, and a mutation fuzz of the model loader; and lib/hnsw.resid
# (hnswprobe.resid): recall against exact search, deletion leaving no
# trace in the encoding, rebuilds, the encoding's round trip, and a
# mutation fuzz of its decoder. The vectors are
# committed: this needs neither the network nor python.
#
# With RESID_WHISPER_GGUF (a model converted by tools/ml/whisper_to_gguf.py)
# and RESID_WHISPER_WAV (16 kHz mono 16-bit), it also transcribes the file
# and, when RESID_WHISPER_TEXT is set, compares the text.
#
# With RESID_BERT_MODELS, a space-separated list of FILE.gguf:NAME (models
# converted by tools/ml/bert_to_gguf.py, NAME minilm for all-MiniLM-L6-v2
# or bge for bge-small-en-v1.5), each model embeds vectors/bert's
# model_texts.txt and is compared with NAME.ref (sentence-transformers'
# embeddings): the ids must match and every cosine be at least 0.9999.
#
# Usage: tests/ml/run.sh [-c COMPILER]
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
COMPILER="$ROOT/build/boot/stage2.bin"
while getopts "c:" opt; do
    case "$opt" in
        c) COMPILER="$(realpath "$OPTARG")" ;;
        *) exit 2 ;;
    esac
done
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
export RESID_HOME="${RESID_HOME:-$ROOT/build/boot}"
# Optimized but unsigned: the suite needs no signing key.
FLAGS="--profile debug -O2"

build() {
    (cd "$ROOT" && "$COMPILER" "$1" $FLAGS ${RESID_TARGET:+--target $RESID_TARGET} -o "$W/$2") > "$W/$2.log" 2>&1 || {
        echo "FAIL build $1"; grep -i -A3 error "$W/$2.log" | head -8; exit 1; }
}
build tests/ml/opsprobe.resid opsprobe
build tests/ml/ggufprobe.resid ggufprobe
build tests/ml/whisperprobe.resid whisperprobe
build tests/ml/bertprobe.resid bertprobe
build tests/ml/hnswprobe.resid hnswprobe

pass=0; fail=0
tally() {  # tally NAME OUTPUT: add a probe's SUMMARY counts
    local s p x
    s="$(printf '%s\n' "$2" | sed -n 's/^SUMMARY //p')"
    if [ -z "$s" ]; then fail=$((fail + 1)); echo "FAIL $1: no summary (aborted?)"; printf '%s\n' "$2" | tail -3; return; fi
    p="$(printf '%s' "$s" | sed -n 's/.*pass=\([0-9]*\).*/\1/p')"; x="$(printf '%s' "$s" | sed -n 's/.*fail=\([0-9]*\).*/\1/p')"
    pass=$((pass + ${p:-0})); fail=$((fail + ${x:-0}))
    printf '%s\n' "$2" | grep '^FAIL' | head -5
}

tally ops "$("$W/opsprobe" "$ROOT/tests/ml/vectors/ops.txt" 2>&1)"

g=0
for f in "$ROOT"/tests/ml/vectors/gguf/*.gguf; do
    out="$("$W/ggufprobe" check "$f" "${f%.gguf}.want" 2>&1)"
    if printf '%s' "$out" | grep -q '^PASS'; then pass=$((pass + 1)); else fail=$((fail + 1)); printf '%s\n' "$out" | tail -2; fi
    g=$((g + 1))
done
# The fuzz: mutants of every valid file must be refused or parsed (and
# their tensors decoded), never abort.
for f in "$ROOT"/tests/ml/vectors/gguf/valid_*.gguf; do
    out="$("$W/ggufprobe" fuzz "$f" 4000 "$(basename "$f" .gguf | cksum | cut -d' ' -f1)" 2>&1)"
    if printf '%s' "$out" | grep -q '^SUMMARY mutants='; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL fuzz $(basename "$f")"; printf '%s\n' "$out" | tail -2; fi
done

tally whisper "$("$W/whisperprobe" "$ROOT/tests/ml/vectors/whisper" 2>&1)"

B="$ROOT/tests/ml/vectors/bert"
tally bert "$("$W/bertprobe" tiny "$B" 2>&1)"
tally bert-tokens "$("$W/bertprobe" tokens "$B" 2>&1)"
for f in "$B"/tiny_*.gguf; do
    out="$("$W/bertprobe" fuzz "$f" 3000 "$(basename "$f" .gguf | cksum | cut -d' ' -f1)" 2>&1)"
    if printf '%s' "$out" | grep -q '^SUMMARY mutants='; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL bert fuzz $(basename "$f")"; printf '%s\n' "$out" | tail -2; fi
done
tally hnsw "$("$W/hnswprobe" check 2>&1)"
tally hnsw-fuzz "$("$W/hnswprobe" fuzz 4000 20261129 2>&1)"
for spec in ${RESID_BERT_MODELS:-}; do
    out="$("$W/bertprobe" model "${spec%:*}" "$B/model_texts.txt" "$B/${spec##*:}.ref" 2>&1)"
    echo "$(basename "${spec%:*}"): $(printf '%s\n' "$out" | sed -n 's/^min cosine //p' | sed 's/^/min cosine /')"
    tally "bert ${spec##*:}" "$out"
done

if [ -n "${RESID_WHISPER_GGUF:-}" ] && [ -n "${RESID_WHISPER_WAV:-}" ]; then
    build examples/whisper_transcribe.resid transcribe
    text="$("$W/transcribe" "$RESID_WHISPER_GGUF" "$RESID_WHISPER_WAV" 2>"$W/tr.err" | head -1)"
    echo "transcribed: $text"; sed -n 's/^timing: //p' "$W/tr.err"
    if [ -n "${RESID_WHISPER_TEXT:-}" ]; then
        if [ "$text" = "$RESID_WHISPER_TEXT" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL transcription: want $RESID_WHISPER_TEXT"; fi
    fi
fi

echo "ml: pass=$pass fail=$fail ($g GGUF files)"
[ "$fail" = 0 ]
