# SPDX-License-Identifier: LicenseRef-Akroa
"""A recording's notes as text its owner can take somewhere else: the title,
when it was, the points, and the transcript when asked for.

Memory is left out. It is the server's own notes about people, and some of it
still waits for a yes."""
from __future__ import annotations

import re
from urllib.parse import quote

FAILED = "(this part could not be transcribed)"
_UNSAFE = re.compile(r'[\x00-\x1f\x7f<>:"/\\|?*]+')


# On paper a name is printed where a turn opens: when somebody else spoke
# before, or the same voice comes back after this long a silence.
TURN_PAUSE_MS = 60_000
_UNNAMED = re.compile(r"Speaker( \d+)?")


def _one_line(text: str) -> str:
    return " ".join((text or "").split())


def from_right(text: str) -> bool:
    """True when a line reads from the right: it has more Arabic or Hebrew letters than Latin ones.

    The first word does not decide it. Arabic speech with English mixed in often opens with an English
    name or word, and such a line set from the left puts its words in the wrong order.
    """
    right = left = 0
    for c in text:
        o = ord(c)
        if 0x0590 <= o <= 0x08FF or 0xFB1D <= o <= 0xFDFF or 0xFE70 <= o <= 0xFEFF:
            right += 1
        elif c.isalpha() and o < 0x250:
            left += 1
    return right > left


def span(ms: int) -> str:
    """How long it was, in words: 31:00 beside 10:00 reads as a second time."""
    seconds = max(0, ms) // 1000
    if seconds < 60:
        return f"{seconds} sec"
    hours, minutes = divmod(round(seconds / 60), 60)
    return f"{hours} h {minutes} min" if hours and minutes else f"{hours} h" if hours else f"{minutes} min"


def turns(lines: list[dict]) -> list[dict]:
    """The same lines, each marked with whether it opens a turn."""
    out, before = [], None
    for line in lines:
        opens = before is None or before["speaker"] != line["speaker"] or line["ms"] - before["ms"] > TURN_PAUSE_MS
        out.append(line | {"opens": opens})
        before = line
    return out


def heard(lines: list[dict]) -> str:
    """Who spoke, in the order they first did. Voices nobody named are only counted."""
    names = list(dict.fromkeys(line["speaker"] for line in lines))
    if not names:
        return ""
    if all(_UNNAMED.fullmatch(name) for name in names):
        return "1 voice" if len(names) == 1 else f"{len(names)} voices"
    return ", ".join(names)


def as_text(n: dict, transcript: bool = False, markdown: bool = False) -> str:
    """Plain text reads well pasted into a chat. Markdown is the same words with
    headings. In both, what was said never starts a line, so a spoken "# ..." or
    "> ..." stays words when the file is opened as Markdown."""
    head = (lambda s: f"## {s}\n") if markdown else (lambda s: s)
    gap = [""] if markdown else []
    out = [f"# {n['title']}" if markdown else n["title"], *gap, " · ".join(p for p in (n["day"], n["time"], n["length"]) if p)]
    if n["company"]:
        out += [*gap, f"Company: {n['company']}"]
    if n["points"]:
        out += ["", head("Points")]
        out += [f"{i}. {_one_line(p['text'])}" + (f" ({p['company']})" if p["company"] else "") for i, p in enumerate(n["points"], 1)]
    if transcript and n["lines"]:
        out += ["", head("Transcript")]
        for line in n["lines"]:
            said = FAILED if line["failed"] else _one_line(line["text"])
            out += [f"**{line['speaker']}** ({line['at']}): {said}", ""] if markdown else [f"[{line['at']}] {line['speaker']}: {said}"]
    return "\n".join(out).rstrip("\n") + "\n"


def file_name(n: dict, ending: str) -> str:
    """The Content-Disposition value for the file. Old browsers get a plain
    name. The rest get the day and the title, without what a file name cannot hold."""
    day = n["day_key"] or "recording"
    title = _UNSAFE.sub(" ", n["title"]).strip(" .")[:80].strip()
    real = " ".join(f"{day} {title}".split())
    return f"attachment; filename=\"notes-{day}.{ending}\"; filename*=UTF-8''{quote(real, safe='')}.{ending}"
