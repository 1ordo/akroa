// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.mock

import com.sun.net.httpserver.HttpExchange
import com.sun.net.httpserver.HttpServer
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import java.net.InetAddress
import java.net.InetSocketAddress
import java.security.MessageDigest
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.Executors

/**
 * A stand-in for the real server, written from the version 1 contract and
 * nothing else. It keeps everything in memory and uses only the JDK's own
 * HTTP server.
 *
 * Tests can make it misbehave: [failNext] answers the next matching requests
 * with a status of your choice, [neverConfirm] makes `complete` say 409,
 * [goneOnComplete] makes it answer as for a recording that fell inside a
 * forgotten stretch, and [deleteOnServer] deletes one as the web page does.
 * [holdPrivate] makes it keep a Private recording unprocessed, as the real
 * server does unless told otherwise, and [ask] makes it wait for the owner.
 * A deleted id stays dead: registering it again answers 410.
 *
 * Checks that drive the app from outside, such as the emulator scripts, use a
 * few extra routes under `/__mock/`. They are not part of the contract and
 * need no token:
 *
 *   GET  /__mock/state    what the server holds: recordings, forgets, request count
 *   POST /__mock/fail     {"pattern","status","times"}  same as [failNext]
 *   POST /__mock/status   {"client_id","status","title","reason"}  pretend processing moved on
 *   POST /__mock/reset    forget everything
 */
