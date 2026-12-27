# SPDX-License-Identifier: LicenseRef-Akroa
"""The call, heard a second time through the microphone.

On a call the far end comes out of the speakers and the microphone hears it.
An app can take most of that out of the sound, and what is left is still loud
enough for a speech model to write it down again: every line of the far end
then stands in the transcript twice, once clean from the call track and once
worse from the microphone, under a voice that was never in the room.

This works on the lines, after both tracks are transcribed:

- A microphone line said while the call talks, in the call's own words, is
  the call. It is not kept.
- A microphone voice that is mostly such lines is the call. What it says
  while the call talks is not kept either, also where the copy was heard so
  badly that the words no longer match.
- A real line that starts or ends with the call's words has them cut off.

Somebody in the room who talks over the call says other words, so they stay.
Nothing here reads sound, and nothing is logged but counts.
"""
from __future__ import annotations

import re
from dataclasses import dataclass
from difflib import SequenceMatcher

# One line as the worker holds it: start_ms, end_ms, track, speaker, text, failed.
Found = tuple[int, int, str, str, str, bool]

NEAR_MS = 3000          # the two tracks are cut into pieces differently: look this far around a line
WIDEN_MS = 500          # a copy runs a little late, so a call line counts for this long after it
LONG = 4                # from this many words a line can be told by its words
SAME_WORDS = 0.6        # share of a line's words found, in order, in the call
UNDER_CALL = 0.5        # share of a line's time during which the call talks
SHORT_UNDER_CALL = 0.8  # the same, for a line too short to tell by its words
VOICE_LINES = 3         # a voice is judged from this many long lines
VOICE_COPIES = 0.5      # share of them that are copies
VOICE_UNDER_CALL = 0.7  # share of the voice's time during which the call talks
CUT_WORDS = 4           # the call's words are cut off a line from this many in a row
KEEP_WORDS = 2          # and only when this many of the line's own are left

_WORD = re.compile(r"[^\W_]+")
_EDGE = " \t\n,.;:!?…،؟\"'"


@dataclass
class Tidied:
    lines: list[Found]
    dropped: int = 0
    trimmed: int = 0


def _words(text: str) -> list[tuple[str, int, int]]:
    return [(m.group().lower(), m.start(), m.end()) for m in _WORD.finditer(text)]


def _spans(call: list[Found]) -> list[tuple[int, int]]:
    out: list[tuple[int, int]] = []
    for start, end in sorted((f[0], f[1] + WIDEN_MS) for f in call):
        if out and start <= out[-1][1]:
            out[-1] = (out[-1][0], max(out[-1][1], end))
        else:
            out.append((start, end))
    return out


def _under(line: Found, spans: list[tuple[int, int]]) -> float:
    """Share of the line's time during which the call talks."""
    start, end = line[0], max(line[1], line[0] + 1)
    covered = sum(max(0, min(end, b) - max(start, a)) for a, b in spans)
    return covered / (end - start)


def _blocks(mine: list[str], theirs: list[str]):
    return [b for b in SequenceMatcher(None, mine, theirs, autojunk=False).get_matching_blocks() if b.size]


def _said_by_call(line: Found, call: list[Found], reach: int) -> list[str]:
    return [w for c in call if c[0] < line[1] + reach and c[1] > line[0] - reach for w, _, _ in _words(c[4])]


def _is_copy(line: Found, call: list[Found], under: float) -> bool:
    mine = [w for w, _, _ in _words(line[4])]
    if not mine:
        return False
    if len(mine) < LONG:
        # Too short to tell by a few shared words: every word must be the
        # call's, said at that very moment.
        theirs = _said_by_call(line, call, WIDEN_MS)
        return under >= SHORT_UNDER_CALL and sum(b.size for b in _blocks(mine, theirs)) == len(mine)
    theirs = _said_by_call(line, call, NEAR_MS)
    same = sum(b.size for b in _blocks(mine, theirs) if b.size >= 2) / len(mine)
    return same >= SAME_WORDS and under >= UNDER_CALL


def _cut(line: Found, call: list[Found]) -> Found | None:
    """The line without the call's words at its start and its end. None when
    nothing of its own is left."""
    text = line[4]
    for _ in range(6):
        words = _words(text)
        if len(words) < CUT_WORDS + KEEP_WORDS:
            break
        blocks = _blocks([w for w, _, _ in words], _said_by_call(line, call, NEAR_MS))
        head = next((b for b in blocks if b.a == 0 and b.size >= CUT_WORDS), None)
        tail = next((b for b in blocks if b.a + b.size == len(words) and b.size >= CUT_WORDS), None)
        if head is not None:
            if len(words) - head.size < KEEP_WORDS:
                return None
            text = text[words[head.size][1]:]
        elif tail is not None:
            if tail.a < KEEP_WORDS:
                return None
            text = text[:words[tail.a][1]].rstrip()
        else:
            break
    if text == line[4]:
        return line
    text = text.lstrip(_EDGE)
    return (line[0], line[1], line[2], line[3], text, line[5]) if _words(text) else None


def tidy(found: list[Found]) -> Tidied:
    """The lines of a call without what the microphone repeated from it.
    Lines of any other kind of recording come back as they are."""
    call = [f for f in found if f[2] == "app" and not f[5]]
    if not call or not any(f[2] == "mic" for f in found):
        return Tidied(list(found))
    spans = _spans(call)

    under = {i: _under(f, spans) for i, f in enumerate(found) if f[2] == "mic" and not f[5]}
    copy = {i for i in under if _is_copy(found[i], call, under[i])}

    # A voice that is mostly the call: its badly heard copies go too.
    voices: dict[str, list[int]] = {}
    for i in under:
        voices.setdefault(found[i][3], []).append(i)
    for members in voices.values():
        long = [i for i in members if len(_words(found[i][4])) >= LONG]
        time = sum(max(1, found[i][1] - found[i][0]) for i in members)
        covered = sum(under[i] * max(1, found[i][1] - found[i][0]) for i in members)
        if (len(long) >= VOICE_LINES and sum(i in copy for i in long) >= VOICE_COPIES * len(long)
                and covered >= VOICE_UNDER_CALL * time):
            copy.update(i for i in members if under[i] >= UNDER_CALL)

    out = Tidied([])
    for i, line in enumerate(found):
        if i in copy:
            out.dropped += 1
            continue
        if i in under:
            cut = _cut(line, call)
            if cut is None:
                out.dropped += 1
                continue
            if cut is not line:
                out.trimmed += 1
                line = cut
        out.lines.append(line)
    return out
