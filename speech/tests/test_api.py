# SPDX-License-Identifier: LicenseRef-Akroa
"""The HTTP contract and the job logic, with fake analysis and a fake ASR server."""
import io

import numpy as np
import pytest
from fastapi.testclient import TestClient

from app import main
from app.asr_client import TranscribeError
from app.turns import Turn

SR = 16000


class FakeAnalyzer:
    def __init__(self, speech, music, turns):
        self.speech, self.music, self.turns = speech, music, turns
        self.diarize_args = None

    def speech_intervals(self, samples):
        return self.speech

    def music_intervals(self, samples):
        return self.music

    def diarize(self, samples, min_speakers, max_speakers):
        self.diarize_args = (min_speakers, max_speakers)
        return self.turns

    def voices(self, samples, speakers, track):
        self.voice_args = (speakers, track)
        # A speaker with under a second of sound gets no vector.
        return {label: {"vector": [1.0, 0.0], "seconds": round(sum(e - s for s, e in ranges), 2), "mean": 0.3, "std": 0.05}
                for label, ranges in speakers.items() if sum(e - s for s, e in ranges) >= 1}


class FakeASR:
    def __init__(self, fail_on=(), language="arabic"):
        self.calls, self.fail_on, self.language = [], set(fail_on), language

    async def __call__(self, wav, prompt, language):
        i = len(self.calls)
        seconds = (len(wav) - 44) / 2 / SR
        self.calls.append({"seconds": seconds, "prompt": prompt, "language": language})
        if i in self.fail_on:
            raise TranscribeError("fake: server said no")
        return f"text {i}", self.language


@pytest.fixture
def setup(monkeypatch):
    def make(seconds=60, speech=None, music=(), turns=None, asr=None, **env):
        for k, v in {"ASR_BACKENDS": '{"qwen3-asr": {"url": "http://base"}, "second-model": {"url": "http://second"}}',
                     "DEFAULT_MODEL": "qwen3-asr", **env}.items():
            monkeypatch.setenv(k, v)
        d = main.Deps()
        d.decode = lambda path: np.zeros(int(seconds * SR), dtype=np.float32)
        d._analyzer = FakeAnalyzer(speech if speech is not None else [(0, seconds)], list(music),
                                   turns if turns is not None else [Turn("a", 0, seconds)])
        fakes = {"qwen3-asr": asr or FakeASR(), "second-model": FakeASR(language="english")}
        d.transcribers = fakes
        monkeypatch.setattr(main, "deps", d)
        return TestClient(main.app), d, fakes
    return make


def post(client, **params):
    return client.post("/asr", params=params, files={"audio_file": ("a.wav", io.BytesIO(b"x"), "audio/wav")})


def test_health_and_models_list_both_models(setup):
    client, _, _ = setup()
    ids = [m["id"] for m in client.get("/v1/models").json()["data"]]
    assert ids == ["qwen3-asr", "second-model"]
    body = client.get("/health").json()
    assert body["status"] == "ok" and "capabilities" not in body


def test_answer_shape_and_each_turn_keeps_its_own_times(setup):
    turns = [Turn("a", 0.0, 10.0), Turn("b", 10.5, 22.0), Turn("a", 23.5, 30.0)]
    client, _, fakes = setup(seconds=30, speech=[(0.4, 9.7), (10.6, 21.8), (23.6, 29.9)], turns=turns)
    body = post(client).json()
    assert set(body) >= {"text", "language", "segments"}
    assert [(s["speaker"], s["start"], s["end"]) for s in body["segments"]] == [
        ("SPEAKER_00", 0.2, 9.9), ("SPEAKER_01", 10.5, 22.0), ("SPEAKER_00", 23.5, 30.0)]
    # the audio sent for each turn is exactly that turn's span
    assert [round(c["seconds"], 1) for c in fakes["qwen3-asr"].calls] == [9.7, 11.5, 6.5]
    assert body["text"] == "text 0\ntext 1\ntext 2"
    assert body["language"] == "ar" and body["errors"] == []


def test_model_is_picked_per_upload_and_unknown_model_is_refused(setup):
    client, _, fakes = setup()
    assert post(client, model="second-model").json()["model"] == "second-model"
    assert len(fakes["second-model"].calls) > 0 and len(fakes["qwen3-asr"].calls) == 0
    r = post(client, model="whisper-1")
    assert r.status_code == 400 and r.json()["available"] == ["qwen3-asr", "second-model"]


