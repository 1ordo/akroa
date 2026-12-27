// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.core

/**
 * Everything the phone owes the server, done in one pass and safe to repeat:
 *
 *  1. forget and delete requests, because privacy comes before convenience;
 *  2. uploads, oldest first, so a recording's predecessor is known before it;
 *  3. mode changes made after a recording was sent;
 *  4. a status refresh for what the server is still working on.
 *
 * A held recording is not part of any of this: it stays on the phone until the
 * person sends it or deletes it.
 *
 * The local sound is deleted in two cases only: after the server answers
 * "confirmed": true, and after it answers 410 "deleted". A 404 alone never
 * deletes sound, because a wrong server address answers 404 too.
 *
 * A refused token (401, 403) stops the pass and changes nothing: it is not the
 * fault of any recording.
 */
class Sync(
    private val store: RecordingStore,
    private val ops: ServerOps,
    private val api: AkroaApi,
) {
    sealed interface Outcome {
        data object Confirmed : Outcome
        data object Skipped : Outcome
        /** The server holds nothing for it any more, and now neither does the phone. */
        data object Gone : Outcome
        /** The token was refused. Nothing about the recording changed. */
        data class Blocked(val error: ErrorInfo) : Outcome
        data class Retry(val why: String, val unreachable: Boolean = false) : Outcome
        data class Failed(val error: ErrorInfo) : Outcome
    }

    data class Report(
        val confirmed: Int = 0,
        val opsDone: Int = 0,
        val retry: Boolean = false,
        val unreachable: Boolean = false,
        val failures: List<ErrorInfo> = emptyList(),
        /** Recordings removed from the phone because the server said they are gone. */
        val dropped: Int = 0,
        /** Set when the token was refused and the pass stopped. */
        val blocked: ErrorInfo? = null,
    )

    /**
     * [recheck] also asks about recordings the server is waiting on the owner
     * for. They do not change by themselves, but the answer may have been given
     * on the web page.
     */
    fun run(recheck: Boolean = false): Report {
        var confirmed = 0
        var opsDone = 0
        var retry = false
        var dropped = 0
        val failures = ArrayList<ErrorInfo>()

        fun offline() = Report(confirmed, opsDone, retry = true, unreachable = true, failures = failures, dropped = dropped)
        fun blocked(r: ApiResult.Refused): Report {
            val info = ErrorInfo(r.code, "The server refused the token. Check the address and the token in Settings.", r.http)
            return Report(confirmed, opsDone, retry, unreachable = false, failures = failures + info, dropped = dropped, blocked = info)
        }

        for (op in ops.pending()) {
            val result: ApiResult<*> = when (op.type) {
                ServerOp.Type.DELETE -> api.delete(op.clientId.orEmpty())
                ServerOp.Type.FORGET -> api.forget(op.from.orEmpty(), op.to.orEmpty())
            }
            when (result) {
                is ApiResult.Ok -> { ops.remove(op.id); opsDone++ }
                is ApiResult.Unreachable -> return offline()
                is ApiResult.Refused -> when {
                    result.auth -> return blocked(result)
                    // Deleting what is already gone is the result that was wanted.
                    op.type == ServerOp.Type.DELETE && result.http == 404 -> { ops.remove(op.id); opsDone++ }
                    result.retryable -> retry = true
                    else -> { ops.markFailed(op.id, result.info); failures += result.info }
                }
            }
        }

        for (meta in store.list().asReversed()) {
            if (!meta.waitsToBeSent) continue
            when (val o = upload(meta.clientId)) {
                Outcome.Confirmed -> confirmed++
                Outcome.Skipped -> Unit
                Outcome.Gone -> dropped++
                is Outcome.Blocked -> return blocked(ApiResult.Refused(o.error.http, o.error.code, o.error.message))
                is Outcome.Retry -> if (o.unreachable) return offline() else retry = true
                is Outcome.Failed -> failures += o.error
            }
        }

        for (meta in store.list()) {
            if (!meta.modeChangePending || meta.state == LocalState.FAILED) continue
            when (val r = api.patchMode(meta.clientId, meta.mode)) {
                is ApiResult.Ok -> store.update(meta.clientId) {
                    val status = r.value.status.ifBlank { it.serverStatus }
                    it.copy(serverMode = meta.mode, serverStatus = status, serverReason = r.value.reasonFor(status), title = r.value.title ?: it.title)
                }
                is ApiResult.Unreachable -> return offline()
                is ApiResult.Refused -> when {
                    r.auth -> return blocked(r)
                    // Deleted on the server. A confirmed recording has no sound here, so only
                    // its card goes. One that is still uploading is settled by its next register.
                    r.http == 404 -> if (meta.state == LocalState.CONFIRMED) { store.delete(meta.clientId); dropped++ } else retry = true
                    r.retryable -> retry = true
                    else -> failures += r.info
                }
            }
        }

        for (meta in store.list()) {
            if (meta.state != LocalState.CONFIRMED || ServerStatus.final(meta.serverStatus)) continue
            if (ServerStatus.asks(meta.serverStatus) && !recheck) continue
            when (val r = api.status(meta.clientId)) {
                is ApiResult.Ok -> store.update(meta.clientId) { it.heard(r.value) }
                is ApiResult.Unreachable -> return offline()
                is ApiResult.Refused -> when {
                    r.auth -> return blocked(r)
                    // Deleted on the web page. The sound left the phone long ago: drop the card.
                    r.http == 404 -> { store.delete(meta.clientId); dropped++ }
                    else -> Unit // a status we could not read is not worth a retry
                }
            }
        }

        return Report(confirmed, opsDone, retry, unreachable = false, failures = failures, dropped = dropped)
    }

    /** Register, send what is missing, ask for confirmation. Every step may be repeated. */
    fun upload(id: String): Outcome {
        val meta = store.load(id) ?: return Outcome.Skipped
        if (!meta.waitsToBeSent) return Outcome.Skipped
        val audio = store.audioFile(id)
        if (!meta.audioPresent || !audio.exists()) {
            return fail(id, ErrorInfo("local_missing", "The sound for this recording is no longer on the phone"))
        }

        var missing = when (val r = api.register(meta.toRegisterRequest())) {
            is ApiResult.Ok -> {
                store.update(id) {
                    it.copy(
                        state = LocalState.REGISTERED,
                        onServer = true,
                        // 201 means the server took the mode we just sent. On 200 it kept whatever it had.
                        serverMode = if (r.http == 201) it.mode else it.serverMode,
                        serverStatus = r.value.status.ifBlank { it.serverStatus },
                        error = null,
                    )
                }
                r.value.missingTracks
            }
            is ApiResult.Refused -> return settle(id, r)
            is ApiResult.Unreachable -> return Outcome.Retry(r.cause, unreachable = true)
        }

        repeat(2) {
            for (name in missing) {
                if (name != meta.track.name) {
                    return fail(id, ErrorInfo("unknown_track", "The server asked for a track this phone does not record: $name"))
                }
                when (val r = api.putTrack(id, name, audio, meta.track.sha256)) {
                    is ApiResult.Ok -> Unit
                    is ApiResult.Unreachable -> return Outcome.Retry(r.cause, unreachable = true)
                    is ApiResult.Refused -> return when (r.http) {
                        422 -> hashMismatch(id, meta, r)
                        404 -> registerAgain(id, r)
                        else -> settle(id, r)
                    }
                }
            }
            when (val r = api.complete(id)) {
                is ApiResult.Ok -> {
                    if (r.value.confirmed && r.value.gone) {
                        // All of it fell inside a stretch that was forgotten. The server kept
                        // nothing and there is no page to open, so nothing stays here either.
                        store.delete(id)
                        return Outcome.Gone
                    }
                    if (r.value.confirmed) {
                        // Description first, then the sound: a kill between the two leaves a stray
                        // file that the next launch removes, never a recording that lost its sound
                        // while still claiming to have it.
                        store.update(id) {
                            it.copy(
                                state = LocalState.CONFIRMED,
                                audioPresent = false,
                                serverStatus = r.value.status ?: it.serverStatus,
                                error = null,
                                attempts = 0,
                                hashRetries = 0,
                            )
                        }
                        store.deleteAudio(id)
                        return Outcome.Confirmed
                    }
                    missing = r.value.missingTracks
                }
                is ApiResult.Refused -> return if (r.http == 404) registerAgain(id, r) else settle(id, r)
                is ApiResult.Unreachable -> return Outcome.Retry(r.cause, unreachable = true)
            }
        }
        return Outcome.Retry("The server still reports missing tracks")
    }

    private fun settle(id: String, r: ApiResult.Refused): Outcome {
        if (r.auth) return Outcome.Blocked(r.info)
        if (r.deleted) {
            // Deleted on the server, and the id stays dead. The copy here goes too.
            // This is the only refusal that removes sound from the phone.
            store.delete(id)
            return Outcome.Gone
        }
        if (!r.retryable) return fail(id, r.info)
        store.update(id) { it.copy(attempts = it.attempts + 1) }
        return Outcome.Retry(r.message)
    }

    /**
     * 404 on a track or on complete, from a server that accepted the recording a
     * moment ago: it was deleted in between. Start again from register on the
     * next pass. A deleted id then answers 410, and only that removes the sound.
     */
    private fun registerAgain(id: String, r: ApiResult.Refused): Outcome {
        store.update(id) { it.copy(attempts = it.attempts + 1) }
        return Outcome.Retry(r.message)
    }

    /**
     * 422: the bytes that arrived do not match their hash. Usually damage on the
     * way, so try again a few times. If the file on the phone itself no longer
     * matches what was announced, stop and say so.
     */
    private fun hashMismatch(id: String, meta: RecordingMeta, r: ApiResult.Refused): Outcome {
        val local = RecordingStore.sha256(store.audioFile(id))
        if (local != meta.track.sha256) {
            return fail(id, ErrorInfo("local_changed", "The file on the phone changed after it was announced to the server", 422))
        }
        val tries = store.update(id) { it.copy(hashRetries = it.hashRetries + 1) }?.hashRetries ?: 0
        return if (tries >= MAX_HASH_RETRIES) fail(id, r.info) else Outcome.Retry(r.message)
    }

    private fun fail(id: String, error: ErrorInfo): Outcome {
        store.update(id) { it.copy(state = LocalState.FAILED, error = error) }
        return Outcome.Failed(error)
    }

    companion object {
        const val MAX_HASH_RETRIES = 3

        /** Puts a refused recording back in line after the person asked to try again. */
        fun requeue(store: RecordingStore, id: String) {
            store.update(id) {
                if (it.state != LocalState.FAILED) it
                else it.copy(state = if (it.onServer) LocalState.REGISTERED else LocalState.FINALIZED, error = null, attempts = 0, hashRetries = 0)
            }
        }
    }
}

/** The reason travels with "waiting" only. Any other status has none. */
internal fun RemoteRecording.reasonFor(status: String?): String? = reason.takeIf { status == ServerStatus.WAITING }

/**
 * Takes over what the server says about a recording it holds. The mode follows
 * the server too, unless a change made on this phone is still waiting to be
 * sent: an answer given on the web page must show here.
 */
internal fun RecordingMeta.heard(remote: RemoteRecording): RecordingMeta {
    val status = remote.status.ifBlank { serverStatus }
    val theirs = remote.mode.takeIf { !modeChangePending }
    return copy(
        serverStatus = status,
        serverReason = remote.reasonFor(status),
        title = remote.title ?: title,
        error = remote.errorText?.let { e -> ErrorInfo("server", e) },
        mode = theirs ?: mode,
        serverMode = theirs ?: serverMode,
    )
}
