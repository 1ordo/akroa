# SPDX-License-Identifier: LicenseRef-Akroa
"""Voices: who is who in a recording.

The rule under test: a voice is remembered only when the owner names a person
and chooses to remember their voice. Nobody else is profiled, nothing comes
from a Private or held recording, what is remembered stays in the database,
and each sample can be removed. An unknown voice stays "Speaker 1" and a weak
match is a question, never a name.

Every voice here is a made-up direction in a small space (see `voice` in
conftest). With its mean 0 and std 0.1, voice(1) scores 9.0 against
voice(.9, .436), 4.0 against voice(.4, .917) and 1.0 against voice(.1, .995).
The name score is 5.0 and the ask score 3.0.
"""
import json
import logging
import sqlite3

import pytest

from app import memory, voices
from app.config import ConfigError, Settings, from_env
from conftest import APP_TOKEN, AUTH, MCP_AUTH, Server, adts, voice
from test_privacy_flow import mcp_data

BASE = "/api/v1"
X = {"X-Requested-With": "akroa"}

OMAR, SARA = voice(1), voice(0, 1)
LIKE_OMAR = voice(.9, 0, .436)          # scores 9.0 against OMAR
MAYBE_OMAR = voice(.4, 0, .917)         # scores 4.0: a guess
STRANGER = voice(.1, 0, 0, .995)        # scores 1.0: nobody


# --- helpers --------------------------------------------------------------------

def room(server, speakers, *, heard=None, work=True, **kw):
    """One microphone. Each speaker says one six-second line, one after the
    other. `heard` is what the speech service would measure for them."""
    server.speech.lines["mic.aac"] = [{"speaker": s, "start": 8.0 * i, "end": 8.0 * i + 6, "text": f"a line from {s}"}
                                      for i, s in enumerate(speakers)]
    server.speech.voices = {f"mic:{s}": v for s, v in (heard or {}).items()}
    cid = server.upload(tracks={"mic": adts(1500)}, **kw)
    if work:
        server.work()
    return cid


def call(server, mic, app, *, heard=None, **kw):
    """A call: the microphone and the other side, as two tracks. `mic` and
    `app` list (speaker, start, end) in seconds of each track."""
    def lines(turns):
        return [{"speaker": s, "start": a, "end": b, "text": f"{s} from {a}"} for s, a, b in turns]
    server.speech.lines["mic.aac"], server.speech.lines["app.aac"] = lines(mic), lines(app)
    server.speech.voices = heard or {}
    cid = server.upload(tracks={"mic": adts(1500), "app": adts(1500, seed=4)}, source="call", **kw)
    server.work()
    return cid


def put(server, cid, label, body, headers=AUTH):
    return server.client.put(f"{BASE}/recordings/{cid}/speakers/{label}", json=body, headers=headers)


def enrol(server, name, v, speaker="E"):
    """The owner names one voice in a new recording and remembers it."""
    cid = room(server, [speaker])
    server.speech.voices = {f"mic:{speaker}": v}
    r = put(server, cid, f"mic:{speaker}", {"name": name, "remember": True})
    assert r.status_code == 200, r.text
    return cid, r.json()["speakers"][0]["person_id"]


def speakers(server, cid):
    return server.client.get(f"{BASE}/recordings/{cid}/result", headers=AUTH).json()["speakers"]


def names(server, cid):
    return [s["name"] for s in speakers(server, cid)]


def is_error(r, status, code):
    assert r.status_code == status and r.json()["error"]["code"] == code, r.text


@pytest.fixture
def signed(server):
    assert server.client.post("/login", data={"token": APP_TOKEN}, follow_redirects=False).status_code == 303
    return server


def act(server, path, body=None):
    return server.client.post(path, json=body or {}, headers=X)


# --- the numbers ------------------------------------------------------------------

def test_the_score_is_the_likeness_set_against_public_voices():
    from app.speech import Voice
    a = Voice((1.0, 0.0), 10, 0.31, 0.04)
    b = Voice((0.6, 0.8), 10, 0.20, 0.10)
    assert voices.score(a, b) == pytest.approx(0.5 * ((0.6 - 0.31) / 0.04 + (0.6 - 0.20) / 0.10))
    assert voices.score(a, b) == voices.score(b, a)
    assert voices.unpack(voices.pack((0.5, -0.25, 1.0))) == (0.5, -0.25, 1.0)      # stored as 32-bit floats


def test_an_answer_that_is_not_a_voice_is_left_out():
    from app.speech import SpeechError, parse_voices
    good = voice(1)
    got = parse_voices({"model": "m", "voices": {
        "ok": good, "short": good | {"vector": [1.0]}, "nan": good | {"vector": [float("nan")] * 8},
        "flat": good | {"std": 0}, "text": good | {"mean": "0.3"}, "list": [1, 2]}})
    assert list(got.voices) == ["ok"] and got.model == "m"
    for bad in ({}, {"model": "m"}, {"voices": {}}, [], None):
        with pytest.raises(SpeechError):
            parse_voices(bad)


def test_settings():
    base = {"AKROA_APP_TOKEN": "a" * 32, "AKROA_MCP_TOKEN": "b" * 32}
    s = from_env(base)
    assert (s.voices, s.mic_split, s.voice_name_score, s.voice_ask_score, s.voice_lead) == (True, "auto", 5.0, 3.0, 1.0)
    s = from_env(base | {"VOICES": "off", "MIC_SPLIT": "off", "VOICE_NAME_SCORE": "6", "VOICE_ASK_SCORE": "4.5",
                         "VOICE_LEAD": "2"})
    assert (s.voices, s.mic_split, s.voice_name_score, s.voice_ask_score, s.voice_lead) == (False, "off", 6.0, 4.5, 2.0)
    for bad in ({"MIC_SPLIT": "always"}, {"VOICE_NAME_SCORE": "high"}, {"VOICE_ASK_SCORE": "9"}, {"VOICE_LEAD": "-1"},
                {"VOICES": "maybe"}):
        with pytest.raises(ConfigError):
            from_env(base | bad).validate()


# --- the upgrade ------------------------------------------------------------------

