# SPDX-License-Identifier: LicenseRef-Akroa
"""Audio in and out: ffmpeg decode to 16 kHz mono, and WAV bytes for one turn."""
from __future__ import annotations

import io
import subprocess
import wave

import numpy as np

SAMPLE_RATE = 16000


class AudioError(Exception):
    pass


def decode_to_16k_mono(path: str, timeout: float = 3600) -> np.ndarray:
    """Decode any audio or video file to 16 kHz mono float32 with ffmpeg."""
    cmd = ["ffmpeg", "-nostdin", "-v", "error", "-protocol_whitelist", "file,pipe",
           "-i", path, "-vn", "-map", "0:a:0", "-ac", "1", "-ar", str(SAMPLE_RATE),
           "-f", "s16le", "-"]
    try:
        proc = subprocess.run(cmd, capture_output=True, timeout=timeout)
    except subprocess.TimeoutExpired as e:
        raise AudioError(f"ffmpeg timed out after {timeout:.0f} s") from e
    if proc.returncode != 0 or not proc.stdout:
        tail = proc.stderr.decode("utf-8", "replace").strip().splitlines()[-1:] or ["no audio decoded"]
        raise AudioError(f"ffmpeg could not decode the upload: {tail[0][:300]}")
    return np.frombuffer(proc.stdout, dtype="<i2").astype(np.float32) / 32768.0


def wav_bytes(samples: np.ndarray) -> bytes:
    """16-bit mono WAV at 16 kHz for one turn."""
    pcm = (np.clip(samples, -1.0, 1.0) * 32767.0).astype("<i2")
    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(SAMPLE_RATE)
        w.writeframes(pcm.tobytes())
    return buf.getvalue()
