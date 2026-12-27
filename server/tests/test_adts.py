# SPDX-License-Identifier: LicenseRef-Akroa
import pytest

from app import adts as A
from conftest import adts


def test_scan_counts_frames(tmp_path):
    f = tmp_path / "a.aac"
    f.write_bytes(adts(100))
    s = A.scan(f)
    assert (s.sample_rate, s.frames) == (48000, 100)
    assert s.duration_ms == 2133


def test_a_frame_cut_short_at_the_end_is_ignored(tmp_path):
    f = tmp_path / "a.aac"
    f.write_bytes(adts(10)[:-5])
    assert A.scan(f).frames == 9


def test_not_adts_is_an_error(tmp_path):
    f = tmp_path / "a.aac"
    f.write_bytes(b"this is not audio at all, just text")
    with pytest.raises(A.AdtsError):
        A.scan(f)
    f.write_bytes(b"")
    with pytest.raises(A.AdtsError):
        A.scan(f)


def test_cut_removes_every_frame_that_touches_the_range(tmp_path):
    f = tmp_path / "a.aac"
    data = adts(100)
    f.write_bytes(data)
    frame = len(data) // 100
    # 1000..1500 ms: frames 46 (starts 981 ms, ends 1002) to 70 (starts 1493).
    left = A.cut(f, [(1000, 1500)])
    assert left.frames == 100 - 25
    kept = f.read_bytes()
    assert kept == data[: 46 * frame] + data[71 * frame :]
    assert not f.with_name("a.aac.cut").exists()


def test_cut_everything_leaves_an_empty_file(tmp_path):
    f = tmp_path / "a.aac"
    f.write_bytes(adts(10))
    assert A.cut(f, [(0, 10_000)]).frames == 0
    assert f.read_bytes() == b""


def test_cuts_merge():
    cuts = A.add_cut([], 10, 15)
    assert cuts == [[10, 5]]
    assert A.add_cut(cuts, 30, 40) == [[10, 5], [30, 10]]
    assert A.add_cut(cuts, 12, 20) == [[10, 10]]
    assert A.add_cut(cuts, 0, 10) == [[0, 15]]
    assert A.add_cut(cuts, 5, 5) == [[10, 5]]


@pytest.mark.parametrize("track,file", [(0, 0), (9, 9), (15, 10), (29, 24), (40, 25), (41, 26), (100, 85)])
def test_time_maps_both_ways(track, file):
    cuts = [[10, 5], [30, 10]]
    assert A.track_to_file(track, cuts) == file
    assert A.file_to_track(file, cuts) == track


def test_time_inside_a_cut_maps_to_where_the_cut_was_made():
    cuts = [[10, 5], [30, 10]]
    assert A.track_to_file(12, cuts) == 10
    assert A.track_to_file(35, cuts) == 25


def test_remaining_leaves_out_what_is_already_gone():
    cuts = [[10, 5], [30, 10]]
    assert A.remaining(0, 50, cuts) == [(0, 10), (15, 30), (40, 50)]
    assert A.remaining(11, 14, cuts) == []
    assert A.remaining(12, 20, cuts) == [(15, 20)]
