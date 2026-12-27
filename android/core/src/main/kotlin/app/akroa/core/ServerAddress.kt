// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.core

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import java.net.URI
import java.net.URLDecoder

object ServerAddress {
    enum class Problem { EMPTY, NOT_AN_ADDRESS, NEEDS_HTTPS }

    sealed interface Check {
        data class Ok(val url: String) : Check
        data class Bad(val problem: Problem) : Check
    }

    /**
     * HTTPS only. Plain HTTP is accepted solely when [allowCleartext] is set,
     * which only the local test build does.
     */
    fun check(input: String, allowCleartext: Boolean): Check {
        val text = input.trim().trimEnd('/')
        if (text.isEmpty()) return Check.Bad(Problem.EMPTY)
        val uri = runCatching { URI(text) }.getOrNull() ?: return Check.Bad(Problem.NOT_AN_ADDRESS)
        val scheme = uri.scheme?.lowercase()
        if (uri.host.isNullOrBlank() || (scheme != "https" && scheme != "http")) return Check.Bad(Problem.NOT_AN_ADDRESS)
        if (scheme == "http" && !allowCleartext) return Check.Bad(Problem.NEEDS_HTTPS)
        return Check.Ok(text)
    }

    /**
     * Where a recording can be read on the server's web page, as the API
     * contract defines it. The server asks for a sign-in the first time and
     * then goes on to this page.
     */
    fun recordingPage(base: String, clientId: String): String = base.trimEnd('/') + "/recordings/" + clientId
}

/**
 * What a setup QR code may hold. Two shapes are understood:
 *   {"url":"https://…","token":"…"}
 *   akroa://pair?url=https%3A%2F%2F…&token=…
 */
object Pairing {
    data class Payload(val url: String, val token: String)

    fun parse(text: String): Payload? {
        val t = text.trim()
        if (t.startsWith("{")) {
            return runCatching {
                val o = Json.parseToJsonElement(t).jsonObject
                val url = (o["url"] ?: o["server"])?.jsonPrimitive?.content
                val token = o["token"]?.jsonPrimitive?.content
                if (url.isNullOrBlank() || token.isNullOrBlank()) null else Payload(url, token)
            }.getOrNull()
        }
        if (t.startsWith("akroa://pair?", ignoreCase = true)) {
            val params = t.substringAfter('?').split('&').mapNotNull {
                val k = it.substringBefore('=', "")
                if (k.isEmpty()) null else k to URLDecoder.decode(it.substringAfter('='), "UTF-8")
            }.toMap()
            val url = params["url"]
            val token = params["token"]
            return if (url.isNullOrBlank() || token.isNullOrBlank()) null else Payload(url, token)
        }
        return null
    }
}
