# SPDX-License-Identifier: LicenseRef-Akroa
"""The privacy rules that hold whatever the model answers.

The model proposes. This file decides. Nothing in here calls a model, reads a
setting or looks at the network, so every rule can be tested with plain values.

What code can and cannot do: it can enforce which kinds of fact exist, that a
fact points at a real line, and that a recording in Private mode feeds nothing.
It cannot understand a sentence. So a fact is kept only when every check
agrees it is harmless, and any disagreement sends it to the person's review.
"""
from __future__ import annotations

import re
from dataclasses import dataclass

from .text import fold

# The only kinds of fact memory holds.
ALLOWED_KINDS = frozenset({"project", "decision", "promise", "date", "role"})
# Kinds that are about a person by their nature.
PERSON_KINDS = frozenset({"promise", "role"})

# Topics that are never remembered.
SENSITIVE_TOPICS = ("health", "money", "relationships", "religion", "politics", "family", "children")

MAX_PEOPLE_PER_RECORDING = 8
MAX_FACTS_PER_RECORDING = 40
MAX_WORDS_PER_RECORDING = 20
MAX_FACT_LENGTH = 400

# Word stems that hint at a topic. English stems match at the start of a word.
# Arabic stems are written folded (see text.fold) and match anywhere in a word,
# because Arabic glues "and", "the", "my" and "for" onto the word itself.
_ENGLISH = {
    "health": ["doctor", "hospital", "clinic", "sick", "ill", "illness", "disease", "cancer", "surgery", "surgeon",
               "pregnan", "medic", "therap", "diagnos", "symptom", "depress", "anxiety", "diabet", "injur", "pill",
               "prescription", "mental health"],
    "money": ["salary", "salaries", "wage", "debt", "loan", "mortgage", "rent", "bank account", "savings",
              "inheritance", "broke", "paycheck", "credit card", "alimony"],
    "relationships": ["wife", "husband", "girlfriend", "boyfriend", "fiance", "divorc", "married", "marriage",
                      "wedding", "engaged", "dating", "affair", "breakup", "broke up", "ex-wife", "ex-husband"],
    "religion": ["pray", "prayer", "mosque", "church", "muslim", "christian", "coptic", "islam", "religio",
                 "fasting", "ramadan", "sheikh", "priest", "atheis", "god"],
    "politics": ["election", "president", "government", "parliament", "politic", "vote", "voting", "protest",
                 "regime", "minister", "opposition party"],
    "family": ["mother", "father", "mom", "mum", "dad", "brother", "sister", "uncle", "aunt", "cousin", "parents",
               "family", "grandma", "grandpa", "grandmother", "grandfather", "in-law", "nephew", "niece"],
    "children": ["son", "daughter", "kid", "kids", "child", "children", "baby", "toddler", "newborn", "school run",
                 "nursery", "kindergarten"],
}
_ARABIC = {
    "health": ["دكتور", "مستشفي", "عياده", "مريض", "عيان", "تعبان", "مرض", "سرطان", "عمليه جراح", "جراحه", "حامل",
               "دوا", "علاج", "تحاليل", "اشعه", "اكتئاب", "سكر الدم", "ضغط الدم", "صحته", "صحتي", "صحتها"],
    "money": ["مرتب", "راتب", "ديون", "دين عليه", "قرض", "سلفه", "ايجار", "حسابي في البنك", "ميراث", "مفلس", "نفقه"],
    "relationships": ["مراتي", "مراته", "جوزي", "جوزها", "خطيب", "خطوبه", "طلاق", "اتطلق", "تجوز", "جواز", "فرحه",
                      "فرحي", "صاحبته", "صاحبتي", "حبيب"],
    "religion": ["صلاه", "بيصلي", "جامع", "مسجد", "كنيسه", "مسلم", "مسيحي", "قبطي", "صايم", "صيام", "رمضان", "شيخ",
                 "قسيس", "ملحد", "دين الاسلام"],
    "politics": ["انتخابات", "الرئيس", "رييس الجمهوريه", "حكومه", "برلمان", "سياسه", "مظاهر", "النظام الحاكم", "وزير",
                 "معارضه"],
    "family": ["امي", "ماما", "ابويا", "بابا", "اخويا", "اختي", "عمي", "خالي", "خالتي", "عمتي", "عيلتي", "عيله",
               "اهلي", "جدي", "جدتي", "تيته", "حماتي", "حمايا", "ابن عمي", "ابن خالي"],
    "children": ["ابني", "بنتي", "عيالي", "اولادي", "ولادي", "طفل", "اطفال", "بيبي", "حضانه", "مدرسه الاولاد"],
}

# English stems that count only as whole words: "son" must not match "sonnet",
# "ill" must not match "illustrate". Every other stem matches the start of a word.
_WHOLE = {"son", "ill", "god", "kid", "kids", "mom", "mum", "dad", "rent", "vote", "pill", "broke", "aunt", "pray",
          "sick", "loan", "wage", "debt", "baby", "wife", "child"}


