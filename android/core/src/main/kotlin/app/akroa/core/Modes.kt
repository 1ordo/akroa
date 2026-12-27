// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.core

/**
 * Work or Private.
 *
 * Every recording made on the phone starts as Private. The choice can be
 * changed before pressing the button, and that choice lasts for one session
 * only: when the session ends, the next one is Private again.
 */
class ModeChoice {
    var next: Mode = Mode.PRIVATE
        private set

    fun choose(mode: Mode) {
        next = mode
    }

    fun sessionEnded() {
        next = Mode.PRIVATE
    }
}

object Modes {
    /**
     * Changes a recording's mode, at any time. If the server already has the
     * recording, the difference between [RecordingMeta.mode] and
     * [RecordingMeta.serverMode] is what tells the next sync to send it.
     *
     * With [holdPrivate], a finished recording the server has never heard of is
     * held when it turns Private, so it is not sent. Turned back to Work it is
     * released, but only if being Private was the reason it was held.
     */
    fun change(store: RecordingStore, id: String, mode: Mode, holdPrivate: Boolean = false): RecordingMeta? =
        store.update(id) {
            val notSent = it.state == LocalState.FINALIZED && !it.onServer
            when {
                it.mode == mode -> it
                mode == Mode.PRIVATE && holdPrivate && notSent && !it.held ->
                    it.copy(mode = mode, held = true, heldWhy = HeldWhy.PRIVATE)
                mode == Mode.WORK && it.heldWhy == HeldWhy.PRIVATE -> it.copy(mode = mode, held = false, heldWhy = null)
                else -> it.copy(mode = mode)
            }
        }
}

/** A recording kept on the phone on purpose. */
object Hold {
    /** Lets a held recording go to the server on the next pass, whatever held it. */
    fun release(store: RecordingStore, id: String): RecordingMeta? =
        store.update(id) { if (it.held || it.heldWhy != null) it.copy(held = false, heldWhy = null) else it }
}
