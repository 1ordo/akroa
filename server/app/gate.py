# SPDX-License-Identifier: LicenseRef-Akroa
"""What the apps and the pages are told about a recording that the worker
leaves alone.

In the database such a recording stays `queued` and carries a `hold`. Its
status never becomes `done`, so everything that shows only finished Work
recordings (the MCP, Slack) cannot see it, whatever else changes.
"""
from __future__ import annotations

WAITING = ("personal", "unsure")


def shown(row) -> str:
    """The status as the apps and the pages see it."""
    if row["status"] == "receiving":
        return "receiving"
    if row["hold"] in WAITING:
        return "waiting"
    if row["hold"] == "private":
        return "unprocessed"
    return row["status"]


def reason(row) -> str | None:
    """Why a waiting recording waits: personal or unsure."""
    return row["hold"] if shown(row) == "waiting" else None
