# SPDX-License-Identifier: LicenseRef-Akroa
"""The arithmetic around a voice vector. No model and no audio code lives here.

A voice vector is a list of numbers that is close to other vectors of the same
voice. This service makes one only when it is asked for one, for the speaker
and the stretches of sound named in the request, and hands it back. It stores
none.

A raw score between two vectors means different things on different sound
paths: two strangers on the same phone line score higher than one person heard
on a microphone and on a phone. So every vector leaves with two more numbers,
how it scores against a fixed set of public voices on its own kind of track.
The caller uses them to put every score on one scale.
"""
from __future__ import annotations

import os
from typing import Iterable

import numpy as np

from .turns import Interval, normalize

# Names the embedding model and the set of public voices together. Vectors made
# under another name are not comparable and the caller must not compare them.
VOICE_MODEL = "eres2net-en-1"
COHORT_FILE = os.path.join(os.path.dirname(__file__), "data", f"cohort-{VOICE_MODEL}.npz")
TRACKS = ("mic", "app")

MAX_SECONDS = 90.0     # sound used for one vector
MAX_PIECE = 10.0       # the model is run on pieces of at most this length
MIN_PIECE = 0.4        # shorter pieces carry too little voice
GOOD_RUN = 1.0         # runs at least this long are used first
TOP = 10               # the closest public voices set the scale
MIN_SPREAD = 0.01      # a floor, so a tight cluster cannot blow a score up


def pieces(ranges: Iterable[Interval], duration: float) -> list[Interval]:
    """The stretches to run the model on: the longest runs first, cut into
    pieces of at most MAX_PIECE, until MAX_SECONDS are used."""
    runs = [(max(0.0, s), min(duration, e)) for s, e in normalize(ranges)]
    runs = sorted(((e - s, s, e) for s, e in runs if e - s >= MIN_PIECE), reverse=True)
    good = [r for r in runs if r[0] >= GOOD_RUN] or runs
    out, used = [], 0.0
    for _, s, e in good:
        a = s
        while a < e:
            # What is left of the budget can be a rounding crumb. Adding a
            # crumb to `a` leaves it unchanged, so stop on it instead.
            left = MAX_SECONDS - used
            if left < MIN_PIECE:
                return out
            b = min(e, a + MAX_PIECE, a + left)
            if b - a >= MIN_PIECE:
                out.append((a, b))
                used += b - a
            if b <= a:
                break
            a = b
    return out


def unit(v: np.ndarray) -> np.ndarray:
    return v / (float(np.linalg.norm(v)) + 1e-9)


def load_cohort(path: str = COHORT_FILE) -> dict[str, np.ndarray]:
    with np.load(path) as f:
        return {t: np.asarray(f[t], np.float32) for t in TRACKS}


def cohort_stats(vector: np.ndarray, cohort: np.ndarray, top: int = TOP) -> tuple[float, float]:
    """Mean and spread of the vector's scores against its closest public voices."""
    scores = np.sort(cohort @ vector)[-top:]
    return float(scores.mean()), max(MIN_SPREAD, float(scores.std()))


def normalised(score: float, a: tuple[float, float], b: tuple[float, float]) -> float:
    """One score on the common scale, from the raw score and both sides'
    numbers. The Akroa server does this sum itself. It is here so the
    scripts that measure the method use the same one."""
    return 0.5 * ((score - a[0]) / a[1] + (score - b[0]) / b[1])


MIN_SIDE = 6.0          # seconds each half needs before two halves are compared
LONG_PIECE = 2.0        # a shorter piece says too little to start a half from
SHORT_PIECE = 3.0       # the one-voice-or-two test looks at pieces this long
MIN_SHORT = 1.0


def short_pieces(parts: Iterable[Interval]) -> list[Interval]:
    """The same sound in pieces of about SHORT_PIECE. A ten-second piece can
    hold two people's turns, and a blend of two voices hides that there are
    two. A three-second piece is nearly always one person."""
    out = []
    for a, b in parts:
        n = max(1, round((b - a) / SHORT_PIECE))
        step = (b - a) / n
        out += [(a + k * step, a + (k + 1) * step) for k in range(n) if step >= MIN_SHORT]
    return out


def halves_alike(vectors: list[np.ndarray], seconds: list[float], cohort: np.ndarray) -> float | None:
    """Is this one voice or two? The pieces are sorted into the two groups
    that differ most, and the answer is how alike those groups are, on the
    same scale as any two voices. One person scores high against themself.
    Two people who were taken for one score low. None when there is too
    little sound to say."""
    long = [i for i, s in enumerate(seconds) if s >= LONG_PIECE]
    if len(long) < 2 or sum(seconds) < 2 * MIN_SIDE:
        return None
    v = np.stack(vectors).astype(np.float32)
    w = np.asarray(seconds, np.float32)
    dots = v[long] @ v[long].T
    a, b = np.unravel_index(int(np.argmin(dots)), dots.shape)
    centres = np.stack([v[long[a]], v[long[b]]])
    side = None
    for _ in range(10):
        new = np.argmax(v @ centres.T, axis=1)
        if side is not None and np.array_equal(new, side):
            break
        side = new
        for k in (0, 1):
            if not (side == k).any():
                return None
            centres[k] = unit((v[side == k] * w[side == k, None]).sum(axis=0))
    if min(float(w[side == 0].sum()), float(w[side == 1].sum())) < MIN_SIDE:
        return None
    one, two = centres
    return normalised(float(one @ two), cohort_stats(one, cohort), cohort_stats(two, cohort))
