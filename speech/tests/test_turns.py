# SPDX-License-Identifier: LicenseRef-Akroa
import math

import pytest

from app.turns import (PlanConfig, PlanStats, Turn, close_gaps, cut_turn, frames_to_intervals,
                       intersect, merge_same_speaker, normalize, plan_turns, relabel,
                       restrict_turns, subtract, total)

CFG = PlanConfig()


def approx(pairs):
    return [(pytest.approx(a), pytest.approx(b)) for a, b in pairs]


# ---- interval maths -------------------------------------------------------

def test_normalize_sorts_joins_and_drops_empty():
    assert normalize([(5, 6), (0, 2), (1, 3), (3, 3), (9, 8)]) == [(0, 3), (5, 6)]


def test_close_gaps_only_bridges_short_gaps():
    assert close_gaps([(0, 1), (1.5, 2), (4, 5)], 0.6) == [(0, 2), (4, 5)]


def test_subtract_and_intersect():
    assert subtract([(0, 10)], [(2, 3), (5, 7)]) == [(0, 2), (3, 5), (7, 10)]
    assert subtract([(0, 10)], [(-1, 11)]) == []
    assert subtract([(0, 10)], []) == [(0, 10)]
    assert intersect([(0, 4), (6, 10)], [(3, 7)]) == [(3, 4), (6, 7)]
    assert total(intersect([(0, 4)], [(4, 8)])) == 0


def test_frames_to_intervals_ignores_short_runs_and_clips_to_duration():
    flags = [False, True, False, True, True, True, False, True, True]
    assert frames_to_intervals(flags, hop=1.0, duration=8.5, min_duration=2.0) == [(3.0, 6.0)]
    assert frames_to_intervals(flags, hop=1.0, duration=8.5, min_duration=1.5) == [(3.0, 6.0), (7.0, 8.5)]


# ---- merging --------------------------------------------------------------

def test_merge_same_speaker_short_gap():
    turns = [Turn("A", 0, 4), Turn("A", 4.8, 9)]
    assert merge_same_speaker(turns, CFG) == [Turn("A", 0, 9)]


def test_merge_keeps_long_gap_apart():
    turns = [Turn("A", 0, 4), Turn("A", 5.5, 9)]
    assert merge_same_speaker(turns, CFG) == turns


def test_merge_never_joins_different_speakers():
    turns = [Turn("A", 0, 4), Turn("B", 4.1, 9)]
    assert merge_same_speaker(turns, CFG) == turns


def test_merge_blocked_by_other_speaker_in_between():
    turns = [Turn("A", 0, 4), Turn("B", 3.9, 4.3), Turn("A", 4.4, 9)]
    assert merge_same_speaker(turns, CFG) == turns


def test_merge_blocked_by_dropped_music_in_the_gap():
    turns = [Turn("A", 0, 4), Turn("A", 4.8, 9)]
    assert merge_same_speaker(turns, CFG, barriers=[(4.1, 4.7)]) == turns


def test_merge_chains_and_keeps_outer_times():
    turns = [Turn("A", 1, 2), Turn("A", 2.5, 3), Turn("A", 3.2, 6), Turn("B", 7, 8)]
    assert merge_same_speaker(turns, CFG) == [Turn("A", 1, 6), Turn("B", 7, 8)]


# ---- dropping music and silence -------------------------------------------

def test_music_only_stretch_is_cut_out_and_counted():
    stats = PlanStats()
    out = restrict_turns([Turn("A", 0, 60)], speech=[(0, 20), (50, 60)], music=[(20, 50)],
                         cfg=CFG, stats=stats)
    assert out == [Turn("A", 0, 20), Turn("A", 50, 60)]
    assert stats.music_seconds_dropped == pytest.approx(30)
    assert stats.turns_dropped_no_speech == 0


def test_turn_with_no_speech_is_dropped_and_counted():
    stats = PlanStats()
    out = restrict_turns([Turn("A", 0, 5), Turn("B", 10, 14)], speech=[(0.5, 4)], music=[],
                         cfg=CFG, stats=stats)
    assert [t.speaker for t in out] == ["A"]
    assert stats.turns_dropped_no_speech == 1
    assert stats.no_speech_seconds_dropped == pytest.approx(4)


def test_turn_is_tightened_to_speech_with_padding_but_never_grows():
    stats = PlanStats()
    out = restrict_turns([Turn("A", 10, 20)], speech=[(12, 15), (16, 18)], music=[],
                         cfg=CFG, stats=stats)
    assert out == [Turn("A", pytest.approx(11.8), pytest.approx(18.2))]
    out = restrict_turns([Turn("A", 10, 20)], speech=[(9, 21)], music=[], cfg=CFG, stats=PlanStats())
    assert out == [Turn("A", 10, 20)]


def test_overlapping_turns_do_not_double_count_music():
    stats = PlanStats()
    restrict_turns([Turn("A", 0, 10), Turn("B", 0, 10)], speech=[(0, 4)], music=[(5, 10)],
                   cfg=CFG, stats=stats)
    assert stats.music_seconds_dropped == pytest.approx(5)


# ---- cutting long turns ---------------------------------------------------

def speech_with_pauses(start, end, every, pause):
    out, t = [], start
    while t < end:
        out.append((t, min(t + every, end)))
        t += every + pause
    return out


def test_short_turn_is_left_whole():
    t = Turn("A", 3, 3 + CFG.max_len)
    assert cut_turn(t, [(3, 39)], CFG, PlanStats()) == [t]