def test_a_database_of_version_3_is_upgraded_and_keeps_its_names(tmp_path):
    s = Server(tmp_path / "d")
    with s.db.tx() as t:
        memory.add_person(t, "Mona Zidan", "designer")
    cid = room(s, ["A", "B"])
    assert put(s, cid, "mic:B", {"name": "Nadia"}).status_code == 200
    s.db.close()
    old = sqlite3.connect(s.settings.db_path)
    old.executescript("""
        CREATE TABLE speakers3(client_id TEXT NOT NULL REFERENCES recordings(client_id) ON DELETE CASCADE,
                               label TEXT NOT NULL, name TEXT NOT NULL, PRIMARY KEY(client_id, label));
        INSERT INTO speakers3 SELECT client_id, label, name FROM speakers;
        DROP TABLE speakers; ALTER TABLE speakers3 RENAME TO speakers;
        DROP TABLE voice_samples;
        ALTER TABLE recordings DROP COLUMN need_voices;
        ALTER TABLE people DROP COLUMN is_me;
        UPDATE meta SET value = '3' WHERE key = 'schema';
    """)
    old.commit(); old.close()

    s.start()
    assert s.rows("SELECT value FROM meta WHERE key = 'schema'")[0]["value"] == "6"
    assert s.rows("SELECT label, name, person_id, match, same_as, refused FROM speakers") == [
        {"label": "mic:B", "name": "Nadia", "person_id": None, "match": None, "same_as": None, "refused": "[]"}]
    assert s.rows("SELECT name, is_me FROM people") == [{"name": "Mona Zidan", "is_me": 0}]
    assert s.rows("SELECT need_voices FROM recordings") == [{"need_voices": 0}]
    assert names(s, cid) == ["Speaker 1", "Nadia"]
    # And the new things work on it.
    s.speech.voices = {"mic:A": OMAR}
    r = put(s, cid, "mic:A", {"name": "Omar Farouk", "remember": True})
    assert r.status_code == 200 and names(s, cid) == ["Omar Farouk", "Nadia"]
    assert s.count("voice_samples") == 1
    s.db.close()


# --- the microphone on a call -----------------------------------------------------

MIC = [("SPEAKER_00", 0, 6), ("SPEAKER_01", 10, 16)]
APP = [("SPEAKER_00", 10, 16), ("SPEAKER_01", 20, 26)]


def test_the_microphone_is_split_only_when_the_speech_service_splits_well(server):
    cid = call(server, MIC, APP)                    # the splitter of before: the microphone is one person
    assert {c["file"]: c["params"]["diarize"] for c in server.speech.calls} == {"mic.aac": "false", "app.aac": "true"}
    assert {r["speaker"] for r in server.rows("SELECT speaker FROM segments")} == {"me", "app:SPEAKER_00", "app:SPEAKER_01"}
    assert names(server, cid) == ["Me", "Speaker 1", "Speaker 2"] and speakers(server, cid)[0]["me"] is True

    server.speech.calls.clear()
    server.speech.splitter = "nemotron"
    cid = call(server, MIC, APP)
    assert {c["file"]: c["params"]["diarize"] for c in server.speech.calls} == {"mic.aac": "true", "app.aac": "true"}
    assert {r["speaker"] for r in server.rows("SELECT speaker FROM segments WHERE client_id = ?", (cid,))} == {
        "mic:SPEAKER_00", "mic:SPEAKER_01", "app:SPEAKER_00", "app:SPEAKER_01"}


def test_mic_split_off_keeps_the_microphone_as_one_person(tmp_path):
    s = Server(tmp_path / "d", mic_split="off")
    s.speech.splitter = "nemotron"
    call(s, MIC, APP)
    assert s.speech.health_calls == 0
    assert {r["speaker"] for r in s.rows("SELECT speaker FROM segments")} == {"me", "app:SPEAKER_00", "app:SPEAKER_01"}
    s.db.close()


def test_a_room_recording_never_asks_how_the_service_splits(server):
    room(server, ["A"])
    assert server.speech.health_calls == 0


# --- one person heard on both tracks ----------------------------------------------

def test_a_person_heard_on_both_tracks_is_one_person_with_one_name(server):
    server.speech.splitter = "nemotron"
    # The far end's first speaker comes out of the laptop and into the microphone.
    cid = call(server, MIC, APP)
    assert server.speech.voice_calls == []                      # joined by time alone: no voice was measured
    rows = {r["label"]: r["same_as"] for r in server.rows("SELECT label, same_as FROM speakers")}
    assert rows == {"app:SPEAKER_00": "mic:SPEAKER_01"}
    listed = speakers(server, cid)
    assert [(s["label"], s["name"]) for s in listed] == [
        ("mic:SPEAKER_00", "Me"), ("mic:SPEAKER_01", "Speaker 1"), ("app:SPEAKER_01", "Speaker 2")]
    lines = server.client.get(f"{BASE}/recordings/{cid}/result", headers=AUTH).json()["lines"]
    assert [l["speaker"] for l in lines] == ["Me", "Speaker 1", "Speaker 1", "Speaker 2"]
    # A name given to either label names the pair, and it is counted once.
    assert put(server, cid, "app:SPEAKER_00", {"name": "Nadia"}).status_code == 200
    assert names(server, cid) == ["Me", "Nadia", "Speaker 2"]
    assert mcp_data(server, "get_recording", id=cid)["speakers"] == ["Me", "Nadia", "Speaker 2"]
    assert put(server, cid, "mic:SPEAKER_01", {"name": None}).status_code == 200
    assert names(server, cid) == ["Me", "Speaker 1", "Speaker 2"]


def test_voices_that_only_touch_are_not_joined(server):
    server.speech.splitter = "nemotron"
    cid = call(server, [("SPEAKER_00", 0, 6), ("SPEAKER_01", 10, 16)], [("SPEAKER_00", 14, 26)])
    assert server.count("speakers", "same_as IS NOT NULL") == 0     # 2 s of 6 overlap: under half
    assert len(speakers(server, cid)) == 3


def test_two_tracks_with_the_same_voice_are_joined_when_the_voices_match(server):
    enrol(server, "Omar Farouk", OMAR)
    server.speech.splitter = "nemotron"
    cid = call(server, [("SPEAKER_00", 0, 6)], [("SPEAKER_00", 10, 16), ("SPEAKER_01", 20, 26)],
               heard={"mic:SPEAKER_00": voice(0, 0, 1), "app:SPEAKER_00": voice(0, 0, .9, .436), "app:SPEAKER_01": STRANGER})
    assert server.rows("SELECT label, same_as FROM speakers WHERE same_as IS NOT NULL") == [
        {"label": "app:SPEAKER_00", "same_as": "mic:SPEAKER_00"}]
    assert len(speakers(server, cid)) == 2


# --- naming -----------------------------------------------------------------------

