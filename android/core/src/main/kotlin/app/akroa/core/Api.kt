// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.core

import kotlinx.serialization.KSerializer
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.put
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.RequestBody.Companion.asRequestBody
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.File
import java.io.IOException
import java.util.concurrent.TimeUnit

/** Server API, version 1. One function per route, nothing clever. */
sealed interface ApiResult<out T> {
    data class Ok<T>(val value: T, val http: Int) : ApiResult<T>

    /** The server answered with an error. */
    data class Refused(val http: Int, val code: String, val message: String) : ApiResult<Nothing> {
        /** The contract: retry on 408, 429 and 5xx. Show every other 4xx. */
        val retryable: Boolean get() = http == 408 || http == 429 || http >= 500
        /** The token was refused. That says nothing about any one recording. */
        val auth: Boolean get() = http == 401 || http == 403
        /** The server's exact word that this id was deleted and stays dead. */
        val deleted: Boolean get() = http == 410 && code == "deleted"
        val info: ErrorInfo get() = ErrorInfo(code, message, http)
    }

    /** No answer at all: offline, DNS, TLS, timeout. Always worth another try. */
    data class Unreachable(val cause: String) : ApiResult<Nothing>
}

@Serializable data class Health(val status: String = "", val api: Int = 0)

@Serializable data class AppRef(@SerialName("bundle_id") val bundleId: String, val name: String)

@Serializable
data class TrackDto(
    val name: String,
    val format: String,
    @SerialName("sample_rate") val sampleRate: Int,
    val channels: Int,
    @SerialName("duration_ms") val durationMs: Long,
    @SerialName("offset_ms") val offsetMs: Long,
    val bytes: Long,
    val sha256: String,
)

@Serializable
data class RegisterRequest(
    @SerialName("client_id") val clientId: String,
    @SerialName("started_at") val startedAt: String,
    @SerialName("ended_at") val endedAt: String,
    val mode: Mode,
    val source: String,
    val apps: List<AppRef>,
    @SerialName("previous_client_id") val previousClientId: String?,
    val tracks: List<TrackDto>,
)

@Serializable
data class Registered(
    @SerialName("client_id") val clientId: String = "",
    val status: String = "",
    @SerialName("missing_tracks") val missingTracks: List<String> = emptyList(),
)

@Serializable data class TrackAck(val name: String = "", val bytes: Long = 0, val sha256: String = "")

@Serializable
data class Completed(
    val confirmed: Boolean = false,
    val status: String? = null,
    @SerialName("missing_tracks") val missingTracks: List<String> = emptyList(),
    /** True when all of it fell inside a stretch forgotten before it arrived: the server kept nothing. */
    val gone: Boolean = false,
)

@Serializable
data class RemoteRecording(
    @SerialName("client_id") val clientId: String = "",
    val status: String = "",
    val mode: Mode? = null,
    val title: String? = null,
    val error: JsonElement? = null,
    /** "personal" or "unsure" while [status] is "waiting". Null otherwise, and from older servers. */
    val reason: String? = null,
) {
    val errorText: String?
        get() = when (val e = error) {
            null -> null
            is JsonPrimitive -> e.content.takeIf { it.isNotBlank() && it != "null" }
            else -> e.toString()
        }
}

/** The owner's answer for a recording the server did not process. */
enum class Decision(val wire: String) {
    /** It is work: process it, and do not ask about it again. */
    WORK("work"),
    /** It is Private: keep it, unprocessed. */
    PRIVATE("private"),
    /** Private, but transcribe it for the owner's eyes only. */
    TRANSCRIBE("transcribe"),
    /** Remove it from the server. */
    DELETE("delete"),
}

/** One thing the owner says about a voice of a recording. */
sealed interface VoiceChange {
    /** A name on this recording only. Null takes it off. */
    data class Name(val name: String?) : VoiceChange
    /** This voice is that person, added to memory if new. [remember] keeps a sample of the voice. */
    data class Is(val name: String, val remember: Boolean) : VoiceChange
    data class Known(val personId: Long, val remember: Boolean) : VoiceChange
    data class Me(val remember: Boolean) : VoiceChange
    /** Yes or no to a guess. */
    data class Confirm(val yes: Boolean) : VoiceChange

