# SPDX-License-Identifier: LicenseRef-Akroa
"""The one worker. It takes one recording at a time through up to four
stages: lines (speech), voices, points, and memory. Before the first of them
a Work recording passes the gate: its opening is checked, work or personal,
and a recording that is not clearly work is set aside for its owner to answer.

The voices stage joins a person heard on both tracks and looks for the voices
the owner chose to remember. It runs for an open Work recording only. When a
voice is remembered later, finished recordings are looked at again in the
background, without leaving the state they are in.

Every stage has the same shape: read what it needs, do the slow call with no
transaction open, then open a transaction and check that the recording is
still there and has not changed before writing anything. A recording that was
deleted meanwhile gets nothing written. One that was cut by a forget is done
again from what is left.
"""
from __future__ import annotations

import asyncio
import json
import logging
import time

from . import adts, companies, echo, hides, joins, memory, pointnames, purge, slack, voices
from .db import Database
from .points import PointsClient, PointsError, TranscriptLine
from .speech import SpeechClient, SpeechError
from .store import AudioStore, TRACK_NAMES
from .text import index_text, now_ms

log = logging.getLogger("akroa.worker")

MAX_POINT_LENGTH = 500
MAX_POINTS_STORED = 30


class Changed(Exception):
    """The recording was deleted or cut while a stage was working on it."""


# The names of a recording's voices are decided in voices.py. The name stays
# here too, for everything that has always asked the worker.
speaker_names = voices.speaker_names

# After the speech service failed to measure voices: how long finished
# recordings wait before they are looked at again.
VOICES_RETRY_SECONDS = 600


def transcript_lines(t, client_id: str) -> tuple[list[TranscriptLine], dict[int, int]]:
    """The lines a model is shown, and which stored line each number is."""
    names = speaker_names(t, client_id)
    lines, index = [], {}
    for row in t.all("SELECT id, idx, speaker, text FROM segments WHERE client_id = ? AND failed = 0 AND hidden = 0 ORDER BY idx",
                     (client_id,)):
        number = row["idx"] + 1
        lines.append(TranscriptLine(number, names.get(row["speaker"], "Speaker"), row["text"]))
        index[number] = row["id"]
    return lines, index


