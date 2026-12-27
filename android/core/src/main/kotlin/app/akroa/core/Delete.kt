// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.core

/** Deleting one recording from the list, on the phone and on the server. */
object Delete {
    /**
     * Removes the recording from the phone. If the server ever accepted it, a
     * delete request is queued for the server too. A recording that continued
     * this one is linked to the one before instead, so the chain has no hole.
     *
     * Returns false for a recording that is being written right now.
     */
    fun apply(store: RecordingStore, ops: ServerOps, id: String): Boolean {
        val meta = store.load(id) ?: return false
        if (meta.state == LocalState.RECORDING) return false
        for (next in store.list()) {
            if (next.previousClientId == id && !next.onServer) {
                store.update(next.clientId) { it.copy(previousClientId = meta.previousClientId) }
            }
        }
        if (meta.onServer) ops.add(ServerOp(type = ServerOp.Type.DELETE, clientId = id))
        store.delete(id)
        return true
    }
}