    fun json(): String = kotlinx.serialization.json.buildJsonObject {
        when (val c = this@VoiceChange) {
            is Name -> put("name", c.name)
            is Is -> { put("name", c.name); put("remember", c.remember) }
            is Known -> { put("person_id", c.personId); put("remember", c.remember) }
            is Me -> { put("me", true); put("remember", c.remember) }
            is Confirm -> put("confirm", c.yes)
        }
    }.toString()
}

@Serializable data class DecisionBody(val decision: String)
@Serializable data class ModePatch(val mode: Mode)
@Serializable data class ForgetRequest(val from: String, val to: String)
@Serializable data class ForgetAck(@SerialName("recordings_changed") val recordingsChanged: Int = 0)
@Serializable private data class ErrorEnvelope(val error: ErrorBody? = null)
@Serializable private data class ErrorBody(val code: String = "", val message: String = "")

fun RecordingMeta.toRegisterRequest(): RegisterRequest = RegisterRequest(
    clientId = clientId,
    startedAt = startedAt,
    endedAt = endedAt ?: Rfc3339.format(ended),
    mode = mode,
    source = "room",
    apps = emptyList(),
    previousClientId = previousClientId,
    tracks = listOf(
        TrackDto(
            track.name, track.format, track.sampleRate, track.channels,
            track.durationMs, track.offsetMs, track.bytes, track.sha256,
        ),
    ),
)

