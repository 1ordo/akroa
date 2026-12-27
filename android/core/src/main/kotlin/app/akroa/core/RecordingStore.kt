// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.core

import java.io.File
import java.io.FileOutputStream
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.MessageDigest
import java.time.Clock
import java.time.OffsetDateTime
import java.util.UUID

/**
 * One folder, two files per recording: `<client_id>.aac` and `<client_id>.json`.
 * The JSON is always replaced whole (write aside, sync, rename), so a crash can
 * leave an old description or a new one, never half of one.
 */
class RecordingStore(val dir: File, private val clock: Clock = Clock.systemDefaultZone()) {
    private val lock = Any()

    init {
        dir.mkdirs()
    }

    fun now(): OffsetDateTime = OffsetDateTime.now(clock)
    fun audioFile(id: String) = File(dir, "$id.aac")
    fun metaFile(id: String) = File(dir, "$id.json")

    /** Writes the description first, so sound never exists without one. */
    fun create(
        mode: Mode,
        previousClientId: String?,
        sampleRate: Int,
        startedAt: OffsetDateTime = now(),
        clientId: String = UUID.randomUUID().toString(),
    ): RecordingMeta = synchronized(lock) {
        val meta = RecordingMeta(
            clientId = clientId,
            startedAt = Rfc3339.format(startedAt),
            mode = mode,
            previousClientId = previousClientId,
            track = TrackMeta(sampleRate = sampleRate),
        )
        write(meta)
        audioFile(clientId).createNewFile()
        meta
    }

    fun load(id: String): RecordingMeta? = synchronized(lock) { read(metaFile(id)) }

    fun save(meta: RecordingMeta): RecordingMeta = synchronized(lock) {
        write(meta)
        meta
    }

    /** Reads, changes and writes under one lock. Returns null when the recording is gone. */
    fun update(id: String, change: (RecordingMeta) -> RecordingMeta): RecordingMeta? = synchronized(lock) {
        val current = read(metaFile(id)) ?: return null
        val next = change(current)
        if (next != current) write(next)
        next
    }

    /** Newest first. */
    fun list(): List<RecordingMeta> = synchronized(lock) {
        (dir.listFiles { f -> f.name.endsWith(".json") && f.name != ServerOps.FILE_NAME } ?: emptyArray())
            .mapNotNull(::read)
            .sortedByDescending { it.startedAt }
    }

    /** What became of a recording when it was closed. */
    sealed interface Closed {
        data class Kept(val meta: RecordingMeta) : Closed
        /** Shorter than the shortest length the person set: removed. */
        data class TooShort(val durationMs: Long) : Closed
        /** Less than [MIN_KEEP_MS] of sound, or nothing to close: removed. */
        data object Empty : Closed
    }

    /**
     * Closes a recording: drops a torn last frame, optionally keeps only the
     * first [keepMs], and records length, size and hash. A recording with less
     * than [MIN_KEEP_MS] of sound left is removed and null is returned.
     */
    fun finalize(
        id: String,
        reason: EndReason,
        recovered: Boolean = false,
        keepMs: Long? = null,
    ): RecordingMeta? = (close(id, reason, KeepRules(), recovered, keepMs) as? Closed.Kept)?.meta

    /**
     * [finalize], with the two rules of [KeepRules] applied in the same step.
     *
     * Only a recording that ends its session is measured against the shortest
     * length: a part closed by a quiet room, by Forget or found after a crash is
     * kept, and so is a part that continues an earlier one. A short end to a
     * long meeting is still part of the meeting.
     *
     * A Private recording is marked held in the same write that marks it
     * finished, so the upload pass never sees it finished and free to go.
     */
    fun close(
        id: String,
        reason: EndReason,
        rules: KeepRules,
        recovered: Boolean = false,
        keepMs: Long? = null,
    ): Closed = synchronized(lock) {
        val meta = read(metaFile(id)) ?: return Closed.Empty
        val audio = audioFile(id)
        val maxFrames = keepMs?.let { Adts.framesForMs(it, meta.track.sampleRate) } ?: Int.MAX_VALUE
        val scan = Adts.trim(audio, maxFrames)
        if (scan.durationMs < MIN_KEEP_MS) {
            deleteLocked(id)
            return Closed.Empty
        }
        val endsSession = reason != EndReason.SILENCE && reason != EndReason.FORGET && reason != EndReason.CRASH
        if (rules.minimumMs > 0 && endsSession && meta.previousClientId == null && scan.durationMs < rules.minimumMs) {
            deleteLocked(id)
            return Closed.TooShort(scan.durationMs)
        }
        val hold = rules.holdPrivate && meta.mode == Mode.PRIVATE && !meta.onServer
        val track = meta.track.copy(
            sampleRate = scan.sampleRate,
            channels = scan.channels,
            durationMs = scan.durationMs,
            bytes = scan.validBytes,
            sha256 = sha256(audio),
        )
        val ended = meta.started.plusNanos((track.offsetMs + track.durationMs) * 1_000_000)
        val next = meta.copy(
            endedAt = Rfc3339.format(ended),
            track = track,
            state = LocalState.FINALIZED,
            endedReason = reason,
            recovered = recovered || meta.recovered,
            held = meta.held || hold,
            heldWhy = if (hold && !meta.held) HeldWhy.PRIVATE else meta.heldWhy,
        )
        write(next)
        Closed.Kept(next)
    }

    /** Removes the sound and keeps the description, once the server has confirmed. */
    fun deleteAudio(id: String) = synchronized(lock) {
        audioFile(id).delete()
        Unit
    }

    fun delete(id: String) = synchronized(lock) { deleteLocked(id) }

    /** Gives a recording a fresh identity, for when the server must forget the old one. */
    fun reissue(id: String): RecordingMeta? = synchronized(lock) {
        val meta = read(metaFile(id)) ?: return null
        val newId = UUID.randomUUID().toString()
        if (audioFile(id).exists()) {
            Files.move(audioFile(id).toPath(), audioFile(newId).toPath(), StandardCopyOption.ATOMIC_MOVE)
        }
        val next = meta.copy(
            clientId = newId,
            state = LocalState.FINALIZED,
            onServer = false,
            serverMode = null,
            serverStatus = null,
            title = null,
            error = null,
            attempts = 0,
        )
        write(next)
        metaFile(id).delete()
        next
    }

    private fun deleteLocked(id: String) {
        audioFile(id).delete()
        metaFile(id).delete()
    }

    private fun read(file: File): RecordingMeta? = try {
        if (file.exists()) CoreJson.decodeFromString(RecordingMeta.serializer(), file.readText()) else null
    } catch (_: Exception) {
        null
    }

    private fun write(meta: RecordingMeta) =
        atomicWrite(metaFile(meta.clientId), CoreJson.encodeToString(RecordingMeta.serializer(), meta))

    companion object {
        /** Anything shorter is a slip of the finger, not a talk. */
        const val MIN_KEEP_MS = 1000L

        fun atomicWrite(target: File, text: String) {
            val tmp = File(target.parentFile, target.name + ".tmp")
            FileOutputStream(tmp).use {
                it.write(text.toByteArray())
                it.fd.sync()
            }
            Files.move(tmp.toPath(), target.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
        }

        fun sha256(file: File): String {
            val md = MessageDigest.getInstance("SHA-256")
            val buf = ByteArray(64 * 1024)
            file.inputStream().use { input ->
                while (true) {
                    val n = input.read(buf)
                    if (n < 0) break
                    md.update(buf, 0, n)
                }
            }
            return md.digest().joinToString("") { "%02x".format(it) }
        }
    }
}
