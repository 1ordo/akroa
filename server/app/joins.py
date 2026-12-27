# SPDX-License-Identifier: LicenseRef-Akroa
"""Pieces of one sentence, put back together.

The speech service cuts the sound at every pause, so somebody who stops to
think comes out as a row of short lines: one word, half a clause, the rest.
A long meeting read that way is a column of fragments. Here the pieces one
voice said in one breath become one line again, before anything is stored,
so the page, the apps, the notes and the MCP all get sentences.

Only neighbours are joined: same track, same voice, nothing from anybody
else starting in between. A line that ends a sentence is joined only to
what follows at once. A joined line stays short enough to cut around and
to point at."""
from __future__ import annotations

# How long a pause may be inside one line: after a piece that stops in the
# middle of a sentence, and after one that ends it.
MID_MS = 2000
END_MS = 700
# Pieces may overlap by a hair where the sound was cut.
OVERLAP_MS = 250
# A joined line is at most this long, in letters and in time.
MAX_CHARS = 280
MAX_MS = 40_000

_ENDS = ".!?؟…。"


def _ended(text: str) -> bool:
    return text.rstrip().rstrip("\"')»”").endswith(tuple(_ENDS))


def join(found: list[tuple]) -> tuple[list[tuple], int]:
    """`found` is the lines in the order they start, each
    (start_ms, end_ms, track, speaker, text, failed). Gives the lines back
    with neighbours joined, and how many pieces went into another line."""
    out: list[tuple] = []
    joined = 0
    for line in found:
        start, end, track, speaker, text, failed = line
        if out:
            p_start, p_end, p_track, p_speaker, p_text, p_failed = out[-1]
            pause = start - p_end
            if (not failed and not p_failed and text.strip() and p_text.strip()
                    and track == p_track and speaker == p_speaker
                    and -OVERLAP_MS <= pause <= (END_MS if _ended(p_text) else MID_MS)
                    and len(p_text) + 1 + len(text) <= MAX_CHARS
                    and max(end, p_end) - p_start <= MAX_MS):
                out[-1] = (p_start, max(end, p_end), track, speaker, f"{p_text.rstrip()} {text.lstrip()}", False)
                joined += 1
                continue
        out.append(line)
    return out, joined