def test_no_voice_is_measured_while_nobody_is_remembered(server):
    room(server, ["A", "B"], heard={"A": OMAR, "B": SARA})
    server.speech.splitter = "nemotron"
    call(server, MIC, APP)
    assert server.speech.voice_calls == [] and server.count("voice_samples") == 0


def test_a_remembered_voice_is_named_in_a_later_recording(server):
    first, omar = enrol(server, "Omar Farouk", OMAR)
    assert server.rows("SELECT person_id, client_id, label, track, model, seconds FROM voice_samples") == [
        {"person_id": omar, "client_id": first, "label": "mic:E", "track": "mic", "model": "eres2net-en-1", "seconds": 40.0}]
    assert speakers(server, first) == [{"label": "mic:E", "name": "Omar Farouk", "person_id": omar, "me": False,
                                        "match": "owner", "guess": None, "remembered": True}]
    server.speech.voice_calls.clear()
    cid = room(server, ["A", "B"], heard={"A": STRANGER, "B": LIKE_OMAR})
    assert speakers(server, cid) == [
        {"label": "mic:A", "name": "Speaker 1", "person_id": None, "me": False, "match": None, "guess": None, "remembered": False},
        {"label": "mic:B", "name": "Omar Farouk", "person_id": omar, "me": False, "match": "voice", "guess": None, "remembered": False}]
    # Each voice was sent with the stretches where it talks alone, in seconds of the file.
    assert server.speech.voice_calls == [{"file": "mic.aac", "track": "mic",
                                          "speakers": {"mic:A": [[0.0, 6.0]], "mic:B": [[8.0, 14.0]]}}]
    # The points were written with the name, and so is everything the MCP reads.
    assert "Omar Farouk: a line from B" in server.points.asked("points")[-1]["user"]
    assert mcp_data(server, "get_recording", id=cid)["speakers"] == ["Omar Farouk", "Speaker 1"]
    assert server.count("voice_samples") == 1                   # being recognised adds nothing


def test_only_the_stretches_where_a_voice_talks_alone_are_sent(server):
    enrol(server, "Omar Farouk", OMAR)
    server.speech.voice_calls.clear()
    server.speech.lines["mic.aac"] = [
        {"speaker": "A", "start": 0.0, "end": 10.0, "text": "a long turn"},
        {"speaker": "B", "start": 4.0, "end": 6.0, "text": "talking over it"},
        {"speaker": "A", "start": 20.0, "end": 20.2, "text": "mm"}]
    server.upload(tracks={"mic": adts(1500)}); server.work()
    asked = server.speech.voice_calls[0]["speakers"]
    assert asked == {"mic:A": [[0.0, 4.0], [6.0, 10.0]]}        # B never talks alone, and 0.2 s says nothing


def test_a_weak_match_is_a_guess_and_never_a_name(server):
    _, omar = enrol(server, "Omar Farouk", OMAR)
    cid = room(server, ["A"], heard={"A": MAYBE_OMAR})
    assert speakers(server, cid) == [{"label": "mic:A", "name": "Speaker 1", "person_id": None, "me": False,
                                      "match": "guess", "guess": {"person_id": omar, "name": "Omar Farouk"},
                                      "remembered": False}]
    # Nothing Claude can read says who it might be.
    assert mcp_data(server, "get_recording", id=cid)["speakers"] == ["Speaker 1"]
    assert [l["speaker"] for l in mcp_data(server, "get_transcript", id=cid)["lines"]] == ["Speaker 1"]
    for tool, args in (("get_recording", {"id": cid}), ("get_transcript", {"id": cid}), ("list_recordings", {}),
                       ("list_people", {}), ("get_person", {"name": "Omar Farouk"})):
        text = json.dumps(mcp_data(server, tool, **args))
        assert not any(word in text for word in ("guess", "vector", "voice", "match", "score")), tool
    assert "Speaker 1: a line from A" in server.points.asked("points")[-1]["user"]


def test_a_short_voice_is_a_guess_at_most(server):
    _, omar = enrol(server, "Omar Farouk", OMAR)
    cid = room(server, ["A"], heard={"A": LIKE_OMAR | {"seconds": 2.0}})
    assert speakers(server, cid)[0]["match"] == "guess" and names(server, cid) == ["Speaker 1"]


def test_a_voice_close_to_two_people_is_not_named(server):
    _, omar = enrol(server, "Omar Farouk", OMAR)
    _, sara = enrol(server, "Sara Lind", voice(.95, .312), speaker="F")
    cid = room(server, ["A"], heard={"A": voice(.99, .141)})         # 9.9 for one, 9.8 for the other
    listed = speakers(server, cid)[0]
    assert listed["name"] == "Speaker 1" and listed["match"] == "guess" and listed["guess"]["person_id"] in (omar, sara)
    # With a clear lead the same voice is named.
    cid = room(server, ["B"], heard={"B": voice(.99, -.141)})        # 9.9 against 8.97: not enough
    assert speakers(server, cid)[0]["match"] == "guess"
    cid = room(server, ["C"], heard={"C": voice(.9, -.436)})         # 9.0 against 7.2
    assert speakers(server, cid)[0]["match"] == "voice" and names(server, cid) == ["Omar Farouk"]


def test_one_person_is_one_voice_in_a_recording(server):
    _, omar = enrol(server, "Omar Farouk", OMAR)
    cid = room(server, ["A", "B"], heard={"A": voice(.7, 0, .714), "B": LIKE_OMAR})
    assert [(s["name"], s["match"]) for s in speakers(server, cid)] == [("Speaker 1", "guess"), ("Omar Farouk", "voice")]
    # A voice the owner already gave to that person keeps it, whatever another voice scores.
    cid = room(server, ["A", "B"])
    assert put(server, cid, "mic:A", {"person_id": omar, "remember": False}).status_code == 200
    server.speech.voices = {"mic:B": LIKE_OMAR}
    with server.db.tx() as t:
        t.execute("UPDATE recordings SET need_voices = 1 WHERE client_id = ?", (cid,))
    server.work()
    assert [(s["name"], s["match"]) for s in speakers(server, cid)] == [("Omar Farouk", "owner"), ("Speaker 2", "guess")]


