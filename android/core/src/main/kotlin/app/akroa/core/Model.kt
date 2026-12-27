// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.core

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.time.OffsetDateTime
import java.time.format.DateTimeFormatter

@Serializable
enum class Mode {
    @SerialName("work") WORK,
    @SerialName("private") PRIVATE;

    val wire: String get() = name.lowercase()
}

/** Where a recording is on its way from the microphone to the server. */
@Serializable
enum class LocalState {
    /** Being written right now, or left that way by a crash. */
    @SerialName("recording") RECORDING,
    /** Complete on the phone, not yet known to the server. */
    @SerialName("finalized") FINALIZED,
    /** The server has the description; the sound may still be on its way. */
    @SerialName("registered") REGISTERED,
    /** The server answered "confirmed": true. Only now is the local sound removed. */
    @SerialName("confirmed") CONFIRMED,
    /** The server refused it in a way that retrying will not fix. */
    @SerialName("failed") FAILED,
}

@Serializable
enum class EndReason {
    @SerialName("user") USER,
    @SerialName("call") CALL,
    @SerialName("mic_taken") MIC_TAKEN,
    @SerialName("mic_silent") MIC_SILENT,
    @SerialName("silence") SILENCE,
    @SerialName("forget") FORGET,
    @SerialName("crash") CRASH,
    @SerialName("error") ERROR,
}

/** Why a finished recording is kept on the phone and not sent. */
@Serializable
enum class HeldWhy {
    /** It is Private, and Private recordings stay on this phone. */
    @SerialName("private") PRIVATE,
}

/**
 * The two rules applied when a recording ends. Both are off here, so the store
 * behaves as before unless the app passes its settings.
 */
data class KeepRules(
    /** A recording that ends its session shorter than this is removed. 0 keeps all. */
    val minimumMs: Long = 0,
    /** A Private recording is held on the phone the moment it is finished. */
    val holdPrivate: Boolean = false,
)

/** The states the server reports for a recording it has confirmed. */
object ServerStatus {
    /** Not processed: the server asks what it is. [RecordingMeta.serverReason] says why. */
    const val WAITING = "waiting"
    /** Private, kept as sound, not processed. */
    const val UNPROCESSED = "unprocessed"

    private val FINAL = setOf("done", "failed")
    private val ASKS = setOf(WAITING, UNPROCESSED)

    /** Nothing more will come, whoever asks. */
    fun final(status: String?): Boolean = status in FINAL
    /** The server will not change it by itself: only the owner's answer does. */
    fun asks(status: String?): Boolean = status in ASKS
    /** Asking again without a reason is pointless. A status the app does not know is not at rest. */
    fun rests(status: String?): Boolean = final(status) || asks(status)
}

@Serializable
data class TrackMeta(
    val name: String = "mic",
    val format: String = "aac",
    @SerialName("sample_rate") val sampleRate: Int,
    val channels: Int = 1,
    @SerialName("duration_ms") val durationMs: Long = 0,
    @SerialName("offset_ms") val offsetMs: Long = 0,
    val bytes: Long = 0,
    val sha256: String = "",
)

@Serializable
data class ErrorInfo(val code: String, val message: String, val http: Int = 0)

/** The small JSON file kept beside each recording. */
@Serializable
data class RecordingMeta(
    val schema: Int = 1,
    @SerialName("client_id") val clientId: String,
    @SerialName("started_at") val startedAt: String,
    @SerialName("ended_at") val endedAt: String? = null,
    val mode: Mode = Mode.PRIVATE,
    val source: String = "room",
    @SerialName("previous_client_id") val previousClientId: String? = null,
    val track: TrackMeta,
    val state: LocalState = LocalState.RECORDING,
    @SerialName("ended_reason") val endedReason: EndReason? = null,
    /** True when the recording was found unfinished at launch and kept. */
    val recovered: Boolean = false,
    /** False once the server confirmed it and the local sound was removed. */
    @SerialName("audio_present") val audioPresent: Boolean = true,
    /** True from the moment the server first accepted the description. */
    @SerialName("on_server") val onServer: Boolean = false,
    /** The mode the server was last told. Differs from [mode] while a change waits to be sent. */
    @SerialName("server_mode") val serverMode: Mode? = null,
    @SerialName("server_status") val serverStatus: String? = null,
    /** Why the server waits for an answer: "personal" or "unsure". Null otherwise. */
    @SerialName("server_reason") val serverReason: String? = null,
    /** True while the recording is kept here on purpose. The upload pass leaves it alone. */
    val held: Boolean = false,
    @SerialName("held_why") val heldWhy: HeldWhy? = null,
    val title: String? = null,
    val error: ErrorInfo? = null,
    val attempts: Int = 0,
    /** How often the server said the bytes did not match. Counted apart from other retries. */
    @SerialName("hash_retries") val hashRetries: Int = 0,
) {
    val started: OffsetDateTime get() = Rfc3339.parse(startedAt)
    val ended: OffsetDateTime get() = endedAt?.let(Rfc3339::parse) ?: started.plusNanos(track.durationMs * 1_000_000)
    val modeChangePending: Boolean get() = onServer && serverMode != mode
    /** Finished, and on its way to the server as soon as the network allows. */
    val waitsToBeSent: Boolean get() = !held && (state == LocalState.FINALIZED || state == LocalState.REGISTERED)
}

object Rfc3339 {
    private val FORMAT = DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss.SSSxxx")
    fun format(t: OffsetDateTime): String = t.format(FORMAT)
    fun parse(s: String): OffsetDateTime = OffsetDateTime.parse(s)
}

internal val CoreJson = Json {
    ignoreUnknownKeys = true
    encodeDefaults = true
    prettyPrint = true
}
