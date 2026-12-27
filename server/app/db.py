# SPDX-License-Identifier: LicenseRef-Akroa
"""The database: one SQLite file, one connection, one lock.

Every write happens inside `Database.tx()`, which holds the lock for the whole
transaction. A delete and the worker saving its results can therefore never
interleave: one of them goes first, and the other sees what it did.
"""
from __future__ import annotations

import sqlite3
import threading
from contextlib import contextmanager
from pathlib import Path

SCHEMA_VERSION = 6

SCHEMA = """
CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);

-- company_id is the company the owner gave the whole recording to.
-- company_manual is 1 once the owner chose, also when the choice was none.
CREATE TABLE IF NOT EXISTS recordings(
  client_id TEXT PRIMARY KEY,
  started_at TEXT NOT NULL,
  ended_at TEXT NOT NULL,
  started_ms INTEGER NOT NULL,
  ended_ms INTEGER NOT NULL,
  mode TEXT NOT NULL CHECK(mode IN ('work','private')),
  source TEXT NOT NULL CHECK(source IN ('call','room')),
  apps TEXT NOT NULL DEFAULT '[]',
  previous_client_id TEXT,
  status TEXT NOT NULL DEFAULT 'receiving'
    CHECK(status IN ('receiving','queued','processing','done','failed')),
  title TEXT,
  error TEXT,
  -- What the worker still owes this recording.
  need_transcribe INTEGER NOT NULL DEFAULT 1,
  need_points INTEGER NOT NULL DEFAULT 1,
  need_memory INTEGER NOT NULL DEFAULT 0,
  -- 1 while a Work recording still owes the opening check: work or personal.
  need_check INTEGER NOT NULL DEFAULT 0,
  -- 1 while its voices are still to be joined across tracks and matched
  -- against the voices the owner chose to remember.
  need_voices INTEGER NOT NULL DEFAULT 0,
  -- The name each voice had when the points were written, as JSON, label to
  -- name. The points follow the names from there (pointnames.py).
  point_names TEXT,
  -- 1 when a part was cut or put back after the points were made.
  points_stale INTEGER NOT NULL DEFAULT 0,
  -- What the owner chose when they had it heard again. language: a code like
  -- "ar", or NULL for whatever each piece is in. speaker_counts: JSON, track
  -- name to the number of people on it, for the tracks they gave one for.
  language TEXT,
  speaker_counts TEXT,
  -- Why the worker leaves this recording alone. personal, unsure: the opening
  -- check stopped it and the owner has to answer. private: it is Private and
  -- Private recordings are not processed. NULL: nothing holds it.
  hold TEXT CHECK(hold IN ('personal','unsure','private')),
  -- 1 once the owner asked for a transcript of this Private recording.
  private_allowed INTEGER NOT NULL DEFAULT 0,
  attempts INTEGER NOT NULL DEFAULT 0,
  next_attempt_ms INTEGER,
  -- Goes up whenever the sound or the lines change under the worker's feet.
  generation INTEGER NOT NULL DEFAULT 0,
  keep_audio INTEGER NOT NULL DEFAULT 0,
  audio_deleted_ms INTEGER,
  slack_posted_ms INTEGER,
  created_ms INTEGER NOT NULL,
  completed_ms INTEGER,
  processed_ms INTEGER,
  company_id INTEGER REFERENCES companies(id) ON DELETE SET NULL,
  company_manual INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS recordings_time ON recordings(started_ms);
CREATE INDEX IF NOT EXISTS recordings_status ON recordings(status);

CREATE TABLE IF NOT EXISTS tracks(
  client_id TEXT NOT NULL REFERENCES recordings(client_id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK(name IN ('mic','app')),
  format TEXT NOT NULL,
  sample_rate INTEGER NOT NULL,
  channels INTEGER NOT NULL,
  duration_ms INTEGER NOT NULL,
  offset_ms INTEGER NOT NULL,
  bytes INTEGER NOT NULL,
  sha256 TEXT NOT NULL,
  received INTEGER NOT NULL DEFAULT 0,
  -- [[start_ms, length_ms], ...] removed from the file, in track time.
  cuts TEXT NOT NULL DEFAULT '[]',
  PRIMARY KEY(client_id, name)
);

CREATE TABLE IF NOT EXISTS segments(
  id INTEGER PRIMARY KEY,
  client_id TEXT NOT NULL REFERENCES recordings(client_id) ON DELETE CASCADE,
  idx INTEGER NOT NULL,
  track TEXT NOT NULL,
  speaker TEXT NOT NULL,
  start_ms INTEGER NOT NULL,
  end_ms INTEGER NOT NULL,
  text TEXT NOT NULL,
  -- What the speech model wrote, kept once a person fixes the line.
  original TEXT,
  -- 1 when the speech model could not transcribe this stretch.
  failed INTEGER NOT NULL DEFAULT 0,
  -- 1 while the line lies in a part its owner cut out (hides.py).
  hidden INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS segments_recording ON segments(client_id, idx);
-- Parts the owner cut out of a recording, in milliseconds from its start.
-- The sound is not touched and a row can be deleted again to take a cut back.
CREATE TABLE IF NOT EXISTS hides(
  id INTEGER PRIMARY KEY,
  client_id TEXT NOT NULL REFERENCES recordings(client_id) ON DELETE CASCADE,
  start_ms INTEGER NOT NULL,
  end_ms INTEGER NOT NULL,
  created_ms INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS hides_recording ON hides(client_id, start_ms);

-- What is known about one voice in one recording. `name` is what the owner
-- typed and always wins. '' means nothing was typed. `person_id` with `match`:
-- owner (the owner said who it is), voice (named from a remembered voice),
-- guess (a weak match, shown as a question and never as a name), no (the
-- owner said it is not that person). `refused` lists every person the owner
-- said no to for this voice. `same_as` is the label this one is joined to
-- when one person is heard on both tracks.
CREATE TABLE IF NOT EXISTS speakers(
  client_id TEXT NOT NULL REFERENCES recordings(client_id) ON DELETE CASCADE,
  label TEXT NOT NULL,
  name TEXT NOT NULL,
  person_id INTEGER REFERENCES people(id) ON DELETE SET NULL,
  match TEXT CHECK(match IN ('owner','voice','guess','no')),
  score REAL,
  same_as TEXT,
  refused TEXT NOT NULL DEFAULT '[]',
  PRIMARY KEY(client_id, label)
);

-- company_id is the one company a point is about, or NULL. company_manual is
-- 1 when the owner said so, 0 when the model proposed it.
CREATE TABLE IF NOT EXISTS points(
  id INTEGER PRIMARY KEY,
  client_id TEXT NOT NULL REFERENCES recordings(client_id) ON DELETE CASCADE,
  idx INTEGER NOT NULL,
  text TEXT NOT NULL,
  -- JSON list of segment ids: where it was said.
  lines TEXT NOT NULL,
  company_id INTEGER REFERENCES companies(id) ON DELETE SET NULL,
  company_manual INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS points_recording ON points(client_id, idx);

-- Memory. Everything below exists only because a Work recording put it there,
-- or because the person typed it in. A person's note is what the owner typed
-- about them. Only the owner writes it.
CREATE TABLE IF NOT EXISTS people(
  id INTEGER PRIMARY KEY,
  name TEXT NOT NULL,
  name_key TEXT NOT NULL UNIQUE,
  role TEXT,
  status TEXT NOT NULL CHECK(status IN ('proposed','approved')),
  origin TEXT NOT NULL CHECK(origin IN ('manual','recording')),
  created_ms INTEGER NOT NULL,
  note TEXT NOT NULL DEFAULT '',
  updated_ms INTEGER,
  -- 1 for the one person who is the owner.
  is_me INTEGER NOT NULL DEFAULT 0
);

-- A remembered voice. A row exists only because the owner named a person
-- and chose to remember their voice, in a Work recording. It holds numbers
-- that describe the voice, never sound. It goes with its person, and with
-- the recording it came from.
CREATE TABLE IF NOT EXISTS voice_samples(
  id INTEGER PRIMARY KEY,
  person_id INTEGER NOT NULL REFERENCES people(id) ON DELETE CASCADE,
  client_id TEXT NOT NULL REFERENCES recordings(client_id) ON DELETE CASCADE,
  label TEXT NOT NULL,
  track TEXT NOT NULL CHECK(track IN ('mic','app')),
  model TEXT NOT NULL,
  vector BLOB NOT NULL,
  mean REAL NOT NULL,
  std REAL NOT NULL,
  seconds REAL NOT NULL,
  created_ms INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS voice_samples_person ON voice_samples(person_id);
CREATE INDEX IF NOT EXISTS voice_samples_recording ON voice_samples(client_id);

CREATE TABLE IF NOT EXISTS person_evidence(
  person_id INTEGER NOT NULL REFERENCES people(id) ON DELETE CASCADE,
  client_id TEXT NOT NULL REFERENCES recordings(client_id) ON DELETE CASCADE,
  PRIMARY KEY(person_id, client_id)
);

CREATE TABLE IF NOT EXISTS facts(
  id INTEGER PRIMARY KEY,
  client_id TEXT NOT NULL REFERENCES recordings(client_id) ON DELETE CASCADE,
  segment_id INTEGER NOT NULL REFERENCES segments(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK(kind IN ('project','decision','promise','date','role')),
  text TEXT NOT NULL,
  person_id INTEGER REFERENCES people(id) ON DELETE CASCADE,
  -- kept: in memory. held: waits for its person to be approved.
  -- review: waits for a yes or no on the fact itself.
  status TEXT NOT NULL CHECK(status IN ('kept','held','review')),
  reason TEXT,
  created_ms INTEGER NOT NULL,
  company_id INTEGER REFERENCES companies(id) ON DELETE SET NULL
);
CREATE INDEX IF NOT EXISTS facts_recording ON facts(client_id);

-- meaning is what a word means, in the owner's words. Only the owner writes
-- it. company_id is the one company the word belongs to, NULL for all.
CREATE TABLE IF NOT EXISTS words(
  id INTEGER PRIMARY KEY,
  word TEXT NOT NULL,
  word_key TEXT NOT NULL UNIQUE,
  status TEXT NOT NULL CHECK(status IN ('active','proposed')),
  -- The recording a proposal came from. NULL when typed in by hand.
  origin_client_id TEXT,
  created_ms INTEGER NOT NULL,
  meaning TEXT NOT NULL DEFAULT '',
  company_id INTEGER REFERENCES companies(id) ON DELETE SET NULL,
  updated_ms INTEGER
);

-- Companies are the owner's data: a name, the other names it goes by, and a
-- note in the owner's own words. Nothing here comes from a model.
CREATE TABLE IF NOT EXISTS companies(
  id INTEGER PRIMARY KEY,
  name TEXT NOT NULL,
  name_key TEXT NOT NULL UNIQUE,
  note TEXT NOT NULL DEFAULT '',
  created_ms INTEGER NOT NULL,
  updated_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS company_aliases(
  company_id INTEGER NOT NULL REFERENCES companies(id) ON DELETE CASCADE,
  alias TEXT NOT NULL,
  alias_key TEXT NOT NULL UNIQUE
);
CREATE INDEX IF NOT EXISTS company_aliases_company ON company_aliases(company_id);

-- The owner's corrections: "what was said on this line is about this company",
-- or about none when company_id is NULL. Points are made again from time to
-- time and lines are not, so a correction is kept on the lines.
CREATE TABLE IF NOT EXISTS line_companies(
  segment_id INTEGER PRIMARY KEY REFERENCES segments(id) ON DELETE CASCADE,
  client_id TEXT NOT NULL REFERENCES recordings(client_id) ON DELETE CASCADE,
  company_id INTEGER REFERENCES companies(id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS line_companies_recording ON line_companies(client_id);

CREATE TABLE IF NOT EXISTS forget_windows(
  id INTEGER PRIMARY KEY,
  from_ms INTEGER NOT NULL,
  to_ms INTEGER NOT NULL,
  created_ms INTEGER NOT NULL
);

-- Ids of deleted recordings: the id and the time, nothing else. They stop a
-- deleted recording from being registered again by an app that still has it.
CREATE TABLE IF NOT EXISTS tombstones(
  client_id TEXT PRIMARY KEY,
  deleted_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS sessions(
  id_hash TEXT PRIMARY KEY,
  created_ms INTEGER NOT NULL,
  expires_ms INTEGER NOT NULL
);

CREATE VIRTUAL TABLE IF NOT EXISTS lines_fts USING fts5(
  text, tokenize = "unicode61 remove_diacritics 2"
);
"""