def test_samples_from_the_same_kind_of_track_are_tried_first(server):
    """Omar was remembered from a microphone and from a call. On a call, the
    sample from a call decides, not the better-scoring one from a room."""
    _, omar = enrol(server, "Omar Farouk", OMAR)
    with server.db.tx() as t:
        row = t.one("SELECT * FROM voice_samples")
        t.execute("INSERT INTO voice_samples(person_id, client_id, label, track, model, vector, mean, std, seconds, created_ms) "
                  "VALUES(?,?,?,?,?,?,?,?,?,?)", (omar, row["client_id"], "x", "app", row["model"],
                                                voices.pack(voice(0, 1)["vector"]), 0.0, 0.1, 30.0, 1))
    cid = call(server, [("S", 0, 6)], [("T", 10, 16)], heard={"app:T": OMAR})
    assert [s["match"] for s in speakers(server, cid)] == [None, None]       # 10.0 against the room sample is not used
    cid = call(server, [("S", 0, 6)], [("T", 10, 16)], heard={"app:T": voice(0, 1)})
    assert speakers(server, cid)[1]["name"] == "Omar Farouk"


def test_a_sample_made_by_another_model_is_not_compared(server):
    enrol(server, "Omar Farouk", OMAR)
    server.speech.voice_model = "another-model-2"
    cid = room(server, ["A"], heard={"A": OMAR})
    assert speakers(server, cid)[0]["match"] is None


def test_voices_off_measures_and_matches_nothing(tmp_path):
    s = Server(tmp_path / "d")
    first, _ = enrol(s, "Omar Farouk", OMAR)
    s.db.close()
    s.overrides = {"voices": False}
    s.start()
    s.speech.voice_calls.clear()
    cid = room(s, ["A"], heard={"A": OMAR})
    assert s.speech.voice_calls == [] and names(s, cid) == ["Speaker 1"]
    is_error(put(s, cid, "mic:A", {"name": "Omar Farouk", "remember": True}), 409, "voices_off")
    assert put(s, cid, "mic:A", {"name": "Omar Farouk"}).status_code == 200          # a plain name still works
    s.db.close()


# --- the owner's answers ------------------------------------------------------------

def test_yes_to_a_guess_names_the_voice_and_keeps_a_sample(server):
    _, omar = enrol(server, "Omar Farouk", OMAR)
    cid = room(server, ["A"], heard={"A": MAYBE_OMAR})
    r = put(server, cid, "mic:A", {"confirm": True})
    assert r.status_code == 200 and r.json()["speakers"] == [
        {"label": "mic:A", "name": "Omar Farouk", "person_id": omar, "me": False, "match": "owner", "guess": None,
         "remembered": True}]
    assert server.count("voice_samples", "person_id = ?", (omar,)) == 2
    is_error(put(server, cid, "mic:A", {"confirm": True}), 409, "no_guess")


def test_yes_to_a_guess_without_sound_still_names_the_voice(server):
    _, omar = enrol(server, "Omar Farouk", OMAR)
    cid = room(server, ["A"], heard={"A": MAYBE_OMAR})
    server.audio.remove_recording(cid)
    with server.db.tx() as t:
        t.execute("UPDATE recordings SET audio_deleted_ms = 1 WHERE client_id = ?", (cid,))
    assert put(server, cid, "mic:A", {"confirm": True}).status_code == 200
    assert names(server, cid) == ["Omar Farouk"] and server.count("voice_samples") == 1


def test_no_to_a_guess_is_remembered_and_the_pair_is_never_proposed_again(server):
    _, omar = enrol(server, "Omar Farouk", OMAR)
    cid = room(server, ["A"], heard={"A": MAYBE_OMAR})
    r = put(server, cid, "mic:A", {"confirm": False})
    assert r.json()["speakers"] == [{"label": "mic:A", "name": "Speaker 1", "person_id": None, "me": False,
                                     "match": "no", "guess": None, "remembered": False}]
    assert server.rows("SELECT match, refused FROM speakers") [-1] == {"match": "no", "refused": f"[{omar}]"}
    # The recording is looked at again, with an even better score this time.
    server.speech.voices = {"mic:A": OMAR}
    with server.db.tx() as t:
        t.execute("UPDATE recordings SET need_voices = 1 WHERE client_id = ?", (cid,))
    server.work()
    assert speakers(server, cid)[0]["name"] == "Speaker 1" and speakers(server, cid)[0]["guess"] is None
    # Another person can still be proposed for it.
    _, sara = enrol(server, "Sara Lind", OMAR, speaker="F")
    server.speech.voices = {"mic:A": OMAR}
    server.work()
    assert speakers(server, cid)[0]["name"] == "Sara Lind"


def test_no_to_a_name_a_voice_gave_takes_it_off(server):
    _, omar = enrol(server, "Omar Farouk", OMAR)
    cid = room(server, ["A"], heard={"A": LIKE_OMAR})
    assert names(server, cid) == ["Omar Farouk"]
    assert put(server, cid, "mic:A", {"confirm": False}).status_code == 200
    assert names(server, cid) == ["Speaker 1"] and speakers(server, cid)[0]["match"] == "no"


def test_the_name_the_owner_types_always_wins(server):
    _, omar = enrol(server, "Omar Farouk", OMAR)
    cid = room(server, ["A", "B"], work=False)
    server.speech.voices = {"mic:A": LIKE_OMAR, "mic:B": STRANGER}
    server.work()
    assert names(server, cid) == ["Omar Farouk", "Speaker 2"]
    assert put(server, cid, "mic:A", {"name": "Tarek"}).status_code == 200
    assert speakers(server, cid)[0] == {"label": "mic:A", "name": "Tarek", "person_id": None, "me": False, "match": None,
                                        "guess": None, "remembered": False}
    # A voice the owner named is never measured again.
    server.speech.voice_calls.clear()
    with server.db.tx() as t:
        t.execute("UPDATE recordings SET need_voices = 1 WHERE client_id = ?", (cid,))
    server.work()
    assert list(server.speech.voice_calls[0]["speakers"]) == ["mic:B"] and names(server, cid) == ["Tarek", "Speaker 2"]


def test_typing_over_a_remembered_voice_removes_the_sample_it_gave(server):
    first, omar = enrol(server, "Omar Farouk", OMAR)
    assert put(server, first, "mic:E", {"name": "Somebody else"}).status_code == 200
    assert server.count("voice_samples") == 0 and names(server, first) == ["Somebody else"]
    assert server.count("people", "id = ?", (omar,)) == 1               # the person stays in memory


# --- me -----------------------------------------------------------------------------

