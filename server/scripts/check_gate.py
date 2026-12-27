#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-Akroa
"""Measure the work or personal check against labelled openings.

    POINTS_URL=http://127.0.0.1:1234/v1 POINTS_MODEL=some-model \\
        uv run python scripts/check_gate.py

It asks the model the same question the server asks, through the same code
(`PointsClient.gate`), once for every opening in a JSON file, and counts how
often the answer was right, wrong, or "can't tell". The file that comes with
the repository, tests/data/gate_openings.json, holds made-up openings only.

The model's address is read from the environment, as the server reads it:
POINTS_URL, POINTS_MODEL and, if the model wants one, POINTS_API_KEY. The key
is never printed. Nothing is stored and nothing but the openings is sent.

What the numbers mean for the owner:

  right         the server would have done the right thing by itself
  can't tell    the recording would wait for an answer: one click, no harm
  wrong, work called personal      also one click: "Process as Work"
  wrong, personal called work      a personal call would have been processed.
                                   This is the number to keep at zero.
"""
from __future__ import annotations

import argparse
import asyncio
import json
import os
import sys
from dataclasses import dataclass, field
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from app.points import PointsClient, PointsError, TranscriptLine  # noqa: E402

DEFAULT_FILE = Path(__file__).resolve().parent.parent / "tests" / "data" / "gate_openings.json"
LABELS = ("work", "personal")


@dataclass
class Result:
    rows: list[dict] = field(default_factory=list)      # id, label, answer, hard, language

    def count(self, **want) -> int:
        return sum(all(row[k] == v for k, v in want.items()) for row in self.rows)

    @property
    def right(self) -> int:
        return sum(row["answer"] == row["label"] for row in self.rows)

    @property
    def unsure(self) -> int:
        return sum(row["answer"] in ("unsure", "failed") for row in self.rows)

    @property
    def wrong(self) -> int:
        return len(self.rows) - self.right - self.unsure

    @property
    def let_through(self) -> int:
        """Personal openings the model called work."""
        return self.count(label="personal", answer="work")


def load(path: Path) -> list[dict]:
    data = json.loads(path.read_text(encoding="utf-8"))
    items = data["openings"] if isinstance(data, dict) else data
    for item in items:
        if item.get("label") not in LABELS:
            raise SystemExit(f"{item.get('id')}: label must be work or personal")
        if not item.get("lines"):
            raise SystemExit(f"{item.get('id')}: no lines")
    return items


async def run(items: list[dict], client: PointsClient, show=None) -> Result:
    result = Result()
    for item in items:
        lines = [TranscriptLine(i + 1, speaker, text) for i, (speaker, text) in enumerate(item["lines"])]
        try:
            answer = await client.gate(lines)
        except PointsError:
            # The server retries, and then lets the recording wait for an answer.
            answer = "failed"
        row = {"id": item["id"], "label": item["label"], "answer": answer, "hard": bool(item.get("hard")),
               "language": item.get("language", "")}
        result.rows.append(row)
        if show:
            show(row)
    return result


def report(result: Result) -> str:
    total = len(result.rows)
    failed = result.count(answer="failed")
    out = [
        f"{total} openings",
        f"  right        {result.right:3d}",
        f"  can't tell   {result.unsure:3d}   (work {sum(r['label'] == 'work' and r['answer'] in ('unsure', 'failed') for r in result.rows)}, "
        f"personal {sum(r['label'] == 'personal' and r['answer'] in ('unsure', 'failed') for r in result.rows)}"
        + (f", of which the model failed on {failed}" if failed else "") + ")",
        f"  wrong        {result.wrong:3d}   (work called personal {result.count(label='work', answer='personal')}, "
        f"personal called work {result.let_through})",
        "",
    ]
    for name, rows in (("hard ones", [r for r in result.rows if r["hard"]]),
                       ("the rest", [r for r in result.rows if not r["hard"]])):
        if rows:
            out.append(f"  {name}: {sum(r['answer'] == r['label'] for r in rows)} of {len(rows)} right")
    for language in sorted({r["language"] for r in result.rows if r["language"]}):
        rows = [r for r in result.rows if r["language"] == language]
        out.append(f"  {language}: {sum(r['answer'] == r['label'] for r in rows)} of {len(rows)} right")
    out.append("")
    if result.let_through:
        ids = ", ".join(r["id"] for r in result.rows if r["label"] == "personal" and r["answer"] == "work")
        out.append(f"Personal openings that would have been processed as work: {result.let_through} ({ids})")
    else:
        out.append("No personal opening would have been processed as work.")
    return "\n".join(out)


def main() -> int:
    parser = argparse.ArgumentParser(description="Measure the work or personal check against labelled openings.")
    parser.add_argument("file", nargs="?", type=Path, default=DEFAULT_FILE, help="JSON file of labelled openings")
    parser.add_argument("--timeout", type=float, default=120, help="seconds to wait for one answer")
    args = parser.parse_args()

    url, model = os.environ.get("POINTS_URL", ""), os.environ.get("POINTS_MODEL", "")
    if not url or not model:
        raise SystemExit("Set POINTS_URL and POINTS_MODEL (and POINTS_API_KEY if the model needs one).")
    client = PointsClient(url, model, os.environ.get("POINTS_API_KEY", ""), timeout=args.timeout)
    items = load(args.file)

    def show(row: dict) -> None:
        mark = "ok" if row["answer"] == row["label"] else ("--" if row["answer"] in ("unsure", "failed") else "XX")
        print(f"  {mark}  {row['id']:<5} {row['label']:<9} answered {row['answer']}", flush=True)

    result = asyncio.run(run(items, client, show))
    print()
    print(report(result))
    return 1 if result.let_through else 0


if __name__ == "__main__":
    raise SystemExit(main())
