# SPDX-License-Identifier: LicenseRef-Akroa
"""AAC in ADTS, as the apps send it, and the time bookkeeping for cut tracks.

Every ADTS frame carries its own header and 1024 samples, so a stretch of
sound can be removed by dropping whole frames. Nothing is decoded.

After a cut the file is shorter than the time it covers. `Cuts` remembers what
was removed so a position in the file can be mapped back to the time it was
recorded at.
"""
from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path

SAMPLES_PER_FRAME = 1024
_RATES = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]


class AdtsError(Exception):
    """The file is not ADTS, or is damaged in the middle."""


@dataclass(frozen=True)
class Scan:
    sample_rate: int
    frames: int

    @property
    def frame_ms(self) -> float:
        return SAMPLES_PER_FRAME * 1000 / self.sample_rate

    @property
    def duration_ms(self) -> int:
        return round(self.frames * self.frame_ms)


def _frames(f):
    """Yields (sample_rate, frame bytes). A frame cut short at the very end of
    the file is left out: that is what a crash mid-write looks like."""
    while True:
        head = f.read(7)
        if len(head) == 0:
            return
        if len(head) < 7:
            return
        if head[0] != 0xFF or (head[1] & 0xF6) != 0xF0:
            raise AdtsError("lost the frame boundary")
        rate_index = (head[2] >> 2) & 0x0F
        if rate_index >= len(_RATES):
            raise AdtsError("unknown sample rate")
        length = ((head[3] & 0x03) << 11) | (head[4] << 3) | (head[5] >> 5)
        if length < 7:
            raise AdtsError("impossible frame length")
        body = f.read(length - 7)
        if len(body) < length - 7:
            return
        yield _RATES[rate_index], head + body


def scan(path: Path) -> Scan:
    rate, count = 0, 0
    with open(path, "rb") as f:
        for r, _ in _frames(f):
            rate = rate or r
            count += 1
    if count == 0:
        raise AdtsError("no audio frames")
    return Scan(rate, count)


def head(path: Path, ms: float) -> bytes:
    """The first `ms` of the file as ADTS bytes, whole frames only. Nothing is
    written to disk. Empty when the file holds no frame."""
    out, index = bytearray(), 0
    with open(path, "rb") as f:
        for rate, frame in _frames(f):
            if index * SAMPLES_PER_FRAME * 1000 / rate >= ms:
                break
            out += frame
            index += 1
    return bytes(out)


def cut(path: Path, ranges_ms: list[tuple[float, float]]) -> Scan:
    """Removes every frame that touches one of the ranges, given in file time.
    Writes a new file and swaps it in, so a crash leaves the old or the new
    file, never half of one. Returns what is left; `frames` may be 0."""
    if not ranges_ms:
        return scan(path)
    tmp = path.with_name(path.name + ".cut")
    rate, kept, index = 0, 0, 0
    try:
        with open(path, "rb") as src, open(tmp, "wb") as dst:
            for r, frame in _frames(src):
                rate = rate or r
                frame_ms = SAMPLES_PER_FRAME * 1000 / rate
                start, end = index * frame_ms, (index + 1) * frame_ms
                index += 1
                if any(start < b and end > a for a, b in ranges_ms):
                    continue
                dst.write(frame)
                kept += 1
            dst.flush()
            os.fsync(dst.fileno())
        os.replace(tmp, path)
    finally:
        tmp.unlink(missing_ok=True)
    if rate == 0:
        raise AdtsError("no audio frames")
    return Scan(rate, kept)


# --- time bookkeeping -------------------------------------------------------

Cuts = list[list[int]]  # [[start_ms, length_ms], ...] in track time, sorted, never overlapping


def add_cut(cuts: Cuts, start: int, end: int) -> Cuts:
    """Merges the range start..end (track time) into the list."""
    if end <= start:
        return [list(c) for c in cuts]
    spans = sorted([(c[0], c[0] + c[1]) for c in cuts] + [(start, end)])
    merged: list[list[int]] = []
    for a, b in spans:
        if merged and a <= merged[-1][1]:
            merged[-1][1] = max(merged[-1][1], b)
        else:
            merged.append([a, b])
    return [[a, b - a] for a, b in merged]


def track_to_file(t: int, cuts: Cuts) -> int:
    """Where track time `t` sits in the shortened file. A time inside a cut
    maps to the point where the cut was made."""
    removed = 0
    for start, length in cuts:
        if t >= start + length:
            removed += length
        elif t > start:
            removed += t - start
        else:
            break
    return t - removed


def file_to_track(t: int, cuts: Cuts) -> int:
    """The track time of position `t` in the shortened file."""
    for start, length in cuts:
        # `t` is already track time for everything before this cut.
        if t >= start:
            t += length
        else:
            break
    return t


def remaining(start: int, end: int, cuts: Cuts) -> list[tuple[int, int]]:
    """The parts of start..end (track time) that are still in the file."""
    parts = [(start, end)]
    for c_start, length in cuts:
        c_end = c_start + length
        nxt = []
        for a, b in parts:
            if c_end <= a or c_start >= b:
                nxt.append((a, b))
                continue
            if a < c_start:
                nxt.append((a, c_start))
            if c_end < b:
                nxt.append((c_end, b))
        parts = nxt
    return [(a, b) for a, b in parts if b > a]
