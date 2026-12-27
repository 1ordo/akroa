# SPDX-License-Identifier: LicenseRef-Akroa
"""Build the set of public voices that puts voice scores on one scale.

    python build_cohort.py --libri <LibriSpeech/dev-clean> --arabic <folder> \
        --model ../models/3dspeaker_speech_eres2net_sv_en_voxceleb_16k.onnx --out ../app/data/cohort-eres2net-en-1.npz

Sources, both open:
  LibriSpeech dev-clean, CC BY 4.0, https://www.openslr.org/12 (40 readers of English).
  LibriVox recordings in Arabic, public domain, one folder of 16 kHz FLAC pieces per reader.
No reader used here is used to test the method (see docs/voices.md).

For every reader it takes one minute of speech and makes it sound four ways:
as recorded and in a small echoing room (the `mic` set), and through two call
codecs, Opus at 16 kbit/s and AMR at 8 kHz (the `app` set). Each gives one
voice vector. The file holds the vectors and nothing else: no sound, no
names, no reader numbers.

Needs numpy, soundfile, scipy, sherpa-onnx and ffmpeg with libopus and
libopencore_amrnb. It is a tool for the maintainer. The service never runs it.
"""
from __future__ import annotations

import argparse
import os
import subprocess
import tempfile

import numpy as np
import sherpa_onnx
import soundfile as sf
from scipy.signal import fftconvolve

SR = 16000
SECONDS = 60
PIECE = 20


def read(path: str) -> np.ndarray:
    x, sr = sf.read(path, dtype="float32", always_2d=False)
    if x.ndim > 1:
        x = x.mean(axis=1)
    if sr != SR:
        raise SystemExit(f"{path}: {sr} Hz, expected {SR}")
    return x


def minute(files: list[str]) -> np.ndarray | None:
    out, n = [], 0
    for f in files:
        x = read(f)
        out.append(x)
        n += len(x)
        if n >= SECONDS * SR:
            return np.concatenate(out)[: SECONDS * SR]
    return None


def room(x: np.ndarray, seed: int) -> np.ndarray:
    """A made-up room: decaying noise as the echo, and a low hum under it."""
    rng = np.random.default_rng(seed)
    n = int(0.5 * SR)
    ir = rng.standard_normal(n).astype(np.float32) * np.exp(-6.9 * np.arange(n) / n)
    ir /= np.sqrt((ir ** 2).sum())
    y = 0.6 * x + 0.4 * fftconvolve(x, ir)[: len(x)].astype(np.float32)
    hum = np.cumsum(rng.standard_normal(len(x)).astype(np.float32))
    hum = (hum - hum.mean()) / (hum.std() + 1e-9)
    return y + hum * np.sqrt(((y ** 2).mean() + 1e-12) / 10 ** (20 / 10))


def codec(x: np.ndarray, kind: str) -> np.ndarray:
    enc = {"nb": (".amr", ["-ar", "8000", "-c:a", "libopencore_amrnb", "-b:a", "12.2k"]),
           "wb": (".opus", ["-ar", "16000", "-c:a", "libopus", "-b:a", "16k"])}[kind]
    with tempfile.TemporaryDirectory() as d:
        a, b, c = os.path.join(d, "a.wav"), os.path.join(d, "b" + enc[0]), os.path.join(d, "c.wav")
        sf.write(a, x, SR)
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", a, "-ac", "1", *enc[1], b], check=True)
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", b, "-ar", str(SR), "-ac", "1", c], check=True)
        y = read(c)
    return np.pad(y, (0, max(0, len(x) - len(y))))[: len(x)]


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--libri", required=True)
    ap.add_argument("--arabic", default="")
    ap.add_argument("--model", required=True)
    ap.add_argument("--out", required=True)
    args = ap.parse_args()

    readers: list[list[str]] = []
    for sid in sorted(os.listdir(args.libri)):
        files = []
        for chapter in sorted(os.listdir(os.path.join(args.libri, sid))):
            d = os.path.join(args.libri, sid, chapter)
            files += sorted(os.path.join(d, n) for n in os.listdir(d) if n.endswith(".flac"))
        readers.append(files)
    if args.arabic:
        for rid in sorted(os.listdir(args.arabic)):
            d = os.path.join(args.arabic, rid)
            readers.append(sorted(os.path.join(d, n) for n in os.listdir(d) if n.endswith(".flac")))

    extractor = sherpa_onnx.SpeakerEmbeddingExtractor(
        sherpa_onnx.SpeakerEmbeddingExtractorConfig(model=args.model, num_threads=4))

    def vector(x: np.ndarray) -> np.ndarray:
        parts = []
        for i in range(0, len(x) - PIECE * SR + 1, PIECE * SR):
            s = extractor.create_stream()
            s.accept_waveform(SR, x[i:i + PIECE * SR])
            s.input_finished()
            v = np.asarray(extractor.compute(s), np.float32)
            parts.append(v / (np.linalg.norm(v) + 1e-9))
        v = np.mean(parts, axis=0)
        return v / (np.linalg.norm(v) + 1e-9)

    sets: dict[str, list[np.ndarray]] = {"mic": [], "app": []}
    for i, files in enumerate(readers):
        x = minute(files)
        if x is None:
            continue
        sets["mic"] += [vector(x), vector(room(x, i))]
        sets["app"] += [vector(codec(x, "wb")), vector(codec(x, "nb"))]
    os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
    np.savez_compressed(args.out, **{k: np.stack(v).astype(np.float16) for k, v in sets.items()})
    print({k: np.stack(v).shape for k, v in sets.items()}, os.path.getsize(args.out), "bytes")


if __name__ == "__main__":
    main()