def test_one_voice_on_the_microphone_of_a_call_is_me_until_my_voice_is_remembered(server):
    server.speech.splitter = "nemotron"
    cid = call(server, [("S", 0, 6)], [("T", 10, 16)])
    assert speakers(server, cid)[0] == {"label": "mic:S", "name": "Me", "person_id": None, "me": True, "match": None,
                                        "guess": None, "remembered": False}
    # Two voices on the microphone: nobody is assumed.
    two = call(server, [("S", 0, 6), ("U", 20, 26)], [("T", 10, 16)])
    assert names(server, two) == ["Speaker 1", "Speaker 2", "Speaker 3"]

    # The owner remembers their own voice from the first call.
    server.speech.voices = {"mic:S": OMAR}
    r = put(server, cid, "mic:S", {"me": True, "remember": True})
    me = r.json()["speakers"][0]["person_id"]
    assert r.json()["speakers"][0] == {"label": "mic:S", "name": "Me", "person_id": me, "me": True, "match": "owner",
                                       "guess": None, "remembered": True}
    assert server.rows("SELECT name, is_me, status, origin FROM people") == [
        {"name": "Me", "is_me": 1, "status": "approved", "origin": "manual"}]

    # From now on the microphone is matched like everybody else and never assumed.
    other = call(server, [("S", 0, 6)], [("T", 10, 16)], heard={"mic:S": STRANGER, "app:T": voice(0, 0, 0, 0, 1)})
    assert names(server, other) == ["Speaker 1", "Speaker 2"] and speakers(server, other)[0]["me"] is False
    mine = call(server, [("S", 0, 6)], [("T", 10, 16)], heard={"mic:S": LIKE_OMAR, "app:T": voice(0, 0, 0, 0, 1)})
    assert speakers(server, mine)[0] == {"label": "mic:S", "name": "Me", "person_id": me, "me": True, "match": "voice",
                                         "guess": None, "remembered": False}
    # There is one "me". Saying it again somewhere else makes no second person.
    assert put(server, two, "mic:U", {"me": True, "remember": False}).status_code == 200
    assert server.count("people", "is_me = 1") == 1 and names(server, two) == ["Speaker 1", "Speaker 2", "Me"]


def test_a_guess_that_it_is_me_asks_about_you(server):
    cid = room(server, ["E"])
    server.speech.voices = {"mic:E": OMAR}
    assert put(server, cid, "mic:E", {"me": True, "remember": True}).status_code == 200
    cid = room(server, ["A"], heard={"A": MAYBE_OMAR})
    assert speakers(server, cid)[0]["guess"]["name"] == "you" and names(server, cid) == ["Speaker 1"]


# --- Private, held, deleted, forgotten --------------------------------------------------

@pytest.mark.private_full
def test_a_private_recording_is_never_matched_and_gives_no_sample(server):
    _, omar = enrol(server, "Omar Farouk", OMAR)
    server.speech.voice_calls.clear()
    cid = room(server, ["A"], heard={"A": OMAR}, mode="private")
    assert server.status(cid) == "done" and server.count("segments", "client_id = ?", (cid,)) == 1
    assert server.speech.voice_calls == [] and names(server, cid) == ["Speaker 1"]
    assert server.rows("SELECT need_voices FROM recordings WHERE client_id = ?", (cid,)) == [{"need_voices": 0}]
    is_error(put(server, cid, "mic:A", {"name": "Omar Farouk", "remember": True}), 409, "not_work")
    is_error(put(server, cid, "mic:A", {"person_id": omar, "remember": True}), 409, "not_work")
    assert server.count("voice_samples") == 1 and server.speech.voice_calls == []
    assert put(server, cid, "mic:A", {"name": "Omar"}).status_code == 200            # a plain name is still allowed
    assert names(server, cid) == ["Omar"]


def test_a_held_recording_is_not_matched_until_its_owner_says_it_is_work(server):
    enrol(server, "Omar Farouk", OMAR)
    server.speech.voice_calls.clear()
    server.points.gate = {"call": "personal"}
    cid = room(server, ["A"], heard={"A": OMAR})
    assert server.rows("SELECT hold FROM recordings WHERE client_id = ?", (cid,)) == [{"hold": "personal"}]
    assert server.speech.voice_calls == [] and server.count("segments", "client_id = ?", (cid,)) == 0
    r = server.client.post(f"{BASE}/recordings/{cid}/decision", json={"decision": "work"}, headers=AUTH)
    assert r.status_code == 200
    server.work()
    assert names(server, cid) == ["Omar Farouk"] and len(server.speech.voice_calls) == 1


def test_turning_a_recording_private_removes_the_sample_it_gave_and_what_it_named(server):
    first, omar = enrol(server, "Omar Farouk", OMAR)
    later = room(server, ["A"], heard={"A": LIKE_OMAR})
    guessed = room(server, ["B"], heard={"B": MAYBE_OMAR})
    assert names(server, later) == ["Omar Farouk"] and speakers(server, guessed)[0]["guess"]
    r = server.client.patch(f"{BASE}/recordings/{first}", json={"mode": "private"}, headers=AUTH)
    assert r.status_code == 200
    assert server.count("voice_samples") == 0
    # With no sample left, the names and guesses it gave elsewhere come off.
    assert names(server, later) == ["Speaker 1"] and speakers(server, later)[0]["match"] is None
    assert speakers(server, guessed)[0]["guess"] is None
    assert server.count("speakers", "person_id IS NOT NULL") == 0
    assert server.count("people", "id = ?", (omar,)) == 1               # the person stays: only the voice went


@pytest.mark.private_full
def test_a_private_recording_keeps_the_owners_name_as_plain_text(server):
    first, omar = enrol(server, "Omar Farouk", OMAR)
    server.client.patch(f"{BASE}/recordings/{first}", json={"mode": "private"}, headers=AUTH)
    assert server.count("voice_samples") == 0
    assert server.rows("SELECT name, person_id, match FROM speakers") == [{"name": "Omar Farouk", "person_id": None, "match": None}]
    assert names(server, first) == ["Omar Farouk"]


def test_a_held_recording_loses_the_sample_it_gave(server):
    first, _ = enrol(server, "Omar Farouk", OMAR)
    with server.db.tx() as t:           # its opening is checked again, and this time it is personal
        t.execute("UPDATE recordings SET status = 'queued', need_check = 1 WHERE client_id = ?", (first,))
    server.points.gate = {"call": "personal"}
    server.work()
    assert server.rows("SELECT hold FROM recordings") == [{"hold": "personal"}]
    assert server.count("voice_samples") == 0


def test_deleting_a_recording_removes_the_sample_it_gave(server):
    first, omar = enrol(server, "Omar Farouk", OMAR)
    later = room(server, ["A"], heard={"A": LIKE_OMAR})
    assert server.client.delete(f"{BASE}/recordings/{first}", headers=AUTH).status_code == 204
    assert server.count("voice_samples") == 0 and names(server, later) == ["Speaker 1"]