def test_prompt_joins_initial_prompt_and_hotwords_and_language_only_when_sent(setup):
    client, _, fakes = setup(seconds=10)
    post(client, initial_prompt="A talk about bridges", hotwords="NorthPine, Orbit")
    assert fakes["qwen3-asr"].calls[0] == {"seconds": pytest.approx(10), "language": None,
                                         "prompt": "A talk about bridges\nNorthPine, Orbit"}
    post(client, language="ar")
    assert fakes["qwen3-asr"].calls[-1]["language"] == "ar"
    assert fakes["qwen3-asr"].calls[-1]["prompt"] is None
    post(client, language="auto")
    assert fakes["qwen3-asr"].calls[-1]["language"] is None


def test_speaker_options_reach_the_diarizer_and_diarize_false_uses_one_speaker(setup):
    client, d, _ = setup(seconds=20, speech=[(0, 8), (12, 20)],
                         turns=[Turn("a", 0, 8), Turn("b", 12, 20)])
    post(client, diarize="true", min_speakers=2, max_speakers=4)
    assert d._analyzer.diarize_args == (2, 4)
    d._analyzer.diarize_args = None
    body = post(client, diarize="false").json()
    assert d._analyzer.diarize_args is None
    assert {s["speaker"] for s in body["segments"]} == {"SPEAKER_00"}
    assert [(s["start"], s["end"]) for s in body["segments"]] == [(0.0, 8.0), (12.0, 20.0)]
    assert post(client, enable_diarization="true").json()["stats"]["speakers"] == 2


def test_music_alone_is_dropped_and_reported(setup):
    client, _, fakes = setup(seconds=70, speech=[(0.2, 19.8), (22, 48), (50.2, 69.5)],
                             music=[(20, 50)], turns=[Turn("a", 0, 70)])
    body = post(client).json()
    assert [(s["start"], s["end"]) for s in body["segments"]] == [(0.0, 20.0), (50.0, 69.7)]
    assert body["dropped"]["music_seconds"] == 30.0
    assert body["dropped"]["music_intervals"] == [[20.0, 50.0]]
    assert body["dropped"]["music_seconds_cut_from_turns"] == 30.0
    assert len(fakes["qwen3-asr"].calls) == 2


def test_music_outside_any_turn_is_still_reported(setup):
    client, _, _ = setup(seconds=60, speech=[(0, 20), (50, 60)], music=[(22, 48)],
                         turns=[Turn("a", 0, 20), Turn("a", 50, 60)])
    dropped = post(client).json()["dropped"]
    assert dropped["music_seconds"] == 26.0 and dropped["music_seconds_cut_from_turns"] == 0.0


def test_turn_without_speech_is_dropped_counted_and_never_sent(setup):
    client, _, fakes = setup(seconds=30, speech=[(0, 10)], turns=[Turn("a", 0, 10), Turn("b", 15, 25)])
    body = post(client).json()
    assert len(body["segments"]) == 1 and len(fakes["qwen3-asr"].calls) == 1
    assert body["dropped"]["no_speech_turns"] == 1 and body["dropped"]["no_speech_seconds"] == 10.0


def test_failed_turn_is_reported_in_the_transcript_and_in_errors(setup):
    turns = [Turn("a", 0, 10), Turn("b", 11, 20), Turn("a", 21, 30)]
    client, _, _ = setup(seconds=30, turns=turns, asr=FakeASR(fail_on={1}))
    r = post(client)
    body = r.json()
    assert r.status_code == 200
    assert len(body["segments"]) == 3                      # nothing vanished
    assert body["segments"][1]["text"].startswith("[ERROR: this part could not be transcribed")
    assert body["errors"] == [{"turn": 1, "speaker": "SPEAKER_01", "start": 11.0, "end": 20.0,
                               "error": "fake: server said no"}]
    assert body["stats"]["turns_failed"] == 1


def test_failed_turn_fails_the_upload_in_strict_mode(setup):
    turns = [Turn("a", 0, 10), Turn("b", 11, 20)]
    client, _, _ = setup(seconds=20, turns=turns, asr=FakeASR(fail_on={1}), ON_TURN_ERROR="fail")
    r = post(client)
    assert r.status_code == 502 and len(r.json()["errors"]) == 1


def test_every_turn_failing_is_an_error_not_an_empty_transcript(setup):
    client, _, _ = setup(seconds=10, asr=FakeASR(fail_on={0}))
    r = post(client)
    assert r.status_code == 502 and "every turn" in r.json()["error"]