class AkroaApi(
    baseUrl: String,
    private val token: String,
    private val http: OkHttpClient = defaultClient(),
) {
    private val base = baseUrl.trimEnd('/') + "/api/v1"
    private val json = Json { ignoreUnknownKeys = true; encodeDefaults = true; explicitNulls = true }

    fun health(): ApiResult<Health> = call(get("/health"), Health.serializer())

    fun register(body: RegisterRequest): ApiResult<Registered> =
        call(post("/recordings", json.encodeToString(RegisterRequest.serializer(), body)), Registered.serializer())

    fun putTrack(clientId: String, name: String, file: File, sha256: String): ApiResult<TrackAck> = call(
        request("/recordings/$clientId/tracks/$name")
            .header("X-Content-SHA256", sha256)
            .put(file.asRequestBody(BYTES))
            .build(),
        TrackAck.serializer(),
    )

    /** 409 is an answer, not a failure: it carries "confirmed": false and what is still missing. */
    fun complete(clientId: String): ApiResult<Completed> =
        call(post("/recordings/$clientId/complete", ""), Completed.serializer(), alsoOk = 409)

    fun status(clientId: String): ApiResult<RemoteRecording> =
        call(get("/recordings/$clientId"), RemoteRecording.serializer())

    fun patchMode(clientId: String, mode: Mode): ApiResult<RemoteRecording> = call(
        request("/recordings/$clientId")
            .patch(json.encodeToString(ModePatch.serializer(), ModePatch(mode)).toRequestBody(JSON))
            .build(),
        RemoteRecording.serializer(),
    )

    /** 200 with the recording as [status] gives it, or 204 with nothing for [Decision.DELETE]. */
    fun decide(clientId: String, decision: Decision): ApiResult<RemoteRecording> = call(
        post("/recordings/$clientId/decision", json.encodeToString(DecisionBody.serializer(), DecisionBody(decision.wire))),
        RemoteRecording.serializer(),
    )

    fun delete(clientId: String): ApiResult<Unit> = call(request("/recordings/$clientId").delete().build(), null)

    fun forget(from: String, to: String): ApiResult<ForgetAck> = call(
        post("/forget", json.encodeToString(ForgetRequest.serializer(), ForgetRequest(from, to))),
        ForgetAck.serializer(),
    )

    /** Every recording on the server, newest first, a page at a time. [before] is the page before's `next`. */
    fun recordings(before: String? = null, limit: Int = 50): ApiResult<RemotePage> {
        val url = (base + "/recordings").toHttpUrl().newBuilder().addQueryParameter("limit", limit.toString())
        if (before != null) url.addQueryParameter("before", before)
        return call(Request.Builder().url(url.build()).header("Authorization", "Bearer $token").get().build(), RemotePage.serializer())
    }

    /** The words go in the body, so they never end up in an address or a log. */
    fun search(q: String): ApiResult<Found> =
        call(post("/search", body { put("q", q) }), Found.serializer())

    fun result(clientId: String): ApiResult<Result> = call(get("/recordings/$clientId/result"), Result.serializer())

    fun people(): ApiResult<People> = call(get("/people"), People.serializer())

    fun companies(): ApiResult<Companies> = call(get("/companies"), Companies.serializer())

    /** All of a recording belongs to one company, or to none with null. */
    fun setCompany(clientId: String, companyId: Long?): ApiResult<Result> =
        call(put("/recordings/$clientId/company", body { put("company_id", companyId) }), Result.serializer())

    /** One change to one voice. See [VoiceChange] for what can be said. */
    fun setVoice(clientId: String, label: String, change: VoiceChange): ApiResult<Result> {
        val url = (base + "/recordings/$clientId/speakers").toHttpUrl().newBuilder().addPathSegment(label).build()
        return call(
            Request.Builder().url(url).header("Authorization", "Bearer $token").put(change.json().toRequestBody(JSON)).build(),
            Result.serializer(),
        )
    }

    /** Hides the lines from [fromLine] to [toLine]. The sound stays whole. */
    fun cut(clientId: String, fromLine: Int, toLine: Int): ApiResult<Result> =
        call(post("/recordings/$clientId/cuts", body { put("from_line", fromLine); put("to_line", toLine) }), Result.serializer())

    fun restoreCut(clientId: String, cutId: Long): ApiResult<Result> =
        call(request("/recordings/$clientId/cuts/$cutId").delete().build(), Result.serializer())

    /** Runs one part of the work again: "points", "speakers" or "transcript". [language] goes with "transcript". */
    fun again(clientId: String, what: String, language: String? = null): ApiResult<RemoteRecording> = call(
        post("/recordings/$clientId/again", body { put("what", what); if (language != null) put("language", language) }),
        RemoteRecording.serializer(),
    )

    private fun body(fill: kotlinx.serialization.json.JsonObjectBuilder.() -> Unit): String =
        kotlinx.serialization.json.buildJsonObject(fill).toString()

    private fun put(path: String, body: String) = request(path).put(body.toRequestBody(JSON)).build()

    private fun request(path: String) = Request.Builder().url(base + path).header("Authorization", "Bearer $token")
    private fun get(path: String) = request(path).get().build()
    private fun post(path: String, body: String): Request {
        val rb: RequestBody = if (body.isEmpty()) ByteArray(0).toRequestBody(null) else body.toRequestBody(JSON)
        return request(path).post(rb).build()
    }

    @Suppress("UNCHECKED_CAST")
    private fun <T> call(request: Request, serializer: KSerializer<T>?, alsoOk: Int = -1): ApiResult<T> = try {
        http.newCall(request).execute().use { response ->
            val code = response.code
            val text = response.body.string()
            if (response.isSuccessful || code == alsoOk) {
                val value = if (serializer == null || text.isBlank()) {
                    if (serializer == null) Unit as T else json.decodeFromString(serializer, "{}")
                } else {
                    json.decodeFromString(serializer, text)
                }
                ApiResult.Ok(value, code)
            } else {
                val err = runCatching { json.decodeFromString(ErrorEnvelope.serializer(), text).error }.getOrNull()
                ApiResult.Refused(code, err?.code?.ifBlank { null } ?: "http_$code", err?.message?.ifBlank { null } ?: "HTTP $code")
            }
        }
    } catch (e: IOException) {
        ApiResult.Unreachable(e.message ?: e.javaClass.simpleName)
    } catch (e: IllegalArgumentException) {
        // A body that is not the JSON the contract promises. Not something a retry fixes.
        ApiResult.Refused(0, "bad_response", e.message ?: "The server sent something unexpected")
    }

    companion object {
        private val JSON = "application/json".toMediaType()
        private val BYTES = "application/octet-stream".toMediaType()

        fun defaultClient(): OkHttpClient = OkHttpClient.Builder()
            .connectTimeout(15, TimeUnit.SECONDS)
            .readTimeout(60, TimeUnit.SECONDS)
            .writeTimeout(120, TimeUnit.SECONDS)
            .retryOnConnectionFailure(false)
            .build()
    }
}