# Columns added after version 1. A database made by an older server gets them
# here. `CREATE TABLE IF NOT EXISTS` above leaves an existing table as it is.
_COMPANY = "INTEGER REFERENCES companies(id) ON DELETE SET NULL"
_ADDED = {
    "recordings": {
        "need_check": "INTEGER NOT NULL DEFAULT 0",
        "hold": "TEXT CHECK(hold IN ('personal','unsure','private'))",
        "private_allowed": "INTEGER NOT NULL DEFAULT 0",
        "company_id": _COMPANY,
        "company_manual": "INTEGER NOT NULL DEFAULT 0",
        "need_voices": "INTEGER NOT NULL DEFAULT 0",
        "point_names": "TEXT",
        "points_stale": "INTEGER NOT NULL DEFAULT 0",
        "language": "TEXT",
        "speaker_counts": "TEXT",
    },
    "segments": {"hidden": "INTEGER NOT NULL DEFAULT 0"},
    "speakers": {
        "person_id": "INTEGER REFERENCES people(id) ON DELETE SET NULL",
        "match": "TEXT CHECK(match IN ('owner','voice','guess','no'))",
        "score": "REAL",
        "same_as": "TEXT",
        "refused": "TEXT NOT NULL DEFAULT '[]'",
    },
    "points": {"company_id": _COMPANY, "company_manual": "INTEGER NOT NULL DEFAULT 0"},
    "facts": {"company_id": _COMPANY},
    "words": {"meaning": "TEXT NOT NULL DEFAULT ''", "company_id": _COMPANY, "updated_ms": "INTEGER"},
    "people": {"note": "TEXT NOT NULL DEFAULT ''", "updated_ms": "INTEGER", "is_me": "INTEGER NOT NULL DEFAULT 0"},
}


