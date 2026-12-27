# SPDX-License-Identifier: LicenseRef-Akroa
"""The arithmetic around a voice vector, and the shipped set of public voices."""
import numpy as np
import pytest

from app import voiceprint


def test_pieces_take_the_longest_runs_first_in_pieces_of_ten_seconds():
    got = voiceprint.pieces([(0, 3), (10, 35), (50, 50.2)], duration=60)
    assert got == [(10, 20), (20, 30), (30, 35), (0, 3)]


def test_pieces_stop_at_ninety_seconds_and_stay_inside_the_file():
    got = voiceprint.pieces([(0, 200)], duration=120)
    assert sum(b - a for a, b in got) == pytest.approx(90) and got[-1][1] <= 120
    assert voiceprint.pieces([(100, 130)], duration=110) == [(100, 110)]


def test_pieces_fall_back_to_short_runs_and_give_up_under_the_minimum():
    assert voiceprint.pieces([(0, 0.6), (5, 5.5)], duration=10) == [(0, 0.6), (5, 5.5)]
    assert voiceprint.pieces([(0, 0.3)], duration=10) == []
    # one good run is used alone: the scraps are left out
    assert voiceprint.pieces([(0, 0.6), (5, 7)], duration=10) == [(5, 7)]


def test_cohort_stats_use_the_closest_voices_and_keep_a_floor():
    cohort = np.eye(4, dtype=np.float32)
    mean, std = voiceprint.cohort_stats(np.array([1, 0, 0, 0], np.float32), cohort, top=2)
    assert mean == pytest.approx(0.5) and std == pytest.approx(0.5)
    mean, std = voiceprint.cohort_stats(np.array([0.5, 0.5, 0.5, 0.5], np.float32), cohort, top=3)
    assert mean == pytest.approx(0.5) and std == voiceprint.MIN_SPREAD


def test_the_same_score_is_weaker_between_voices_that_score_high_with_everyone():
    plain = voiceprint.normalised(0.6, (0.2, 0.05), (0.2, 0.05))
    phone = voiceprint.normalised(0.6, (0.5, 0.05), (0.5, 0.05))
    assert plain == pytest.approx(8.0) and phone == pytest.approx(2.0)


def test_the_shipped_cohort_has_both_track_kinds_and_unit_vectors():
    cohort = voiceprint.load_cohort()
    assert set(cohort) == {"mic", "app"}
    for vectors in cohort.values():
        assert vectors.ndim == 2 and vectors.shape[0] >= 60
        assert np.allclose(np.linalg.norm(vectors, axis=1), 1, atol=0.01)


def test_pieces_end_when_the_budget_left_is_a_rounding_crumb():
    # With these runs the seconds used come to 90 less a rounding crumb. The
    # cutter once added that crumb to its position, moved nowhere and never ended.
    runs = [(1.78, 13.35), (15.29, 22.42), (23.59, 31.52), (34.41, 37.46), (39.92, 50.3), (53.02, 62.68),
            (65.2, 72.87), (74.77, 81.6), (82.24, 93.07), (94.99, 99.79), (101.55, 108.91), (110.3, 116.41),
            (118.26, 126.87), (128.9, 136.02)]
    out = voiceprint.pieces(runs, 140.0)
    assert sum(b - a for a, b in out) <= voiceprint.MAX_SECONDS + 1e-6
    assert sum(b - a for a, b in out) > voiceprint.MAX_SECONDS - voiceprint.MAX_PIECE
    assert all(voiceprint.MIN_PIECE <= b - a <= voiceprint.MAX_PIECE + 1e-9 for a, b in out)


def test_short_pieces_cover_the_same_sound_in_three_second_steps():
    out = voiceprint.short_pieces([(0.0, 10.0), (20.0, 21.4), (30.0, 30.6)])
    assert [round(b - a, 2) for a, b in out] == [3.33, 3.33, 3.33, 1.4]      # the 0.6 s piece is too short to judge
    assert out[0][0] == 0.0 and abs(out[2][1] - 10.0) < 1e-9


def test_one_voice_scores_high_against_itself_and_two_voices_low():
    rng = np.random.default_rng(3)
    cohort = np.stack([voiceprint.unit(v) for v in rng.normal(size=(100, 32)).astype(np.float32)])
    one, other = voiceprint.unit(rng.normal(size=32)), voiceprint.unit(rng.normal(size=32))
    near = lambda v: voiceprint.unit(v + 0.05 * rng.normal(size=32))
    same = voiceprint.halves_alike([near(one) for _ in range(8)], [5.0] * 8, cohort)
    mixed = voiceprint.halves_alike([near(one) for _ in range(4)] + [near(other) for _ in range(4)], [5.0] * 8, cohort)
    assert same is not None and mixed is not None
    assert same > mixed + 5
    # Too little sound, or one side too short, gives no answer.
    assert voiceprint.halves_alike([near(one), near(other)], [5.0, 5.0], cohort) is None
    assert voiceprint.halves_alike([near(one) for _ in range(7)] + [near(other)], [5.0] * 7 + [3.0], cohort) is None