def _english_pattern(stems: list[str]) -> re.Pattern:
    whole = [re.escape(s) for s in stems if s in _WHOLE]
    prefix = [re.escape(s) for s in stems if s not in _WHOLE]
    parts = []
    if whole:
        parts.append(r"(?:" + "|".join(whole) + r")(?:s|'s)?(?![a-z])")
    if prefix:
        parts.append(r"(?:" + "|".join(prefix) + r")")
    return re.compile(r"(?<![a-z])(?:" + "|".join(parts) + r")")


_ENGLISH_RE = {topic: _english_pattern(stems) for topic, stems in _ENGLISH.items()}


def sensitive_topics(text: str) -> list[str]:
    """Topics the words in `text` hint at. A hint, not a verdict: "the family
    of products" trips it too, which is why a hit sends a fact to review
    instead of deleting it."""
    folded = fold(text)
    return [
        topic for topic in SENSITIVE_TOPICS
        if _ENGLISH_RE[topic].search(folded) or any(stem in folded for stem in _ARABIC[topic])
    ]


@dataclass(frozen=True)
class Candidate:
    """A fact as the model proposed it. Every field is untrusted."""
    kind: object = None
    text: object = None
    line: object = None          # line number in the transcript the model saw
    person: object = None        # a name, or None
    sensitive: object = None     # "no", "yes" or "unsure"


@dataclass(frozen=True)
class Verdict:
    action: str                  # "keep", "hold", "review" or "drop"
    reason: str = ""

    @property
    def stored(self) -> bool:
        return self.action != "drop"


def judge_fact(c: Candidate, *, mode: str, valid_lines: set[int], person_approved: bool | None) -> Verdict:
    """Decides what happens to one proposed fact.

    mode             the recording's mode right now
    valid_lines      line numbers that exist in this recording and were transcribed
    person_approved  None when the fact names nobody, else whether the person
                     named has already been approved by the owner
    """
    # 1. A Private recording feeds memory nothing. Not even the review queue.
    if mode != "work":
        return Verdict("drop", "private recording")
    # 2. Only the five kinds exist.
    if not isinstance(c.kind, str) or c.kind.strip().lower() not in ALLOWED_KINDS:
        return Verdict("drop", "kind not allowed")
    # 3. A fact is a short sentence.
    if not isinstance(c.text, str) or not c.text.strip():
        return Verdict("drop", "empty")
    if len(c.text) > MAX_FACT_LENGTH:
        return Verdict("drop", "too long")
    # 4. It must point at a line that exists. No line, no fact.
    if isinstance(c.line, bool) or not isinstance(c.line, int) or c.line not in valid_lines:
        return Verdict("drop", "no such line")
    # 5. The model says it is about a sensitive topic: gone.
    flag = c.sensitive.strip().lower() if isinstance(c.sensitive, str) else None
    if flag == "yes":
        return Verdict("drop", "sensitive topic")
    # 6. The model is unsure, or did not say: the owner decides.
    if flag != "no":
        return Verdict("review", "the model was not sure this is safe to keep")
    # 7. The model says it is fine but the words hint otherwise: the owner decides.
    topics = sensitive_topics(c.text)
    if topics:
        return Verdict("review", "mentions " + ", ".join(topics))
    # 8. A fact about someone who has not been approved waits for that yes.
    if person_approved is False:
        return Verdict("hold", "waits for the person to be approved")
    # 9. A promise or a role belongs to somebody. With nobody named, the owner
    #    decides, because code cannot tell who it is about.
    if person_approved is None and c.kind.strip().lower() in PERSON_KINDS:
        return Verdict("review", "names no person")
    return Verdict("keep")


def clean_name(value: object) -> str | None:
    """A person's name as proposed by the model, or None when it is not one."""
    if not isinstance(value, str):
        return None
    if "\n" in value or "\t" in value:
        return None
    name = " ".join(value.split())
    if not (2 <= len(name) <= 60):
        return None
    if any(ch in name for ch in "<>{}[]|\\/") or any(ch.isdigit() for ch in name):
        return None
    if len(name.split()) > 5:
        return None
    return name


def clean_word(value: object) -> str | None:
    """A word or short term worth teaching the speech model."""
    if not isinstance(value, str):
        return None
    if "\n" in value or "\t" in value:
        return None
    word = " ".join(value.split())
    if not (2 <= len(word) <= 40) or len(word.split()) > 4:
        return None
    if any(ch in word for ch in "<>{}[]|\\,;"):
        return None
    if sensitive_topics(word):
        return None
    return word


def may_leave(mode: str, status: str) -> bool:
    """Whether a recording may be seen outside the owner's own page: by the
    MCP, by Slack. One place, so the rule cannot drift."""
    return mode == "work" and status == "done"
