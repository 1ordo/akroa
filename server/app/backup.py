# SPDX-License-Identifier: LicenseRef-Akroa
"""Copies of the database: one a night, kept a week.

A backup holds everything the database held when it was made, including what
was deleted since. So whenever something is removed for privacy, every older
backup is replaced by one fresh copy (`replace_all`).
"""
from __future__ import annotations

import os
import time
from pathlib import Path

from .db import Database

PREFIX = "akroa-"


class Backups:
    def __init__(self, db: Database, folder: Path, keep_days: int = 7):
        self.db = db
        self.folder = folder
        self.keep_days = keep_days
        # Called after the folder changed, so a copy elsewhere can follow.
        self.on_change = None
        folder.mkdir(parents=True, exist_ok=True)
        os.chmod(folder, 0o700)

    def list(self) -> list[Path]:
        return sorted(self.folder.glob(f"{PREFIX}*.sqlite"))

    def make(self) -> Path:
        stamp = time.strftime("%Y%m%d-%H%M%S", time.gmtime())
        target = self.folder / f"{PREFIX}{stamp}-{time.time_ns() % 1_000_000:06d}.sqlite"
        tmp = target.with_suffix(".tmp")
        tmp.unlink(missing_ok=True)
        self.db.backup_to(tmp)
        os.chmod(tmp, 0o600)
        os.replace(tmp, target)
        return target

    def prune(self, now: float | None = None) -> int:
        now = time.time() if now is None else now
        limit = now - self.keep_days * 24 * 3600
        removed = 0
        for path in self.list():
            if path.stat().st_mtime < limit:
                path.unlink(missing_ok=True)
                removed += 1
        return removed

    def nightly(self) -> Path:
        made = self.make()
        self.prune()
        self._changed()
        return made

    def _changed(self) -> None:
        if self.on_change is not None:
            self.on_change()

    def replace_all(self) -> Path:
        made = self.make()
        for path in self.list():
            if path != made:
                path.unlink(missing_ok=True)
        for stray in self.folder.glob("*.tmp"):
            stray.unlink(missing_ok=True)
        self._changed()
        return made