def test_long_turn_is_cut_at_pauses_near_thirty_seconds():
    speech = speech_with_pauses(0, 100, every=9.4, pause=0.6)   # a pause every 10 s
    stats = PlanStats()
    pieces = cut_turn(Turn("A", 0, 100), speech, CFG, stats)
    assert stats.hard_cuts == 0
    assert pieces[0].start == 0 and pieces[-1].end == 100
    for p in pieces:
        assert p.duration <= CFG.max_len
    for a, b in zip(pieces, pieces[1:]):
        assert a.end <= b.start                    # pieces never overlap
        assert b.start - a.end <= 0.6 + 1e-9       # only the pause is left out
        # the cut sits inside a pause: no speech lies between the pieces
        assert total(intersect([(a.end, b.start)], speech)) == pytest.approx(0)
    assert all(25 <= p.duration <= 31 for p in pieces[:-1])
    # no speech is lost
    covered = total(intersect([(p.start, p.end) for p in pieces], speech))
    assert covered == pytest.approx(total(speech))


def test_cut_prefers_a_clear_pause_late_in_the_window():
    # pauses start at 16 (long), 24 (short) and 28 (clear): the 28 s one wins
    speech = [(0, 16), (18, 24), (24.25, 28), (28.6, 80)]
    pieces = cut_turn(Turn("A", 0, 80), speech, CFG, PlanStats())
    assert pieces[0] == Turn("A", 0, pytest.approx(28.2))
    assert pieces[1].start == pytest.approx(28.4)


def test_no_pause_means_hard_cut_with_touching_pieces():
    stats = PlanStats()
    pieces = cut_turn(Turn("A", 10, 110), [(10, 110)], CFG, stats)
    assert [(p.start, p.end) for p in pieces] == approx([(10, 40), (40, 70), (70, 100), (100, 110)])
    assert stats.hard_cuts == 3


def test_cut_skips_a_long_silence_inside_a_turn():
    speech = [(0, 20), (80, 130)]
    pieces = cut_turn(Turn("A", 0, 130), speech, CFG, PlanStats())
    assert pieces[0] == Turn("A", 0, pytest.approx(20.2))
    assert pieces[1].start == pytest.approx(79.8)
    assert all(p.duration <= CFG.max_len for p in pieces)


# ---- labels and the whole plan --------------------------------------------

def test_relabel_orders_speakers_by_first_appearance():
    out = relabel([Turn("7", 5, 6), Turn("2", 0, 1), Turn("7", 2, 3)])
    assert [(t.speaker, t.start) for t in out] == [("SPEAKER_00", 0), ("SPEAKER_01", 2), ("SPEAKER_01", 5)]


def test_plan_times_are_each_pieces_own_and_stay_inside_the_source_turn():
    diar = [Turn("x", 0.0, 12.0), Turn("y", 12.4, 30.0), Turn("x", 30.5, 95.0), Turn("x", 95.6, 100.0)]
    speech = [(0.3, 11.8), (12.5, 29.7)] + speech_with_pauses(30.6, 99.5, every=7.5, pause=0.5)
    pieces, stats = plan_turns(diar, speech, music=[])
    assert stats.turns_in == 4 and stats.turns_out == len(pieces)
    assert [p.speaker for p in pieces][:2] == ["SPEAKER_00", "SPEAKER_01"]
    assert all(p.end > p.start for p in pieces)
    assert all(a.start <= b.start for a, b in zip(pieces, pieces[1:]))
    assert all(p.duration <= CFG.max_len for p in pieces)
    assert pieces[0].start == pytest.approx(0.1) and pieces[0].end == pytest.approx(12.0)
    # the two x turns (gap 0.6 s) were merged before cutting, then cut at pauses
    x = [p for p in pieces if p.speaker == "SPEAKER_00" and p.start > 30]
    assert len(x) >= 2 and x[0].start == pytest.approx(30.5) and x[-1].end == pytest.approx(99.7)
    assert math.isclose(stats.music_seconds_dropped, 0)


def test_plan_drops_music_alone_but_keeps_speech_over_music():
    # 0-20 speech, 20-50 music alone (the diarizer wrongly kept it in the turn), 50-70 speech
    diar = [Turn("x", 0, 70)]
    pieces, stats = plan_turns(diar, speech=[(0.2, 19.8), (22, 48), (50.2, 69.5)], music=[(20, 50)])
    assert [(p.start, p.end) for p in pieces] == approx([(0.0, 20.0), (50.0, 69.7)])
    assert stats.music_seconds_dropped == pytest.approx(30)


def test_plan_with_nothing_but_music_returns_no_turns():
    pieces, stats = plan_turns([Turn("x", 0, 30)], speech=[(1, 29)], music=[(0, 30)])
    assert pieces == [] and stats.music_seconds_dropped == pytest.approx(30)


# ---- speaker activity bits ------------------------------------------------------

def test_activity_bits_become_turns_per_speaker_and_overlap_is_kept():
    from app.turns import activity_to_turns
    # 0.1 s frames. Speaker 0 talks 0-2 s, speaker 1 talks 1.5-4 s: both for half a second.
    bits = [1] * 15 + [3] * 5 + [2] * 20
    turns = activity_to_turns(bits, 0.1)
    assert [(t.speaker, round(t.start, 1), round(t.end, 1)) for t in turns] == [("0", 0.0, 2.0), ("1", 1.5, 4.0)]


def test_activity_closes_short_pauses_and_drops_blips():
    from app.turns import activity_to_turns
    # speaker 0: 1 s, a 0.3 s pause, 1 s. speaker 2: a 0.2 s blip.
    bits = [1] * 10 + [0] * 3 + [1] * 10 + [0] * 10 + [4] * 2
    turns = activity_to_turns(bits, 0.1)
    assert [(t.speaker, round(t.start, 1), round(t.end, 1)) for t in turns] == [("0", 0.0, 2.3)]
    assert activity_to_turns([], 0.08) == [] and activity_to_turns([0, 0], 0.08) == []