class Worker:
    def __init__(self, db: Database, audio: AudioStore, settings, speech: SpeechClient, points: PointsClient,
                 backups=None, slack_transport=None):
        self.db, self.audio, self.settings = db, audio, settings
        self.speech, self.points, self.backups = speech, points, backups
        self._slack_transport = slack_transport
        self._loop: asyncio.AbstractEventLoop | None = None
        self._event: asyncio.Event | None = None
        self._current: tuple[str, asyncio.Task] | None = None
        self._voices_after = 0.0

    # --- being told things, from any thread ----------------------------------

    def wake(self) -> None:
        if self._loop and self._event and not self._loop.is_closed():
            self._loop.call_soon_threadsafe(self._event.set)

    def cancel(self, client_id: str) -> None:
        """Stops work on a recording that was just deleted, so its sound stops
        travelling to the speech service."""
        current = self._current
        if current and current[0] == client_id:
            task = current[1]
            task.get_loop().call_soon_threadsafe(task.cancel)

    def recover(self) -> int:
        """After a restart: what was mid-flight goes back in the queue."""
        with self.db.tx() as t:
            return t.execute("UPDATE recordings SET status = 'queued' WHERE status = 'processing'").rowcount

    # --- the loop -------------------------------------------------------------

    async def run_forever(self) -> None:
        self._loop = asyncio.get_running_loop()
        self._event = asyncio.Event()
        while True:
            try:
                worked = await self.run_once()
            except asyncio.CancelledError:
                raise
            except Exception:
                log.exception("the worker hit an unexpected error")
                worked = False
            if not worked:
                self._event.clear()
                try:
                    await asyncio.wait_for(self._event.wait(), timeout=15)
                except asyncio.TimeoutError:
                    pass

    def _claim(self) -> str | None:
        with self.db.tx() as t:
            row = t.one(
                "SELECT client_id FROM recordings WHERE status = 'queued' AND hold IS NULL "
                "AND (next_attempt_ms IS NULL OR next_attempt_ms <= ?) ORDER BY COALESCE(completed_ms, created_ms) LIMIT 1",
                (now_ms(),))
            if row is None:
                return None
            t.execute("UPDATE recordings SET status = 'processing', attempts = attempts + 1 WHERE client_id = ?",
                      (row["client_id"],))
            return row["client_id"]

    def _claim_voices(self) -> str | None:
        """A finished Work recording whose voices are to be looked at again.
        It stays `done` all the while: nothing else about it changes."""
        if time.monotonic() < self._voices_after:
            return None
        with self.db.tx() as t:
            row = t.one("SELECT client_id FROM recordings WHERE status = 'done' AND need_voices = 1 "
                        "ORDER BY started_ms DESC LIMIT 1")
            return row["client_id"] if row else None

    async def run_once(self) -> bool:
        """Works on one recording, if one is waiting. Returns whether it did."""
        client_id = self._claim()
        if client_id is None:
            client_id = self._claim_voices()
            if client_id is None:
                return False
            task = asyncio.ensure_future(self._voices_again(client_id))
        else:
            task = asyncio.ensure_future(self._process(client_id))
        self._current = (client_id, task)
        try:
            await task
        except asyncio.CancelledError:
            if not task.cancelled():
                # We are being shut down, not the job. Stop the job and pass it on.
                task.cancel()
                raise
            log.info("stopped work on a recording that was deleted")
        finally:
            self._current = None
        return task.cancelled() or task.result() is not False

    async def _voices_again(self, client_id: str) -> bool:
        """Returns False when the speech service did not answer, so the
        loop rests instead of asking again at once."""
        with self.db.tx() as t:
            rec = t.one("SELECT * FROM recordings WHERE client_id = ?", (client_id,))
        if rec is None:
            return True
        try:
            await self._voices(rec)
        except Changed:
            pass                                    # it changed: whatever changed it queued what is needed
        except SpeechError as e:
            if e.retryable:
                self._voices_after = time.monotonic() + VOICES_RETRY_SECONDS
                return False
            self._voices_done(client_id)
        except asyncio.CancelledError:
            raise
        except Exception as e:
            log.error("looking at voices again failed with %s", type(e).__name__)
            self._voices_done(client_id)
        return True

    def _voices_done(self, client_id: str) -> None:
        with self.db.tx() as t:
            t.execute("UPDATE recordings SET need_voices = 0 WHERE client_id = ?", (client_id,))

    async def _process(self, client_id: str) -> None:
        stage = "lines"
        voices_tried = False
        try:
            while True:
                with self.db.tx() as t:
                    rec = t.one("SELECT * FROM recordings WHERE client_id = ?", (client_id,))
                if rec is None:
                    return
                if rec["hold"] or self._hold_private(rec):
                    self._set_aside(client_id)
                    return
                if rec["need_check"] and rec["mode"] == "work":
                    stage = "check"
                    if await self._check(rec):
                        return
                elif rec["need_transcribe"]:
                    stage = "lines"
                    await self._lines(rec)
                elif rec["need_voices"] and not voices_tried:
                    # Never in the way of the points: when the speech service
                    # cannot measure voices now, the recording goes on and its
                    # voices are looked at again once it is finished.
                    stage, voices_tried = "voices", True
                    try:
                        await self._voices(rec)
                    except SpeechError as e:
                        log.warning("voices could not be measured (%s)", "will retry" if e.retryable else "not retried")
                        await self._voices(rec, measure=False)
                        if not e.retryable:
                            self._voices_done(client_id)
                    except Changed:
                        raise
                    except Exception as e:
                        # Voices are never a reason for a recording to fail.
                        log.error("stage voices failed with %s", type(e).__name__)
                        self._voices_done(client_id)
                elif rec["need_points"]:
                    stage = "points"
                    await self._points(rec)
                elif rec["need_memory"]:
                    stage = "memory"
                    await self._memory(rec)
                else:
                    break
            await self._finish(client_id)
        except Changed:
            with self.db.tx() as t:
                t.execute("UPDATE recordings SET status = 'queued', next_attempt_ms = NULL "
                          "WHERE client_id = ? AND status = 'processing'", (client_id,))
            self.wake()
        except (SpeechError, PointsError) as e:
            self._failed(client_id, stage, str(e), e.retryable)
        except asyncio.CancelledError:
            raise
        except Exception as e:
            # The message of an unknown error could hold anything, so only its type is kept.
            log.error("stage %s failed with %s", stage, type(e).__name__)
            self._failed(client_id, stage, f"Unexpected error ({type(e).__name__})", True)

    def _failed(self, client_id: str, stage: str, message: str, retryable: bool) -> None:
        with self.db.tx() as t:
            rec = t.one("SELECT attempts FROM recordings WHERE client_id = ?", (client_id,))
            if rec is None:
                return
            if retryable and rec["attempts"] < self.settings.max_attempts:
                wait = min(1800, 30 * 2 ** (rec["attempts"] - 1)) * 1000
                t.execute("UPDATE recordings SET status = 'queued', error = ?, next_attempt_ms = ? WHERE client_id = ?",
                          (message, now_ms() + wait, client_id))
            elif stage == "check":
                # The check could not run. The recording is neither processed
                # unchecked nor lost: it waits for its owner's answer.
                t.execute("UPDATE recordings SET status = 'queued', hold = 'unsure', error = ?, attempts = 0, "
                          "next_attempt_ms = NULL WHERE client_id = ?",
                          (f"The work or personal check could not run: {message}", client_id))
            elif stage == "lines":
                t.execute("UPDATE recordings SET status = 'failed', error = ? WHERE client_id = ?", (message, client_id))
            else:
                # The lines are there. Only the summary or the memory step is
                # missing, and can be asked for again from the page.
                what = "The points could not be made" if stage == "points" else "Memory could not be updated"
                t.execute("UPDATE recordings SET status = 'done', processed_ms = ?, error = ? WHERE client_id = ?",
                          (now_ms(), f"{what}: {message}", client_id))

    # --- the gate: what is not processed ---------------------------------------

    def _hold_private(self, rec) -> bool:
        """A Private recording is not processed unless Private processing is
        on or its owner asked for this one. Checked here as well as where the
        mode is set, so no path into the queue gets around it."""
        if rec["mode"] != "private" or rec["private_allowed"]:
            return False
        with self.db.tx() as t:
            if self.settings.private_processing == "off":
                t.execute("UPDATE recordings SET hold = 'private' WHERE client_id = ?", (rec["client_id"],))
                return True
            # Processed because the server is set to. Remembered on the
            # recording, so turning the setting off later leaves it as it is.
            t.execute("UPDATE recordings SET private_allowed = 1 WHERE client_id = ?", (rec["client_id"],))
        return False

    def _set_aside(self, client_id: str) -> None:
        with self.db.tx() as t:
            t.execute("UPDATE recordings SET status = 'queued', attempts = 0, next_attempt_ms = NULL "
                      "WHERE client_id = ? AND status = 'processing'", (client_id,))

    async def _check(self, rec) -> bool:
        """Listens to the opening of a Work recording and asks: work or
        personal? Returns True when the recording is now held. The opening's
        words live in this function only. Nothing of them is stored, whatever
        the answer."""
        cid, generation = rec["client_id"], rec["generation"]
        if not self.settings.personal_check:
            # The check is switched off. This recording is processed without
            # it, and is not checked later either.
            with self.db.tx() as t:
                t.execute("UPDATE recordings SET need_check = 0 WHERE client_id = ?", (cid,))
            return False
        with self.db.tx() as t:
            tracks = t.all("SELECT * FROM tracks WHERE client_id = ? AND received = 1", (cid,))
            hotwords = memory.spelling_terms(t)
        said = []
        for track in sorted(tracks, key=lambda r: TRACK_NAMES.index(r["name"])):
            name = track["name"]
            if not self.audio.has(cid, name):
                continue
            try:
                opening = adts.head(self.audio.path(cid, name), self.settings.opening_seconds * 1000)
            except adts.AdtsError:
                continue
            if not opening:
                continue
            lines = await self.speech.transcribe_bytes(f"opening-{name}.aac", opening, diarize=False, hotwords=hotwords)
            if rec["source"] == "call":
                who = "Me" if name == "mic" else "Other side"
            else:
                who = "Speaker"
            said += [(track["offset_ms"] + int(line.start * 1000), who, line.text)
                     for line in lines if not line.failed and line.text]
        said.sort(key=lambda x: x[0])
        opening_lines = [TranscriptLine(i + 1, who, text) for i, (_, who, text) in enumerate(said)]
        verdict = await self.points.gate(opening_lines)

        with self.db.tx() as t:
            self._still(t, cid, generation)
            if t.value("SELECT mode FROM recordings WHERE client_id = ?", (cid,)) != "work":
                return False    # turned Private meanwhile: the rule for Private decides
            if verdict == "work":
                t.execute("UPDATE recordings SET need_check = 0 WHERE client_id = ?", (cid,))
                return False
            t.execute("UPDATE recordings SET status = 'queued', hold = ?, error = NULL, attempts = 0, next_attempt_ms = NULL "
                      "WHERE client_id = ?", ("personal" if verdict == "personal" else "unsure", cid))
            companies.drop_tags(t, cid)     # a held recording belongs to no company
            voices.drop_of_recording(t, cid)    # and gives nothing to voices
            return True

    # --- stage 1: lines -------------------------------------------------------

    async def _lines(self, rec) -> None:
        cid, generation = rec["client_id"], rec["generation"]
        with self.db.tx() as t:
            tracks = t.all("SELECT * FROM tracks WHERE client_id = ? AND received = 1", (cid,))
            hotwords = memory.spelling_terms(t)
        found = []
        counts = json.loads(rec["speaker_counts"] or "{}")
        # On a call the microphone used to be taken for one person, the owner.
        # That is still done when the speech service cannot split a track
        # well. When it can, the microphone is split too: a colleague may sit
        # next to the owner, and the laptop may not be the owner's at all.
        on_call_mic = rec["source"] == "call" and any(tr["name"] == "mic" for tr in tracks)
        split_mic = False
        if on_call_mic and self.settings.mic_split == "auto":
            try:
                split_mic = await self.speech.splitter() == "nemotron"
            except SpeechError:
                pass    # it does not say: the microphone is one person, as before
        for track in sorted(tracks, key=lambda r: TRACK_NAMES.index(r["name"])):
            name = track["name"]
            if not self.audio.has(cid, name):
                continue    # everything in it was forgotten
            mine = rec["source"] == "call" and name == "mic" and not split_mic
            # What the owner chose when they had it heard again: the language,
            # and how many people are on this track.
            lines = await self.speech.transcribe(self.audio.path(cid, name), diarize=not mine, hotwords=hotwords,
                                                 languages=self.settings.languages, language=rec["language"],
                                                 speakers=None if mine else counts.get(name))
            cuts = json.loads(track["cuts"])
            for line in lines:
                start = track["offset_ms"] + adts.file_to_track(int(line.start * 1000), cuts)
                end = track["offset_ms"] + adts.file_to_track(max(int(line.start * 1000), int(line.end * 1000) - 1), cuts) + 1
                found.append((start, end, name, "me" if mine else f"{name}:{line.speaker}", line.text, line.failed))
        found.sort(key=lambda x: (x[0], x[2]))
        if rec["source"] == "call":
            # The far end comes out of the speakers, so the microphone hears
            # the call a second time. Those lines are the call track's, and
            # better there.
            tidied = echo.tidy(found)
            if tidied.dropped or tidied.trimmed:
                log.info("lines: %d of %d were the call heard by the microphone, %d had its words cut off",
                         tidied.dropped, len(found), tidied.trimmed)
            found = tidied.lines
        # The sound is cut at every pause. What one voice said in one breath is one line again.
        found, joined = joins.join(found)
        if joined:
            log.info("lines: %d pieces were joined to the line before them", joined)

        with self.db.tx() as t:
            self._still(t, cid, generation)
            purge._drop_lines(t, cid)
            # New lines can give a label to another voice than before, so what
            # a remembered voice found in the old lines does not carry over.
            t.execute("UPDATE speakers SET person_id = NULL, match = NULL, score = NULL "
                      "WHERE client_id = ? AND match IN ('voice', 'guess')", (cid,))
            for idx, (start, end, name, speaker, text, failed) in enumerate(found):
                cur = t.execute(
                    "INSERT INTO segments(client_id, idx, track, speaker, start_ms, end_ms, text, failed) VALUES(?,?,?,?,?,?,?,?)",
                    (cid, idx, name, speaker, start, end, text, 1 if failed else 0))
                if not failed:
                    t.execute("INSERT INTO lines_fts(rowid, text) VALUES(?, ?)", (cur.lastrowid, index_text(text)))
            hides.mark(t, cid)      # a part that was cut stays cut in the new lines
            t.execute("UPDATE recordings SET need_transcribe = 0, need_voices = 1 WHERE client_id = ?", (cid,))

    # --- stage 2: voices ------------------------------------------------------

    async def _voices(self, rec, measure: bool = True) -> None:
        """Joins a person heard on both tracks, and looks for the voices the
        owner chose to remember. While nobody's voice is remembered, no voice
        is measured at all. What the speech service says about a voice is
        used inside this function and then dropped."""
        cid, generation = rec["client_id"], rec["generation"]
        with self.db.tx() as t:
            now = t.one("SELECT mode, hold, audio_deleted_ms FROM recordings WHERE client_id = ?", (cid,))
            if now is None:
                return
            if not voices.allowed(now):
                # Private, or waiting for its owner: nothing here is for it.
                t.execute("UPDATE recordings SET need_voices = 0 WHERE client_id = ?", (cid,))
                return
            plan = voices.plan(t, cid)
        heard = {}
        if measure and self.settings.voices and plan.have_samples and now["audio_deleted_ms"] is None:
            for track, labels in plan.asks.items():
                if not self.audio.has(cid, track):
                    continue
                got = await self.speech.voices(self.audio.path(cid, track), track, labels)
                heard.update({label: (got.model, voice) for label, voice in got.voices.items() if label in labels})
        with self.db.tx() as t:
            self._still(t, cid, generation)
            if not voices.allowed(t.one("SELECT mode, hold FROM recordings WHERE client_id = ?", (cid,))):
                # Turned Private or held while the voices were measured. Nothing is kept.
                t.execute("UPDATE recordings SET need_voices = 0 WHERE client_id = ?", (cid,))
                return
            counts = voices.settle(t, cid, plan, heard, self.settings)
            pointnames.follow(t, cid)
            if measure:
                t.execute("UPDATE recordings SET need_voices = 0 WHERE client_id = ?", (cid,))
            log.info("voices: %s", counts)

    # --- stage 3: points ------------------------------------------------------

    async def _points(self, rec) -> None:
        cid, generation = rec["client_id"], rec["generation"]
        with self.db.tx() as t:
            lines, index = transcript_lines(t, cid)
            written = pointnames.now(t, cid)
            # Only a Work recording is told about the owner's companies and
            # can be tagged. A Private one gets spelling help and nothing else.
            if rec["mode"] == "work":
                ctx = companies.context_for(t, cid, lines)
                terms, context = ctx.terms, companies.render(ctx)
            else:
                terms, context = memory.spelling_terms(t), ""
        title, clean = None, []
        if lines:
            result = await self.points.points(lines, terms, context)
            title = result.title
            for point in result.points:
                text, cited = point.get("text"), point.get("lines")
                if not isinstance(text, str) or not text.strip() or not isinstance(cited, list):
                    continue
                # A point must name a line that exists. Otherwise it is not kept.
                ids = [index[n] for n in cited if isinstance(n, int) and not isinstance(n, bool) and n in index]
                if not ids:
                    continue
                clean.append((" ".join(text.split())[:MAX_POINT_LENGTH], sorted(set(ids)), point.get("company")))
                if len(clean) >= MAX_POINTS_STORED:
                    break
        with self.db.tx() as t:
            self._still(t, cid, generation)
            now = t.one("SELECT mode, hold, company_id, company_manual FROM recordings WHERE client_id = ?", (cid,))
            tagged = companies.may_tag(now)         # asked again: it may have turned Private meanwhile
            marked = companies.marks(t, cid) if tagged else {}
            t.execute("DELETE FROM points WHERE client_id = ?", (cid,))
            for idx, (text, ids, proposed) in enumerate(clean):
                company, manual = None, 0
                if tagged:
                    # The model's word is looked up in the owner's list. What
                    # the owner said about these lines always comes first.
                    company, manual = companies.for_point(now, marked, ids, companies.resolve(t, proposed))
                t.execute("INSERT INTO points(client_id, idx, text, lines, company_id, company_manual) VALUES(?,?,?,?,?,?)",
                          (cid, idx, text, json.dumps(ids), company, manual))
            if tagged:
                companies.retag_facts(t, cid)
            t.execute("UPDATE recordings SET need_points = 0, points_stale = 0, title = ?, point_names = ? WHERE client_id = ?",
                      (title, json.dumps(written, ensure_ascii=False), cid))
            pointnames.follow(t, cid)       # a voice may have been named while the model wrote

    # --- stage 4: memory ------------------------------------------------------

    async def _memory(self, rec) -> None:
        cid, generation = rec["client_id"], rec["generation"]
        with self.db.tx() as t:
            # Checked here, before the model is asked, and again before anything is stored.
            if t.value("SELECT mode FROM recordings WHERE client_id = ?", (cid,)) != "work":
                t.execute("UPDATE recordings SET need_memory = 0 WHERE client_id = ?", (cid,))
                return
            lines, index = transcript_lines(t, cid)
            ctx = companies.context_for(t, cid, lines)
            # The names of the companies and nothing else. No note and no
            # meaning goes to the question whose answers can become facts.
            terms, context = ctx.terms, companies.render(ctx, notes=False)
        result = await self.points.memory(lines, terms, context) if lines else None
        with self.db.tx() as t:
            self._still(t, cid, generation)
            if t.value("SELECT mode FROM recordings WHERE client_id = ?", (cid,)) != "work":
                # Turned Private while the model was thinking. Its answer is thrown away.
                t.execute("UPDATE recordings SET need_memory = 0 WHERE client_id = ?", (cid,))
                return
            purge.drop_memory_of(t, cid)
            if result is not None:
                counts = memory.store_candidates(t, cid, result, index)
                log.info("memory: %s", counts)
            t.execute("UPDATE recordings SET need_memory = 0 WHERE client_id = ?", (cid,))

    # --- done -----------------------------------------------------------------

    async def _finish(self, client_id: str) -> None:
        with self.db.tx() as t:
            t.execute(
                "UPDATE recordings SET status = 'done', processed_ms = ?, error = NULL, attempts = 0, next_attempt_ms = NULL "
                "WHERE client_id = ? AND status = 'processing'", (now_ms(), client_id))
            rec = t.one("SELECT * FROM recordings WHERE client_id = ?", (client_id,))
            points = [r["text"] for r in t.all("SELECT text FROM points WHERE client_id = ? ORDER BY idx", (client_id,))]
        if rec is None or rec["slack_posted_ms"] or not self.settings.slack_webhook_url:
            return
        try:
            posted = await slack.post_summary(self.settings.slack_webhook_url, mode=rec["mode"], status=rec["status"],
                                              title=rec["title"], points=points, transport=self._slack_transport)
        except Exception as e:
            log.warning("Slack did not take the post (%s)", type(e).__name__)
            return
        if posted:
            with self.db.tx() as t:
                t.execute("UPDATE recordings SET slack_posted_ms = ? WHERE client_id = ?", (now_ms(), client_id))

    @staticmethod
    def _still(t, client_id: str, generation: int) -> None:
        row = t.one("SELECT generation FROM recordings WHERE client_id = ?", (client_id,))
        if row is None or row["generation"] != generation:
            raise Changed()