def test_forgetting_a_stretch_removes_the_sample_and_matches_again(server):
    first, omar = enrol(server, "Omar Farouk", OMAR)
    second = room(server, ["A"], heard={"A": LIKE_OMAR}, started="2026-12-22T11:00:00+02:00", ended="2026-12-22T11:01:00+02:00")
    assert put(server, second, "mic:A", {"confirm": False}).status_code == 200          # say no, then yes by hand
    assert put(server, second, "mic:A", {"person_id": omar, "remember": True}).status_code == 200
    assert server.count("voice_samples") == 2
    r = server.client.post(f"{BASE}/forget", headers=AUTH,
                           json={"from": "2026-12-22T11:00:20+02:00", "to": "2026-12-22T11:00:30+02:00"})
    assert r.status_code == 200
    assert [r["client_id"] for r in server.rows("SELECT client_id FROM voice_samples")] == [first]
    server.work()
    assert names(server, second) == ["Omar Farouk"]             # what the owner said about the voice stays
    assert speakers(server, second)[0]["remembered"] is False


def test_forgetting_a_person_removes_their_voice(signed):
    first, omar = enrol(signed, "Omar Farouk", OMAR)
    later = room(signed, ["A"], heard={"A": LIKE_OMAR})
    assert act(signed, f"/web/people/{omar}/forget").status_code == 200
    assert signed.count("voice_samples") == 0 and signed.count("people") == 0
    assert names(signed, later) == ["Speaker 1"] and names(signed, first) == ["Speaker 1"]


def test_a_removed_sample_is_gone_from_the_disk(signed):
    """A removed sample goes through the same compaction as a forget."""
    first, omar = enrol(signed, "Omar Farouk", voice(.123456789, .987654321))
    with signed.db.tx() as t:
        blob = t.one("SELECT vector FROM voice_samples")["vector"]
    signed.db._conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    assert any(blob in p.read_bytes() for p in signed.data_dir.rglob("*") if p.is_file())
    sample = signed.rows("SELECT id FROM voice_samples")[0]["id"]
    assert act(signed, f"/web/voices/{sample}/remove").status_code == 200
    assert not any(blob in p.read_bytes() for p in signed.data_dir.rglob("*") if p.is_file())


# --- samples ------------------------------------------------------------------------

def test_five_samples_per_person_and_track_and_the_newest_win(server):
    _, omar = enrol(server, "Omar Farouk", OMAR)
    made = []
    for i in range(6):
        cid = room(server, [f"S{i}"])
        server.speech.voices = {f"mic:S{i}": OMAR}
        assert put(server, cid, f"mic:S{i}", {"person_id": omar, "remember": True}).status_code == 200
        made.append(cid)
        with server.db.tx() as t:       # each sample a little older than the next
            t.execute("UPDATE voice_samples SET created_ms = created_ms - 1000")
    kept = [r["client_id"] for r in server.rows("SELECT client_id FROM voice_samples ORDER BY created_ms")]
    assert kept == made[1:]
    # Remembering the same voice of the same recording again replaces its sample.
    assert put(server, made[5], "mic:S5", {"person_id": omar, "remember": True}).status_code == 200
    assert server.count("voice_samples") == 5


def test_remembering_a_voice_looks_at_finished_recordings_again(server):
    before = room(server, ["A", "B"], heard={"A": LIKE_OMAR, "B": STRANGER})
    assert put(server, before, "mic:B", {"name": "Nadia"}).status_code == 200
    assert names(server, before) == ["Speaker 1", "Nadia"] and server.speech.voice_calls == []
    points = server.rows("SELECT id, text FROM points WHERE client_id = ?", (before,))
    _, omar = enrol(server, "Omar Farouk", OMAR)
    assert server.rows("SELECT need_voices, status FROM recordings WHERE client_id = ?", (before,)) == [
        {"need_voices": 1, "status": "done"}]
    server.speech.voices = {"mic:A": LIKE_OMAR, "mic:B": OMAR}
    server.work()
    assert names(server, before) == ["Omar Farouk", "Nadia"]            # the voice the owner named is left alone
    assert [list(c["speakers"]) for c in server.speech.voice_calls[1:]] == [["mic:A"]]
    assert server.status(before) == "done" and server.rows("SELECT id, text FROM points WHERE client_id = ?", (before,)) == points  # nothing else was redone
    assert server.rows("SELECT need_voices FROM recordings WHERE client_id = ?", (before,)) == [{"need_voices": 0}]


def test_a_recording_without_sound_is_not_looked_at_again(server):
    before = room(server, ["A"])
    server.audio.remove_recording(before)
    with server.db.tx() as t:
        t.execute("UPDATE recordings SET audio_deleted_ms = 1 WHERE client_id = ?", (before,))
    enrol(server, "Omar Farouk", OMAR)
    assert server.rows("SELECT need_voices FROM recordings WHERE client_id = ?", (before,)) == [{"need_voices": 0}]


# --- when the speech service is down --------------------------------------------------

def test_a_recording_is_finished_even_when_voices_cannot_be_measured(server, caplog):
    enrol(server, "Omar Farouk", OMAR)
    server.speech.voice_status = 503
    cid = room(server, ["A"], heard={"A": LIKE_OMAR})
    assert server.status(cid) == "done" and server.count("points", "client_id = ?", (cid,)) == 1
    assert server.rows("SELECT need_voices, error FROM recordings WHERE client_id = ?", (cid,)) == [
        {"need_voices": 1, "error": None}]
    assert names(server, cid) == ["Speaker 1"]
    # It is tried again later, and then the voice is found.
    server.speech.voice_status = 200
    server.app.state.worker._voices_after = 0
    server.work()
    assert names(server, cid) == ["Omar Farouk"]


def test_remembering_fails_cleanly_when_the_speech_service_is_down(server):
    cid = room(server, ["A"])
    server.speech.voice_status = 500
    is_error(put(server, cid, "mic:A", {"name": "Omar Farouk", "remember": True}), 503, "speech_unavailable")
    assert server.count("voice_samples") == 0


def test_the_numbers_of_a_voice_never_reach_a_log(server, caplog):
    caplog.set_level(logging.DEBUG)
    special = voice(.123456789, .987654321)
    enrol(server, "Omar Farouk", special)
    room(server, ["A"], heard={"A": special})
    server.speech.voice_status = 500
    room(server, ["B"], heard={"B": special})
    text = caplog.text
    assert "voices:" in text                                    # the stage does log what it did
    for number in special["vector"][:2]:
        assert str(number)[:8] not in text and f"{number:.4f}" not in text


