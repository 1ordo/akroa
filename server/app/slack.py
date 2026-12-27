# SPDX-License-Identifier: LicenseRef-Akroa
"""Slack. With no webhook set, nothing is ever sent.

A webhook can post but cannot take a post back. So a recording that was posted
and is then turned Private stays in Slack. Until that is solved with a bot
token that can delete, keep the webhook empty or accept that limit.
"""
from __future__ import annotations

import httpx

from .privacy import may_leave


def summary_text(title: str | None, points: list[str]) -> str:
    head = f"*{title}*" if title else "*Recording*"
    return "\n".join([head, *[f"• {p}" for p in points]])


async def post_summary(webhook_url: str, *, mode: str, status: str, title: str | None, points: list[str],
                       transport: httpx.AsyncBaseTransport | None = None) -> bool:
    """Posts the points of one finished Work recording. Returns whether it posted."""
    if not webhook_url.strip():
        return False
    if not may_leave(mode, status) or not points:
        return False
    async with httpx.AsyncClient(transport=transport, timeout=20) as client:
        response = await client.post(webhook_url, json={"text": summary_text(title, points)})
    return response.status_code == 200
