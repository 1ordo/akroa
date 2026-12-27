// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.core

import java.io.File
import java.time.Instant

/**
 * Run once when the app process starts, before anything records. Whatever a
 * kill or an empty battery left unfinished is closed at its last whole frame
 * and kept.
 */
object Recovery {
    /**
     * [holdPrivate] is the person's "Private stays on this phone" setting. What a
     * crash left behind is never dropped for being short: it was not ended by anyone.
     */
    fun run(store: RecordingStore, holdPrivate: Boolean = false): List<RecordingMeta> {
        val kept = ArrayList<RecordingMeta>()
        val files = store.dir.listFiles() ?: return kept

        files.filter { it.name.endsWith(".tmp") }.forEach(File::delete)

        // Sound whose description never reached the disk. It should not happen,
        // because the description is written first, but sound is not thrown away
        // on a technicality.
        files.filter { it.name.endsWith(".aac") }.forEach { audio ->
            val id = audio.name.removeSuffix(".aac")
            val known = store.load(id)
            if (known != null) {
                // Confirmed by the server, then killed before the sound was removed.
                if (!known.audioPresent) audio.delete()
                return@forEach
            }
            val scan = Adts.scan(audio)
            if (scan.frames == 0) {
                audio.delete()
                return@forEach
            }
            val started = Instant.ofEpochMilli(audio.lastModified() - scan.durationMs)
                .atZone(store.now().offset).toOffsetDateTime()
            store.create(Mode.PRIVATE, null, scan.sampleRate, started, id)
        }

        for (meta in store.list()) {
            if (meta.state != LocalState.RECORDING) continue
            val closed = store.close(meta.clientId, EndReason.CRASH, KeepRules(holdPrivate = holdPrivate), recovered = true)
            (closed as? RecordingStore.Closed.Kept)?.let { kept += it.meta }
        }
        return kept
    }
}
