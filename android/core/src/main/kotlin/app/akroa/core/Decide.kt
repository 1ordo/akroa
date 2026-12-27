// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.core

/**
 * The owner's answer for a recording the server did not process: it is work,
 * it is Private, transcribe it for me only, or delete it.
 *
 * The answer goes to the server at once and is not queued. It is a reply to a
 * question on the screen, so if the server cannot be reached the person is told
 * and the question stays.
 */
object Decide {
    sealed interface Outcome {
        /** The server took the answer. [meta] is null when the recording is gone. */
        data class Done(val meta: RecordingMeta?) : Outcome
        data class Refused(val message: String) : Outcome
        data object Unreachable : Outcome
    }

    fun apply(store: RecordingStore, api: AkroaApi, id: String, decision: Decision): Outcome =
        when (val r = api.decide(id, decision)) {
            is ApiResult.Ok -> {
                if (decision == Decision.DELETE) {
                    store.delete(id)
                    Outcome.Done(null)
                } else {
                    val mode = if (decision == Decision.WORK) Mode.WORK else Mode.PRIVATE
                    Outcome.Done(
                        store.update(id) {
                            val status = r.value.status.ifBlank { it.serverStatus }
                            it.copy(
                                mode = mode,
                                serverMode = mode,
                                serverStatus = status,
                                serverReason = r.value.reasonFor(status),
                                title = r.value.title ?: it.title,
                                error = null,
                            )
                        },
                    )
                }
            }
            is ApiResult.Unreachable -> Outcome.Unreachable
            is ApiResult.Refused -> when {
                // Deleted on the web page in the meantime. A confirmed recording has no
                // sound here, so only its card goes.
                (r.http == 404 || r.deleted) && store.load(id)?.audioPresent == false -> {
                    store.delete(id)
                    Outcome.Done(null)
                }
                else -> Outcome.Refused(r.message)
            }
        }
}
