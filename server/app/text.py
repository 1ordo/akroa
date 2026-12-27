# SPDX-License-Identifier: LicenseRef-Akroa
"""Text helpers: times, and folding Arabic and English so search finds a word
however it was typed."""
from __future__ import annotations

import re
import unicodedata
from datetime import datetime, timezone

# Arabic marks that change how a word looks but not which word it is.
_MARKS = re.compile("[\u0610-\u061a\u064b-\u065f\u0670\u06d6-\u06ed\u0640]")
_FOLD = str.maketrans({
    "أ": "ا", "إ": "ا", "آ": "ا", "ٱ": "ا",
    "ى": "ي", "ئ": "ي", "ؤ": "و", "ة": "ه",
})
_WORD = re.compile(r"[\w]+", re.UNICODE)


def fold(text: str) -> str:
    """Lower case, no Arabic vowel marks, one form for each letter family.

    "أحمد", "احمد" and "أَحْمَد" fold to the same string. So do "مدرسة" and "مدرسه".
    """
    text = unicodedata.normalize("NFKC", text)
    text = _MARKS.sub("", text)
    return text.translate(_FOLD).lower()


def words(text: str) -> list[str]:
    return _WORD.findall(fold(text))


# Arabic writes "and", "to", "with", "like" and "the" glued to the front of a
# word: "لأحمد" is "to Ahmed". Longest first.
_PREFIXES = ("وبال", "وكال", "فبال", "فكال", "وال", "فال", "بال", "كال", "ولل", "فلل", "لل", "ال", "و", "ف", "ب", "ل", "ك")
_ARABIC = re.compile("[\u0621-\u064a]")


def bare(word: str) -> str | None:
    """A folded Arabic word without its glued-on prefix, or None when it has
    none. At least three letters must be left, so short words stay whole."""
    if not _ARABIC.match(word):
        return None
    for prefix in _PREFIXES:
        if word.startswith(prefix) and len(word) - len(prefix) >= 3:
            return word[len(prefix):]
    return None


def index_text(text: str) -> str:
    """What goes in the search index for one line: the folded text, then the
    bare form of every Arabic word that has a prefix. The line itself is
    stored elsewhere, unchanged."""
    folded = fold(text)
    extra = [b for b in (bare(w) for w in _WORD.findall(folded)) if b]
    return folded + (" " + " ".join(extra) if extra else "")


def fts_query(query: str, every: bool = True) -> str | None:
    """Turns what a person typed into a full-text query: every word must be
    there, with or without an Arabic prefix, and the last one may be the
    start of a longer word. With `every` off, one of the words is enough."""
    tokens = words(query)
    if not tokens:
        return None
    parts = []
    for i, token in enumerate(tokens):
        star = "*" if i == len(tokens) - 1 else ""
        forms = [token] + ([bare(token)] if bare(token) else [])
        terms = [f'"{form}"{star}' for form in forms]
        parts.append(terms[0] if len(terms) == 1 else "(" + " OR ".join(terms) + ")")
    return (" AND " if every else " OR ").join(parts)


def holds_all(query: str):
    """A test for a short text, such as a title or a point: does it hold every
    word of the query? The same rules as the index: folded, an Arabic word with
    or without its prefix, and the last word may be the start of a longer one."""
    tokens = words(query)

    def test(text: str) -> bool:
        have = set(words(text))
        have |= {b for b in (bare(w) for w in have) if b}
        if not tokens:
            return False
        for i, token in enumerate(tokens):
            forms = {token, bare(token) or token}
            if forms & have:
                continue
            if i == len(tokens) - 1 and any(w.startswith(f) for w in have for f in forms):
                continue
            return False
        return True
    return test


def parse_time(value: str) -> datetime:
    """RFC 3339 with an offset. A time without one is refused: the server
    cannot know which clock it was read from."""
    if not isinstance(value, str) or "T" not in value.upper():
        raise ValueError("not an RFC 3339 time")
    try:
        parsed = datetime.fromisoformat(value.replace("z", "Z"))
    except ValueError as e:
        raise ValueError("not an RFC 3339 time") from e
    if parsed.tzinfo is None:
        raise ValueError("the time has no offset")
    return parsed


def to_ms(value: datetime) -> int:
    return int(value.timestamp() * 1000)


def now_ms() -> int:
    return to_ms(datetime.now(timezone.utc))


def ms_to_iso(ms: int) -> str:
    return datetime.fromtimestamp(ms / 1000, timezone.utc).isoformat().replace("+00:00", "Z")


def clock(ms: int) -> str:
    """12:34 or 1:02:03, for a position inside a recording."""
    s = max(0, ms) // 1000
    h, m, sec = s // 3600, (s % 3600) // 60, s % 60
    return f"{h}:{m:02d}:{sec:02d}" if h else f"{m}:{sec:02d}"
