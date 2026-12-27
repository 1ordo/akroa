# SPDX-License-Identifier: LicenseRef-Akroa
"""Pieces of one sentence become one line again."""
from app import joins


def line(start, end, text, speaker="mic:0", track="mic", failed=False):
    return (start, end, track, speaker, text, failed)


def texts(found):
    return [x[4] for x in joins.join(found)[0]]


def test_a_sentence_said_with_pauses_is_one_line():
    found = [line(0, 400, "So"), line(1200, 2500, "the green crates"), line(3900, 6000, "go out on Tuesday.")]
    out, joined = joins.join(found)
    assert [x[4] for x in out] == ["So the green crates go out on Tuesday."] and joined == 2
    assert out[0][:2] == (0, 6000)                                   # it spans its pieces


def test_a_finished_sentence_is_joined_only_to_what_follows_at_once():
    assert texts([line(0, 2000, "That is settled."), line(2300, 4000, "Next is the forklift.")]) == ["That is settled. Next is the forklift."]
    assert texts([line(0, 2000, "That is settled."), line(3500, 5000, "Next is the forklift.")]) == ["That is settled.", "Next is the forklift."]
    # Arabic ends a question its own way.
    assert texts([line(0, 2000, "هل وصلت الشحنة؟"), line(3500, 5000, "نعم")]) == ["هل وصلت الشحنة؟", "نعم"]


def test_another_voice_or_track_is_never_joined():
    found = [line(0, 1000, "and then"), line(1100, 2000, "yes", speaker="mic:1"), line(2100, 3000, "we close")]
    assert texts(found) == ["and then", "yes", "we close"]
    assert texts([line(0, 1000, "and then"), line(1100, 2000, "we close", speaker="app:0", track="app")]) == ["and then", "we close"]


def test_a_line_that_could_not_be_heard_stands_alone():
    found = [line(0, 1000, "and then"), line(1100, 2000, "", failed=True), line(2100, 3000, "we close")]
    out, joined = joins.join(found)
    assert [x[5] for x in out] == [False, True, False] and joined == 0


def test_a_joined_line_stays_short_enough_to_cut_around():
    words = [line(n * 1000, n * 1000 + 900, "word" * 10) for n in range(30)]      # one voice, no pause, half a minute
    out, _ = joins.join(words)
    assert len(out) > 1 and all(len(x[4]) <= joins.MAX_CHARS and x[1] - x[0] <= joins.MAX_MS for x in out)
    assert " ".join(x[4] for x in out) == " ".join(x[4] for x in words)            # nothing is lost


def test_the_worker_stores_sentences(server):
    from conftest import AUTH, adts
    server.speech.default = [
        {"speaker": "SPEAKER_00", "start": 0.0, "end": 0.4, "text": "So"},
        {"speaker": "SPEAKER_00", "start": 1.2, "end": 2.5, "text": "the green crates"},
        {"speaker": "SPEAKER_00", "start": 3.9, "end": 6.0, "text": "go out on Tuesday."},
        {"speaker": "SPEAKER_01", "start": 6.4, "end": 7.0, "text": "Fine."},
    ]
    cid = server.upload(tracks={"mic": adts(200)})
    server.work()
    lines = server.client.get(f"/api/v1/recordings/{cid}/result", headers=AUTH).json()["lines"]
    assert [x["text"] for x in lines] == ["So the green crates go out on Tuesday.", "Fine."]
    assert [x["n"] for x in lines] == [1, 2]


def test_the_page_reads_in_turns(server):
    """One voice is named once for what it says in a row, a short answer is one small row,
    a long silence is said, and a recording with many lines can be searched."""
    from conftest import APP_TOKEN, adts
    talk = [
        {"speaker": "SPEAKER_00", "start": 0.0, "end": 4.0, "text": "The green crates go out on Tuesday morning."},
        {"speaker": "SPEAKER_00", "start": 6.0, "end": 9.0, "text": "The blue ones wait for the second lorry."},
        {"speaker": "SPEAKER_01", "start": 10.0, "end": 10.6, "text": "Fine."},
        {"speaker": "SPEAKER_00", "start": 12.0, "end": 16.0, "text": "Then the yard is empty by Wednesday."},
        {"speaker": "SPEAKER_01", "start": 200.0, "end": 204.0, "text": "I am back, where were we with the yard?"},
    ]
    talk += [{"speaker": f"SPEAKER_0{n % 2}", "start": 210.0 + n * 6, "end": 214.0 + n * 6,
              "text": f"Bay {n} is counted and signed off by the yard."} for n in range(10)]
    server.speech.default = talk
    cid = server.upload(tracks={"mic": adts(2700)})
    server.work()
    assert server.client.post("/login", data={"token": APP_TOKEN}, follow_redirects=False).status_code == 303
    page = server.client.get(f"/recordings/{cid}").text

    assert page.count('class="line cont"') == 1                    # the second thing the first voice says in a row
    assert page.count('class="line brief"') == 1                   # "Fine." between two turns of the other voice
    assert page.count('class="pause"') == 1 and "3 min of silence" in page
    assert "data-find" in page and "data-strip-here" in page
    assert page.count('class="share"') == 2                        # each of the two voices, with its part of the talking