# --- the routes -----------------------------------------------------------------------

def test_the_speaker_route_checks_who_asks_and_what_is_sent(server):
    cid = room(server, ["A"])
    url = f"{BASE}/recordings/{cid}/speakers/mic:A"
    is_error(server.client.put(url, json={"name": "X"}), 401, "unauthorized")
    is_error(server.client.put(url, json={"name": "X"}, headers=MCP_AUTH), 403, "forbidden")        # never for Claude's token
    for bad in ([], "name", {}, {"name": 3}, {"name": "x" * 61}, {"person_id": "3"}, {"person_id": True},
                {"confirm": "yes"}, {"name": "X", "remember": "yes"}, {"me": False}):
        is_error(put(server, cid, "mic:A", bad), 400, "bad_request")
    is_error(put(server, cid, "mic:nobody", {"name": "X"}), 404, "not_found")
    is_error(put(server, "0" * 8 + "-0000-4000-8000-" + "0" * 12, "mic:A", {"name": "X"}), 404, "not_found")
    is_error(put(server, cid, "mic:A", {"person_id": 999, "remember": False}), 404, "not_found")
    is_error(put(server, cid, "mic:A", {"confirm": True}), 409, "no_guess")
    is_error(put(server, cid, "mic:A", {"confirm": False}), 409, "no_guess")
    assert server.count("speakers") == 0 and server.count("people") == 0


def test_two_people_taken_for_one_voice_are_not_remembered(server):
    # The speech service says how alike the two halves of a voice are. Under
    # the ask score they are two people, and nothing of them is kept.
    cid = room(server, ["A", "B"], heard={"A": OMAR | {"alike": 1.2}, "B": SARA | {"alike": 11.0}})
    is_error(put(server, cid, "mic:A", {"name": "Omar Farouk", "remember": True}), 409, "mixed_voice")
    assert server.count("voice_samples") == 0
    assert names(server, cid) == ["Omar Farouk", "Speaker 2"]                 # the name stays, as the owner said it
    assert speakers(server, cid)[0]["remembered"] is False
    assert put(server, cid, "mic:B", {"name": "Sara Nabil", "remember": True}).status_code == 200
    assert server.count("voice_samples") == 1


def test_a_voice_that_sounds_like_two_people_is_asked_about_and_never_named(server):
    _, omar = enrol(server, "Omar Farouk", OMAR)
    cid = room(server, ["A"], heard={"A": OMAR | {"alike": 0.4}})
    listed = speakers(server, cid)
    assert listed[0]["name"] == "Speaker 1" and listed[0]["match"] == "guess"
    assert listed[0]["guess"] == {"person_id": omar, "name": "Omar Farouk"}
    # The same voice in one piece is named.
    again = room(server, ["A"], heard={"A": OMAR | {"alike": 9.0}}, started="2026-12-23T10:00:00+02:00", ended="2026-12-23T10:01:00+02:00")
    assert names(server, again) == ["Omar Farouk"]


def test_remember_needs_sound_and_enough_of_the_voice(server):
    cid = room(server, ["A", "B"])
    is_error(put(server, cid, "mic:A", {"name": "Omar Farouk", "remember": True}), 409, "too_short")     # the service found too little
    assert server.count("people") == 1 and names(server, cid) == ["Omar Farouk", "Speaker 2"]            # named, not remembered
    assert speakers(server, cid)[0]["remembered"] is False
    server.audio.remove_recording(cid)
    with server.db.tx() as t:
        t.execute("UPDATE recordings SET audio_deleted_ms = 1 WHERE client_id = ?", (cid,))
    calls = len(server.speech.voice_calls)
    is_error(put(server, cid, "mic:B", {"name": "Sara Lind", "remember": True}), 409, "no_sound")
    assert names(server, cid) == ["Omar Farouk", "Speaker 2"] and len(server.speech.voice_calls) == calls   # refused before anything changed
    assert server.count("voice_samples") == 0


def test_the_people_route_lists_approved_people_and_how_many_samples(server):
    _, omar = enrol(server, "Omar Farouk", OMAR)
    with server.db.tx() as t:
        mona = memory.add_person(t, "Mona Zidan")
        t.execute("INSERT INTO people(name, name_key, status, origin, created_ms) VALUES('Hidden', 'hidden', 'proposed', 'recording', 0)")
    cid = room(server, ["A"])
    put(server, cid, "mic:A", {"me": True, "remember": False})
    r = server.client.get(f"{BASE}/people", headers=AUTH)
    me = server.rows("SELECT id FROM people WHERE is_me = 1")[0]["id"]
    assert r.status_code == 200 and r.json() == {"people": [
        {"id": me, "name": "Me", "me": True, "voice_samples": 0},
        {"id": mona, "name": "Mona Zidan", "me": False, "voice_samples": 0},
        {"id": omar, "name": "Omar Farouk", "me": False, "voice_samples": 1}]}
    assert "vector" not in r.text
    is_error(server.client.get(f"{BASE}/people"), 401, "unauthorized")
    is_error(server.client.get(f"{BASE}/people", headers=MCP_AUTH), 403, "forbidden")


def test_remembering_by_name_uses_the_person_who_is_already_there(server):
    with server.db.tx() as t:
        mona = memory.add_person(t, "Mona Zidan")
    cid = room(server, ["A"])
    server.speech.voices = {"mic:A": OMAR}
    r = put(server, cid, "mic:A", {"name": "mona zidan", "remember": True})
    assert r.json()["speakers"][0]["person_id"] == mona and server.count("people") == 1


def test_a_person_a_recording_proposed_is_kept_once_their_voice_is_remembered(server):
    """The owner's choice to remember someone outlives the recording that
    first mentioned them."""
    with server.db.tx() as t:
        t.execute("INSERT INTO people(name, name_key, status, origin, created_ms) VALUES('Omar Farouk', 'omar farouk', 'approved', 'recording', 0)")
    cid = room(server, ["A"])
    server.speech.voices = {"mic:A": OMAR}
    assert put(server, cid, "mic:A", {"name": "Omar Farouk", "remember": True}).status_code == 200
    assert server.rows("SELECT origin FROM people") == [{"origin": "manual"}]


# --- the pages ------------------------------------------------------------------------

