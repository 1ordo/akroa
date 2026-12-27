# SPDX-License-Identifier: LicenseRef-Akroa
"""Where the sound lives: one folder per recording, one file per track."""
from __future__ import annotations

import os
import re
import shutil
import uuid
from pathlib import Path

_ID = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")
TRACK_NAMES = ("mic", "app")


def is_client_id(value: object) -> bool:
    return isinstance(value, str) and bool(_ID.match(value))


class AudioStore:
    def __init__(self, root: Path):
        self.root = root
        root.mkdir(parents=True, exist_ok=True)

    def folder(self, client_id: str) -> Path:
        # The id becomes a folder name, so it is checked here too, not only at the door.
        if not is_client_id(client_id):
            raise ValueError("not a recording id")
        return self.root / client_id

    def path(self, client_id: str, name: str) -> Path:
        if name not in TRACK_NAMES:
            raise ValueError("not a track name")
        return self.folder(client_id) / f"{name}.aac"

    def new_part(self, client_id: str, name: str) -> Path:
        """A fresh file to receive an upload into. It becomes the track only
        once every byte has arrived and the hashes agree."""
        folder = self.folder(client_id)
        folder.mkdir(parents=True, exist_ok=True)
        if name not in TRACK_NAMES:
            raise ValueError("not a track name")
        return folder / f".part-{name}-{uuid.uuid4().hex}"

    def commit(self, part: Path, client_id: str, name: str) -> None:
        final = self.path(client_id, name)
        os.replace(part, final)
        fd = os.open(final.parent, os.O_RDONLY)
        try:
            os.fsync(fd)
        finally:
            os.close(fd)

    def has(self, client_id: str, name: str) -> bool:
        p = self.path(client_id, name)
        return p.exists() and p.stat().st_size > 0

    def remove_track(self, client_id: str, name: str) -> None:
        self.path(client_id, name).unlink(missing_ok=True)

    def remove_recording(self, client_id: str) -> None:
        shutil.rmtree(self.folder(client_id), ignore_errors=True)

    def sweep(self, known: set[str]) -> int:
        """Removes what no recording owns: folders left by a crash between
        deleting a row and deleting its files, and half-received uploads."""
        removed = 0
        for folder in self.root.iterdir():
            if not folder.is_dir():
                continue
            if folder.name not in known:
                shutil.rmtree(folder, ignore_errors=True)
                removed += 1
                continue
            for part in folder.glob(".part-*"):
                part.unlink(missing_ok=True)
                removed += 1
            for part in folder.glob("*.cut"):
                part.unlink(missing_ok=True)
        return removed