class MockAkroaServer(
    private val token: String = "test-token",
    port: Int = 0,
    /** Listen on every network interface, for a real phone on the same Wi-Fi. Off by default. */
    lan: Boolean = false,
    /** The read-only token. It may not use this API: 403. */
    private val readOnlyToken: String = "mcp-token",
) : AutoCloseable {

    class Recording(
        val clientId: String,
        val body: JsonObject,
        var mode: String,
        var status: String = "receiving",
        val expected: Map<String, Pair<Long, String>>,
        val received: MutableMap<String, ByteArray> = LinkedHashMap(),
        var title: String? = null,
        /** "personal" or "unsure" while [status] is "waiting". */
        var reason: String? = null,
    ) {
        val missing: List<String> get() = expected.keys.filter { it !in received }
    }

    val recordings = LinkedHashMap<String, Recording>()
    val forgets = CopyOnWriteArrayList<Pair<String, String>>()
    val log = CopyOnWriteArrayList<String>()

    /** Ids that were deleted. */
    val deleted: MutableSet<String> = java.util.concurrent.ConcurrentHashMap.newKeySet()

    @Volatile var neverConfirm = false
    @Volatile var goneOnComplete = false
    /** A Private recording is confirmed as "unprocessed" and stays that way until asked for. */
    @Volatile var holdPrivate = false
    private val failures = CopyOnWriteArrayList<Triple<Regex, Int, IntArray>>()

    // This machine only, unless asked: the /__mock/ routes need no token.
    private val server: HttpServer = HttpServer.create(
        if (lan) InetSocketAddress(port) else InetSocketAddress(InetAddress.getLoopbackAddress(), port),
        0,
    )
    val port: Int get() = server.address.port
    val baseUrl: String get() = "http://127.0.0.1:$port"

    init {
        server.createContext("/") { ex -> handleSafely(ex) }
        server.executor = Executors.newFixedThreadPool(4)
        server.start()
    }

    /** The next [times] requests whose "METHOD path" matches [pattern] get [status]. */
    fun failNext(pattern: String, status: Int, times: Int = 1) {
        failures += Triple(Regex(pattern), status, intArrayOf(times))
    }

    /** Deletes a recording the way the web page does. */
    @Synchronized
    fun deleteOnServer(clientId: String) {
        recordings.remove(clientId)
        deleted += clientId
    }

    /** The server heard the opening and now waits for the owner: [reason] is "personal" or "unsure". */
    @Synchronized
    fun ask(clientId: String, reason: String) {
        recordings[clientId]?.let {
            it.status = "waiting"
            it.reason = reason
        }
    }

    fun requests(pattern: String): Int = log.count { Regex(pattern).containsMatchIn(it) }

    override fun close() = server.stop(0)

    private fun handleSafely(ex: HttpExchange) {
        try {
            handle(ex)
        } catch (e: Exception) {
            error(ex, 500, "internal", e.message ?: "mock server error")
        } finally {
            ex.close()
        }
    }

    @Synchronized
    private fun handle(ex: HttpExchange) {
        val method = ex.requestMethod
        val path = ex.requestURI.path.trimEnd('/')
        val line = "$method $path"
        val bytes = ex.requestBody.readBytes()

        if (path.startsWith("/__mock/")) return control(ex, method, path, bytes)

        val bearer = ex.requestHeaders.getFirst("Authorization")
        if (bearer == "Bearer $readOnlyToken") {
            return error(ex, 403, "forbidden", "This token can only read through the MCP", line)
        }
        if (bearer != "Bearer $token") {
            return error(ex, 401, "unauthorized", "Missing or wrong bearer token", line)
        }
        failures.firstOrNull { it.first.containsMatchIn(line) && it.third[0] > 0 }?.let {
            it.third[0]--
            return error(ex, it.second, "injected", "Failure injected by the test", line)
        }

        val parts = path.removePrefix("/api/v1").split('/').filter(String::isNotEmpty)
        if (!path.startsWith("/api/v1")) return error(ex, 404, "not_found", "No such route", line)

        when {
            method == "GET" && parts == listOf("health") ->
                reply(ex, 200, buildJsonObject { put("status", "ok"); put("api", 1) }, line)

            method == "POST" && parts == listOf("recordings") -> register(ex, bytes, line)

            method == "POST" && parts == listOf("forget") -> {
                val o = parse(bytes) ?: return error(ex, 400, "bad_json", "Body is not JSON", line)
                val from = o.string("from") ?: return error(ex, 400, "bad_request", "from is required", line)
                val to = o.string("to") ?: return error(ex, 400, "bad_request", "to is required", line)
                forgets += from to to
                reply(ex, 200, buildJsonObject { put("recordings_changed", recordings.size) }, line)
            }

            parts.size >= 2 && parts[0] == "recordings" -> {
                val rec = recordings[parts[1]] ?: return error(ex, 404, "not_found", "No such recording", line)
                when {
                    method == "PUT" && parts.size == 4 && parts[2] == "tracks" -> putTrack(ex, rec, parts[3], bytes, line)
                    method == "POST" && parts.size == 3 && parts[2] == "complete" -> {
                        if (rec.missing.isNotEmpty() || neverConfirm) {
                            reply(ex, 409, buildJsonObject {
                                put("confirmed", false)
                                put("missing_tracks", buildJsonArray { rec.missing.forEach { add(JsonPrimitive(it)) } })
                            }, line)
                        } else if (goneOnComplete) {
                            deleteOnServer(rec.clientId)
                            reply(ex, 200, buildJsonObject { put("confirmed", true); put("status", "done"); put("gone", true) }, line)
                        } else {
                            if (rec.status == "receiving") rec.status = if (holdPrivate && rec.mode == "private") "unprocessed" else "queued"
                            reply(ex, 200, buildJsonObject { put("confirmed", true); put("status", rec.status) }, line)
                        }
                    }
                    method == "GET" && parts.size == 2 -> reply(ex, 200, describe(rec), line)
                    method == "PATCH" && parts.size == 2 -> {
                        val mode = parse(bytes)?.string("mode")
                        if (mode != "work" && mode != "private") return error(ex, 400, "bad_request", "mode must be work or private", line)
                        rec.mode = mode
                        // An explicit Work is an answer. Private under the hold is kept as sound only.
                        if (rec.status == "waiting") {
                            rec.reason = null
                            rec.status = if (mode == "work") "queued" else "unprocessed"
                        } else if (holdPrivate && mode == "private" && rec.status != "receiving") {
                            rec.status = "unprocessed"
                        } else if (mode == "work" && rec.status == "unprocessed") {
                            rec.status = "queued"
                        }
                        reply(ex, 200, describe(rec), line)
                    }
                    method == "POST" && parts.size == 3 && parts[2] == "decision" -> {
                        when (parse(bytes)?.string("decision")) {
                            "work" -> { rec.mode = "work"; rec.status = "queued"; rec.reason = null }
                            "private" -> { rec.mode = "private"; rec.status = "unprocessed"; rec.reason = null }
                            "transcribe" -> {
                                if (rec.mode != "private" && rec.status != "waiting") {
                                    return error(ex, 409, "not_private", "Only a Private recording can be transcribed for the owner alone", line)
                                }
                                rec.mode = "private"; rec.status = "queued"; rec.reason = null
                            }
                            "delete" -> {
                                deleteOnServer(rec.clientId)
                                log += "$line -> 204"
                                ex.sendResponseHeaders(204, -1)
                                return
                            }
                            else -> return error(ex, 400, "bad_request", "decision must be work, private, transcribe or delete", line)
                        }
                        reply(ex, 200, describe(rec), line)
                    }
                    method == "DELETE" && parts.size == 2 -> {
                        deleteOnServer(rec.clientId)
                        log += "$line -> 204"
                        ex.sendResponseHeaders(204, -1)
                    }
                    else -> error(ex, 404, "not_found", "No such route", line)
                }
            }

            else -> error(ex, 404, "not_found", "No such route", line)
        }
    }

    private fun control(ex: HttpExchange, method: String, path: String, bytes: ByteArray) {
        val body = parse(bytes)
        val answer = when {
            method == "GET" && path == "/__mock/state" -> buildJsonObject {
                put("requests", log.size)
                put("recordings", buildJsonArray {
                    recordings.values.forEach { rec ->
                        add(buildJsonObject {
                            put("client_id", rec.clientId)
                            put("mode", rec.mode)
                            put("status", rec.status)
                            put("previous_client_id", rec.body["previous_client_id"] ?: JsonNull)
                            put("missing", buildJsonArray { rec.missing.forEach { add(JsonPrimitive(it)) } })
                            put("tracks", buildJsonObject {
                                rec.received.forEach { (name, data) ->
                                    put(name, buildJsonObject { put("bytes", data.size); put("sha256", sha256(data)) })
                                }
                            })
                        })
                    }
                })
                put("forgets", buildJsonArray {
                    forgets.forEach { (from, to) -> add(buildJsonObject { put("from", from); put("to", to) }) }
                })
            }
            method == "POST" && path == "/__mock/fail" && body != null -> {
                failNext(body.string("pattern") ?: ".", body.text("status")?.toIntOrNull() ?: 503, body.text("times")?.toIntOrNull() ?: 1)
                buildJsonObject { put("ok", true) }
            }
            method == "POST" && path == "/__mock/status" && body != null -> {
                val rec = recordings[body.string("client_id")]
                if (rec != null) {
                    body.string("status")?.let { rec.status = it }
                    body.string("title")?.let { rec.title = it }
                    rec.reason = body.string("reason")
                }
                buildJsonObject { put("ok", rec != null) }
            }
            method == "POST" && path == "/__mock/reset" -> {
                recordings.clear(); forgets.clear(); failures.clear(); log.clear(); deleted.clear(); neverConfirm = false; goneOnComplete = false; holdPrivate = false
                buildJsonObject { put("ok", true) }
            }
            else -> buildJsonObject { put("ok", false) }
        }
        val out = answer.toString().toByteArray()
        ex.responseHeaders.add("Content-Type", "application/json")
        ex.sendResponseHeaders(200, out.size.toLong())
        ex.responseBody.use { it.write(out) }
    }

    private fun register(ex: HttpExchange, bytes: ByteArray, line: String) {
        val o = parse(bytes) ?: return error(ex, 400, "bad_json", "Body is not JSON", line)
        val id = o.string("client_id") ?: return error(ex, 400, "bad_request", "client_id is required", line)
        for (key in listOf("started_at", "ended_at", "mode", "source", "apps", "previous_client_id", "tracks")) {
            if (key !in o) return error(ex, 400, "bad_request", "$key is required", line)
        }
        val mode = o.string("mode")
        if (mode != "work" && mode != "private") return error(ex, 400, "bad_request", "mode must be work or private", line)
        if (o.string("source") !in setOf("call", "room")) return error(ex, 400, "bad_request", "source must be call or room", line)
        for (key in listOf("started_at", "ended_at")) {
            val t = o.string(key).orEmpty()
            if (!RFC3339_WITH_OFFSET.matches(t)) return error(ex, 400, "bad_request", "$key must be RFC 3339 with an offset", line)
        }

        if (id in deleted) return error(ex, 410, "deleted", "This recording was deleted and cannot be sent again", line)

        val existing = recordings[id]
        val rec = existing ?: Recording(
            clientId = id,
            body = o,
            mode = mode,
            expected = o.getValue("tracks").jsonArray.associate {
                val t = it.jsonObject
                t.string("name")!! to (t.getValue("bytes").jsonPrimitive.content.toLong() to t.string("sha256")!!)
            },
        ).also { recordings[id] = it }

        reply(ex, if (existing == null) 201 else 200, buildJsonObject {
            put("client_id", id)
            put("status", rec.status)
            put("missing_tracks", buildJsonArray { rec.missing.forEach { add(JsonPrimitive(it)) } })
        }, line)
    }

    private fun putTrack(ex: HttpExchange, rec: Recording, name: String, bytes: ByteArray, line: String) {
        val announced = rec.expected[name] ?: return error(ex, 404, "not_found", "No such track", line)
        val header = ex.requestHeaders.getFirst("X-Content-SHA256")
            ?: return error(ex, 400, "bad_request", "X-Content-SHA256 is required", line)
        val actual = sha256(bytes)
        // The contract says "422 when the hash doesn't match" without saying which
        // two hashes. This mock checks both the header and the registered value.
        if (!actual.equals(header, ignoreCase = true) || !actual.equals(announced.second, ignoreCase = true)) {
            return error(ex, 422, "hash_mismatch", "Body does not match its SHA-256", line)
        }
        rec.received[name] = bytes
        reply(ex, 200, buildJsonObject { put("name", name); put("bytes", bytes.size); put("sha256", actual) }, line)
    }

    private fun describe(rec: Recording) = buildJsonObject {
        put("client_id", rec.clientId)
        put("status", rec.status)
        put("mode", rec.mode)
        put("title", rec.title?.let { JsonPrimitive(it) } ?: JsonNull)
        put("error", JsonNull)
        put("reason", rec.reason?.let { JsonPrimitive(it) } ?: JsonNull)
    }

    private fun reply(ex: HttpExchange, status: Int, body: JsonObject, line: String) {
        log += "$line -> $status"
        val out = body.toString().toByteArray()
        ex.responseHeaders.add("Content-Type", "application/json")
        ex.sendResponseHeaders(status, out.size.toLong())
        ex.responseBody.use { it.write(out) }
    }

    private fun error(ex: HttpExchange, status: Int, code: String, message: String, line: String = "") {
        if (line.isNotEmpty()) log += "$line -> $status"
        val out = buildJsonObject {
            put("error", buildJsonObject { put("code", code); put("message", message) })
        }.toString().toByteArray()
        ex.responseHeaders.add("Content-Type", "application/json")
        ex.sendResponseHeaders(status, out.size.toLong())
        ex.responseBody.use { it.write(out) }
    }

    private fun parse(bytes: ByteArray): JsonObject? =
        runCatching { Json.parseToJsonElement(String(bytes)).jsonObject }.getOrNull()

    private fun JsonObject.text(key: String): String? = (this[key] as? JsonPrimitive)?.content

    private fun JsonObject.string(key: String): String? =
        (this[key] as? JsonPrimitive)?.takeIf { it.isString }?.content

    companion object {
        private val RFC3339_WITH_OFFSET = Regex("""\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?(Z|[+-]\d\d:\d\d)""")

        fun sha256(bytes: ByteArray): String =
            MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

        @Suppress("unused")
        val emptyArray = JsonArray(emptyList())
    }
}
