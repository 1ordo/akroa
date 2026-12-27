# SPDX-License-Identifier: LicenseRef-Akroa
"""Turn logic: interval maths, merging, cutting and timing.

Pure functions over (start, end) pairs in seconds. No audio, model or network
code lives here, so every rule is covered by unit tests.
"""
from __future__ import annotations

from dataclasses import dataclass
from typing import Iterable, Sequence

Interval = tuple[float, float]


@dataclass(frozen=True)
class Turn:
    speaker: str
    start: float
    end: float

    @property
    def duration(self) -> float:
        return self.end - self.start


@dataclass
class PlanConfig:
    merge_gap: float = 1.0     # join same-speaker neighbours when the gap is at most this
    target_len: float = 30.0   # aim for pieces of about this length
    max_len: float = 36.0      # turns up to this length are left whole
    min_piece: float = 5.0     # never cut at a pause earlier than this into a piece
    min_pause: float = 0.2     # a gap in speech counts as a pause from this length
    good_pause: float = 0.5    # a pause this long is always a good place to cut
    pad: float = 0.2           # audio kept around speech when tightening a turn
    min_speech: float = 0.3    # a piece with less speech than this is dropped


@dataclass
class PlanStats:
    turns_in: int = 0
    turns_out: int = 0
    music_seconds_dropped: float = 0.0
    no_speech_seconds_dropped: float = 0.0
    silence_seconds_trimmed: float = 0.0
    turns_dropped_no_speech: int = 0
    hard_cuts: int = 0


def normalize(intervals: Iterable[Interval]) -> list[Interval]:
    """Sort, drop empty intervals and join the ones that overlap or touch."""
    out: list[Interval] = []
    for s, e in sorted((float(s), float(e)) for s, e in intervals if e > s):
        if out and s <= out[-1][1]:
            out[-1] = (out[-1][0], max(out[-1][1], e))
        else:
            out.append((s, e))
    return out


def close_gaps(intervals: Iterable[Interval], max_gap: float) -> list[Interval]:
    """Join intervals whose gap is at most max_gap."""
    out: list[Interval] = []
    for s, e in normalize(intervals):
        if out and s - out[-1][1] <= max_gap:
            out[-1] = (out[-1][0], max(out[-1][1], e))
        else:
            out.append((s, e))
    return out


def total(intervals: Iterable[Interval]) -> float:
    return sum(e - s for s, e in intervals)


def intersect(a: Iterable[Interval], b: Iterable[Interval]) -> list[Interval]:
    a, b = normalize(a), normalize(b)
    out: list[Interval] = []
    i = j = 0
    while i < len(a) and j < len(b):
        s, e = max(a[i][0], b[j][0]), min(a[i][1], b[j][1])
        if e > s:
            out.append((s, e))
        if a[i][1] <= b[j][1]:
            i += 1
        else:
            j += 1
    return out


def subtract(a: Iterable[Interval], b: Iterable[Interval]) -> list[Interval]:
    """The parts of a that are not covered by b."""
    b = normalize(b)
    out: list[Interval] = []
    for s, e in normalize(a):
        cur = s
        for bs, be in b:
            if be <= cur:
                continue
            if bs >= e:
                break
            if bs > cur:
                out.append((cur, bs))
            cur = max(cur, be)
            if cur >= e:
                break
        if cur < e:
            out.append((cur, e))
    return out


def frames_to_intervals(flags: Sequence[bool], hop: float, duration: float,
                        min_duration: float) -> list[Interval]:
    """Runs of true frames become intervals. Runs shorter than min_duration are ignored."""
    out: list[Interval] = []
    start = None
    for i, flag in enumerate(list(flags) + [False]):
        if flag and start is None:
            start = i
        elif not flag and start is not None:
            s, e = start * hop, min(i * hop, duration)
            if e - s >= min_duration:
                out.append((s, e))
            start = None
    return out


def activity_to_turns(activity: Sequence[int], hop: float, min_on: float = 0.3,
                      min_off: float = 0.5) -> list[Turn]:
    """Per-frame speaker bits become turns. Bit n set means speaker n talks in
    that frame, and several may be set at once. One speaker's pauses up to
    min_off are closed and what is left shorter than min_on is dropped, the
    same tidying the other splitter gets."""
    out: list[Turn] = []
    seen = 0
    for bits in activity:
        seen |= int(bits)
    slot = 0
    while seen >> slot:
        if (seen >> slot) & 1:
            runs = frames_to_intervals([(int(b) >> slot) & 1 == 1 for b in activity], hop, len(activity) * hop, 0.0)
            out += [Turn(str(slot), s, e) for s, e in close_gaps(runs, min_off) if e - s >= min_on]
        slot += 1
    return sorted(out, key=lambda t: (t.start, t.end))


