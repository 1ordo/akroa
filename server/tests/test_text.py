# SPDX-License-Identifier: LicenseRef-Akroa
import pytest

from app import text as T


def test_arabic_spellings_fold_together():
    assert T.fold("أحمد") == T.fold("احمد") == T.fold("أَحْمَد") == T.fold("إحمد")
    assert T.fold("مدرسة") == T.fold("مدرسه")
    assert T.fold("مستشفى") == T.fold("مستشفي")
    assert T.fold("الـــمشروع") == T.fold("المشروع")
    assert T.fold("Orbit Project") == "orbit project"


def test_query_requires_every_word_and_lets_the_last_one_be_a_prefix():
    assert T.fts_query("أحمد deadl") == '"احمد" AND "deadl"*'
    assert T.fts_query('  "; DROP -- ') == '"drop"*'
    assert T.fts_query("  ") is None


def test_times_need_an_offset():
    assert T.to_ms(T.parse_time("2026-12-22T10:00:00Z")) == T.to_ms(T.parse_time("2026-12-22T12:00:00.000+02:00"))
    for bad in ["2026-12-22T10:00:00", "yesterday", "2026-12-22", "", None, 5]:
        with pytest.raises(ValueError):
            T.parse_time(bad)


def test_clock():
    assert T.clock(0) == "0:00"
    assert T.clock(754_000) == "12:34"
    assert T.clock(3_723_000) == "1:02:03"


def test_arabic_words_are_found_with_or_without_a_glued_prefix():
    from app.text import bare, fts_query, index_text
    assert bare("لاحمد") == "احمد" and bare("والعرض") == "عرض" and bare("للشركه") == "شركه"
    assert bare("ولد") is None and bare("pricing") is None and bare("احمد") is None
    assert index_text("هنبعت العرض لأحمد") == "هنبعت العرض لاحمد عرض احمد"
    assert fts_query("لأحمد") == '("لاحمد"* OR "احمد"*)'
    assert fts_query("ship it") == '"ship" AND "it"*'