def test_undecodable_upload_is_a_clear_400(setup):
    client, d, _ = setup()

    def bad(path):
        raise main.AudioError("ffmpeg could not decode the upload: invalid data")
    d.decode = bad
    r = post(client)
    assert r.status_code == 400 and "could not decode" in r.json()["error"]


def test_hint_words_are_capped(setup):
    """A very long list of hint words is cut, not passed on whole."""
    client, d, fakes = setup()
    assert post(client, hotwords="x" * 5000).status_code == 200
    calls = fakes["qwen3-asr"].calls
    assert calls and all(len(call["prompt"]) == main.MAX_PROMPT_CHARS for call in calls)


# ---- voices -------------------------------------------------------------------

def post_voices(client, speakers, **params):
    return client.post("/voices", params=params, data={"speakers": speakers},
                       files={"audio_file": ("a.aac", io.BytesIO(b"x"), "audio/aac")})


def test_health_names_the_splitter(setup):
    client, d, _ = setup()
    assert client.get("/health").json()["splitter"] == "pyannote"
    d._analyzer.splitter = "nemotron"
    assert client.get("/health").json()["splitter"] == "nemotron"


def test_voices_gives_one_vector_per_named_speaker_and_names_the_model(setup):
    client, d, _ = setup(seconds=60)
    body = post_voices(client, '{"a": [[0, 12.5], [20, 30]], "b": [[40, 40.5]]}', track="app").json()
    assert body["model"] == "eres2net-en-1"
    assert set(body["voices"]) == {"a"}             # b has too little sound
    assert body["voices"]["a"] == {"vector": [1.0, 0.0], "seconds": 22.5, "mean": 0.3, "std": 0.05}
    assert d._analyzer.voice_args == ({"a": [(0.0, 12.5), (20.0, 30.0)], "b": [(40.0, 40.5)]}, "app")


@pytest.mark.parametrize("speakers", [
    "not json", "[]", "{}", '{"a": "x"}', '{"a": [[1]]}', '{"a": [[2, 1]]}', '{"a": [[-1, 2]]}',
    '{"a": [[true, 2]]}', '{"": [[0, 1]]}', '{"a": [["0", 1]]}',
])
def test_voices_refuses_a_request_it_cannot_read(setup, speakers):
    client, d, _ = setup()
    r = post_voices(client, speakers)
    assert r.status_code == 400 and not hasattr(d._analyzer, "voice_args")


def test_voices_refuses_an_unknown_track_and_too_many_speakers(setup):
    client, _, _ = setup()
    assert post_voices(client, '{"a": [[0, 1]]}', track="room").status_code == 400
    many = "{" + ", ".join(f'"s{i}": [[0, 1]]' for i in range(17)) + "}"
    assert post_voices(client, many).status_code == 400


def test_voices_never_logs_a_vector(setup, caplog):
    client, _, _ = setup(seconds=30)
    with caplog.at_level("INFO"):
        post_voices(client, '{"a": [[0, 10]]}')
    assert "vector" not in caplog.text and "1.0, 0.0" not in caplog.text
    assert "voices track=mic asked=1 made=1" in caplog.text


# --- what the model makes up -------------------------------------------------

class ScriptedASR:
    """Answers by rule: `answer(i, seconds, prompt, language)` gives (text, language)."""
    def __init__(self, answer):
        self.calls, self.answer = [], answer

    async def __call__(self, wav, prompt, language):
        seconds = (len(wav) - 44) / 2 / SR
        self.calls.append({"seconds": round(seconds, 2), "prompt": prompt, "language": language})
        return self.answer(len(self.calls) - 1, seconds, prompt, language)


HINTS = "Dana, Omar, NorthPine, Lakeside"


def test_a_piece_that_comes_back_as_the_hint_words_is_heard_again_without_them(setup):
    """On an unclear piece the model can answer with its own prompt. Nobody
    said those names, so that answer is never kept."""
    def answer(i, seconds, prompt, language):
        if seconds < 3:
            return ("Dana, Omar, NorthPine, Lakeside." if prompt else "Okay."), "english"
        return "We met Dana and Omar at NorthPine.", "english"
    asr = ScriptedASR(answer)
    client, _, _ = setup(seconds=40, turns=[Turn("a", 0, 20), Turn("b", 22, 24)], asr=asr)
    body = post(client, hotwords=HINTS).json()
    assert [s["text"] for s in body["segments"]] == ["We met Dana and Omar at NorthPine.", "Okay."]
    assert body["stats"]["prompt_echoes"] == 1
    assert asr.calls[-1]["prompt"] is None and asr.calls[-1]["seconds"] == asr.calls[-2]["seconds"]