def restrict_turns(turns: Sequence[Turn], speech: Sequence[Interval],
                   music: Sequence[Interval], cfg: PlanConfig, stats: PlanStats) -> list[Turn]:
    """Remove music-only stretches from each turn, tighten what is left to the
    speech inside it, and drop pieces that hold no speech."""
    speech, music = normalize(speech), normalize(music)
    covered = normalize((t.start, t.end) for t in turns)
    stats.music_seconds_dropped += total(intersect(covered, music))
    out: list[Turn] = []
    for t in sorted(turns, key=lambda t: (t.start, t.end)):
        for ps, pe in subtract([(t.start, t.end)], music):
            sp = intersect([(ps, pe)], speech)
            if total(sp) < cfg.min_speech:
                stats.no_speech_seconds_dropped += pe - ps
                stats.turns_dropped_no_speech += 1
                continue
            s = max(ps, sp[0][0] - cfg.pad)
            e = min(pe, sp[-1][1] + cfg.pad)
            stats.silence_seconds_trimmed += (pe - ps) - (e - s)
            out.append(Turn(t.speaker, s, e))
    return out


def merge_same_speaker(turns: Sequence[Turn], cfg: PlanConfig,
                       barriers: Sequence[Interval] = ()) -> list[Turn]:
    """Join neighbouring turns of one speaker when the gap between them is short.
    Neighbouring means next to each other in start order, so another speaker's
    turn in between keeps them apart. A barrier (dropped music) in the gap also does."""
    barriers = normalize(barriers)
    out: list[Turn] = []
    for t in sorted(turns, key=lambda t: (t.start, t.end)):
        if out:
            p = out[-1]
            gap = t.start - p.end
            blocked = gap > 0 and bool(intersect([(p.end, t.start)], barriers))
            if p.speaker == t.speaker and gap <= cfg.merge_gap and not blocked:
                out[-1] = Turn(p.speaker, p.start, max(p.end, t.end))
                continue
        out.append(t)
    return out


def cut_turn(t: Turn, speech: Sequence[Interval], cfg: PlanConfig, stats: PlanStats) -> list[Turn]:
    """Cut a long turn into pieces of about target_len, at pauses where possible.
    A piece ends where the pause starts and the next begins where it ends
    (each keeps up to pad of the pause), so piece times stay tight to the speech."""
    if t.duration <= cfg.max_len:
        return [t]
    inside = intersect([(t.start, t.end)], speech)
    pauses = [(a[1], b[0]) for a, b in zip(inside, inside[1:]) if b[0] - a[1] >= cfg.min_pause]
    out: list[Turn] = []
    cur = t.start
    while t.end - cur > cfg.max_len:
        lo, hi = cur + cfg.min_piece, cur + cfg.target_len
        cands = [p for p in pauses if lo <= p[0] <= hi]
        late = [p for p in cands if p[0] >= cur + cfg.target_len / 2]
        good = [p for p in late if p[1] - p[0] >= cfg.good_pause]
        if good:
            ps, pe = good[-1]                                   # latest clear pause
        elif late:
            ps, pe = max(late, key=lambda p: (p[1] - p[0], p[0]))  # longest short pause
        elif cands:
            ps, pe = cands[-1]
        else:
            stats.hard_cuts += 1                                # no pause: cut mid-speech
            out.append(Turn(t.speaker, cur, hi))
            cur = hi
            continue
        mid = (ps + pe) / 2
        out.append(Turn(t.speaker, cur, min(ps + cfg.pad, mid)))
        cur = max(pe - cfg.pad, mid)
    out.append(Turn(t.speaker, cur, t.end))
    return out


def relabel(turns: Sequence[Turn]) -> list[Turn]:
    """Name speakers SPEAKER_00, SPEAKER_01, ... in order of first appearance."""
    names: dict[str, str] = {}
    out = []
    for t in sorted(turns, key=lambda t: (t.start, t.end)):
        names.setdefault(t.speaker, f"SPEAKER_{len(names):02d}")
        out.append(Turn(names[t.speaker], t.start, t.end))
    return out


def plan_turns(turns: Sequence[Turn], speech: Sequence[Interval], music: Sequence[Interval],
               cfg: PlanConfig | None = None) -> tuple[list[Turn], PlanStats]:
    """From raw speaker turns to the list of pieces to transcribe."""
    cfg = cfg or PlanConfig()
    stats = PlanStats(turns_in=len(turns))
    kept = restrict_turns(turns, speech, music, cfg, stats)
    merged = merge_same_speaker(kept, cfg, barriers=music)
    pieces = [p for t in merged for p in cut_turn(t, speech, cfg, stats)]
    out = relabel(pieces)
    stats.turns_out = len(out)
    return out, stats
