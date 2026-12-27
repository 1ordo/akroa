// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.core

import java.time.Duration
import java.time.OffsetDateTime

/**
 * "Forget the last ten minutes."
 *
 * On the phone the sound is cut out at once. For anything the server already
 * knows about, requests are queued: delete the recordings that are being cut,
 * and forget that stretch of time.
 *
 * A recording that is cut after the server has heard of it gets a new
 * client_id. The server's copy of the old one is deleted and the shortened
 * remainder is sent as a new recording, so the server never has to reconcile
 * a description with sound that no longer matches it.
 *
 * The caller closes the recording in progress first; this only ever sees
 * finished recordings.
 */
object Forget {
    val WINDOW: Duration = Duration.ofMinutes(10)

    data class Result(
        val from: OffsetDateTime,
        val to: OffsetDateTime,
        val removedMs: Long,
        val deleted: Set<String>,
        /** Old client_id to new client_id, for recordings that were shortened and reissued. */
        val reissued: Map<String, String>,
        val serverAsked: Boolean,
    ) {
        /** The recording to link the next one to, given the one it would have been linked to. */
        fun survivor(id: String?): String? = when (id) {
            null -> null
            in deleted -> null
            else -> reissued[id] ?: id
        }
    }

    fun apply(
        store: RecordingStore,
        ops: ServerOps,
        now: OffsetDateTime = store.now(),
        window: Duration = WINDOW,
    ): Result {
        val from = now.minus(window)
        var removedMs = 0L
        var serverTouched = false
        val deleted = HashSet<String>()
        val reissued = HashMap<String, String>()

        for (meta in store.list()) {
            if (meta.state == LocalState.RECORDING) continue
            val started = meta.started
            val ended = meta.ended
            if (!ended.isAfter(from) || started.isAfter(now)) continue

            if (meta.onServer) serverTouched = true
            val whole = !started.isBefore(from)

            if (!meta.audioPresent) {
                // Already confirmed and gone from the phone. The server's forget covers the sound.
                if (whole) {
                    store.delete(meta.clientId)
                    deleted += meta.clientId
                } else {
                    // The title was made from sound that is now being forgotten.
                    // Drop it, and ask the server again once it has worked on the rest.
                    store.update(meta.clientId) { it.copy(title = null, serverStatus = "queued") }
                }
                continue
            }

            if (whole) {
                if (meta.onServer) ops.add(ServerOp(type = ServerOp.Type.DELETE, clientId = meta.clientId))
                store.delete(meta.clientId)
                deleted += meta.clientId
                removedMs += meta.track.durationMs
                continue
            }

            val keepMs = Duration.between(started, from).toMillis() - meta.track.offsetMs
            var id = meta.clientId
            if (meta.onServer) {
                ops.add(ServerOp(type = ServerOp.Type.DELETE, clientId = id))
                id = store.reissue(id)?.clientId ?: continue
                reissued[meta.clientId] = id
            }
            val kept = store.finalize(id, EndReason.FORGET, keepMs = keepMs)
            if (kept == null) {
                deleted += meta.clientId
                reissued.remove(meta.clientId)
                removedMs += meta.track.durationMs
            } else {
                removedMs += meta.track.durationMs - kept.track.durationMs
            }
        }

        if (serverTouched) {
            ops.add(ServerOp(type = ServerOp.Type.FORGET, from = Rfc3339.format(from), to = Rfc3339.format(now)))
        }
        return Result(from, now, removedMs, deleted, reissued, serverTouched)
    }
}