def test_a_piece_that_is_only_the_hint_words_either_way_is_dropped(setup):
    asr = ScriptedASR(lambda i, seconds, prompt, language:
                      ("Dana, Omar, NorthPine, Lakeside." if prompt else "", "english") if seconds < 3 else ("Hello there.", "english"))
    client, _, _ = setup(seconds=40, turns=[Turn("a", 0, 20), Turn("b", 22, 24)], asr=asr)
    body = post(client, hotwords=HINTS).json()
    assert [s["text"] for s in body["segments"]] == ["Hello there."]
    assert body["stats"]["prompt_echoes"] == 1 and body["stats"]["turns_empty"] == 1


def test_names_said_in_a_real_sentence_are_not_taken_for_the_hint_words(setup):
    asr = ScriptedASR(lambda i, seconds, prompt, language: ("Omar and Dana went to Lakeside.", "english"))
    client, _, _ = setup(seconds=20, turns=[Turn("a", 0, 2)], asr=asr)
    body = post(client, hotwords=HINTS).json()
    assert body["segments"][0]["text"] == "Omar and Dana went to Lakeside." and body["stats"]["prompt_echoes"] == 0
    assert len(asr.calls) == 1


def stray(language_of_short):
    """Two long English turns and one short turn the model hears as something else."""
    def answer(i, seconds, prompt, language):
        if seconds >= 3:
            return "A long English sentence.", "english"
        if language is None:
            return "一年。", language_of_short
        return ("Okay." if language == "en" else "?"), "english"
    return ScriptedASR(answer)


TALK = [Turn("a", 0, 20), Turn("b", 21, 22), Turn("a", 23, 43)]


def test_a_short_piece_in_a_language_nobody_else_spoke_is_heard_again_in_the_main_one(setup):
    asr = stray("chinese")
    client, _, _ = setup(seconds=45, turns=TALK, asr=asr)
    body = post(client).json()
    assert [s["text"] for s in body["segments"]] == ["A long English sentence.", "Okay.", "A long English sentence."]
    assert body["stats"]["language_retries"] == 1 and body["language"] == "en"
    assert asr.calls[-1]["language"] == "en" and asr.calls[-1]["seconds"] == 1.0
    assert "chinese" not in body["stats"]["language_seconds"]


def test_a_stray_piece_with_nothing_in_it_is_dropped(setup):
    def answer(i, seconds, prompt, language):
        if seconds >= 3:
            return "A long English sentence.", "english"
        return ("ही", "hindi") if language is None else ("", "english")
    client, _, _ = setup(seconds=45, turns=TALK, asr=ScriptedASR(answer))
    body = post(client).json()
    assert len(body["segments"]) == 2 and body["stats"]["language_dropped"] == 1


def test_a_language_the_caller_expects_is_left_alone_however_little_of_it_there_is(setup):
    """A few words of Arabic in an English meeting are real when the owner speaks both."""
    asr = stray("arabic")
    client, _, _ = setup(seconds=45, turns=TALK, asr=asr)
    body = post(client, languages="ar,en").json()
    assert body["segments"][1]["text"] == "一年。" and body["stats"]["language_retries"] == 0
    assert len(asr.calls) == 3


def test_a_long_piece_in_another_language_is_never_second_guessed(setup):
    asr = ScriptedASR(lambda i, seconds, prompt, language: ("Une longue phrase.", "french") if i == 1 else ("A long English sentence.", "english"))
    client, _, _ = setup(seconds=200, turns=[Turn("a", 0, 30), Turn("b", 31, 37), Turn("a", 38, 68), Turn("a", 70, 100), Turn("a", 102, 132), Turn("a", 134, 164)], asr=asr)
    body = post(client).json()
    assert body["segments"][1]["text"] == "Une longue phrase." and body["stats"]["language_retries"] == 0


def test_a_fixed_language_turns_the_second_look_off(setup):
    asr = stray("chinese")
    client, _, _ = setup(seconds=45, turns=TALK, asr=asr)
    body = post(client, language="en").json()
    assert body["stats"]["language_retries"] == 0 and len(asr.calls) == 3