def test_the_recording_page_shows_named_guessed_and_unknown_voices(signed):
    _, omar = enrol(signed, "Omar Farouk", OMAR)
    cid = room(signed, ["A", "B", "C"], heard={"A": LIKE_OMAR, "B": voice(.4, .2, .894), "C": STRANGER})
    page = signed.client.get(f"/recordings/{cid}").text
    block = page.split('<ul class="voices">', 1)[1].split("</section>", 1)[0]
    rows = block.split("<li ")[1:]
    assert 'data-state="voice"' in rows[0] and 'value="Omar Farouk"' in rows[0] and "by voice" in rows[0] and 'data-voice="no"' in rows[0]
    assert 'data-state="guess"' in rows[1] and 'value="Speaker 2"' in rows[1] and "Sounds like Omar Farouk?" in rows[1]
    assert 'data-voice="yes"' in rows[1] and 'data-voice="no"' in rows[1]
    assert 'data-state="plain"' in rows[2] and 'value="Speaker 3"' in rows[2] and 'data-voice="me"' in rows[2]
    assert "Only remember a voice when that person agrees." in block
    # The guessed name is not on the lines.
    said = page.split('<ol class="lines"', 1)[1]
    assert said.count(">Omar Farouk<") == 1 and ">Speaker 2<" in said

    # The page's own route: yes to the guess.
    r = act(signed, f"/web/recordings/{cid}/speakers", {"label": "mic:B", "confirm": True})
    assert r.json() == {"label": "mic:B", "labels": ["mic:B"], "name": "Omar Farouk", "person_id": omar,
                        "remembered": 1, "sample_removed": False}
    # The owner's answer wins. The voice that had been named Omar by itself goes back to a question.
    assert [(s["name"], s["match"]) for s in speakers(signed, cid)] == [
        ("Speaker 1", "guess"), ("Omar Farouk", "owner"), ("Speaker 3", None)]
    # A typed name offers to remember it. A remembered one says so.
    act(signed, f"/web/recordings/{cid}/speakers", {"label": "mic:C", "name": "Sara Lind"})
    rows = signed.client.get(f"/recordings/{cid}").text.split('<ul class="voices">', 1)[1].split("</section>", 1)[0].split("<li ")[1:]
    assert 'data-state="named"' in rows[2] and 'data-voice="remember"' in rows[2]
    signed.speech.voices = {"mic:C": SARA}
    r = act(signed, f"/web/recordings/{cid}/speakers", {"label": "mic:C", "name": "Sara Lind", "remember": True})
    assert r.status_code == 200 and r.json()["remembered"] == 1 and r.json()["name"] == "Sara Lind"
    rows = signed.client.get(f"/recordings/{cid}").text.split('<ul class="voices">', 1)[1].split("</section>", 1)[0].split("<li ")[1:]
    assert 'data-state="linked"' in rows[2] and "voice remembered" in rows[2] and "data-voice" not in rows[2]


def test_the_page_offers_to_remember_only_where_a_voice_can_be_remembered(signed):
    cid = room(signed, ["A"])
    act(signed, f"/web/recordings/{cid}/speakers", {"label": "mic:A", "name": "Sara Lind"})
    assert 'data-voice="remember"' in signed.client.get(f"/recordings/{cid}").text
    signed.audio.remove_recording(cid)
    with signed.db.tx() as t:
        t.execute("UPDATE recordings SET audio_deleted_ms = 1 WHERE client_id = ?", (cid,))
    page = signed.client.get(f"/recordings/{cid}").text
    assert 'data-voice="remember"' not in page and "Only remember a voice" not in page
    r = act(signed, f"/web/recordings/{cid}/speakers", {"label": "mic:A", "name": "Sara Lind", "remember": True})
    assert r.status_code == 409 and r.json()["error"]["code"] == "no_sound"


def test_the_voice_routes_of_the_page_need_the_session_and_the_header(server):
    cid = room(server, ["A"])
    for path in (f"/web/recordings/{cid}/speakers", "/web/voices/1/remove", "/web/people/1/forget-voice"):
        assert act(server, path, {"label": "mic:A", "name": "X"}).status_code == 401
    server.client.post("/login", data={"token": APP_TOKEN}, follow_redirects=False)
    for path in (f"/web/recordings/{cid}/speakers", "/web/voices/1/remove", "/web/people/1/forget-voice"):
        assert server.client.post(path, json={"label": "mic:A", "name": "X"}).status_code == 403
    assert act(server, "/web/voices/1/remove").status_code == 404
    assert act(server, "/web/people/1/forget-voice").status_code == 404


def test_the_people_page_lists_each_sample_and_removes_them(signed):
    first, omar = enrol(signed, "Omar Farouk", OMAR)
    second = room(signed, ["A"], heard={"A": MAYBE_OMAR})
    put(signed, second, "mic:A", {"confirm": True})
    named = room(signed, ["B"], heard={"B": LIKE_OMAR})
    page = signed.client.get("/people").text
    card = page.split('<div class="remembered"', 1)[1].split("</div>\n    {%", 1)[0]
    assert "Voice remembered" in card and "2 samples" in card and card.count("/remove") == 2
    assert "microphone" in card and "40 s" in card and f"/recordings/{first}" in card and f"/recordings/{second}" in card
    assert "Forget this voice" in card and "Only remember a voice when that person agrees." in page
    assert "vector" not in page

    ids = [r["id"] for r in signed.rows("SELECT id FROM voice_samples ORDER BY id")]
    assert act(signed, f"/web/voices/{ids[0]}/remove").json() == {"removed": True}
    assert names(signed, named) == ["Omar Farouk"]                      # one sample is left: the name stays
    assert act(signed, f"/web/voices/{ids[1]}/remove").status_code == 200
    # The last sample went, so the name it gave elsewhere comes off. What the owner said stays.
    assert names(signed, named) == ["Speaker 1"] and names(signed, first) == ["Omar Farouk"]
    assert "Voice remembered" not in signed.client.get("/people").text
    assert signed.count("people", "id = ?", (omar,)) == 1


def test_forget_this_voice_removes_every_sample_and_keeps_the_person(signed):
    first, omar = enrol(signed, "Omar Farouk", OMAR)
    named = room(signed, ["B"], heard={"B": LIKE_OMAR})
    assert act(signed, f"/web/people/{omar}/forget-voice").json() == {"forgotten": True}
    assert signed.count("voice_samples") == 0 and signed.count("people", "id = ?", (omar,)) == 1
    assert names(signed, named) == ["Speaker 1"]
    # A new recording with that voice is not matched: nothing is measured any more.
    signed.speech.voice_calls.clear()
    room(signed, ["C"], heard={"C": OMAR})
    assert signed.speech.voice_calls == []