def _upgrade(t: "Tx") -> None:
    missing = []
    for table, columns in _ADDED.items():
        have = {row["name"] for row in t.all(f"PRAGMA table_info({table})")}
        for name, kind in columns.items():
            if name not in have:
                t.execute(f"ALTER TABLE {table} ADD COLUMN {name} {kind}")
                if table == "recordings":
                    missing.append(name)
    if "private_allowed" in missing:
        # A Private recording that an older server already transcribed keeps
        # what it has, and can have its points made again.
        t.execute(
            "UPDATE recordings SET private_allowed = 1 WHERE mode = 'private' AND (processed_ms IS NOT NULL "
            "OR EXISTS (SELECT 1 FROM segments s WHERE s.client_id = recordings.client_id))")


class Database:
    def __init__(self, path: Path):
        path.parent.mkdir(parents=True, exist_ok=True)
        self.path = path
        self._lock = threading.RLock()
        self._conn = sqlite3.connect(path, check_same_thread=False, isolation_level=None)
        self._conn.row_factory = sqlite3.Row
        c = self._conn
        c.execute("PRAGMA journal_mode=WAL")
        # FULL: an app deletes its own copy once we say "confirmed", so what we
        # confirmed has to survive a power cut.
        c.execute("PRAGMA synchronous=FULL")
        c.execute("PRAGMA foreign_keys=ON")
        # Deleted rows are overwritten with zeros instead of left in free pages.
        c.execute("PRAGMA secure_delete=ON")
        c.execute("PRAGMA busy_timeout=5000")
        with self.tx() as t:
            t.executescript_safe(SCHEMA)
            _upgrade(t)
            t.execute("INSERT OR REPLACE INTO meta(key, value) VALUES('schema', ?)", (str(SCHEMA_VERSION),))

    @contextmanager
    def tx(self):
        """One transaction. The lock is held from BEGIN to COMMIT."""
        with self._lock:
            nested = self._conn.in_transaction
            if not nested:
                self._conn.execute("BEGIN IMMEDIATE")
            try:
                yield Tx(self._conn)
            except BaseException:
                if not nested:
                    self._conn.execute("ROLLBACK")
                raise
            else:
                if not nested:
                    self._conn.execute("COMMIT")

    def scrub(self) -> None:
        """Run after anything was removed for privacy. Folds the search index
        so removed words leave it, empties the write-ahead log, and rewrites
        the file so no freed page keeps old text."""
        with self._lock:
            self._conn.execute("INSERT INTO lines_fts(lines_fts) VALUES('optimize')")
            self._conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")
            self._conn.execute("VACUUM")
            self._conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")

    def backup_to(self, target: Path) -> None:
        with self._lock:
            self._conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")
            out = sqlite3.connect(target)
            try:
                self._conn.backup(out)
            finally:
                out.close()

    def close(self) -> None:
        with self._lock:
            self._conn.close()


class Tx:
    """A thin wrapper so call sites read `t.one(...)`, `t.all(...)`."""

    def __init__(self, conn: sqlite3.Connection):
        self._c = conn

    def execute(self, sql: str, args: tuple | dict = ()) -> sqlite3.Cursor:
        return self._c.execute(sql, args)

    def executescript_safe(self, script: str) -> None:
        # executescript() commits behind our back, so run statements one by one.
        for statement in script.split(";\n"):
            if statement.strip():
                self._c.execute(statement)

    def one(self, sql: str, args: tuple | dict = ()) -> sqlite3.Row | None:
        return self._c.execute(sql, args).fetchone()

    def all(self, sql: str, args: tuple | dict = ()) -> list[sqlite3.Row]:
        return self._c.execute(sql, args).fetchall()

    def value(self, sql: str, args: tuple | dict = ()):
        row = self._c.execute(sql, args).fetchone()
        return row[0] if row else None
