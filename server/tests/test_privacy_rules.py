# SPDX-License-Identifier: LicenseRef-Akroa
"""The rules in app/privacy.py, with plain values. No model, no database."""
import pytest

from app.privacy import Candidate, clean_name, clean_word, judge_fact, may_leave, sensitive_topics

LINES = {1, 2, 3}


def judge(mode="work", person_approved=None, **fields):
    base = dict(kind="decision", text="Ship the pricing page on Monday", line=2, sensitive="no")
    base.update(fields)
    return judge_fact(Candidate(**base), mode=mode, valid_lines=LINES, person_approved=person_approved)


def test_a_clean_work_fact_is_kept():
    assert judge().action == "keep"


def test_a_private_recording_feeds_memory_nothing_not_even_review():
    for sensitive in ("no", "unsure", "yes", None):
        v = judge(mode="private", sensitive=sensitive)
        assert v.action == "drop" and not v.stored
    assert judge(mode="anything else").action == "drop"


@pytest.mark.parametrize("kind", ["health", "family", "money", "note", "opinion", "", None, 5, ["decision"], "DECISION "])
def test_only_the_five_kinds_exist(kind):
    expected = "keep" if kind == "DECISION " else "drop"
    assert judge(kind=kind).action == expected


@pytest.mark.parametrize("kind", ["project", "decision", "promise", "date", "role"])
def test_each_allowed_kind_passes(kind):
    assert judge(kind=kind, person_approved=True).action == "keep"


@pytest.mark.parametrize("kind,expected", [("project", "keep"), ("decision", "keep"), ("date", "keep"),
                                           ("promise", "review"), ("role", "review"), (" Role ", "review")])
def test_a_promise_or_role_with_nobody_named_waits_for_review(kind, expected):
    assert judge(kind=kind, person_approved=None).action == expected
    assert judge(kind=kind, person_approved=False).action == "hold"


@pytest.mark.parametrize("line", [None, 0, 4, -1, "2", 2.0, True, [2]])
def test_a_fact_must_point_at_a_line_that_exists(line):
    assert judge(line=line).action == "drop"


def test_the_model_flag_decides_between_drop_and_review():
    assert judge(sensitive="yes").action == "drop"
    assert judge(sensitive=" YES ").action == "drop"
    assert judge(sensitive="unsure").action == "review"
    # Saying nothing, or something else, is not a "no".
    for flag in (None, "", "maybe", "false", 0, False, "nope"):
        assert judge(sensitive=flag).action == "review", flag


@pytest.mark.parametrize("text,topic", [
    ("He decided to start chemo for his cancer next month", "health"),
    ("She promised to visit her mother in hospital", "health"),
    ("He will ask for a salary raise", "money"),
    ("They decided to get married in June", "relationships"),
    ("He will pray at the mosque before the demo", "religion"),
    ("They will vote in the election on Tuesday", "politics"),
    ("He promised his son a bike", "children"),
    ("Her kids start school on the 5th", "children"),
    ("قرر يروح للدكتور يوم الاتنين", "health"),
    ("وعد إنه هيدفع الإيجار بكرة", "money"),
    ("هيتجوز الشهر الجاي", "relationships"),
    ("ابنه عنده امتحان يوم الخميس", None),
    ("وعد ابني بعجلة", "children"),
    ("أمي تعبانة ومحتاجة عملية", "family"),
])
def test_a_fact_the_model_called_safe_goes_to_review_when_its_words_hint_otherwise(text, topic):
    v = judge(text=text, sensitive="no")
    if topic is None:
        assert v.action in ("keep", "review")
    else:
        assert v.action == "review", text
        assert topic in sensitive_topics(text)


@pytest.mark.parametrize("text", [
    "Ship the pricing page on Monday",
    "Sara owns the Android release",
    "The sonnet demo is on the 12th",
    "Illustrations are due Friday",
    "Use the godot engine for the prototype",
    "Orbit reads part numbers from photos",
    "هنسلم المشروع يوم الخميس",
    "أحمد مسؤول عن الباك اند",
    "الديدلاين بتاع الريليز يوم ٥",
])
def test_ordinary_work_talk_is_not_flagged(text):
    assert sensitive_topics(text) == []
    assert judge(text=text).action == "keep"


def test_a_fact_about_someone_not_approved_waits_for_them():
    assert judge(person_approved=False).action == "hold"
    assert judge(person_approved=True).action == "keep"
    assert judge(person_approved=None).action == "keep"
    # Holding never beats a stricter result.
    assert judge(person_approved=False, sensitive="yes").action == "drop"
    assert judge(person_approved=False, sensitive="unsure").action == "review"


def test_empty_or_huge_text_is_dropped():
    assert judge(text="").action == "drop"
    assert judge(text="   ").action == "drop"
    assert judge(text=None).action == "drop"
    assert judge(text="x" * 401).action == "drop"


def test_names():
    assert clean_name("  Sara   Adel ") == "Sara Adel"
    assert clean_name("أحمد") == "أحمد"
    for bad in [None, 5, "", "A", "x" * 61, "<script>", "Agent 47", "a b c d e f", "line\nbreak"]:
        assert clean_name(bad) is None, bad


def test_words():
    assert clean_word(" NorthPine ") == "NorthPine"
    assert clean_word("pricing platform") == "pricing platform"
    for bad in [None, "", "a", "x" * 41, "one two three four five", "a,b", "his mother", "دكتور"]:
        assert clean_word(bad) is None, bad


def test_only_finished_work_recordings_may_leave():
    assert may_leave("work", "done")
    for mode, status in [("private", "done"), ("work", "processing"), ("work", "queued"), ("work", "failed"),
                         ("work", "receiving"), ("private", "queued")]:
        assert not may_leave(mode, status)
